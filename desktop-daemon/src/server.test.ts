import test from 'node:test';
import assert from 'node:assert/strict';
import { WebSocket } from 'ws';
import {
  decryptEnvelope,
  deriveSessionKey,
  encryptEnvelope,
  generateX25519KeyPair,
  type EncryptedEnvelope,
  type HostRpcMessage,
} from '@cursor-remote/protocol';
import { classifyRisk, PermissionManager } from './permissionManager.js';
import { deduplicateModels, getBuiltinModels } from './modelDiscovery.js';
import { CursorRemoteDaemon } from './server.js';

test('classifyRisk marks destructive commands and protected files as biometric-gated', () => {
  assert.deepEqual(classifyRisk('Shell', 'rm -rf ./dist'), { riskLevel: 'destructiveShell', requiresBiometric: true });
  assert.deepEqual(classifyRisk('Write', undefined, ['.env.production']), { riskLevel: 'fileEdit', requiresBiometric: true });
  assert.deepEqual(classifyRisk('Read', undefined, ['src/index.ts']), { riskLevel: 'readOnly', requiresBiometric: false });
});

test('PermissionManager enforces biometric verification for high-risk approvals', async () => {
  const pm = new PermissionManager();
  let emittedId = '';
  const pending = pm.requestApproval(
    {
      sessionId: 's1',
      workspaceId: 'w1',
      workspaceName: 'app',
      toolName: 'Shell',
      title: 'Force push',
      summary: 'Push force',
      commandOrDiff: 'git push --force origin main',
    },
    (req) => {
      emittedId = req.id;
    }
  );

  await assert.rejects(() => pm.resolveApproval(emittedId, 'approve', undefined, false));
  await pm.resolveApproval(emittedId, 'approve', undefined, true);
  const result = await pending;
  assert.equal(result.decision, 'approve');
});

test('deduplicateModels prefers custom models over builtin collisions', () => {
  const custom = [
    {
      ...getBuiltinModels()[0],
      id: 'claude-4-sonnet',
      isCustom: true,
      providerLabel: 'Local Proxy',
    },
  ];
  const merged = deduplicateModels([custom, getBuiltinModels()]);
  const sonnet = merged.find((m) => m.id === 'claude-4-sonnet');
  assert.equal(sonnet?.isCustom, true);
  assert.equal(sonnet?.providerLabel, 'Local Proxy');
});

test('End-to-end encrypted WebSocket pairing and model sync roundtrip', async () => {
  const daemon = new CursorRemoteDaemon({ port: 0, ipcPort: 0, enableBonjour: false, enableQrOutput: false });
  const { port, pairing } = await daemon.start();
  const phoneKeys = generateX25519KeyPair();

  try {
    const ws = new WebSocket(`ws://127.0.0.1:${port}/ws`);
    await new Promise<void>((resolve, reject) => {
      ws.once('open', () => resolve());
      ws.once('error', reject);
    });

    const nextMessage = () =>
      new Promise<string>((resolve) => {
        ws.once('message', (data) => resolve(data.toString('utf8')));
      });

    ws.send(
      JSON.stringify({
        type: 'pair.complete',
        deviceId: 'iphone-test',
        deviceName: 'iPhone 16 Pro',
        clientPublicKey: phoneKeys.publicKeyBase64,
        pairingCode: pairing.pairingCode,
      })
    );

    const accepted = JSON.parse(await nextMessage()) as Extract<HostRpcMessage, { type: 'pair.accepted' }>;
    assert.equal(accepted.type, 'pair.accepted');
    assert.equal(accepted.host.hostId, pairing.hostId);

    const sessionKey = deriveSessionKey(phoneKeys.privateKeyRaw, Buffer.from(pairing.hostPublicKey, 'base64'));
    ws.send(JSON.stringify(encryptEnvelope({ type: 'models.list' }, sessionKey, accepted.sessionToken, 'iphone-test')));

    const encryptedReply = JSON.parse(await nextMessage()) as EncryptedEnvelope;
    const modelsReply = decryptEnvelope<Extract<HostRpcMessage, { type: 'models.snapshot' }>>(encryptedReply, sessionKey);
    assert.equal(modelsReply.type, 'models.snapshot');
    assert.ok(modelsReply.models.length >= 4);

    ws.close();
  } finally {
    await daemon.stop();
  }
});
