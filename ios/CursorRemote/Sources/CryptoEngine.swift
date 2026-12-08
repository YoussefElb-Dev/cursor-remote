import Foundation
import CryptoKit

final class CryptoEngine {
    private static let keyDefaultsKey = "cursor_remote_x25519_private_key_v1"
    private static let hkdfSalt = Data("cursor-remote-e2ee-v1".utf8)
    private static let hkdfInfo = Data("session-key".utf8)

    let privateKey: Curve25519.KeyAgreement.PrivateKey
    let publicKeyBase64: String
    let fingerprint: String

    init() {
        if let saved = UserDefaults.standard.string(forKey: Self.keyDefaultsKey),
           let raw = Data(base64Encoded: saved),
           let restored = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) {
            self.privateKey = restored
        } else {
            let generated = Curve25519.KeyAgreement.PrivateKey()
            UserDefaults.standard.set(generated.rawRepresentation.base64EncodedString(), forKey: Self.keyDefaultsKey)
            self.privateKey = generated
        }

        let pubRaw = self.privateKey.publicKey.rawRepresentation
        self.publicKeyBase64 = pubRaw.base64EncodedString()
        self.fingerprint = Self.computeFingerprint(pubRaw)
    }

    static func computeFingerprint(_ publicKeyRaw: Data) -> String {
        let digest = SHA256.hash(data: publicKeyRaw)
        let hex = digest.map { String(format: "%02X", $0) }.joined()
        let p1 = String(hex.prefix(4))
        let p2 = String(hex.dropFirst(4).prefix(4))
        let p3 = String(hex.dropFirst(8).prefix(4))
        let p4 = String(hex.dropFirst(12).prefix(4))
        return "\(p1)-\(p2)-\(p3)-\(p4)"
    }

    func deriveSessionKey(remotePublicKeyBase64: String) throws -> SymmetricKey {
        guard let remoteRaw = Data(base64Encoded: remotePublicKeyBase64) else {
            throw NSError(domain: "CursorRemoteCrypto", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid remote X25519 public key"])
        }
        let remotePublicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: remoteRaw)
        let sharedSecret = try privateKey.sharedSecretFromKeyAgreement(with: remotePublicKey)
        return sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Self.hkdfSalt,
            sharedInfo: Self.hkdfInfo,
            outputByteCount: 32
        )
    }

    func encryptEnvelope<T: Encodable>(
        payload: T,
        sessionKey: SymmetricKey,
        sessionId: String,
        senderId: String
    ) throws -> EncryptedEnvelope {
        let plaintext = try JSONEncoder().encode(payload)
        let nonce = AES.GCM.Nonce()
        let aad = Data(sessionId.utf8)
        let sealed = try AES.GCM.seal(plaintext, using: sessionKey, nonce: nonce, authenticating: aad)
        return EncryptedEnvelope(
            v: 1,
            type: "e2ee",
            sessionId: sessionId,
            senderId: senderId,
            nonceBase64: Data(nonce).base64EncodedString(),
            ciphertextBase64: sealed.ciphertext.base64EncodedString(),
            tagBase64: sealed.tag.base64EncodedString(),
            ts: Int64(Date().timeIntervalSince1970 * 1000)
        )
    }

    func decryptEnvelope(_ envelope: EncryptedEnvelope, sessionKey: SymmetricKey) throws -> Data {
        guard let nonceData = Data(base64Encoded: envelope.nonceBase64),
              let ciphertext = Data(base64Encoded: envelope.ciphertextBase64),
              let tag = Data(base64Encoded: envelope.tagBase64) else {
            throw NSError(domain: "CursorRemoteCrypto", code: 2, userInfo: [NSLocalizedDescriptionKey: "Malformed encrypted envelope"])
        }
        let nonce = try AES.GCM.Nonce(data: nonceData)
        let sealedBox = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        let aad = Data(envelope.sessionId.utf8)
        return try AES.GCM.open(sealedBox, using: sessionKey, authenticating: aad)
    }
}
