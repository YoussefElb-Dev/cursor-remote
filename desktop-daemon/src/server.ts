#!/usr/bin/env node
import crypto from 'node:crypto';
import fs from 'node:fs/promises';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { Bonjour } from 'bonjour-service';
import qrcode from 'qrcode-terminal';
import { WebSocket, WebSocketServer } from 'ws';
import {
  decryptEnvelope,
  deriveSessionKey,
  encryptEnvelope,
  generatePairingCode,
  generateX25519KeyPair,
  keyPairFromRawPrivateKey,
  type ClientRpcMessage,
  type DiagnosticItem,
  type EncryptedEnvelope,
  type HostInfo,
  type HostRpcMessage,
  type ModelDescriptor,
  type PairingQrPayload,
  type X25519KeyPairRaw,
} from '@cursor-remote/protocol';
import { AgentBridge } from './agentBridge.js';
import { discoverAllHostModels } from './modelDiscovery.js';
import { PermissionManager } from './permissionManager.js';
import { WorkspaceService } from './workspaceService.js';

interface PeerState {
  deviceId: string;
  deviceName: string;
  sessionId: string;
  sessionKey: Buffer;
  ws: WebSocket;
  apnsDeviceToken?: string;
  liveActivityPushToken?: string;
}

export interface DaemonOptions {
  port?: number;
  ipcPort?: number;
  relayUrl?: string;
  workspacePaths?: string[];
  enableBonjour?: boolean;
  enableQrOutput?: boolean;
  sessionsFilePath?: string;
  importCursorTranscripts?: boolean;
  cursorProjectsDir?: string;
  transcriptWatchIntervalMs?: number;
}

function getLocalIPv4Addresses(): string[] {
  const nets = os.networkInterfaces();
  const ranked: Array<{ address: string; priority: number }> = [];
  for (const [ifaceName, entries] of Object.entries(nets)) {
    const isVirtual = /vEthernet|WSL|Hyper-V|Docker|VirtualBox|VMware|Tailscale|Loopback/i.test(ifaceName);
    for (const addr of entries ?? []) {
      if (addr.family === 'IPv4' && !addr.internal) {
        let priority = isVirtual ? 50 : 10;
        if (!isVirtual && addr.address.startsWith('192.168.')) priority = 1;
        else if (!isVirtual && addr.address.startsWith('10.')) priority = 2;
        else if (!isVirtual && /^172\.(1[6-9]|2\d|3[01])\./.test(addr.address)) priority = 3;
        ranked.push({ address: addr.address, priority });
      }
    }
  }
  ranked.sort((a, b) => a.priority - b.priority);
  return ranked.length ? ranked.map((r) => r.address) : ['127.0.0.1'];
}

export class CursorRemoteDaemon {
  private keyPair!: X25519KeyPairRaw;
  private hostId!: string;
  private pairingCode = generatePairingCode();
  private models: ModelDescriptor[] = [];
  private diagnosticsByWorkspace = new Map<string, DiagnosticItem[]>();
  private peers = new Map<WebSocket, PeerState>();
  private ideExtensionSockets = new Set<WebSocket>();
  private keepAwakeEnabled = false;
  private httpServer?: http.Server;
  private wss?: WebSocketServer;
  private ipcWss?: WebSocketServer;
  private bonjour?: Bonjour;
  private relaySocket?: WebSocket;

  public readonly workspaceService = new WorkspaceService();
  public readonly permissionManager = new PermissionManager();
  public readonly agentBridge: AgentBridge;

  constructor(private options: DaemonOptions = {}) {
    this.agentBridge = new AgentBridge(
      this.workspaceService,
      this.permissionManager,
      () => this.models,
      options.sessionsFilePath,
      options.cursorProjectsDir
    );
  }

  private async loadOrCreateIdentity(): Promise<void> {
    const configDir = path.join(os.homedir(), '.cursor-remote');
    const idFile = path.join(configDir, 'host-identity.json');
    try {
      const raw = JSON.parse(await fs.readFile(idFile, 'utf8')) as { hostId: string; privateKeyBase64: string };
      this.hostId = raw.hostId;
      this.keyPair = keyPairFromRawPrivateKey(raw.privateKeyBase64);
    } catch {
      this.hostId = crypto.randomUUID();
      this.keyPair = generateX25519KeyPair();
      await fs.mkdir(configDir, { recursive: true }).catch(() => {});
      await fs
        .writeFile(
          idFile,
          JSON.stringify({ hostId: this.hostId, privateKeyBase64: this.keyPair.privateKeyBase64 }, null, 2),
          'utf8'
        )
        .catch(() => {});
    }
  }

  public getHostInfo(): HostInfo {
    const totalMem = os.totalmem() / 1024 ** 3;
    const freeMem = os.freemem() / 1024 ** 3;
    const load = os.loadavg()[0] ?? 0;
    const cpuCount = os.cpus().length || 1;
    const address = this.httpServer?.address();
    const port = typeof address === 'object' && address ? address.port : (this.options.port ?? 48721);

    return {
      hostId: this.hostId,
      hostName: os.hostname(),
      platform: process.platform as HostInfo['platform'],
      osVersion: os.release(),
      daemonVersion: '1.0.0',
      lanAddresses: getLocalIPv4Addresses(),
      lanPort: port,
      relayUrl: this.options.relayUrl ?? process.env.CURSOR_REMOTE_RELAY_URL,
      publicKeyBase64: this.keyPair.publicKeyBase64,
      fingerprint: this.keyPair.fingerprint,
      telemetry: {
        cpuPercent: Math.min(100, Math.round((load / cpuCount) * 100)),
        memoryUsedGb: Number((totalMem - freeMem).toFixed(1)),
        memoryTotalGb: Number(totalMem.toFixed(1)),
        uptimeSec: Math.round(os.uptime()),
        keepAwakeEnabled: this.keepAwakeEnabled,
        cursorIdeConnected: this.ideExtensionSockets.size > 0,
        activeWindowCount: this.ideExtensionSockets.size,
      },
    };
  }

  public getPairingPayload(): PairingQrPayload {
    const host = this.getHostInfo();
    const primaryIp = host.lanAddresses[0] ?? '127.0.0.1';
    return {
      v: 1,
      hostId: host.hostId,
      hostName: host.hostName,
      lanUrl: `ws://${primaryIp}:${host.lanPort}/ws`,
      relayUrl: host.relayUrl,
      hostPublicKey: host.publicKeyBase64,
      pairingCode: this.pairingCode,
      fingerprint: host.fingerprint,
      expiresAt: new Date(Date.now() + 15 * 60 * 1000).toISOString(),
    };
  }

  public async start(): Promise<{ port: number; pairing: PairingQrPayload }> {
    await this.loadOrCreateIdentity();
    const roots = this.options.workspacePaths?.length ? this.options.workspacePaths : [process.cwd()];
    for (const root of roots) {
      this.workspaceService.registerWorkspace(root, true);
    }
    this.models = await discoverAllHostModels();
    const initialWorkspaces = await this.workspaceService.listWorkspaces();
    const defaultWsId = initialWorkspaces[0]?.id ?? 'ws-default';
    const defaultModelId = this.models[0]?.id ?? 'cursor-auto';
    await this.agentBridge.initializeSessions(defaultWsId, defaultModelId, this.options.importCursorTranscripts !== false);
    if (this.options.importCursorTranscripts !== false) {
      this.agentBridge.startTranscriptWatcher(
        defaultWsId,
        defaultModelId,
        (sessions) => {
          this.broadcastEncrypted({ type: 'sessions.snapshot', sessions });
        },
        this.options.transcriptWatchIntervalMs ?? 2500
      );
    }

    this.httpServer = http.createServer((req, res) => this.handleHttp(req, res));
    this.wss = new WebSocketServer({ server: this.httpServer, path: '/ws' });
    this.wss.on('connection', (ws) => this.attachClientSocket(ws));

    const listenPort = this.options.port ?? Number(process.env.CURSOR_REMOTE_PORT ?? 48721);
    await new Promise<void>((resolve) => this.httpServer!.listen(listenPort, '0.0.0.0', resolve));

    const actualPort = (this.httpServer.address() as { port: number }).port;
    const ipcPort = this.options.ipcPort ?? Number(process.env.CURSOR_REMOTE_IPC_PORT ?? 48722);
    if (ipcPort > 0) {
      this.ipcWss = new WebSocketServer({ host: '127.0.0.1', port: ipcPort });
      this.ipcWss.on('connection', (ws) => this.attachIdeExtensionSocket(ws));
    }

    if (this.options.enableBonjour !== false) {
      try {
        this.bonjour = new Bonjour();
        this.bonjour.publish({
          name: `Cursor Remote (${os.hostname()})`,
          type: 'cursorremote',
          port: actualPort,
          txt: { hostId: this.hostId, fp: this.keyPair.fingerprint },
        });
      } catch {
        // Bonjour is best-effort on restricted networks.
      }
    }

    const relayUrl = this.options.relayUrl ?? process.env.CURSOR_REMOTE_RELAY_URL;
    if (relayUrl) {
      this.connectToRelay(relayUrl);
    }

    const pairing = this.getPairingPayload();
    if (this.options.enableQrOutput) {
      console.log(`\nCursor Remote Companion listening on ${pairing.lanUrl}`);
      console.log(`Pairing Code: ${pairing.pairingCode}  |  Fingerprint: ${pairing.fingerprint}`);
      console.log(`Discovered ${this.models.length} model(s) on host.\n`);
      qrcode.generate(JSON.stringify(pairing), { small: true });
    }
    return { port: actualPort, pairing };
  }

  public async stop(): Promise<void> {
    this.agentBridge.stopTranscriptWatcher();
    this.relaySocket?.close();
    this.bonjour?.unpublishAll();
    this.bonjour?.destroy();
    await Promise.all([
      new Promise<void>((resolve) => (this.wss ? this.wss.close(() => resolve()) : resolve())),
      new Promise<void>((resolve) => (this.ipcWss ? this.ipcWss.close(() => resolve()) : resolve())),
      new Promise<void>((resolve) => (this.httpServer ? this.httpServer.close(() => resolve()) : resolve())),
    ]);
  }

  private handleHttp(req: http.IncomingMessage, res: http.ServerResponse): void {
    const url = new URL(req.url ?? '/', 'http://localhost');
    if (url.pathname === '/health') {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: true, host: this.getHostInfo(), modelsCount: this.models.length }));
      return;
    }
    if (url.pathname === '/pairing') {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify(this.getPairingPayload()));
      return;
    }
    if (url.pathname.startsWith('/preview/')) {
      const match = /^\/preview\/(\d+)(\/.*)?$/.exec(url.pathname);
      if (!match) {
        res.writeHead(400).end('Invalid preview route. Use /preview/<port>/<path>');
        return;
      }
      const targetPort = Number(match[1]);
      const targetPath = (match[2] ?? '/') + url.search;
      const proxyReq = http.request(
        { host: '127.0.0.1', port: targetPort, path: targetPath, method: req.method, headers: req.headers },
        (proxyRes) => {
          res.writeHead(proxyRes.statusCode ?? 200, proxyRes.headers);
          proxyRes.pipe(res);
        }
      );
      proxyReq.on('error', (err) => {
        res.writeHead(502, { 'Content-Type': 'text/plain' }).end(`Localhost preview unreachable on port ${targetPort}: ${err.message}`);
      });
      req.pipe(proxyReq);
      return;
    }
    res.writeHead(404).end('Not found');
  }

  private attachClientSocket(ws: WebSocket): void {
    ws.on('message', async (raw) => {
      try {
        const parsed = JSON.parse(raw.toString('utf8')) as ClientRpcMessage | EncryptedEnvelope;
        if (parsed.type === 'pair.complete') {
          this.handlePairing(ws, parsed);
          return;
        }
        if (parsed.type === 'e2ee') {
          const peer = this.peers.get(ws);
          if (!peer) return;
          const decrypted = decryptEnvelope<ClientRpcMessage>(parsed, peer.sessionKey);
          await this.handleRpc(peer, decrypted);
        }
      } catch (err) {
        const message = err instanceof Error ? err.message : String(err);
        ws.send(JSON.stringify({ type: 'chat.error', sessionId: 'system', error: message }));
      }
    });
    ws.on('close', () => {
      this.peers.delete(ws);
    });
  }

  private handlePairing(
    ws: WebSocket,
    msg: Extract<ClientRpcMessage, { type: 'pair.complete' }>
  ): void {
    if (msg.pairingCode !== this.pairingCode) {
      const rejected: HostRpcMessage = { type: 'pair.rejected', reason: 'Invalid pairing code' };
      ws.send(JSON.stringify(rejected));
      return;
    }
    const clientPubRaw = Buffer.from(msg.clientPublicKey, 'base64');
    const sessionKey = deriveSessionKey(this.keyPair.privateKeyRaw, clientPubRaw);
    const sessionToken = crypto.randomUUID();
    const peer: PeerState = {
      deviceId: msg.deviceId,
      deviceName: msg.deviceName,
      sessionId: sessionToken,
      sessionKey,
      ws,
    };
    this.peers.set(ws, peer);
    const accepted: HostRpcMessage = {
      type: 'pair.accepted',
      host: this.getHostInfo(),
      sessionToken,
    };
    ws.send(JSON.stringify(accepted));
    // Immediately push initial snapshots so iOS populates models, workspaces & chats right away.
    this.sendEncrypted(peer, { type: 'models.snapshot', models: this.models });
    this.sendEncrypted(peer, { type: 'sessions.snapshot', sessions: this.agentBridge.listSessions() });
    void this.workspaceService.listWorkspaces().then((wsList) => {
      this.sendEncrypted(peer, { type: 'workspaces.snapshot', workspaces: wsList });
    });
  }

  private sendEncrypted(peer: PeerState, message: HostRpcMessage): void {
    if (peer.ws.readyState !== WebSocket.OPEN) return;
    const envelope = encryptEnvelope(message, peer.sessionKey, peer.sessionId, this.hostId);
    peer.ws.send(JSON.stringify(envelope));
  }

  private broadcastEncrypted(message: HostRpcMessage): void {
    for (const peer of this.peers.values()) {
      this.sendEncrypted(peer, message);
    }
  }

  private async handleRpc(peer: PeerState, msg: ClientRpcMessage): Promise<void> {
    switch (msg.type) {
      case 'host.ping':
        this.sendEncrypted(peer, { type: 'host.pong', ts: msg.ts, telemetry: this.getHostInfo().telemetry });
        return;
      case 'models.list':
        this.models = await discoverAllHostModels();
        this.sendEncrypted(peer, { type: 'models.snapshot', models: this.models });
        return;
      case 'models.pin':
        this.models = this.models.map((m) => (m.id === msg.modelId ? { ...m, isPinned: msg.pinned } : m));
        this.sendEncrypted(peer, { type: 'models.snapshot', models: this.models });
        return;
      case 'workspaces.list':
        this.sendEncrypted(peer, { type: 'workspaces.snapshot', workspaces: await this.workspaceService.listWorkspaces() });
        return;
      case 'workspaces.open':
        this.workspaceService.registerWorkspace(msg.path, true);
        this.sendEncrypted(peer, { type: 'workspaces.snapshot', workspaces: await this.workspaceService.listWorkspaces() });
        return;
      case 'sessions.list':
        if (this.options.importCursorTranscripts !== false) {
          await this.agentBridge.syncCursorAgentTranscripts();
        }
        this.sendEncrypted(peer, { type: 'sessions.snapshot', sessions: this.agentBridge.listSessions(msg.workspaceId) });
        return;
      case 'sessions.create':
        this.agentBridge.createSession(msg);
        this.broadcastEncrypted({ type: 'sessions.snapshot', sessions: this.agentBridge.listSessions() });
        return;
      case 'sessions.rename':
        this.agentBridge.renameSession(msg.sessionId, msg.title);
        this.broadcastEncrypted({ type: 'sessions.snapshot', sessions: this.agentBridge.listSessions() });
        return;
      case 'sessions.pin':
        this.agentBridge.pinSession(msg.sessionId, msg.pinned);
        this.broadcastEncrypted({ type: 'sessions.snapshot', sessions: this.agentBridge.listSessions() });
        return;
      case 'sessions.delete':
        this.agentBridge.deleteSession(msg.sessionId);
        this.broadcastEncrypted({ type: 'sessions.snapshot', sessions: this.agentBridge.listSessions() });
        return;
      case 'chat.editMessage': {
        const workspaces = await this.workspaceService.listWorkspaces();
        const wsInfo = workspaces.find((w) => w.id === msg.workspaceId) ?? workspaces[0];
        if (!wsInfo) return;
        void this.agentBridge.editMessageAndResend(
          {
            ...msg,
            workspaceId: wsInfo.id,
            workspaceName: wsInfo.name,
          },
          {
            onDelta: (sessionId, messageId, delta) =>
              this.broadcastEncrypted({ type: 'chat.delta', sessionId, messageId, ...delta }),
            onTool: (sessionId, messageId, toolCall) =>
              this.broadcastEncrypted({ type: 'chat.tool', sessionId, messageId, toolCall }),
            onCompleted: (sessionId, message) =>
              this.broadcastEncrypted({ type: 'chat.completed', sessionId, message }),
            onError: (sessionId, error, isRateLimit) =>
              this.broadcastEncrypted({ type: 'chat.error', sessionId, error, isRateLimit }),
            onPermissionRequested: (request) =>
              this.broadcastEncrypted({ type: 'permission.requested', request }),
            onLiveActivity: (snapshot) =>
              this.broadcastEncrypted({ type: 'liveActivity.update', snapshot }),
            onIdeForward: (payload) => this.sendToIdeExtensions(payload),
          }
        );
        return;
      }
      case 'chat.send': {
        const workspaces = await this.workspaceService.listWorkspaces();
        const wsInfo = workspaces.find((w) => w.id === msg.workspaceId) ?? workspaces[0];
        if (!wsInfo) return;
        void this.agentBridge.sendPrompt(
          {
            ...msg,
            workspaceId: wsInfo.id,
            workspaceName: wsInfo.name,
          },
          {
            onDelta: (sessionId, messageId, delta) =>
              this.broadcastEncrypted({ type: 'chat.delta', sessionId, messageId, ...delta }),
            onTool: (sessionId, messageId, toolCall) =>
              this.broadcastEncrypted({ type: 'chat.tool', sessionId, messageId, toolCall }),
            onCompleted: (sessionId, message) =>
              this.broadcastEncrypted({ type: 'chat.completed', sessionId, message }),
            onError: (sessionId, error, isRateLimit) =>
              this.broadcastEncrypted({ type: 'chat.error', sessionId, error, isRateLimit }),
            onPermissionRequested: (request) =>
              this.broadcastEncrypted({ type: 'permission.requested', request }),
            onLiveActivity: (snapshot) =>
              this.broadcastEncrypted({ type: 'liveActivity.update', snapshot }),
            onIdeForward: (payload) => this.sendToIdeExtensions(payload),
          }
        );
        return;
      }
      case 'chat.steer':
        this.agentBridge.steerSession(msg.sessionId, msg.instruction);
        return;
      case 'chat.abort':
        this.agentBridge.abortSession(msg.sessionId);
        return;
      case 'chat.compact':
        this.agentBridge.compactSession(msg.sessionId);
        this.sendEncrypted(peer, { type: 'sessions.snapshot', sessions: this.agentBridge.listSessions() });
        return;
      case 'permission.respond': {
        await this.permissionManager.resolveApproval(
          msg.requestId,
          msg.decision,
          msg.reason,
          Boolean(msg.biometricVerified)
        );
        this.broadcastEncrypted({ type: 'permission.resolved', requestId: msg.requestId, decision: msg.decision });
        return;
      }
      case 'files.tree': {
        const nodes = await this.workspaceService.listFiles(msg.workspaceId, msg.relativePath);
        this.sendEncrypted(peer, { type: 'files.tree.result', workspaceId: msg.workspaceId, nodes });
        return;
      }
      case 'files.read': {
        const file = await this.workspaceService.readFile(msg.workspaceId, msg.relativePath);
        this.sendEncrypted(peer, {
          type: 'files.read.result',
          workspaceId: msg.workspaceId,
          relativePath: msg.relativePath,
          ...file,
        });
        return;
      }
      case 'files.upload':
        await this.workspaceService.saveUploadedFile(msg.workspaceId, msg.targetPath, msg.dataBase64);
        return;
      case 'git.diff': {
        const diff = await this.workspaceService.getGitDiff(msg.workspaceId);
        this.sendEncrypted(peer, { type: 'git.diff.result', workspaceId: msg.workspaceId, ...diff });
        return;
      }
      case 'git.action':
        await this.workspaceService.runGitAction(msg.workspaceId, msg.action, msg);
        this.sendEncrypted(peer, {
          type: 'git.diff.result',
          workspaceId: msg.workspaceId,
          ...(await this.workspaceService.getGitDiff(msg.workspaceId)),
        });
        return;
      case 'terminal.list':
        this.sendEncrypted(peer, {
          type: 'terminal.list.result',
          workspaceId: msg.workspaceId,
          terminals: this.workspaceService.listTerminals(),
        });
        return;
      case 'terminal.run':
        this.workspaceService.runTerminalCommand(msg.workspaceId, msg.command, (terminalId, chunk) => {
          this.broadcastEncrypted({ type: 'terminal.output', terminalId, chunk });
        });
        this.sendEncrypted(peer, {
          type: 'terminal.list.result',
          workspaceId: msg.workspaceId,
          terminals: this.workspaceService.listTerminals(),
        });
        return;
      case 'terminal.input':
        this.workspaceService.sendTerminalInput(msg.terminalId, msg.data);
        return;
      case 'diagnostics.list':
        this.sendEncrypted(peer, {
          type: 'diagnostics.result',
          workspaceId: msg.workspaceId,
          items: this.diagnosticsByWorkspace.get(msg.workspaceId) ?? [],
        });
        return;
      case 'ide.command':
        this.sendToIdeExtensions(msg);
        return;
      case 'host.keepAwake':
        this.keepAwakeEnabled = msg.enabled;
        this.sendEncrypted(peer, { type: 'host.pong', ts: Date.now(), telemetry: this.getHostInfo().telemetry });
        return;
      case 'apns.register':
        peer.apnsDeviceToken = msg.deviceToken;
        peer.liveActivityPushToken = msg.liveActivityPushToken;
        return;
    }
  }

  private attachIdeExtensionSocket(ws: WebSocket): void {
    this.ideExtensionSockets.add(ws);
    ws.on('message', (raw) => {
      try {
        const msg = JSON.parse(raw.toString('utf8')) as { type: string; workspacePath?: string; items?: DiagnosticItem[] };
        if (msg.type === 'ide.workspaceOpened' && msg.workspacePath) {
          this.workspaceService.registerWorkspace(msg.workspacePath, true);
        } else if (msg.type === 'ide.diagnostics' && msg.workspacePath && msg.items) {
          const wsInfo = this.workspaceService.registerWorkspace(msg.workspacePath, true);
          this.diagnosticsByWorkspace.set(wsInfo.id, msg.items);
          this.broadcastEncrypted({ type: 'diagnostics.result', workspaceId: wsInfo.id, items: msg.items });
        }
      } catch {
        // Ignore malformed local IPC messages.
      }
    });
    ws.on('close', () => this.ideExtensionSockets.delete(ws));
  }

  private sendToIdeExtensions(payload: Record<string, unknown>): boolean {
    let delivered = false;
    const raw = JSON.stringify(payload);
    for (const sock of this.ideExtensionSockets) {
      if (sock.readyState === WebSocket.OPEN) {
        sock.send(raw);
        delivered = true;
      }
    }
    return delivered;
  }

  private connectToRelay(relayUrl: string): void {
    const url = `${relayUrl.replace(/\/$/, '')}/host/${this.hostId}`;
    const ws = new WebSocket(url);
    this.relaySocket = ws;
    ws.on('message', (raw) => {
      // Relay forwards raw encrypted/pairing frames identically to direct LAN clients.
      this.wss?.emit('connection', ws);
      ws.emit('message', raw);
    });
  }
}

const isMain =
  typeof process.argv[1] === 'string' && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href;

if (isMain) {
  const daemon = new CursorRemoteDaemon({ enableQrOutput: true });
  void daemon.start();
}
