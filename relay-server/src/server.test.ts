import test from 'node:test';
import assert from 'node:assert/strict';
import { WebSocket } from 'ws';
import { ZeroKnowledgeRelay } from './server.js';

test('ZeroKnowledgeRelay forwards opaque encrypted frames between host and phone without inspection', async () => {
  const relay = new ZeroKnowledgeRelay();
  const port = await relay.start(0);

  try {
    const host = new WebSocket(`ws://127.0.0.1:${port}/host/host-abc`);
    const client = new WebSocket(`ws://127.0.0.1:${port}/client/host-abc`);

    await Promise.all([
      new Promise<void>((r) => host.once('open', () => r())),
      new Promise<void>((r) => client.once('open', () => r())),
    ]);

    const hostReceived = new Promise<string>((r) => host.once('message', (d) => r(d.toString('utf8'))));
    client.send(JSON.stringify({ v: 1, type: 'e2ee', ciphertextBase64: 'opaque-cipher' }));
    assert.equal(JSON.parse(await hostReceived).ciphertextBase64, 'opaque-cipher');

    const clientReceived = new Promise<string>((r) => client.once('message', (d) => r(d.toString('utf8'))));
    host.send(JSON.stringify({ v: 1, type: 'e2ee', ciphertextBase64: 'opaque-reply' }));
    assert.equal(JSON.parse(await clientReceived).ciphertextBase64, 'opaque-reply');

    host.close();
    client.close();
  } finally {
    await relay.stop();
  }
});
