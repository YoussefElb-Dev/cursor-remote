import CryptoKit
import Foundation
import Security

public enum PocketCryptoError: Error, Equatable {
    case invalidRemotePublicKey
    case invalidCiphertext
    case invalidDirection
    case replayDetected
    case invalidEncryptedFrame
    case keychainError(OSStatus)
}

public struct DirectionalKeys: Sendable {
    public let bridgeToPhone: SymmetricKey
    public let phoneToBridge: SymmetricKey
    public let sasCode: String
}

/// Wire-compatible EncryptedFrame matching `pocketide.v1.EncryptedFrame` proto3 layout.
public struct WireEncryptedFrame: Equatable, Sendable {
    public var v: UInt32
    public var sid: String
    public var seq: UInt64
    public var direction: UInt32
    public var keyEpoch: UInt32
    public var ciphertext: Data

    public init(v: UInt32, sid: String, seq: UInt64, direction: UInt32, keyEpoch: UInt32, ciphertext: Data) {
        self.v = v
        self.sid = sid
        self.seq = seq
        self.direction = direction
        self.keyEpoch = keyEpoch
        self.ciphertext = ciphertext
    }

    public func marshalProto() -> Data {
        var out = Data()
        if v != 0 { ProtoWire.appendVarintField(1, UInt64(v), to: &out) }
        if !sid.isEmpty { ProtoWire.appendBytesField(2, Data(sid.utf8), to: &out) }
        if seq != 0 { ProtoWire.appendVarintField(3, seq, to: &out) }
        if direction != 0 { ProtoWire.appendVarintField(4, UInt64(direction), to: &out) }
        if keyEpoch != 0 { ProtoWire.appendVarintField(5, UInt64(keyEpoch), to: &out) }
        if !ciphertext.isEmpty { ProtoWire.appendBytesField(6, ciphertext, to: &out) }
        return out
    }

    public static func unmarshalProto(_ data: Data) throws -> WireEncryptedFrame {
        var v: UInt32 = 0
        var sid = ""
        var seq: UInt64 = 0
        var direction: UInt32 = 0
        var keyEpoch: UInt32 = 0
        var ciphertext = Data()

        var idx = data.startIndex
        while idx < data.endIndex {
            let tag = try ProtoWire.readVarint(data, &idx)
            let fieldNum = tag >> 3
            let wireType = tag & 0x07
            switch (fieldNum, wireType) {
            case (1, 0): v = UInt32(truncatingIfNeeded: try ProtoWire.readVarint(data, &idx))
            case (2, 2):
                let bytes = try ProtoWire.readBytes(data, &idx)
                sid = String(decoding: bytes, as: UTF8.self)
            case (3, 0): seq = try ProtoWire.readVarint(data, &idx)
            case (4, 0): direction = UInt32(truncatingIfNeeded: try ProtoWire.readVarint(data, &idx))
            case (5, 0): keyEpoch = UInt32(truncatingIfNeeded: try ProtoWire.readVarint(data, &idx))
            case (6, 2): ciphertext = try ProtoWire.readBytes(data, &idx)
            default:
                try ProtoWire.skipField(wireType: wireType, data, &idx)
            }
        }
        return WireEncryptedFrame(v: v, sid: sid, seq: seq, direction: direction, keyEpoch: keyEpoch, ciphertext: ciphertext)
    }
}

private enum ProtoWire {
    static func appendVarint(_ value: UInt64, to data: inout Data) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        data.append(UInt8(v))
    }

    static func appendVarintField(_ field: UInt64, _ value: UInt64, to data: inout Data) {
        appendVarint((field << 3) | 0, to: &data)
        appendVarint(value, to: &data)
    }

    static func appendBytesField(_ field: UInt64, _ bytes: Data, to data: inout Data) {
        appendVarint((field << 3) | 2, to: &data)
        appendVarint(UInt64(bytes.count), to: &data)
        data.append(bytes)
    }

    static func readVarint(_ data: Data, _ idx: inout Data.Index) throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while idx < data.endIndex {
            let b = data[idx]
            idx = data.index(after: idx)
            result |= UInt64(b & 0x7F) << shift
            if (b & 0x80) == 0 { return result }
            shift += 7
            if shift >= 64 { throw PocketCryptoError.invalidEncryptedFrame }
        }
        throw PocketCryptoError.invalidEncryptedFrame
    }

    static func readBytes(_ data: Data, _ idx: inout Data.Index) throws -> Data {
        let len = Int(try readVarint(data, &idx))
        guard len >= 0, let end = data.index(idx, offsetBy: len, limitedBy: data.endIndex) else {
            throw PocketCryptoError.invalidEncryptedFrame
        }
        let slice = data[idx..<end]
        idx = end
        return Data(slice)
    }

    static func skipField(wireType: UInt64, _ data: Data, _ idx: inout Data.Index) throws {
        switch wireType {
        case 0: _ = try readVarint(data, &idx)
        case 1:
            guard let end = data.index(idx, offsetBy: 8, limitedBy: data.endIndex) else { throw PocketCryptoError.invalidEncryptedFrame }
            idx = end
        case 2: _ = try readBytes(data, &idx)
        case 5:
            guard let end = data.index(idx, offsetBy: 4, limitedBy: data.endIndex) else { throw PocketCryptoError.invalidEncryptedFrame }
            idx = end
        default: throw PocketCryptoError.invalidEncryptedFrame
        }
    }
}

/// Byte-for-byte compatible CryptoKit implementation of PocketIDE E2EE (`bridge/internal/crypto/e2ee.go`).
public enum PocketIDECrypto {
    public static let directionBridgeToPhone: UInt32 = 1
    public static let directionPhoneToBridge: UInt32 = 2

    private static let keychainService = "com.pocketide.app.identity"
    private static let keychainAccount = "x25519-device-identity"

    /// Loads or generates the phone's long-term X25519 identity key stored securely in iOS Keychain.
    public static func loadOrCreateIdentityKey() -> Curve25519.KeyAgreement.PrivateKey {
        if let raw = readKeychainData(), let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) {
            return key
        }
        let created = Curve25519.KeyAgreement.PrivateKey()
        saveKeychainData(created.rawRepresentation)
        return created
    }

    /// Derives the 6-digit Short Authentication String (SAS) identically to Go `crypto.VerificationCode`.
    public static func verificationCode(bridgePub: Data, phonePub: Data, transcript: Data) -> String {
        var hasher = SHA256()
        hasher.update(data: Data("pocketide-sas-v1".utf8))
        hasher.update(data: bridgePub)
        hasher.update(data: phonePub)
        hasher.update(data: transcript)
        let digest = Data(hasher.finalize())
        let val = digest.withUnsafeBytes { ptr -> UInt32 in
            let raw = ptr.load(as: UInt32.self)
            return UInt32(bigEndian: raw) % 1_000_000
        }
        return String(format: "%06u", val)
    }

    /// Runs X25519 ECDH + HKDF-SHA256 identically to Go `crypto.DeriveSessionKeys`.
    public static func deriveSessionKeys(
        localPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        remotePublicKeyData: Data,
        bridgePub: Data,
        phonePub: Data,
        transcript: Data
    ) throws -> DirectionalKeys {
        guard let remotePub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: remotePublicKeyData) else {
            throw PocketCryptoError.invalidRemotePublicKey
        }
        let shared = try localPrivateKey.sharedSecretFromKeyAgreement(with: remotePub)
        var saltHasher = SHA256()
        saltHasher.update(data: bridgePub)
        saltHasher.update(data: phonePub)
        saltHasher.update(data: transcript)
        let salt = Data(saltHasher.finalize())

        let b2p = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: Data("pocketide-v1-b2p".utf8),
            outputByteCount: 32
        )
        let p2b = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: Data("pocketide-v1-p2b".utf8),
            outputByteCount: 32
        )
        return DirectionalKeys(
            bridgeToPhone: b2p,
            phoneToBridge: p2b,
            sasCode: verificationCode(bridgePub: bridgePub, phonePub: phonePub, transcript: transcript)
        )
    }

    fileprivate static func buildNonce(keyEpoch: UInt32, seq: UInt64) throws -> ChaChaPoly.Nonce {
        var bytes = Data(capacity: 12)
        var beEpoch = keyEpoch.bigEndian
        var beSeq = seq.bigEndian
        withUnsafeBytes(of: &beEpoch) { bytes.append(contentsOf: $0) }
        withUnsafeBytes(of: &beSeq) { bytes.append(contentsOf: $0) }
        return try ChaChaPoly.Nonce(data: bytes)
    }

    fileprivate static func buildAAD(v: UInt32, direction: UInt32, sid: String, seq: UInt64) -> Data {
        var aad = Data()
        var beV = v.bigEndian
        withUnsafeBytes(of: &beV) { aad.append(contentsOf: $0) }
        aad.append(UInt8(truncatingIfNeeded: direction))
        aad.append(contentsOf: sid.utf8)
        var beSeq = seq.bigEndian
        withUnsafeBytes(of: &beSeq) { aad.append(contentsOf: $0) }
        return aad
    }

    private static func readKeychainData() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func saveKeychainData(_ data: Data) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// Authenticated ChaCha20-Poly1305 session cipher with AAD binding and 64-frame sliding replay window.
public final class PocketSessionCipher: @unchecked Sendable {
    private let lock = NSLock()
    private let sendKey: SymmetricKey
    private let recvKey: SymmetricKey
    private let sendDir: UInt32
    private let recvDir: UInt32
    private let keyEpoch: UInt32

    private var sendSeq: UInt64 = 0
    private var maxRecvSeq: UInt64 = 0
    private var recvBitmap: UInt64 = 0
    private var hasRecv = false

    public init(keys: DirectionalKeys, isBridge: Bool = false, keyEpoch: UInt32 = 1) {
        if isBridge {
            self.sendKey = keys.bridgeToPhone
            self.recvKey = keys.phoneToBridge
            self.sendDir = PocketIDECrypto.directionBridgeToPhone
            self.recvDir = PocketIDECrypto.directionPhoneToBridge
        } else {
            self.sendKey = keys.phoneToBridge
            self.recvKey = keys.bridgeToPhone
            self.sendDir = PocketIDECrypto.directionPhoneToBridge
            self.recvDir = PocketIDECrypto.directionBridgeToPhone
        }
        self.keyEpoch = keyEpoch
    }

    public func seal(plaintext: Data, v: UInt32 = 1, sid: String = "") throws -> WireEncryptedFrame {
        lock.lock()
        sendSeq += 1
        let seq = sendSeq
        lock.unlock()

        let nonce = try PocketIDECrypto.buildNonce(keyEpoch: keyEpoch, seq: seq)
        let aad = PocketIDECrypto.buildAAD(v: v, direction: sendDir, sid: sid, seq: seq)
        let box = try ChaChaPoly.seal(plaintext, using: sendKey, nonce: nonce, authenticating: aad)
        var combined = Data(box.ciphertext)
        combined.append(box.tag)
        return WireEncryptedFrame(
            v: v,
            sid: sid,
            seq: seq,
            direction: sendDir,
            keyEpoch: keyEpoch,
            ciphertext: combined
        )
    }

    public func open(_ frame: WireEncryptedFrame) throws -> Data {
        guard frame.direction == recvDir else {
            throw PocketCryptoError.invalidDirection
        }
        guard frame.ciphertext.count >= 16 else {
            throw PocketCryptoError.invalidCiphertext
        }
        let nonce = try PocketIDECrypto.buildNonce(keyEpoch: frame.keyEpoch, seq: frame.seq)
        let aad = PocketIDECrypto.buildAAD(v: frame.v, direction: frame.direction, sid: frame.sid, seq: frame.seq)
        let split = frame.ciphertext.count - 16
        let ct = frame.ciphertext.prefix(split)
        let tag = frame.ciphertext.suffix(16)
        let sealedBox = try ChaChaPoly.SealedBox(nonce: nonce, ciphertext: ct, tag: tag)
        let plaintext: Data
        do {
            plaintext = try ChaChaPoly.open(sealedBox, using: recvKey, authenticating: aad)
        } catch {
            throw PocketCryptoError.invalidCiphertext
        }

        lock.lock()
        defer { lock.unlock() }
        try checkAndRecordReplayLocked(seq: frame.seq)
        return plaintext
    }

    private func checkAndRecordReplayLocked(seq: UInt64) throws {
        guard seq != 0 else { throw PocketCryptoError.replayDetected }
        if !hasRecv {
            hasRecv = true
            maxRecvSeq = seq
            recvBitmap = 1
            return
        }
        if seq > maxRecvSeq {
            let shift = seq - maxRecvSeq
            if shift >= 64 {
                recvBitmap = 1
            } else {
                recvBitmap = (recvBitmap << shift) | 1
            }
            maxRecvSeq = seq
            return
        }
        let diff = maxRecvSeq - seq
        if diff >= 64 { throw PocketCryptoError.replayDetected }
        let mask: UInt64 = 1 << diff
        if (recvBitmap & mask) != 0 { throw PocketCryptoError.replayDetected }
        recvBitmap |= mask
    }
}
