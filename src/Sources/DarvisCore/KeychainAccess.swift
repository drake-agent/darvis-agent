import Foundation
import Darwin
import LocalAuthentication
import OSLog
import Security

package enum KeychainAccess {
    package enum Outcome: Equatable, Sendable { case found, missing, unavailable, failed }

    package static func outcome(_ status: OSStatus) -> Outcome {
        switch status {
        case errSecSuccess: .found
        case errSecItemNotFound: .missing
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled: .unavailable
        default: .failed
        }
    }

    package static func quiet(_ query: [String: Any]) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query = query
        query[kSecUseAuthenticationContext as String] = context
        return query
    }

    package static func copy(_ query: [String: Any], switch toggle: InteractionSwitch? = InteractionSwitch.system)
        -> (outcome: Outcome, status: OSStatus, item: CFTypeRef?) {
        let query = quiet(query)
        var item: CFTypeRef?
        let status = withoutAsking(switch: toggle) { SecItemCopyMatching(query as CFDictionary, &item) }
        return (outcome(status), status, item)
    }

    package static func withoutAsking(switch toggle: InteractionSwitch? = InteractionSwitch.system,
                                      _ body: () throws -> OSStatus) rethrows -> OSStatus {
        lock.lock(); defer { lock.unlock() }
        #if os(macOS)
        guard let toggle, let was = toggle.get(), toggle.set(false) else { return errSecInteractionNotAllowed }
        defer { _ = toggle.set(was) }
        #endif
        return try body()
    }

    package static func interactive<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }

    package static func noteUnavailable(_ key: String, status: OSStatus) {
        lock.lock()
        let first = noted.insert(key).inserted
        lock.unlock()
        guard first else { return }
        Logger(subsystem: "app.darvis", category: "Keychain")
            .notice("\(key, privacy: .public) unavailable without asking (\(status, privacy: .public))")
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var noted: Set<String> = []

    #if os(macOS)
    fileprivate typealias SetAllowed = @convention(c) (UInt8) -> Int32
    fileprivate typealias GetAllowed = @convention(c) (UnsafeMutablePointer<UInt8>) -> Int32
    fileprivate static let legacySetter: SetAllowed? = symbol("SecKeychainSetUserInteractionAllowed")
    fileprivate static let legacyGetter: GetAllowed? = symbol("SecKeychainGetUserInteractionAllowed")
    private static func symbol<T>(_ name: String) -> T? {
        guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }
    #endif
}

package struct GenericPasswords: Sendable {
    package enum Writes: Sendable {
        case quiet
        case mayAsk
    }
    package enum Accessible: Sendable {
        case afterFirstUnlockThisDeviceOnly, whenUnlockedThisDeviceOnly
        var value: CFString {
            switch self {
            case .afterFirstUnlockThisDeviceOnly: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            case .whenUnlockedThisDeviceOnly: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            }
        }
    }

    package let service: String
    package let writes: Writes
    package let accessible: Accessible
    package let notSynchronizable: Bool
    package let updateSetsAccessible: Bool
    private let toggle: InteractionSwitch?
    private let calls: KeychainCalls

    package init(service: String, writes: Writes, accessible: Accessible = .afterFirstUnlockThisDeviceOnly,
                 notSynchronizable: Bool = false, updateSetsAccessible: Bool = false,
                 switch toggle: InteractionSwitch? = InteractionSwitch.system, calls: KeychainCalls = .system) {
        self.service = service; self.writes = writes; self.accessible = accessible
        self.notSynchronizable = notSynchronizable; self.updateSetsAccessible = updateSetsAccessible
        self.toggle = toggle; self.calls = calls
    }

    package func match(_ account: String) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        if notSynchronizable { query[kSecAttrSynchronizable as String] = false }
        return query
    }

    package func queries(_ account: String) -> (read: [String: Any], match: [String: Any], add: [String: Any]) {
        var read = match(account)
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var add = match(account)
        add[kSecAttrAccessible as String] = accessible.value
        return (KeychainAccess.quiet(read), writeQuery(match(account)), writeQuery(add))
    }

    package func read(_ account: String) -> (outcome: KeychainAccess.Outcome, status: OSStatus, data: Data?) {
        let query = queries(account).read
        let calls = calls
        var data: Data?
        let status = KeychainAccess.withoutAsking(switch: toggle) {
            let answer = calls.copy(query)
            data = answer.data
            return answer.status
        }
        return (KeychainAccess.outcome(status), status, data)
    }

    package func save(_ data: Data, account: String) -> OSStatus {
        let queries = queries(account)
        var add = queries.add
        add[kSecValueData as String] = data
        var attributes: [String: Any] = [kSecValueData as String: data]
        if updateSetsAccessible { attributes[kSecAttrAccessible as String] = accessible.value }
        let match = queries.match
        let calls = calls
        return write {
            let updated = calls.update(match, attributes)
            guard updated == errSecItemNotFound else { return updated }
            return calls.add(add)
        }
    }

    package func delete(_ account: String) -> OSStatus {
        let match = queries(account).match
        let calls = calls
        return write { calls.delete(match) }
    }

    private func writeQuery(_ query: [String: Any]) -> [String: Any] {
        writes == .quiet ? KeychainAccess.quiet(query) : query
    }

    private func write(_ body: () -> OSStatus) -> OSStatus {
        switch writes {
        case .quiet: KeychainAccess.withoutAsking(switch: toggle, body)
        case .mayAsk: KeychainAccess.interactive(body)
        }
    }
}

package struct KeychainCalls: Sendable {
    package let add: @Sendable ([String: Any]) -> OSStatus
    package let update: @Sendable ([String: Any], [String: Any]) -> OSStatus
    package let delete: @Sendable ([String: Any]) -> OSStatus
    package let copy: @Sendable ([String: Any]) -> (status: OSStatus, data: Data?)
    package init(add: @escaping @Sendable ([String: Any]) -> OSStatus,
                 update: @escaping @Sendable ([String: Any], [String: Any]) -> OSStatus,
                 delete: @escaping @Sendable ([String: Any]) -> OSStatus,
                 copy: @escaping @Sendable ([String: Any]) -> (status: OSStatus, data: Data?)) {
        self.add = add; self.update = update; self.delete = delete; self.copy = copy
    }
    package static let system = KeychainCalls(
        add: { SecItemAdd($0 as CFDictionary, nil) },
        update: { SecItemUpdate($0 as CFDictionary, $1 as CFDictionary) },
        delete: { SecItemDelete($0 as CFDictionary) },
        copy: { query in
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            return (status, item as? Data)
        })
}

package struct InteractionSwitch: Sendable {
    package let get: @Sendable () -> Bool?
    package let set: @Sendable (Bool) -> Bool
    package init(get: @escaping @Sendable () -> Bool?, set: @escaping @Sendable (Bool) -> Bool) { self.get = get; self.set = set }

    package static let system: InteractionSwitch? = {
        #if os(macOS)
        guard let setAllowed = KeychainAccess.legacySetter, let getAllowed = KeychainAccess.legacyGetter else { return nil }
        return InteractionSwitch(get: {
            var value: UInt8 = 1
            return getAllowed(&value) == errSecSuccess ? value != 0 : nil
        }, set: { setAllowed($0 ? 1 : 0) == errSecSuccess })
        #else
        return nil
        #endif
    }()
}

package struct KeychainUnavailable: LocalizedError {
    package init() {}
    package var errorDescription: String? { "키체인이 잠겨 있어 연결 정보를 읽지 못했어요. 잠금을 해제한 뒤 다시 시도하거나 새로 연결하세요." }
}
