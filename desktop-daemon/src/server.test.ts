import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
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

test('End-to-end encrypted WebSocket pairing, auto-snapshots, and session CRUD persistence', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'cursor-remote-test-'));
  const sessionsFilePath = path.join(tmpDir, 'sessions.json');
  const daemon = new CursorRemoteDaemon({
    port: 0,
    ipcPort: 0,
    enableBonjour: false,
    enableQrOutput: false,
    sessionsFilePath,
    importCursorTranscripts: false,
  });
  const { port, pairing } = await daemon.start();
  const phoneKeys = generateX25519KeyPair();

  try {
    const ws = new WebSocket(`ws://127.0.0.1:${port}/ws`);
    const incoming: string[] = [];
    const waiters: Array<(msg: string) => void> = [];
    ws.on('message', (data) => {
      const str = data.toString('utf8');
      const w = waiters.shift();
      if (w) w(str);
      else incoming.push(str);
    });
    const nextMessage = () =>
      incoming.length > 0
        ? Promise.resolve(incoming.shift()!)
        : new Promise<string>((resolve) => waiters.push(resolve));

    await new Promise<void>((resolve, reject) => {
      ws.once('open', () => resolve());
      ws.once('error', reject);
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
    const readEncrypted = async () =>
      decryptEnvelope<HostRpcMessage>(JSON.parse(await nextMessage()) as EncryptedEnvelope, sessionKey);

    const receivedTypes = new Set<string>();
    for (let i = 0; i < 3; i++) {
      const msg = await readEncrypted();
      receivedTypes.add(msg.type);
      if (msg.type === 'models.snapshot') assert.ok(msg.models.length >= 4);
      if (msg.type === 'sessions.snapshot') assert.ok(msg.sessions.length >= 1);
    }
    assert.ok(receivedTypes.has('models.snapshot'));
    assert.ok(receivedTypes.has('sessions.snapshot'));
    assert.ok(receivedTypes.has('workspaces.snapshot'));

    // Create, rename, and pin a chat session
    ws.send(
      JSON.stringify(
        encryptEnvelope(
          {
            type: 'sessions.create',
            sessionId: 'chat-custom-1',
            workspaceId: 'ws-default',
            title: 'Initial Title',
            modelId: 'claude-4-sonnet',
            mode: 'agent',
            reasoningEffort: 'high',
          },
          sessionKey,
          accepted.sessionToken,
          'iphone-test'
        )
      )
    );
    const createdSnap = await readEncrypted();
    assert.equal(createdSnap.type, 'sessions.snapshot');
    assert.ok(createdSnap.sessions.some((s) => s.id === 'chat-custom-1'));

    ws.send(
      JSON.stringify(
        encryptEnvelope(
          { type: 'sessions.rename', sessionId: 'chat-custom-1', title: 'Renamed OLED Chat' },
          sessionKey,
          accepted.sessionToken,
          'iphone-test'
        )
      )
    );
    const renamedSnap = await readEncrypted();
    assert.equal(renamedSnap.type, 'sessions.snapshot');
    assert.equal(renamedSnap.sessions.find((s) => s.id === 'chat-custom-1')?.title, 'Renamed OLED Chat');

    ws.close();
  } finally {
    await daemon.stop();
    await fs.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
  }
});

test('Live Cursor transcript watcher pushes future desktop chats and appended turns to paired iPhone', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'cursor-remote-watch-'));
  const sessionsFilePath = path.join(tmpDir, 'sessions.json');
  const cursorProjectsDir = path.join(tmpDir, 'cursor-projects');
  const transcriptsDir = path.join(cursorProjectsDir, 'demo-project', 'agent-transcripts');
  await fs.mkdir(transcriptsDir, { recursive: true });

  const daemon = new CursorRemoteDaemon({
    port: 0,
    ipcPort: 0,
    enableBonjour: false,
    enableQrOutput: false,
    sessionsFilePath,
    cursorProjectsDir,
    importCursorTranscripts: true,
    transcriptWatchIntervalMs: 120,
  });
  const { port, pairing } = await daemon.start();
  const phoneKeys = generateX25519KeyPair();

  try {
    const ws = new WebSocket(`ws://127.0.0.1:${port}/ws`);
    const incoming: string[] = [];
    const waiters: Array<(msg: string) => void> = [];
    ws.on('message', (data) => {
      const str = data.toString('utf8');
      const w = waiters.shift();
      if (w) w(str);
      else incoming.push(str);
    });
    const nextMessage = () =>
      incoming.length > 0
        ? Promise.resolve(incoming.shift()!)
        : new Promise<string>((resolve) => waiters.push(resolve));

    await new Promise<void>((resolve, reject) => {
      ws.once('open', () => resolve());
      ws.once('error', reject);
    });

    ws.send(
      JSON.stringify({
        type: 'pair.complete',
        deviceId: 'iphone-watch-test',
        deviceName: 'iPhone 16 Pro',
        clientPublicKey: phoneKeys.publicKeyBase64,
        pairingCode: pairing.pairingCode,
      })
    );

    const accepted = JSON.parse(await nextMessage()) as Extract<HostRpcMessage, { type: 'pair.accepted' }>;
    const sessionKey = deriveSessionKey(phoneKeys.privateKeyRaw, Buffer.from(pairing.hostPublicKey, 'base64'));
    const readEncrypted = async () =>
      decryptEnvelope<HostRpcMessage>(JSON.parse(await nextMessage()) as EncryptedEnvelope, sessionKey);

    // Drain the 3 initial snapshots
    await readEncrypted();
    await readEncrypted();
    await readEncrypted();

    // Now simulate a FUTURE Cursor chat created on desktop while paired
    const transcriptPath = path.join(transcriptsDir, 'future-session-99.jsonl');
    await fs.writeFile(
      transcriptPath,
      JSON.stringify({ role: 'user', content: '<user_query>Build live sync watcher</user_query>' }) + '\n' +
        JSON.stringify({ role: 'assistant', content: 'Watcher added!' }) + '\n',
      'utf8'
    );

    const pushedCreate = await readEncrypted();
    assert.equal(pushedCreate.type, 'sessions.snapshot');
    const syncedChat = pushedCreate.sessions.find((s) => s.id === 'cursor-future-session-99');
    assert.ok(syncedChat, 'Expected future desktop Cursor chat to push live');
    assert.equal(syncedChat?.messages.length, 2);

    // Append a follow-up turn on desktop and verify it pushes live too
    await fs.appendFile(
      transcriptPath,
      JSON.stringify({ role: 'user', content: 'Does follow-up sync too?' }) + '\n' +
        JSON.stringify({ role: 'assistant', content: 'Yes, automatically!' }) + '\n',
      'utf8'
    );

    const pushedUpdate = await readEncrypted();
    assert.equal(pushedUpdate.type, 'sessions.snapshot');
    const updatedChat = pushedUpdate.sessions.find((s) => s.id === 'cursor-future-session-99');
    assert.equal(updatedChat?.messages.length, 4);

    ws.close();
  } finally {
    await daemon.stop();
    await fs.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
  }
});
