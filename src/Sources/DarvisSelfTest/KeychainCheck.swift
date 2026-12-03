import Foundation
import LocalAuthentication
import Security
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor func keychainCheck() async throws {
    try require(KeychainAccess.outcome(errSecSuccess) == .found && KeychainAccess.outcome(errSecItemNotFound) == .missing,
                "success → found, not found → missing")
    try require([errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled].allSatisfy { KeychainAccess.outcome($0) == .unavailable },
                "interaction not allowed / auth failed / user canceled → unavailable, not missing")
    try require(KeychainAccess.outcome(errSecParam) == .failed, "other errors → failed")

    let quiet = KeychainAccess.quiet([kSecClass as String: kSecClassGenericPassword])
    let context = quiet[kSecUseAuthenticationContext as String] as? LAContext
    try require(context?.interactionNotAllowed == true, "the read query carries an LAContext that may not interact")
    try require(InteractionSwitch.system != nil, "the login-keychain interaction switch is found")

    let ran = Flags()
    let broken: [(String, InteractionSwitch?)] = [
        ("missing symbols", nil),
        ("get fails", InteractionSwitch(get: { nil }, set: { _ in true })),
        ("set fails", InteractionSwitch(get: { true }, set: { _ in false })),
    ]
    for (label, toggle) in broken {
        let status = KeychainAccess.withoutAsking(switch: toggle) { ran.add("body"); return errSecSuccess }
        try require(status == errSecInteractionNotAllowed && !ran.has("body"), "switch \(label): call not made, unavailable")
        let read = KeychainAccess.copy([kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: "app.darvis.selftest.\(UUID().uuidString)"], switch: toggle)
        try require(read.outcome == .unavailable, "switch \(label): read comes back unavailable without reading")
    }
    let working = InteractionSwitch(get: { ran.add("get"); return true }, set: { ran.add("set \($0)"); return true })
    _ = KeychainAccess.withoutAsking(switch: working) { ran.add("body"); return errSecSuccess }
    try require(ran.log == ["get", "set false", "body", "set true"], "working switch: off for the call, restored after")

    let address = "100.64.0.1"
    let saved = try PairingEndpoint.generate(host: address, port: 18741, name: "Mac")
    var generated = 0
    let make = { () throws -> PairingEndpoint in generated += 1; return try .generate(host: address, port: 18741, name: "Mac") }
    do {
        _ = try HostPairingChoice.pick(rotate: false, address: address, load: { throw KeychainUnavailable() }, generate: make)
        throw CheckError.failed("a locked Keychain issued a pairing")
    } catch is KeychainUnavailable {}
    try require(generated == 0, "locked Keychain: no new host pairing, the error reaches the user")
    let kept = try HostPairingChoice.pick(rotate: false, address: address, load: { saved }, generate: make)
    try require(kept.pair == saved && kept.saved == saved && generated == 0, "saved pairing for this address is reused (and not written again)")
    var loaded = false
    let rotated = try HostPairingChoice.pick(rotate: true, address: address, load: { loaded = true; return saved }, generate: make)
    try require(!loaded && generated == 1 && rotated.pair != saved && rotated.saved == nil, "rotate never reads the Keychain")
    _ = try HostPairingChoice.pick(rotate: false, address: address, load: { nil }, generate: make)
    try require(generated == 2, "nothing saved → a new pairing")

    let other = try PairingEndpoint.generate(host: "100.64.0.9", port: 18741, name: "Mac")
    let cases: [(String, () throws -> PairingEndpoint?)] = [
        ("nothing saved", { nil }), ("another address", { other }), ("locked", { throw KeychainUnavailable() }),
    ]
    for (label, load) in cases {
        generated = 0
        do {
            _ = try HostPairingChoice.pick(rotate: false, reuseOnly: true, address: address, load: load, generate: make)
            throw CheckError.failed("auto-start (\(label)) made a pairing")
        } catch is HostPairingChoice.NeedsUser {
            try require(label != "locked", "auto-start (\(label)): asks the user to turn it on again or issue a new code")
        } catch is KeychainUnavailable {
            try require(label == "locked", "auto-start (locked): the locked-Keychain message")
        }
        try require(generated == 0, "auto-start (\(label)): no new pairing, so nothing to write")
    }
    var writes = 0
    let reused = try HostPairingChoice.pick(rotate: false, reuseOnly: true, address: address, load: { saved }, generate: make)
    try HostPairingChoice.store(reused.pair, over: reused.saved) { _ in writes += 1 }
    try require(reused.pair == saved && generated == 0 && writes == 0, "auto-start reuses the saved pairing with zero writes")
    try HostPairingChoice.store(rotated.pair, over: nil) { _ in writes += 1 }
    try require(writes == 1, "a user's start writes the new pairing")

    let legacy = LegacyPhoneStorage(endpoint: try .generate(host: "100.64.0.2", port: 18741, name: "Mac"))
    let repository = PhonePairingRepository(storage: legacy)
    let restored = try repository.load()
    try require(restored.computers.map(\.endpoint) == [legacy.endpoint] && restored.selectedID == restored.computers.first?.id,
                "phone: legacy Mac restored in memory")
    try require(try repository.load() == restored, "phone: same id on every restore")
    try require(legacy.writes == 0 && legacy.removes == 0, "phone restore: zero writes, zero deletes")
    try repository.save(restored)
    try require(legacy.writes == 1 && legacy.removes == 1 && legacy.stored != nil, "phone: the next change persists the list, then removes the legacy item")

    for lockedLegacy in [false, true] {
        let storage = LockedPhoneStorage(lockedLegacy: lockedLegacy)
        do { _ = try PhonePairingRepository(storage: storage).load(); throw CheckError.failed("locked phone storage loaded") }
        catch is KeychainUnavailable {}
        try require(storage.writes == 0 && storage.removes == 0,
                    lockedLegacy ? "phone: locked legacy item is not migrated or removed" : "phone: locked list is not overwritten")
    }

    let mac = PairedComputer(endpoint: try .generate(host: "100.64.0.3", port: 18741, name: "Mac"))
    let unlocking = UnlockingPhoneStorage(saved: try JSONEncoder().encode(PairedComputers(computers: [mac])))
    let pairing = PhonePairing(storage: unlocking, makeClient: { RemoteClient(endpoint: $0) })
    pairing.restore()
    try require(pairing.computers.isEmpty && pairing.needsRestore && pairing.error != nil, "phone locked: empty list, 다시 시도 offered")
    unlocking.locked = false
    pairing.restore()
    try require(pairing.computers.map(\.id) == [mac.id] && !pairing.needsRestore && pairing.error == nil,
                "phone 다시 시도 after unlock: saved list restored")
    try require(unlocking.writes == 0 && unlocking.removes == 0, "phone 다시 시도: zero writes, zero deletes")

    try phoneRemoveThoughtCacheCheck()

    try pairingKeychainCheck()

    let missing = KeychainAccess.copy([kSecClass as String: kSecClassGenericPassword,
                                       kSecAttrService as String: "app.darvis.selftest.\(UUID().uuidString)",
                                       kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne])
    try require(missing.outcome == .missing || missing.outcome == .unavailable, "real read of a missing item: \(missing.status), no dialog")
}

@MainActor func phoneRemoveThoughtCacheCheck() throws {
    let mac = PairedComputer(endpoint: try .generate(host: "100.64.0.3", port: 18741, name: "Mac"))
    let thoughtsBase = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-phone-remove-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: thoughtsBase) }
    let other = PairedComputer(endpoint: try .generate(host: "100.64.0.4", port: 18741, name: "Studio"))
    let removing = UnlockingPhoneStorage(saved: try JSONEncoder().encode(PairedComputers(computers: [mac, other])))
    removing.locked = false
    let removal = PhonePairing(storage: removing, makeClient: { RemoteClient(endpoint: $0) })
    removal.thoughtsBase = thoughtsBase
    removal.restore()
    let goneCache = PhoneThoughtCache(base: thoughtsBase, computer: mac.endpoint.identity)
    let keptCache = PhoneThoughtCache(base: thoughtsBase, computer: other.endpoint.identity)
    try goneCache.rememberSupport(); try keptCache.rememberSupport()
    try require(removal.remove(mac.id) && removal.computers.map(\.id) == [other.id], "phone remove: the Mac leaves the list")
    try require(!FileManager.default.fileExists(atPath: goneCache.root.path) && keptCache.remembersSupport,
                "phone remove: the removed Mac's thought cache is deleted, the other Mac's stays")
    print("PASS phone remove: a removed Mac's thought cache leaves the phone")
}

private func pairingKeychainCheck() throws {
    let fake = FakePairingCalls()
    let store = PairingKeychain.Store(switch: fake.toggle, calls: fake.calls)
    let service = DarvisProfile.keychainService("app.darvis.pairing.v1")
    try require(store.items.service == service, "PairingKeychain: the pairing service")
    for account in ["host", "phone", "phone-computers"] {
        fake.copyStatus = errSecInteractionNotAllowed
        do {
            _ = try store.loadData(account: account, limit: 4096)
            throw CheckError.failed("PairingKeychain locked read (\(account)): throws KeychainUnavailable, not nothing saved")
        } catch is KeychainUnavailable {}
        print("PASS: PairingKeychain locked read (\(account)): throws KeychainUnavailable, not nothing saved")
        fake.copyStatus = errSecItemNotFound
        try require(try store.loadData(account: account, limit: 4096) == nil, "PairingKeychain not found (\(account)): nothing saved")
    }

    let secret = Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    try store.saveData(secret, account: "host")
    try store.remove(account: "host")
    let log = fake.log
    for kind in ["copy", "update", "add", "delete"] {
        let queries = log.filter { $0.kind == kind }.map(\.query)
        try require(!queries.isEmpty && queries.allSatisfy { $0[kSecAttrService as String] as? String == service },
                    "PairingKeychain \(kind) query: the pairing service")
        try require(queries.allSatisfy { $0[kSecAttrSynchronizable as String] as? Bool == false },
                    "PairingKeychain \(kind) query: never syncs to iCloud (kSecAttrSynchronizable false)")
    }
    let unlocked = kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
    try require(log.filter { $0.kind == "add" }.allSatisfy { $0.query[kSecAttrAccessible as String] as? String == unlocked },
                "PairingKeychain add query: readable only while this device is unlocked")
    try require(log.filter { $0.kind == "update" }.allSatisfy { $0.attributes?[kSecAttrAccessible as String] as? String == unlocked },
                "PairingKeychain update attributes: readable only while this device is unlocked")
}

private final class FakePairingCalls: @unchecked Sendable {
    struct Call { let kind: String; let query: [String: Any]; let attributes: [String: Any]? }
    private let lock = NSLock()
    private var recorded: [Call] = []
    private var allowed = true
    private var status = errSecItemNotFound
    var copyStatus: OSStatus {
        get { lock.withLock { status } }
        set { lock.withLock { status = newValue } }
    }
    var log: [Call] { lock.withLock { recorded } }
    var toggle: InteractionSwitch {
        InteractionSwitch(get: { [self] in lock.withLock { allowed } }, set: { [self] value in lock.withLock { allowed = value }; return true })
    }
    var calls: KeychainCalls {
        KeychainCalls(add: { [self] in record("add", $0); return errSecSuccess },
                      update: { [self] in record("update", $0, $1); return errSecItemNotFound },
                      delete: { [self] in record("delete", $0); return errSecSuccess },
                      copy: { [self] in record("copy", $0); return (copyStatus, nil) })
    }
    private func record(_ kind: String, _ query: [String: Any], _ attributes: [String: Any]? = nil) {
        lock.withLock { recorded.append(Call(kind: kind, query: query, attributes: attributes)) }
    }
}

private final class Flags: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var log: [String] = []
    func add(_ value: String) { lock.lock(); log.append(value); lock.unlock() }
    func has(_ value: String) -> Bool { lock.lock(); defer { lock.unlock() }; return log.contains(value) }
}

@MainActor private final class LegacyPhoneStorage: PhonePairingStorage {
    let endpoint: PairingEndpoint
    var stored: Data?
    var writes = 0, removes = 0
    private var legacyGone = false
    init(endpoint: PairingEndpoint) { self.endpoint = endpoint }
    func read() throws -> Data? { stored }
    func write(_ data: Data) throws { writes += 1; stored = data }
    func readLegacy() throws -> PairingEndpoint? { legacyGone ? nil : endpoint }
    func removeLegacy() throws { removes += 1; legacyGone = true }
}

@MainActor private final class UnlockingPhoneStorage: PhonePairingStorage {
    let saved: Data
    var locked = true
    var writes = 0, removes = 0
    init(saved: Data) { self.saved = saved }
    func read() throws -> Data? { if locked { throw KeychainUnavailable() }; return saved }
    func write(_ data: Data) throws { writes += 1 }
    func readLegacy() throws -> PairingEndpoint? { if locked { throw KeychainUnavailable() }; return nil }
    func removeLegacy() throws { removes += 1 }
}

@MainActor private final class LockedPhoneStorage: PhonePairingStorage {
    let lockedLegacy: Bool
    var writes = 0, removes = 0
    init(lockedLegacy: Bool) { self.lockedLegacy = lockedLegacy }
    func read() throws -> Data? { if lockedLegacy { return nil }; throw KeychainUnavailable() }
    func write(_ data: Data) throws { writes += 1 }
    func readLegacy() throws -> PairingEndpoint? { throw KeychainUnavailable() }
    func removeLegacy() throws { removes += 1 }
}
