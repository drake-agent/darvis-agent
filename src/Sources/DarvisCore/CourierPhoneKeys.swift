import Foundation
import CryptoKit
import Security
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

public enum CourierPhoneKeys {
    static let pins = GenericPasswords(service: "app.darvis.courier-pin", writes: .mayAsk, accessible: .whenUnlockedThisDeviceOnly,
                                       notSynchronizable: true)

    public enum Failure: Error, Equatable { case noEnclave, keyFailed, saveFailed }

    public static var available: Bool { SecureEnclave.isAvailable }

    public static func pin(for computer: UUID) -> CourierPhone.Pin? {
        guard let data = pins.read(computer.uuidString).data else { return nil }
        return try? JSONDecoder().decode(CourierPhone.Pin.self, from: data)
    }

    static func save(_ pin: CourierPhone.Pin, for computer: UUID) throws {
        let data: Data
        do { data = try JSONEncoder().encode(pin) } catch { throw Failure.saveFailed }
        guard pins.save(data, account: computer.uuidString) == errSecSuccess else { throw Failure.saveFailed }
    }

    private static func pendingAccount(_ computer: UUID) -> String { "pending.\(computer.uuidString)" }

    public static func pending(for computer: UUID) -> [CourierPhone.PendingPin] {
        guard let data = pins.read(pendingAccount(computer)).data else { return [] }
        return (try? JSONDecoder().decode([CourierPhone.PendingPin].self, from: data)) ?? []
    }

    public static func addPending(_ row: CourierPhone.PendingPin, for computer: UUID) throws {
        let rows = pending(for: computer).filter { $0.askID != row.askID } + [row]
        try writePending(Array(rows.suffix(CourierPhone.PendingPin.maxRows)), for: computer)
    }

    public static func settle(_ items: [CourierPhone.Item], for computer: UUID) -> CourierPhone.Pin? {
        let rows = pending(for: computer)
        guard !rows.isEmpty else { return nil }
        let (commit, keep) = CourierPhone.settle(rows, items: items)
        if let commit { guard (try? save(commit, for: computer)) != nil else { return nil } }
        if keep != rows { try? writePending(keep, for: computer) }
        return commit
    }

    private static func writePending(_ rows: [CourierPhone.PendingPin], for computer: UUID) throws {
        if rows.isEmpty {
            let status = pins.delete(pendingAccount(computer))
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.saveFailed }
            return
        }
        let data: Data
        do { data = try JSONEncoder().encode(rows) } catch { throw Failure.saveFailed }
        guard pins.save(data, account: pendingAccount(computer)) == errSecSuccess else { throw Failure.saveFailed }
    }

    public static func newKey() throws -> SecureEnclave.P256.Signing.PrivateKey {
        guard available else { throw Failure.noEnclave }
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           [.privateKeyUsage, .biometryCurrentSet], &error) else {
            throw Failure.keyFailed
        }
        do { return try SecureEnclave.P256.Signing.PrivateKey(accessControl: access) } catch { throw Failure.keyFailed }
    }

    public static func enroll(_ ask: CourierPhone.Ask, key: SecureEnclave.P256.Signing.PrivateKey, now: Date = Date()) throws -> (answer: Data, pin: CourierPhone.Pin) {
        guard ask.kind == .enroll, let authorityKey = ask.authorityKey, let keyVersion = ask.keyVersion else { throw CourierPhone.Failure.badAsk }
        let publicKey = key.publicKey.x963Representation
        let answer = try CourierPhone.enrollAnswer(ask, phonePublicKey: publicKey) { message in
            try key.signature(for: message).derRepresentation
        }
        let pin = CourierPhone.Pin(authorityKey: authorityKey, keyVersion: keyVersion, recoveryKey: ask.recoveryKey,
                                   phoneKey: key.dataRepresentation, phonePublicKey: publicKey, enrolledAt: now)
        return (answer, pin)
    }

    public static func seal(_ ask: CourierPhone.Ask, value: inout Data, pin: CourierPhone.Pin) throws -> Data {
        defer { value.resetBytes(in: 0..<value.count) }
        let key: SecureEnclave.P256.Signing.PrivateKey
        do {
            #if canImport(LocalAuthentication)
            let context = LAContext()
            context.localizedReason = "Courier 키 넣기" // copy:prompt
            key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: pin.phoneKey, authenticationContext: context)
            #else
            key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: pin.phoneKey)
            #endif
        } catch { throw CourierPhone.Failure.notEnrolled }
        return try CourierPhone.secretAnswer(ask, value: value, pin: pin) { message in
            try key.signature(for: message).derRepresentation
        }
    }
}
