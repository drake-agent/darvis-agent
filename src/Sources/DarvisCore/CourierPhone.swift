import Foundation
import CryptoKit

public enum CourierPhone {
    public static let askPath = "/v1/courier/ask"
    public static let waitPath = "/v1/courier/wait"
    public static let resultPath = "/v1/courier/result"
    public static let maxLifetime: TimeInterval = 15 * 60
    public static let maxAnswerBytes = 48 * 1024
    public static let maxValueBytes = 16 * 1024
    public static let enrollDomain = "estate-courier-phone-enroll-v1"
    public static let intakeDomain = "estate-courier-phone-intake-v1"

    public enum Kind: String, Codable, Sendable { case enroll, secret }

    public struct Ask: Codable, Sendable, Equatable, Identifiable {
        public var v: Int
        public var kind: Kind
        public var id: String
        public var expiresAt: Int64
        public var authorityKey: String?
        public var keyVersion: UInt64?
        public var recoveryKey: String?
        public var label: String?
        public var name: String?
        public var agent: String?
        public var why: String?
        public var source: String?
        public var aad: String?

        public init(v: Int = 1, kind: Kind, id: String, expiresAt: Int64, authorityKey: String? = nil, keyVersion: UInt64? = nil,
                    recoveryKey: String? = nil, label: String? = nil, name: String? = nil, agent: String? = nil, why: String? = nil,
                    source: String? = nil, aad: String? = nil) {
            self.v = v; self.kind = kind; self.id = id; self.expiresAt = expiresAt; self.authorityKey = authorityKey
            self.keyVersion = keyVersion; self.recoveryKey = recoveryKey; self.label = label; self.name = name; self.agent = agent
            self.why = why; self.source = source; self.aad = aad
        }

        public var expires: Date { Date(timeIntervalSince1970: TimeInterval(expiresAt)) }

        public func validated(now: Date) -> Ask? {
            let seconds = TimeInterval(expiresAt) - now.timeIntervalSince1970
            guard v == 1, CourierPhone.isID(id), seconds > 0, seconds <= CourierPhone.maxLifetime else { return nil }
            switch kind {
            case .enroll:
                guard let authorityKey, CourierPhone.agreementKey(authorityKey) != nil, let keyVersion, keyVersion > 0,
                      recoveryKey.map({ CourierPhone.agreementKey($0) != nil }) ?? true,
                      label == nil, name == nil, agent == nil, why == nil, source == nil, aad == nil else { return nil }
                return self
            case .secret:
                let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
                guard let label, !label.isEmpty, label.count <= 128, label.unicodeScalars.allSatisfy(allowed.contains),
                      let name, CourierPhone.isLine(name, max: 80, empty: false), let agent, CourierPhone.isLine(agent, max: 64, empty: false),
                      let why, CourierPhone.isLine(why, max: 300, empty: true),
                      source.map({ $0.count <= 500 && URL(string: $0)?.scheme == "https" && URL(string: $0)?.host?.isEmpty == false }) ?? true,
                      let aad, aad.count <= 8_192, let bytes = Data(base64Encoded: aad), !bytes.isEmpty,
                      authorityKey == nil, keyVersion == nil, recoveryKey == nil else { return nil }
                return self
            }
        }
    }

    public enum State: String, Codable, Sendable { case open, answered, stored, failed }

    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public var ask: Ask
        public var state: State
        public var code: String?
        public var id: String { ask.id }
        public init(ask: Ask, state: State, code: String? = nil) { self.ask = ask; self.state = state; self.code = code }
        public static let maxItems = 10
    }

    public struct AnswerHead: Decodable, Sendable { public var v: Int; public var id: String }

    public static func isID(_ text: String) -> Bool {
        text.utf8.count == 32 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func isLine(_ text: String, max: Int, empty: Bool) -> Bool {
        (empty || !text.isEmpty) && text.count <= max && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    public static func agreementKey(_ base64: String) -> P256.KeyAgreement.PublicKey? {
        Data(base64Encoded: base64).flatMap { try? P256.KeyAgreement.PublicKey(x963Representation: $0) }
    }

    public static func fingerprint(_ x963: Data) -> String {
        let hex = String(x963.sha256Hex.prefix(16)).uppercased()
        return stride(from: 0, to: 16, by: 4).map { start in
            String(hex[hex.index(hex.startIndex, offsetBy: start)..<hex.index(hex.startIndex, offsetBy: start + 4)])
        }.joined(separator: "-")
    }

    public struct Pin: Codable, Sendable, Equatable {
        public var authorityKey: String
        public var keyVersion: UInt64
        public var recoveryKey: String?
        public var phoneKey: Data
        public var phonePublicKey: Data
        public var enrolledAt: Date
        public init(authorityKey: String, keyVersion: UInt64, recoveryKey: String?, phoneKey: Data, phonePublicKey: Data, enrolledAt: Date) {
            self.authorityKey = authorityKey; self.keyVersion = keyVersion; self.recoveryKey = recoveryKey
            self.phoneKey = phoneKey; self.phonePublicKey = phonePublicKey; self.enrolledAt = enrolledAt
        }
    }

    public struct PendingPin: Codable, Sendable, Equatable {
        public var askID: String
        public var pin: Pin
        public init(askID: String, pin: Pin) { self.askID = askID; self.pin = pin }
        public static let maxRows = 4
    }

    public static let showFinished: TimeInterval = 10 * 60

    public static func settle(_ pending: [PendingPin], items: [Item]) -> (commit: Pin?, keep: [PendingPin]) {
        var commit: Pin?
        var keep: [PendingPin] = []
        for row in pending.sorted(by: { $0.pin.enrolledAt < $1.pin.enrolledAt }) {
            guard let item = items.first(where: { $0.id == row.askID && $0.ask.kind == .enroll }) else { continue }
            switch item.state {
            case .stored: commit = row.pin
            case .failed: continue
            case .open, .answered: keep.append(row)
            }
        }
        return (commit, keep)
    }

    public static let pushKey = "courier"
    public static func pushMac(userInfo: [AnyHashable: Any]) -> String? {
        guard let fields = userInfo[pushKey] as? [String: Any], Set(fields.keys) == ["mac"], let mac = fields["mac"] as? String,
              mac.utf8.count == 16, mac.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return mac
    }

    public enum Failure: Error, Equatable { case notEnrolled, badAsk, tooLong, empty }

    public static func enrollMessage(_ ask: Ask, phoneKey: String) -> Data {
        Data([enrollDomain, ask.id, ask.authorityKey ?? "", String(ask.keyVersion ?? 0), ask.recoveryKey ?? "-", phoneKey]
            .joined(separator: "\n").utf8)
    }

    public static func enrollAnswer(_ ask: Ask, phonePublicKey: Data, sign: (Data) throws -> Data) throws -> Data {
        guard ask.kind == .enroll, ask.authorityKey != nil else { throw Failure.badAsk }
        let phoneKey = phonePublicKey.base64EncodedString()
        let signature = try sign(enrollMessage(ask, phoneKey: phoneKey))
        return json(["v": 1, "id": ask.id, "phoneKey": phoneKey, "signature": signature.base64EncodedString()])
    }

    public static func declineAnswer(_ id: String) -> Data { json(["v": 1, "id": id, "declined": true]) }

    public static func intakeMessage(id: String, label: String, aad: String, ciphertext: String, authority: [String: Any],
                                     recovery: [String: Any]?, digest: String) -> Data {
        func fields(_ envelope: [String: Any]) -> [String] {
            ["keyVersion", "ephemeralPublicKey", "sealedDEK"].map { "\(envelope[$0] ?? "")" }
        }
        let parts = [intakeDomain, id, label, aad, ciphertext] + fields(authority) + (recovery.map(fields) ?? ["-"]) + [digest]
        return Data(parts.joined(separator: "\n").utf8)
    }

    public static func secretAnswer(_ ask: Ask, value: Data, pin: Pin, sign: (Data) throws -> Data) throws -> Data {
        guard ask.kind == .secret, let label = ask.label, let aadText = ask.aad, let aad = Data(base64Encoded: aadText) else { throw Failure.badAsk }
        guard !value.isEmpty else { throw Failure.empty }
        guard value.count <= maxValueBytes else { throw Failure.tooLong }
        guard let authorityKey = agreementKey(pin.authorityKey) else { throw Failure.notEnrolled }
        var sealed = try CourierSeal.seal(value, aad: aad)
        defer { sealed.dek.resetBytes(in: 0..<sealed.dek.count) }
        let authority = try CourierSeal.wrap(sealed.dek, to: authorityKey, keyVersion: pin.keyVersion, context: aad)
        let recovery = try pin.recoveryKey.map { key -> CourierSeal.Envelope in
            guard let bytes = Data(base64Encoded: key) else { throw Failure.notEnrolled }
            return try CourierSeal.wrapRecovery(sealed.dek, recoveryPublicKey: bytes, aad: aad)
        }
        sealed.dek.resetBytes(in: 0..<sealed.dek.count)
        func row(_ envelope: CourierSeal.Envelope) -> [String: Any] {
            ["keyVersion": envelope.keyVersion, "ephemeralPublicKey": envelope.ephemeralPublicKey.base64EncodedString(),
             "sealedDEK": envelope.sealedDEK.base64EncodedString()]
        }
        let ciphertext = sealed.ciphertext.base64EncodedString()
        let digest = Data(SHA256.hash(data: sealed.ciphertext)).base64EncodedString()
        let authorityRow = row(authority), recoveryRow = recovery.map(row)
        let signature = try sign(intakeMessage(id: ask.id, label: label, aad: aadText, ciphertext: ciphertext, authority: authorityRow,
                                               recovery: recoveryRow, digest: digest))
        return json(["v": 1, "id": ask.id, "ciphertext": ciphertext, "authority": authorityRow, "recovery": recoveryRow ?? NSNull(),
                     "digest": digest, "signature": signature.base64EncodedString()])
    }

    static func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }
}
