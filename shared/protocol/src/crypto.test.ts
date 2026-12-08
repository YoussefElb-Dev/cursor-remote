import test from 'node:test';
import assert from 'node:assert/strict';
import {
  generateX25519KeyPair,
  keyPairFromRawPrivateKey,
  deriveSessionKey,
  encryptEnvelope,
  decryptEnvelope,
} from './crypto.js';

test('X25519 + HKDF-SHA256 + AES-256-GCM roundtrip matches across peers', () => {
  const host = generateX25519KeyPair();
  const phone = generateX25519KeyPair();

  assert.equal(host.publicKeyRaw.length, 32);
  assert.equal(phone.publicKeyRaw.length, 32);

  const restoredHost = keyPairFromRawPrivateKey(host.privateKeyBase64);
  assert.equal(restoredHost.publicKeyBase64, host.publicKeyBase64);

  const hostKey = deriveSessionKey(host.privateKeyRaw, phone.publicKeyRaw);
  const phoneKey = deriveSessionKey(phone.privateKeyRaw, host.publicKeyRaw);
  assert.deepEqual(hostKey, phoneKey);

  const secretPayload = { type: 'chat.send', prompt: 'Refactor auth middleware', modelId: 'gemini-4-neon' };
  const envelope = encryptEnvelope(secretPayload, phoneKey, 'sess-123', 'iphone-16-pro');
  const decrypted = decryptEnvelope<typeof secretPayload>(envelope, hostKey);
  assert.deepEqual(decrypted, secretPayload);
});

test('Tampered ciphertext or sessionId AAD is rejected', () => {
  const a = generateX25519KeyPair();
  const b = generateX25519KeyPair();
  const key = deriveSessionKey(a.privateKeyRaw, b.publicKeyRaw);

  const envelope = encryptEnvelope({ ok: true }, key, 'sess-1', 'peer-a');
  assert.throws(() => {
    decryptEnvelope({ ...envelope, sessionId: 'sess-tampered' }, key);
  });
});
