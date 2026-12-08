import crypto from 'node:crypto';
import type { EncryptedEnvelope } from './schema.js';

const X25519_SPKI_PREFIX = Buffer.from('302a300506032b656e032100', 'hex');
const X25519_PKCS8_PREFIX = Buffer.from('302e020100300506032b656e04220420', 'hex');
const HKDF_SALT = Buffer.from('cursor-remote-e2ee-v1', 'utf8');
const HKDF_INFO = Buffer.from('session-key', 'utf8');

export interface X25519KeyPairRaw {
  publicKeyRaw: Buffer;
  privateKeyRaw: Buffer;
  publicKeyBase64: string;
  privateKeyBase64: string;
  fingerprint: string;
}

export function generateX25519KeyPair(): X25519KeyPairRaw {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('x25519');
  const spkiDer = publicKey.export({ type: 'spki', format: 'der' });
  const pkcs8Der = privateKey.export({ type: 'pkcs8', format: 'der' });

  const publicKeyRaw = Buffer.from(spkiDer.subarray(X25519_SPKI_PREFIX.length));
  const privateKeyRaw = Buffer.from(pkcs8Der.subarray(X25519_PKCS8_PREFIX.length));

  return {
    publicKeyRaw,
    privateKeyRaw,
    publicKeyBase64: publicKeyRaw.toString('base64'),
    privateKeyBase64: privateKeyRaw.toString('base64'),
    fingerprint: computeKeyFingerprint(publicKeyRaw),
  };
}

export function keyPairFromRawPrivateKey(privateKeyBase64: string): X25519KeyPairRaw {
  const privateKeyRaw = Buffer.from(privateKeyBase64, 'base64');
  if (privateKeyRaw.length !== 32) {
    throw new Error(`Invalid X25519 private key length: ${privateKeyRaw.length}`);
  }
  const privateKeyObj = crypto.createPrivateKey({
    key: Buffer.concat([X25519_PKCS8_PREFIX, privateKeyRaw]),
    format: 'der',
    type: 'pkcs8',
  });
  const publicKeyObj = crypto.createPublicKey(privateKeyObj);
  const spkiDer = publicKeyObj.export({ type: 'spki', format: 'der' });
  const publicKeyRaw = Buffer.from(spkiDer.subarray(X25519_SPKI_PREFIX.length));

  return {
    publicKeyRaw,
    privateKeyRaw,
    publicKeyBase64: publicKeyRaw.toString('base64'),
    privateKeyBase64: privateKeyRaw.toString('base64'),
    fingerprint: computeKeyFingerprint(publicKeyRaw),
  };
}

export function computeKeyFingerprint(publicKeyRaw: Buffer): string {
  const hash = crypto.createHash('sha256').update(publicKeyRaw).digest('hex').toUpperCase();
  return `${hash.slice(0, 4)}-${hash.slice(4, 8)}-${hash.slice(8, 12)}-${hash.slice(12, 16)}`;
}

export function deriveSessionKey(localPrivateKeyRaw: Buffer, remotePublicKeyRaw: Buffer): Buffer {
  if (localPrivateKeyRaw.length !== 32 || remotePublicKeyRaw.length !== 32) {
    throw new Error('X25519 keys must be 32 raw bytes');
  }
  const privateKey = crypto.createPrivateKey({
    key: Buffer.concat([X25519_PKCS8_PREFIX, localPrivateKeyRaw]),
    format: 'der',
    type: 'pkcs8',
  });
  const publicKey = crypto.createPublicKey({
    key: Buffer.concat([X25519_SPKI_PREFIX, remotePublicKeyRaw]),
    format: 'der',
    type: 'spki',
  });
  const sharedSecret = crypto.diffieHellman({ privateKey, publicKey });
  const derived = crypto.hkdfSync('sha256', sharedSecret, HKDF_SALT, HKDF_INFO, 32);
  return Buffer.from(derived);
}

export function encryptEnvelope(
  payload: unknown,
  sessionKey: Buffer,
  sessionId: string,
  senderId: string
): EncryptedEnvelope {
  const nonce = crypto.randomBytes(12);
  const aad = Buffer.from(sessionId, 'utf8');
  const plaintext = Buffer.from(JSON.stringify(payload), 'utf8');

  const cipher = crypto.createCipheriv('aes-256-gcm', sessionKey, nonce);
  cipher.setAAD(aad);
  const ciphertext = Buffer.concat([cipher.update(plaintext), cipher.final()]);
  const tag = cipher.getAuthTag();

  return {
    v: 1,
    type: 'e2ee',
    sessionId,
    senderId,
    nonceBase64: nonce.toString('base64'),
    ciphertextBase64: ciphertext.toString('base64'),
    tagBase64: tag.toString('base64'),
    ts: Date.now(),
  };
}

export function decryptEnvelope<T = unknown>(envelope: EncryptedEnvelope, sessionKey: Buffer): T {
  const nonce = Buffer.from(envelope.nonceBase64, 'base64');
  const ciphertext = Buffer.from(envelope.ciphertextBase64, 'base64');
  const tag = Buffer.from(envelope.tagBase64, 'base64');
  const aad = Buffer.from(envelope.sessionId, 'utf8');

  const decipher = crypto.createDecipheriv('aes-256-gcm', sessionKey, nonce);
  decipher.setAAD(aad);
  decipher.setAuthTag(tag);
  const plaintext = Buffer.concat([decipher.update(ciphertext), decipher.final()]);
  return JSON.parse(plaintext.toString('utf8')) as T;
}

export function generatePairingCode(): string {
  return String(crypto.randomInt(100000, 999999));
}
