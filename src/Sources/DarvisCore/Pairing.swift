import Foundation
import Security

public struct PairingEndpoint: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let version: Int
    public let host: String
    public let port: UInt16
    public let name: String
    public let identity: UUID
    public let secret: Data
    public var description: String { "PairingEndpoint(redacted)" }
    public var debugDescription: String { description }
    public var pushID: String {
        var data = Data(identity.uuidString.utf8)
        data.append(secret)
        return String(data.sha256Hex.prefix(16))
    }

    public init(host: String, port: UInt16, name: String, identity: UUID, secret: Data) throws {
        self.version = 1; self.host = host; self.port = port; self.name = name
        self.identity = identity; self.secret = secret
        try validate()
    }
    public static func generate(host: String, port: UInt16, name: String) throws -> PairingEndpoint {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw DarvisError.unpaired }
        return try PairingEndpoint(host: host, port: port, name: name, identity: UUID(), secret: Data(bytes))
    }
    public func validate() throws {
        guard version == 1, secret.count == 32, port > 0,
              !name.isEmpty, name.utf8.count <= 100, !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              Self.validHost(host) else { throw DarvisError.unpaired }
    }
    private static func validHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253, host.utf8.allSatisfy({ $0 < 128 }) else { return false }
        if host == "localhost" { return true }
        if host.hasSuffix(".local") {
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            return labels.count >= 2 && labels.allSatisfy { label in
                !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
                label.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
            }
        }
        return IPv4.octets(host, leadingZeros: false).map(IPv4.isPrivate) ?? false
    }
    public func pairingCode() throws -> String {
        try validate()
        return "DARVIS1:" + (try JSONEncoder().encode(self)).base64EncodedString()
    }
    public init(pairingCode: String) throws {
        guard pairingCode.utf8.count <= 4096, pairingCode.hasPrefix("DARVIS1:"),
              let data = Data(base64Encoded: String(pairingCode.dropFirst(8))) else { throw DarvisError.unpaired }
        do { self = try JSONDecoder().decode(Self.self, from: data) }
        catch { throw DarvisError.unpaired }
        try validate()
    }
}

public enum Tailnet {
    public static func isTunnel(_ interface: String) -> Bool { interface.hasPrefix("utun") }

    public static func isTailscale(_ host: String, interface: String) -> Bool { IPv4.isCGNAT(host) && isTunnel(interface) }
}

public enum PairingKeychain {
    public static func load(account: String) throws -> PairingEndpoint? {
        guard let data = try loadData(account: account, limit: 4096) else { return nil }
        guard let endpoint = try? JSONDecoder().decode(PairingEndpoint.self, from: data) else { throw failure }
        try endpoint.validate()
        return endpoint
    }
    package static func loadData(account: String, limit: Int) throws -> Data? {
        try Store().loadData(account: account, limit: limit)
    }
    public static func save(_ endpoint: PairingEndpoint, account: String) throws {
        try endpoint.validate()
        try saveData(JSONEncoder().encode(endpoint), account: account)
    }
    package static func saveData(_ data: Data, account: String) throws { try Store().saveData(data, account: account) }
    public static func remove(account: String) throws { try Store().remove(account: account) }

    package struct Store: Sendable {
        package let items: GenericPasswords
        package init(switch toggle: InteractionSwitch? = InteractionSwitch.system, calls: KeychainCalls = .system) {
            items = GenericPasswords(service: DarvisProfile.keychainService("app.darvis.pairing.v1"), writes: .mayAsk,
                                     accessible: .whenUnlockedThisDeviceOnly, notSynchronizable: true, updateSetsAccessible: true,
                                     switch: toggle, calls: calls)
        }
        private func checked(_ account: String) throws -> String {
            guard ["host", "phone", "phone-computers"].contains(account) else { throw DarvisError.unpaired }
            return account
        }
        package func loadData(account: String, limit: Int) throws -> Data? {
            let read = items.read(try checked(account))
            switch read.outcome {
            case .missing: return nil
            case .unavailable:
                KeychainAccess.noteUnavailable("pairing.\(account)", status: read.status)
                throw KeychainUnavailable()
            case .failed: throw PairingKeychain.failure
            case .found:
                guard let data = read.data, data.count <= limit else { throw PairingKeychain.failure }
                return data
            }
        }
        package func saveData(_ data: Data, account: String) throws {
            guard items.save(data, account: try checked(account)) == errSecSuccess else { throw PairingKeychain.failure }
        }
        package func remove(account: String) throws {
            let status = items.delete(try checked(account))
            guard status == errSecSuccess || status == errSecItemNotFound else { throw PairingKeychain.failure }
        }
    }
    private static var failure: DarvisError { .transport("연결 정보를 기기에 안전하게 저장하지 못했어요. 잠금을 해제한 뒤 다시 시도해 주세요.") }
}
