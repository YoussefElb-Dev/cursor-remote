import crypto from 'node:crypto';
import http from 'node:http';
import http2 from 'node:http2';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { WebSocket, WebSocketServer } from 'ws';

interface RelayRoom {
  host?: WebSocket;
  clients: Set<WebSocket>;
}

export interface ApnsConfig {
  teamId: string;
  keyId: string;
  privateKeyPem: string;
  bundleId: string;
  sandbox?: boolean;
}

function base64Url(input: Buffer | string): string {
  return Buffer.from(input).toString('base64').replace(/=/g, '').replace(/\+/g, '-').replace(/\//g, '_');
}

export function createApnsJwt(config: ApnsConfig): string {
  const header = base64Url(JSON.stringify({ alg: 'ES256', kid: config.keyId }));
  const claims = base64Url(JSON.stringify({ iss: config.teamId, iat: Math.floor(Date.now() / 1000) }));
  const unsigned = `${header}.${claims}`;
  const signature = crypto.sign('sha256', Buffer.from(unsigned), {
    key: config.privateKeyPem,
    dsaEncoding: 'ieee-p1363',
  });
  return `${unsigned}.${base64Url(signature)}`;
}

export async function sendApnsLiveActivityUpdate(
  config: ApnsConfig,
  pushToken: string,
  contentState: Record<string, unknown>,
  event: 'update' | 'end' = 'update'
): Promise<{ status: number }> {
  const host = config.sandbox ? 'https://api.sandbox.push.apple.com' : 'https://api.push.apple.com';
  const jwt = createApnsJwt(config);
  const client = http2.connect(host);

  return new Promise((resolve, reject) => {
    const req = client.request({
      ':method': 'POST',
      ':path': `/3/device/${pushToken}`,
      authorization: `bearer ${jwt}`,
      'apns-push-type': 'liveactivity',
      'apns-topic': `${config.bundleId}.push-type.liveactivity`,
      'apns-priority': '10',
      'content-type': 'application/json',
    });

    let status = 500;
    req.on('response', (headers) => {
      status = Number(headers[':status'] ?? 500);
    });
    req.on('error', (err) => {
      client.close();
      reject(err);
    });
    req.on('end', () => {
      client.close();
      resolve({ status });
    });

    req.end(
      JSON.stringify({
        aps: {
          timestamp: Math.floor(Date.now() / 1000),
          event,
          'content-state': contentState,
        },
      })
    );
  });
}

export class ZeroKnowledgeRelay {
  private rooms = new Map<string, RelayRoom>();
  private httpServer?: http.Server;
  private wss?: WebSocketServer;

  private getRoom(hostId: string): RelayRoom {
    let room = this.rooms.get(hostId);
    if (!room) {
      room = { clients: new Set() };
      this.rooms.set(hostId, room);
    }
    return room;
  }

  public async start(port = Number(process.env.PORT ?? 48800)): Promise<number> {
    this.httpServer = http.createServer((req, res) => {
      if (req.url === '/health') {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ ok: true, activeRooms: this.rooms.size, zeroKnowledge: true }));
        return;
      }
      res.writeHead(404).end('Not found');
    });

    this.wss = new WebSocketServer({ server: this.httpServer });
    this.wss.on('connection', (ws, req) => {
      const url = new URL(req.url ?? '/', 'http://localhost');
      const match = /^\/(host|client)\/([a-zA-Z0-9-]+)$/.exec(url.pathname);
      if (!match) {
        ws.close(1008, 'Expected /host/:hostId or /client/:hostId');
        return;
      }
      const [, role, hostId] = match;
      const room = this.getRoom(hostId);

      if (role === 'host') {
        room.host?.close();
        room.host = ws;
        ws.on('message', (data) => {
          const text = data.toString('utf8');
          for (const client of room.clients) {
            if (client.readyState === WebSocket.OPEN) client.send(text);
          }
        });
        ws.on('close', () => {
          if (room.host === ws) room.host = undefined;
          if (!room.host && room.clients.size === 0) this.rooms.delete(hostId);
        });
      } else {
        room.clients.add(ws);
        ws.on('message', (data) => {
          if (room.host?.readyState === WebSocket.OPEN) {
            room.host.send(data.toString('utf8'));
          }
        });
        ws.on('close', () => {
          room.clients.delete(ws);
          if (!room.host && room.clients.size === 0) this.rooms.delete(hostId);
        });
      }
    });

    await new Promise<void>((resolve) => this.httpServer!.listen(port, '0.0.0.0', resolve));
    return (this.httpServer.address() as { port: number }).port;
  }

  public async stop(): Promise<void> {
    await Promise.all([
      new Promise<void>((resolve) => (this.wss ? this.wss.close(() => resolve()) : resolve())),
      new Promise<void>((resolve) => (this.httpServer ? this.httpServer.close(() => resolve()) : resolve())),
    ]);
  }
}

const isMain =
  typeof process.argv[1] === 'string' && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href;

if (isMain) {
  const relay = new ZeroKnowledgeRelay();
  void relay.start().then((port) => console.log(`Cursor Remote Zero-Knowledge Relay listening on :${port}`));
}
