import CryptoKit
import XCTest
@testable import PocketIDE

final class PocketIDECoreTests: XCTestCase {
    func testE2EEHandshakeSASMITMAndReplayProtection() throws {
        let bridgePriv = Curve25519.KeyAgreement.PrivateKey()
        let phonePriv = Curve25519.KeyAgreement.PrivateKey()
        let attackerPriv = Curve25519.KeyAgreement.PrivateKey()

        let bridgePub = bridgePriv.publicKey.rawRepresentation
        let phonePub = phonePriv.publicKey.rawRepresentation
        let attackerPub = attackerPriv.publicKey.rawRepresentation
        let transcript = Data("482910".utf8)

        let bridgeKeys = try PocketIDECrypto.deriveSessionKeys(
            localPrivateKey: bridgePriv,
            remotePublicKeyData: phonePub,
            bridgePub: bridgePub,
            phonePub: phonePub,
            transcript: transcript
        )
        let phoneKeys = try PocketIDECrypto.deriveSessionKeys(
            localPrivateKey: phonePriv,
            remotePublicKeyData: bridgePub,
            bridgePub: bridgePub,
            phonePub: phonePub,
            transcript: transcript
        )
        XCTAssertEqual(bridgeKeys.sasCode, phoneKeys.sasCode, "Honest pairing SAS codes must match")
        XCTAssertEqual(bridgeKeys.sasCode.count, 6)

        // MITM public key substitution must diverge SAS code.
        let mitmKeys = try PocketIDECrypto.deriveSessionKeys(
            localPrivateKey: attackerPriv,
            remotePublicKeyData: phonePub,
            bridgePub: attackerPub,
            phonePub: phonePub,
            transcript: transcript
        )
        XCTAssertNotEqual(mitmKeys.sasCode, bridgeKeys.sasCode)

        let bridgeCipher = PocketSessionCipher(keys: bridgeKeys, isBridge: true, keyEpoch: 1)
        let phoneCipher = PocketSessionCipher(keys: phoneKeys, isBridge: false, keyEpoch: 1)

        let secret = Data("SUPER_SECRET_CODE_PATCH".utf8)
        let frame = try bridgeCipher.seal(plaintext: secret, v: 1, sid: "s_1")

        // Proto3 wire roundtrip for EncryptedFrame.
        let protoBytes = frame.marshalProto()
        let decodedFrame = try WireEncryptedFrame.unmarshalProto(protoBytes)
        XCTAssertEqual(decodedFrame, frame)

        // First open succeeds.
        let opened = try phoneCipher.open(decodedFrame)
        XCTAssertEqual(opened, secret)

        // Replay MUST fail.
        XCTAssertThrowsError(try phoneCipher.open(decodedFrame)) { err in
            XCTAssertEqual(err as? PocketCryptoError, .replayDetected)
        }

        // AAD tamper MUST fail AEAD auth.
        var tampered = try bridgeCipher.seal(plaintext: secret, v: 1, sid: "s_1")
        tampered.sid = "s_tampered"
        XCTAssertThrowsError(try phoneCipher.open(tampered)) { err in
            XCTAssertEqual(err as? PocketCryptoError, .invalidCiphertext)
        }
    }

    func testDestructiveCommandNeverAllowsAlwaysScope() {
        let sanitized = ApprovalScope.sanitizedScopes(for: .destructive, serverAllowed: [.once, .session, .folder, .always])
        XCTAssertFalse(sanitized.contains(.always))
        XCTAssertTrue(sanitized.contains(.once))
    }

    func testUnknownFutureEventForwardCompatibility() throws {
        let raw = #"{"v":1,"sid":"s_99","seq":42,"type":"future.quantum_debug","ts_origin":1765245000000,"payload":{"nested":{"enabled":true}}}"#
        let env = try JSONDecoder().decode(WireEnvelope.self, from: Data(raw.utf8))
        XCTAssertEqual(env.v, 1)
        XCTAssertEqual(env.sid, "s_99")
        XCTAssertEqual(env.seq, 42)
        XCTAssertEqual(env.type, "future.quantum_debug")
    }
}
