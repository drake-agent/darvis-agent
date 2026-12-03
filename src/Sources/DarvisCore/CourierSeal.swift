import Foundation
import CryptoKit

public enum CourierSeal {
    public struct Sealed: Sendable {
        public let ciphertext: Data
        public var dek: Data
    }

    public struct Envelope: Equatable, Sendable {
        public let keyVersion: UInt64
        public let ephemeralPublicKey: Data
        public let sealedDEK: Data
    }

    public enum Failure: Error, Equatable { case invalidKey, invalidInput }

    public static func seal(_ plaintext: Data, aad: Data) throws -> Sealed {
        try seal(plaintext, aad: aad, key: SymmetricKey(size: .bits256), nonce: ChaChaPoly.Nonce())
    }

    package static func seal(_ plaintext: Data, aad: Data, key: SymmetricKey, nonce: ChaChaPoly.Nonce) throws -> Sealed {
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: nonce, authenticating: aad)
        return Sealed(ciphertext: box.combined, dek: key.withUnsafeBytes { Data($0) })
    }

    public static func wrap(_ dek: Data, to recipient: P256.KeyAgreement.PublicKey, keyVersion: UInt64, context: Data) throws -> Envelope {
        try wrap(dek, to: recipient, keyVersion: keyVersion, context: context, ephemeral: P256.KeyAgreement.PrivateKey(), nonce: ChaChaPoly.Nonce())
    }

    package static func wrap(_ dek: Data, to recipient: P256.KeyAgreement.PublicKey, keyVersion: UInt64, context: Data,
                             ephemeral: P256.KeyAgreement.PrivateKey, nonce: ChaChaPoly.Nonce) throws -> Envelope {
        guard dek.count == 32, keyVersion > 0 else { throw Failure.invalidInput }
        var agreed = try ephemeral.sharedSecretFromKeyAgreement(with: recipient).withUnsafeBytes { Data($0) }
        defer { agreed.resetBytes(in: 0..<agreed.count) }
        let effective = effectiveContext(context, keyVersion: keyVersion)
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: agreed), salt: Data(SHA256.hash(data: effective)),
                                         info: Data("estate-secret-courier-wrap-v1".utf8) + effective, outputByteCount: 32)
        let box = try ChaChaPoly.seal(dek, using: key, nonce: nonce, authenticating: effective)
        return Envelope(keyVersion: keyVersion, ephemeralPublicKey: ephemeral.publicKey.x963Representation, sealedDEK: box.combined)
    }

    public static let recoveryKeyVersion: UInt64 = 1

    public static func wrapRecovery(_ dek: Data, recoveryPublicKey: Data, aad: Data) throws -> Envelope {
        guard let recipient = try? P256.KeyAgreement.PublicKey(x963Representation: recoveryPublicKey) else { throw Failure.invalidKey }
        return try wrap(dek, to: recipient, keyVersion: recoveryKeyVersion, context: recoveryContext(aad: aad))
    }

    package static func recoveryContext(aad: Data) -> Data {
        CBOR.map(["v": .unsigned(1), "recipient": .text("recovery"), "aad": .bytes(aad)])
    }

    package static func effectiveContext(_ context: Data, keyVersion: UInt64) -> Data {
        CBOR.map(["v": .unsigned(1), "key_version": .unsigned(keyVersion), "context": .bytes(context)])
    }

    package enum CBOR {
        package enum Value { case unsigned(UInt64), bytes(Data), text(String) }

        package static func map(_ entries: [String: Value]) -> Data {
            var out = Data()
            head(major: 5, UInt64(entries.count), &out)
            let sorted = entries.map { (key: text($0.key), value: $0.value) }
                .sorted { $0.key.count != $1.key.count ? $0.key.count < $1.key.count : $0.key.lexicographicallyPrecedes($1.key) }
            for entry in sorted {
                out.append(entry.key)
                switch entry.value {
                case .unsigned(let number): head(major: 0, number, &out)
                case .bytes(let bytes): head(major: 2, UInt64(bytes.count), &out); out.append(bytes)
                case .text(let string): out.append(text(string))
                }
            }
            return out
        }

        private static func text(_ string: String) -> Data {
            var out = Data()
            let bytes = Data(string.utf8)
            head(major: 3, UInt64(bytes.count), &out)
            out.append(bytes)
            return out
        }

        private static func head(major: UInt8, _ value: UInt64, _ out: inout Data) {
            let width: Int
            switch value {
            case 0..<24: out.append((major << 5) | UInt8(value)); return
            case 24...0xff: out.append((major << 5) | 24); width = 1
            case 0x100...0xffff: out.append((major << 5) | 25); width = 2
            case 0x10000...0xffff_ffff: out.append((major << 5) | 26); width = 4
            default: out.append((major << 5) | 27); width = 8
            }
            for shift in stride(from: (width - 1) * 8, through: 0, by: -8) { out.append(UInt8((value >> UInt64(shift)) & 0xff)) }
        }
    }
}
