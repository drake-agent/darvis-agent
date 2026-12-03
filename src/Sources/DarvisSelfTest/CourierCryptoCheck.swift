import Foundation
import CryptoKit
import DarvisCore

extension SelfTest {
    static func courierCryptoCheck() throws {
        func input(_ label: String) -> Data { Data(SHA256.hash(data: Data("darvis-courier-vector-\(label)".utf8))) }
        func b64(_ text: String) -> Data { Data(base64Encoded: text)! }
        let authority = try P256.KeyAgreement.PrivateKey(rawRepresentation: input("authority"))
        let recovery = try P256.KeyAgreement.PrivateKey(rawRepresentation: input("recovery"))
        let dek = input("dek")
        let plaintext = Data("sk-test-darvis-courier-vector-not-a-real-key".utf8)
        let aad = Data("darvis-courier-vector-aad".utf8)
        let sealed = try CourierSeal.seal(plaintext, aad: aad, key: SymmetricKey(data: dek), nonce: try ChaChaPoly.Nonce(data: input("seal-nonce").prefix(12)))
        try require(sealed.ciphertext == b64("AQ4mXyezquHPA3hq3LJoUel6a70KdaAs7lhas0LQei7vrCnfVk35WQEexy9Iw178YAWQlqR3nMSKaF76+B9eECVmbTZQdG0T"), "seal matches the courier vector")
        try require(Data(SHA256.hash(data: sealed.ciphertext)) == b64("tfVRJadtHQTxtnYE+AhTawpjrqyA3pv7sWxtBpzSfjk="), "digest matches")
        let wrapped = try CourierSeal.wrap(dek, to: authority.publicKey, keyVersion: 3, context: aad,
                                           ephemeral: try P256.KeyAgreement.PrivateKey(rawRepresentation: input("authority-ephemeral")),
                                           nonce: try ChaChaPoly.Nonce(data: input("authority-nonce").prefix(12)))
        try require(wrapped.keyVersion == 3 && wrapped.ephemeralPublicKey == b64("BHQiGJOPlbKtOODM+h7OJhVc85k0BofL3MvdOO0iO8VjMqHgOgPM1sHEjHE/IVZqpd9zVGBNOCcfh6DnySL4l2o=") && wrapped.sealedDEK == b64("9xr0eO0Ra3C3CnzYYxoqizlscVjAfKVz2X7/DHoJBUmmtiygqmT6RyX1+rjpRX4fo91dLz4a8ImqUhqS"),
                    "authority envelope matches the courier vector")
        let recovered = try CourierSeal.wrap(dek, to: recovery.publicKey, keyVersion: CourierSeal.recoveryKeyVersion,
                                             context: CourierSeal.recoveryContext(aad: aad),
                                             ephemeral: try P256.KeyAgreement.PrivateKey(rawRepresentation: input("recovery-ephemeral")),
                                             nonce: try ChaChaPoly.Nonce(data: input("recovery-nonce").prefix(12)))
        try require(recovered.keyVersion == 1 && recovered.ephemeralPublicKey == b64("BKjXAQaoK7NC5WhNC274bm+wPhvIXFdJb5uVjtXRhN6bErxAHvEB/rUTOldP3tp0U6hd8GRu81/LrpbqVz8Palw=") && recovered.sealedDEK == b64("rRWWQSp6HR+UaRM4cZJX/Zhdxnv1Y6XbYFrFxFEwVH78vw9b78UVoa1x7da01OSQ0TZxlA5/gYbmKWMx"),
                    "recovery envelope matches the courier vector")
        try require(authority.publicKey.x963Representation == b64("BBSpIKjZn6w4ZbRP4bRCTMieCSC0LHJQ2+XSkFWmmqeqFJEgI5knoSQy0BUC2S2jeGMiayiWFkSJOLeO+r3IeUM=") && CourierPhone.fingerprint(b64("BBSpIKjZn6w4ZbRP4bRCTMieCSC0LHJQ2+XSkFWmmqeqFJEgI5knoSQy0BUC2S2jeGMiayiWFkSJOLeO+r3IeUM=")) == "8F59-BFDC-4EAB-3F1A",
                    "fingerprint: first 8 bytes of SHA-256, upper hex in groups of 4")

        let now = Date()
        let expires = Int64(now.timeIntervalSince1970) + 600
        let signer = P256.Signing.PrivateKey()
        let pin = CourierPhone.Pin(authorityKey: authority.publicKey.x963Representation.base64EncodedString(), keyVersion: 3,
                                   recoveryKey: recovery.publicKey.x963Representation.base64EncodedString(), phoneKey: Data(),
                                   phonePublicKey: signer.publicKey.x963Representation, enrolledAt: now)
        let ask = CourierPhone.Ask(kind: .secret, id: String(repeating: "c", count: 32), expiresAt: expires, label: "openai-api-key",
                                   name: "OpenAI", agent: "Claude Code", why: "test", source: nil, aad: aad.base64EncodedString())
        try require(ask.validated(now: now) != nil, "a well-formed secret ask is valid")
        let answer = try CourierPhone.secretAnswer(ask, value: plaintext, pin: pin) { try signer.signature(for: $0).derRepresentation }
        let text = String(decoding: answer, as: UTF8.self)
        try require(!text.contains("sk-test") && answer.range(of: plaintext) == nil, "the answer never holds the value in plain text")
        let row = try JSONSerialization.jsonObject(with: answer) as? [String: Any] ?? [:]
        let ciphertext = row["ciphertext"] as? String ?? "", digest = row["digest"] as? String ?? ""
        let authorityRow = row["authority"] as? [String: Any] ?? [:], recoveryRow = row["recovery"] as? [String: Any]
        func opened(_ envelopeRow: [String: Any], key: P256.KeyAgreement.PrivateKey, context: Data) throws -> Data {
            let version = (envelopeRow["keyVersion"] as? NSNumber)?.uint64Value ?? 0
            let ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: b64(envelopeRow["ephemeralPublicKey"] as? String ?? ""))
            let agreed = try key.sharedSecretFromKeyAgreement(with: ephemeral).withUnsafeBytes { Data($0) }
            let effective = CourierSeal.effectiveContext(context, keyVersion: version)
            let wrapKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: agreed), salt: Data(SHA256.hash(data: effective)),
                                                 info: Data("estate-secret-courier-wrap-v1".utf8) + effective, outputByteCount: 32)
            let dek = try ChaChaPoly.open(try ChaChaPoly.SealedBox(combined: b64(envelopeRow["sealedDEK"] as? String ?? "")), using: wrapKey,
                                          authenticating: effective)
            return try ChaChaPoly.open(try ChaChaPoly.SealedBox(combined: b64(ciphertext)), using: SymmetricKey(data: dek), authenticating: aad)
        }
        try require((authorityRow["keyVersion"] as? NSNumber)?.uint64Value == 3 && (try? opened(authorityRow, key: authority, context: aad)) == plaintext,
                    "the laptop's key opens it under the pinned key version")
        try require(recoveryRow.flatMap { try? opened($0, key: recovery, context: CourierSeal.recoveryContext(aad: aad)) } == plaintext,
                    "the recovery key opens it")
        try require(b64(digest) == Data(SHA256.hash(data: b64(ciphertext))), "digest = SHA-256 of the ciphertext")
        let message = CourierPhone.intakeMessage(id: ask.id, label: "openai-api-key", aad: ask.aad ?? "", ciphertext: ciphertext,
                                                 authority: authorityRow, recovery: recoveryRow, digest: digest)
        let lines = String(decoding: message, as: UTF8.self).components(separatedBy: "\n")
        try require(lines.count == 12 && lines[0] == "estate-courier-phone-intake-v1" && lines[5] == "3" && lines[8] == "1",
                    "intake message: domain, id, label, aad, ciphertext, 3 authority and 3 recovery fields, digest")
        let signature = try P256.Signing.ECDSASignature(derRepresentation: b64(row["signature"] as? String ?? ""))
        try require(signer.publicKey.isValidSignature(signature, for: message), "the signature checks over the wire message")

        var plainPin = pin
        plainPin.recoveryKey = nil
        let single = try CourierPhone.secretAnswer(ask, value: plaintext, pin: plainPin) { try signer.signature(for: $0).derRepresentation }
        let singleRow = try JSONSerialization.jsonObject(with: single) as? [String: Any] ?? [:]
        try require(singleRow["recovery"] is NSNull && String(decoding: single, as: UTF8.self).contains("\"recovery\":null"), "no recovery key: recovery is null")
        let singleMessage = CourierPhone.intakeMessage(id: ask.id, label: "openai-api-key", aad: ask.aad ?? "", ciphertext: singleRow["ciphertext"] as? String ?? "",
                                                       authority: singleRow["authority"] as? [String: Any] ?? [:], recovery: nil,
                                                       digest: singleRow["digest"] as? String ?? "")
        try require(String(decoding: singleMessage, as: UTF8.self).components(separatedBy: "\n")[8] == "-", "no recovery key: '-' in the message")
        try require((try? CourierPhone.secretAnswer(ask, value: Data(), pin: pin) { _ in Data() }) == nil, "an empty value is refused")
        try require((try? CourierPhone.secretAnswer(ask, value: Data(count: CourierPhone.maxValueBytes + 1), pin: pin) { _ in Data() }) == nil,
                    "a value over 16 KB is refused")

        let enroll = CourierPhone.Ask(kind: .enroll, id: String(repeating: "d", count: 32), expiresAt: expires,
                                      authorityKey: pin.authorityKey, keyVersion: 3, recoveryKey: nil)
        try require(enroll.validated(now: now) != nil, "a well-formed enroll ask is valid")
        let enrolled = try CourierPhone.enrollAnswer(enroll, phonePublicKey: signer.publicKey.x963Representation) { try signer.signature(for: $0).derRepresentation }
        let enrollRow = try JSONSerialization.jsonObject(with: enrolled) as? [String: Any] ?? [:]
        let enrollMessage = "estate-courier-phone-enroll-v1\n\(enroll.id)\n\(pin.authorityKey)\n3\n-\n\(signer.publicKey.x963Representation.base64EncodedString())"
        try require(enrollRow["phoneKey"] as? String == signer.publicKey.x963Representation.base64EncodedString()
                    && signer.publicKey.isValidSignature(try P256.Signing.ECDSASignature(derRepresentation: b64(enrollRow["signature"] as? String ?? "")),
                                                         for: Data(enrollMessage.utf8)), "the enroll signature checks over the spec message")
        try require(String(decoding: CourierPhone.declineAnswer(ask.id), as: UTF8.self) == "{\"declined\":true,\"id\":\"\(ask.id)\",\"v\":1}", "decline answer")

        var bad = ask; bad.id = "C" + String(repeating: "c", count: 31)
        try require(bad.validated(now: now) == nil, "an id that is not 32 lowercase hex is refused")
        bad = ask; bad.expiresAt = Int64(now.timeIntervalSince1970) - 1
        try require(bad.validated(now: now) == nil, "an expired ask is refused")
        bad = ask; bad.expiresAt = Int64(now.timeIntervalSince1970) + 3_600
        try require(bad.validated(now: now) == nil, "an ask open for an hour is refused")
        bad = ask; bad.source = "http://example.com/keys"
        try require(bad.validated(now: now) == nil, "a non-https source is refused")
        bad = ask; bad.label = "a b"
        try require(bad.validated(now: now) == nil, "a label with a space is refused")
        bad = ask; bad.authorityKey = pin.authorityKey
        try require(bad.validated(now: now) == nil, "a secret ask carrying an enroll key is refused")
        bad = enroll; bad.authorityKey = Data(repeating: 4, count: 65).base64EncodedString()
        try require(bad.validated(now: now) == nil, "an enroll ask with a key off the curve is refused")
        print("COURIER_CRYPTO_OK")
    }
}
