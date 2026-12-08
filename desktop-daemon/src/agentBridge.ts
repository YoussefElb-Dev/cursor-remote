import crypto from 'node:crypto';
import fsSync from 'node:fs';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import type {
  AgentTaskStatus,
  ChatMessage,
  ChatSession,
  CursorMode,
  LiveActivitySnapshot,
  MessageAttachment,
  ModelDescriptor,
  PermissionRequest,
  ReasoningEffort,
  ToolCallRecord,
} from '@cursor-remote/protocol';
import { PermissionManager } from './permissionManager.js';
import { WorkspaceService } from './workspaceService.js';

export interface AgentBridgeCallbacks {
  onDelta: (sessionId: string, messageId: string, delta: { contentDelta?: string; thinkingDelta?: string; status: AgentTaskStatus }) => void;
  onTool: (sessionId: string, messageId: string, toolCall: ToolCallRecord) => void;
  onCompleted: (sessionId: string, message: ChatMessage) => void;
  onError: (sessionId: string, error: string, isRateLimit?: boolean) => void;
  onPermissionRequested: (request: PermissionRequest) => void;
  onLiveActivity: (snapshot: LiveActivitySnapshot) => void;
  onIdeForward?: (payload: Record<string, unknown>) => boolean;
}

export class AgentBridge {
  private sessions = new Map<string, ChatSession>();
  private activeControllers = new Map<string, AbortController>();
  private steeringQueues = new Map<string, string[]>();
  private transcriptMtimes = new Map<string, number>();
  private deletedSessionIds = new Set<string>();
  private sessionsFilePath: string;
  private cursorProjectsDir: string;
  private watchTimer?: NodeJS.Timeout;
  private fsWatcher?: fsSync.FSWatcher;
  private debounceTimer?: NodeJS.Timeout;
  private isSyncingTranscripts = false;
  private defaultWorkspaceId = 'ws-default';
  private defaultModelId = 'cursor-auto';

  constructor(
    private workspaceService: WorkspaceService,
    private permissionManager: PermissionManager,
    private getModels: () => ModelDescriptor[],
    sessionsFilePath?: string,
    cursorProjectsDir?: string
  ) {
    this.sessionsFilePath = sessionsFilePath ?? path.join(os.homedir(), '.cursor-remote', 'sessions.json');
    this.cursorProjectsDir = cursorProjectsDir ?? path.join(os.homedir(), '.cursor', 'projects');
  }

  public async initializeSessions(defaultWorkspaceId: string, defaultModelId: string, importCursorTranscripts = true): Promise<void> {
    this.defaultWorkspaceId = defaultWorkspaceId;
    this.defaultModelId = defaultModelId;

    try {
      const raw = await fs.readFile(this.sessionsFilePath, 'utf8');
      const parsed = JSON.parse(raw) as ChatSession[];
      if (Array.isArray(parsed)) {
        for (const sess of parsed) {
          if (sess && typeof sess.id === 'string' && Array.isArray(sess.messages)) {
            this.sessions.set(sess.id, {
              ...sess,
              status: sess.status === 'streaming' || sess.status === 'thinking' ? 'idle' : sess.status,
            });
          }
        }
      }
    } catch {
      // No persisted sessions yet.
    }

    if (importCursorTranscripts) {
      await this.syncCursorAgentTranscripts(defaultWorkspaceId, defaultModelId);
    }

    if (this.sessions.size === 0) {
      const now = new Date().toISOString();
      const starter: ChatSession = {
        id: `session-${crypto.randomUUID().slice(0, 8)}`,
        workspaceId: defaultWorkspaceId,
        title: 'Workspace Assistant',
        modelId: defaultModelId,
        mode: 'agent',
        reasoningEffort: 'high',
        maxMode: false,
        status: 'idle',
        contextTokensUsed: 0,
        contextTokensLimit: 200_000,
        updatedAt: now,
        unreadCount: 0,
        isPinned: false,
        messages: [],
      };
      this.sessions.set(starter.id, starter);
      await this.persistSessions();
    }
  }

  public startTranscriptWatcher(
    defaultWorkspaceId: string,
    defaultModelId: string,
    onSessionsChanged: (sessions: ChatSession[]) => void,
    intervalMs = 2500
  ): void {
    this.stopTranscriptWatcher();
    this.defaultWorkspaceId = defaultWorkspaceId;
    this.defaultModelId = defaultModelId;

    const runSync = async () => {
      if (this.isSyncingTranscripts) return;
      this.isSyncingTranscripts = true;
      try {
        const changed = await this.syncCursorAgentTranscripts(this.defaultWorkspaceId, this.defaultModelId);
        if (changed) {
          onSessionsChanged(this.listSessions());
        }
      } finally {
        this.isSyncingTranscripts = false;
      }
    };

    // Best-effort instant filesystem watcher on Windows/macOS
    try {
      if (fsSync.existsSync(this.cursorProjectsDir)) {
        this.fsWatcher = fsSync.watch(this.cursorProjectsDir, { recursive: true }, (_event, filename) => {
          if (filename && !filename.endsWith('.jsonl') && !filename.includes('agent-transcripts')) return;
          if (this.debounceTimer) clearTimeout(this.debounceTimer);
          this.debounceTimer = setTimeout(() => {
            void runSync();
          }, 350);
        });
        this.fsWatcher.on('error', () => {
          // Polling timer keeps sync alive if recursive watch fails.
        });
      }
    } catch {
      // Recursive fs.watch not supported on some platforms; polling handles it.
    }

    this.watchTimer = setInterval(() => {
      void runSync();
    }, intervalMs);
    this.watchTimer.unref();
  }

  public stopTranscriptWatcher(): void {
    if (this.debounceTimer) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = undefined;
    }
    if (this.watchTimer) {
      clearInterval(this.watchTimer);
      this.watchTimer = undefined;
    }
    if (this.fsWatcher) {
      try {
        this.fsWatcher.close();
      } catch {
        // Ignore close error.
      }
      this.fsWatcher = undefined;
    }
  }

  public async syncCursorAgentTranscripts(
    defaultWorkspaceId = this.defaultWorkspaceId,
    defaultModelId = this.defaultModelId
  ): Promise<boolean> {
    let changed = false;
    try {
      const projectEntries = await fs.readdir(this.cursorProjectsDir, { withFileTypes: true });
      const candidates: Array<{ filePath: string; mtimeMs: number; size: number; sessionId: string }> = [];

      for (const proj of projectEntries) {
        if (!proj.isDirectory()) continue;
        const transcriptsDir = path.join(this.cursorProjectsDir, proj.name, 'agent-transcripts');
        try {
          const files = await fs.readdir(transcriptsDir, { withFileTypes: true });
          for (const f of files) {
            if (f.isFile() && f.name.endsWith('.jsonl')) {
              const full = path.join(transcriptsDir, f.name);
              const stat = await fs.stat(full).catch(() => null);
              if (stat) {
                candidates.push({
                  filePath: full,
                  mtimeMs: stat.mtimeMs,
                  size: stat.size,
                  sessionId: `cursor-${f.name.replace(/\.jsonl$/, '')}`,
                });
              }
            } else if (f.isDirectory()) {
              const nested = path.join(transcriptsDir, f.name, `${f.name}.jsonl`);
              const stat = await fs.stat(nested).catch(() => null);
              if (stat) {
                candidates.push({
                  filePath: nested,
                  mtimeMs: stat.mtimeMs,
                  size: stat.size,
                  sessionId: `cursor-${f.name}`,
                });
              }
            }
          }
        } catch {
          // Project may not have transcripts.
        }
      }

      candidates.sort((a, b) => b.mtimeMs - a.mtimeMs);
      for (const item of candidates.slice(0, 20)) {
        if (this.deletedSessionIds.has(item.sessionId)) continue;
        if (this.activeControllers.has(item.sessionId)) continue;

        const fingerprint = Math.round(item.mtimeMs) + item.size;
        const existing = this.sessions.get(item.sessionId);
        if (existing && this.transcriptMtimes.get(item.sessionId) === fingerprint) {
          continue;
        }

        const parsed = await this.parseTranscriptFile(
          item.filePath,
          item.sessionId,
          existing?.workspaceId ?? defaultWorkspaceId,
          existing?.modelId ?? defaultModelId,
          item.mtimeMs
        );
        if (!parsed || parsed.messages.length === 0) continue;

        if (existing) {
          const prevSignature = existing.messages.map((m) => `${m.role}:${m.content.length}`).join('|');
          const nextSignature = parsed.messages.map((m) => `${m.role}:${m.content.length}`).join('|');
          this.transcriptMtimes.set(item.sessionId, fingerprint);
          if (prevSignature === nextSignature) continue;
          existing.messages = parsed.messages;
          existing.updatedAt = parsed.updatedAt;
          existing.contextTokensUsed = parsed.contextTokensUsed;
          existing.status = 'completed';
          changed = true;
        } else {
          this.sessions.set(parsed.id, parsed);
          this.transcriptMtimes.set(item.sessionId, fingerprint);
          changed = true;
        }
      }

      if (changed) {
        await this.persistSessions();
      }
    } catch {
      // Cursor projects directory not present on host.
    }
    return changed;
  }

  private async parseTranscriptFile(
    filePath: string,
    sessionId: string,
    workspaceId: string,
    modelId: string,
    mtimeMs: number
  ): Promise<ChatSession | null> {
    try {
      const text = await fs.readFile(filePath, 'utf8');
      const lines = text.split(/\r?\n/).filter((l) => l.trim().length > 0).slice(-40);
      const messages: ChatMessage[] = [];
      let msgIndex = 0;
      for (const line of lines) {
        try {
          const parsed = JSON.parse(line) as {
            role?: string;
            message?: { content?: Array<{ type?: string; text?: string }> | string };
            content?: string;
          };
          const role = parsed.role === 'user' || parsed.role === 'assistant' ? parsed.role : null;
          if (!role) continue;
          let content = '';
          if (typeof parsed.content === 'string') {
            content = parsed.content;
          } else if (typeof parsed.message?.content === 'string') {
            content = parsed.message.content;
          } else if (Array.isArray(parsed.message?.content)) {
            content = parsed.message.content
              .filter((b) => b.type === 'text' && typeof b.text === 'string')
              .map((b) => b.text!)
              .join('\n');
          }
          content = content.replace(/<user_query>|<\/user_query>/g, '').trim();
          if (!content) continue;
          messages.push({
            id: `${sessionId}-m-${msgIndex++}`,
            sessionId,
            role,
            content: content.slice(0, 6000),
            modelId,
            mode: 'agent',
            createdAt: new Date(mtimeMs).toISOString(),
            isStreaming: false,
          });
        } catch {
          // Skip malformed transcript line.
        }
      }
      if (messages.length === 0) return null;
      const firstUser = messages.find((m) => m.role === 'user')?.content ?? 'Cursor Chat';
      const cleanTitle = firstUser.replace(/\s+/g, ' ').trim().slice(0, 48) || 'Cursor Chat';
      return {
        id: sessionId,
        workspaceId,
        title: cleanTitle,
        modelId,
        mode: 'agent',
        reasoningEffort: 'high',
        maxMode: false,
        status: 'completed',
        contextTokensUsed: Math.min(120_000, messages.reduce((acc, m) => acc + Math.ceil(m.content.length / 4), 0)),
        contextTokensLimit: 200_000,
        updatedAt: new Date(mtimeMs).toISOString(),
        unreadCount: 0,
        isPinned: false,
        messages,
      };
    } catch {
      return null;
    }
  }

  private async persistSessions(): Promise<void> {
    try {
      await fs.mkdir(path.dirname(this.sessionsFilePath), { recursive: true });
      const list = this.listSessions();
      await fs.writeFile(this.sessionsFilePath, JSON.stringify(list, null, 2), 'utf8');
    } catch {
      // Best-effort persistence.
    }
  }

  public listSessions(workspaceId?: string): ChatSession[] {
    const all = Array.from(this.sessions.values()).sort((a, b) => {
      const pinDiff = Number(Boolean(b.isPinned)) - Number(Boolean(a.isPinned));
      if (pinDiff !== 0) return pinDiff;
      return b.updatedAt.localeCompare(a.updatedAt);
    });
    return workspaceId ? all.filter((s) => s.workspaceId === workspaceId) : all;
  }

  public createSession(params: {
    sessionId?: string;
    workspaceId: string;
    title?: string;
    modelId: string;
    mode: CursorMode;
    reasoningEffort: ReasoningEffort;
    maxMode?: boolean;
  }): ChatSession {
    const model = this.getModels().find((m) => m.id === params.modelId);
    const created: ChatSession = {
      id: params.sessionId ?? crypto.randomUUID(),
      workspaceId: params.workspaceId,
      title: params.title?.trim() || 'New Chat',
      modelId: params.modelId,
      mode: params.mode,
      reasoningEffort: params.reasoningEffort,
      maxMode: Boolean(params.maxMode),
      status: 'idle',
      contextTokensUsed: 0,
      contextTokensLimit: model?.contextWindow ?? 200_000,
      updatedAt: new Date().toISOString(),
      unreadCount: 0,
      isPinned: false,
      messages: [],
    };
    this.deletedSessionIds.delete(created.id);
    this.sessions.set(created.id, created);
    void this.persistSessions();
    return created;
  }

  public renameSession(sessionId: string, title: string): ChatSession | null {
    const session = this.sessions.get(sessionId);
    if (!session) return null;
    const cleaned = title.trim();
    if (!cleaned) return session;
    session.title = cleaned.slice(0, 80);
    session.updatedAt = new Date().toISOString();
    void this.persistSessions();
    return session;
  }

  public pinSession(sessionId: string, pinned: boolean): ChatSession | null {
    const session = this.sessions.get(sessionId);
    if (!session) return null;
    session.isPinned = pinned;
    void this.persistSessions();
    return session;
  }

  public deleteSession(sessionId: string): boolean {
    this.abortSession(sessionId);
    this.deletedSessionIds.add(sessionId);
    const deleted = this.sessions.delete(sessionId);
    if (deleted) void this.persistSessions();
    return deleted;
  }

  public steerSession(sessionId: string, instruction: string): void {
    const queue = this.steeringQueues.get(sessionId) ?? [];
    queue.push(instruction);
    this.steeringQueues.set(sessionId, queue);
  }

  public abortSession(sessionId: string): void {
    const ctrl = this.activeControllers.get(sessionId);
    if (ctrl) {
      ctrl.abort();
      this.activeControllers.delete(sessionId);
    }
    const session = this.sessions.get(sessionId);
    if (session) {
      session.status = 'cancelled';
      session.updatedAt = new Date().toISOString();
      void this.persistSessions();
    }
  }

  public compactSession(sessionId: string): ChatSession | null {
    const session = this.sessions.get(sessionId);
    if (!session) return null;
    if (session.messages.length > 4) {
      const summaryMsg: ChatMessage = {
        id: crypto.randomUUID(),
        sessionId,
        role: 'system',
        content: `Compacted ${session.messages.length - 2} earlier turns into rolling workspace summary.`,
        createdAt: new Date().toISOString(),
      };
      session.messages = [summaryMsg, ...session.messages.slice(-2)];
      session.contextTokensUsed = Math.max(1200, Math.round(session.contextTokensUsed * 0.25));
      session.updatedAt = new Date().toISOString();
      void this.persistSessions();
    }
    return session;
  }

  public async editMessageAndResend(
    params: {
      sessionId: string;
      workspaceId: string;
      workspaceName: string;
      messageId: string;
      newContent: string;
      modelId: string;
      mode: CursorMode;
      reasoningEffort: ReasoningEffort;
      maxMode?: boolean;
    },
    callbacks: AgentBridgeCallbacks
  ): Promise<void> {
    const session = this.sessions.get(params.sessionId);
    if (session) {
      const idx = session.messages.findIndex((m) => m.id === params.messageId);
      if (idx >= 0) {
        session.messages = session.messages.slice(0, idx);
      }
    }
    await this.sendPrompt(
      {
        sessionId: params.sessionId,
        workspaceId: params.workspaceId,
        workspaceName: params.workspaceName,
        prompt: params.newContent,
        modelId: params.modelId,
        mode: params.mode,
        reasoningEffort: params.reasoningEffort,
        maxMode: params.maxMode,
      },
      callbacks
    );
  }

  public async sendPrompt(
    params: {
      sessionId: string;
      workspaceId: string;
      workspaceName: string;
      prompt: string;
      modelId: string;
      mode: CursorMode;
      reasoningEffort: ReasoningEffort;
      maxMode?: boolean;
      attachments?: MessageAttachment[];
      mentionedPaths?: string[];
    },
    callbacks: AgentBridgeCallbacks
  ): Promise<void> {
    const model = this.getModels().find((m) => m.id === params.modelId);
    const session = this.getOrCreateSession(params, model);
    const startedAt = new Date().toISOString();

    const savedAttachments: MessageAttachment[] = [];
    for (const att of params.attachments ?? []) {
      if (att.dataBase64) {
        const savedPath = await this.workspaceService
          .saveUploadedFile(params.workspaceId, att.fileName, att.dataBase64)
          .catch(() => undefined);
        savedAttachments.push({ ...att, dataBase64: undefined, savedWorkspacePath: savedPath });
      } else {
        savedAttachments.push(att);
      }
    }

    const userMsg: ChatMessage = {
      id: crypto.randomUUID(),
      sessionId: session.id,
      role: 'user',
      content: params.prompt,
      modelId: params.modelId,
      mode: params.mode,
      attachments: savedAttachments,
      createdAt: startedAt,
    };
    if (session.messages.length === 0 && (session.title === 'New Chat' || session.title === 'New Session' || session.title === 'Workspace Assistant')) {
      session.title = params.prompt.replace(/\s+/g, ' ').trim().slice(0, 48) || session.title;
    }
    session.messages.push(userMsg);
    session.modelId = params.modelId;
    session.mode = params.mode;
    session.reasoningEffort = params.reasoningEffort;
    session.status = 'thinking';
    session.updatedAt = startedAt;
    void this.persistSessions();

    const assistantMsgId = crypto.randomUUID();
    const controller = new AbortController();
    this.activeControllers.set(session.id, controller);

    const emitLive = (status: AgentTaskStatus, currentStep: string, progress: number, pending?: PermissionRequest) => {
      const pendingApprovals = this.permissionManager.getPendingRequests();
      callbacks.onLiveActivity({
        taskId: assistantMsgId,
        sessionId: session.id,
        workspaceName: params.workspaceName,
        modelName: model?.displayName ?? params.modelId,
        status,
        currentStep,
        progress,
        activeTasksCount: this.activeControllers.size,
        pendingApprovalsCount: pendingApprovals.length,
        pendingApproval: pending
          ? {
              requestId: pending.id,
              title: pending.title,
              toolName: pending.toolName,
              riskLevel: pending.riskLevel,
            }
          : undefined,
        startedAt,
        updatedAt: new Date().toISOString(),
      });
    };

    emitLive('thinking', `Routing to ${model?.displayName ?? params.modelId}`, 0.15);

    callbacks.onIdeForward?.({
      type: 'ide.agentPrompt',
      sessionId: session.id,
      workspaceId: params.workspaceId,
      prompt: params.prompt,
      modelId: params.modelId,
      mode: params.mode,
      reasoningEffort: params.reasoningEffort,
      attachments: savedAttachments,
      mentionedPaths: params.mentionedPaths,
    });

    try {
      let commandOutput = '';
      const shellMatch = /^\/run\s+(.+)$/i.exec(params.prompt.trim());
      const toolCalls: ToolCallRecord[] = [];

      if (shellMatch) {
        const command = shellMatch[1].trim();
        emitLive('awaitingApproval', `Permission needed: ${command}`, 0.35);
        const approval = await this.permissionManager.requestApproval(
          {
            sessionId: session.id,
            workspaceId: params.workspaceId,
            workspaceName: params.workspaceName,
            toolName: 'Shell',
            title: 'Run host terminal command',
            summary: `Execute command in ${params.workspaceName}`,
            commandOrDiff: command,
          },
          (req) => {
            session.status = 'awaitingApproval';
            callbacks.onPermissionRequested(req);
            emitLive('awaitingApproval', req.title, 0.35, req);
          }
        );

        const toolRecord: ToolCallRecord = {
          id: crypto.randomUUID(),
          name: 'Shell',
          summary: command,
          status: approval.decision === 'deny' ? 'denied' : 'running',
          startedAt: new Date().toISOString(),
        };
        toolCalls.push(toolRecord);
        callbacks.onTool(session.id, assistantMsgId, toolRecord);

        if (approval.decision === 'deny') {
          commandOutput = `Command denied by user${approval.reason ? `: ${approval.reason}` : ''}.`;
        } else {
          emitLive('runningTool', `Running ${command}`, 0.6);
          const term = this.workspaceService.runTerminalCommand(params.workspaceId, command, () => {});
          commandOutput = `Started terminal task \`${term.id}\` in \`${params.workspaceName}\`. Check Workspace Explorer > Terminals for live output.`;
          toolRecord.status = 'completed';
          toolRecord.finishedAt = new Date().toISOString();
          toolRecord.outputPreview = commandOutput;
          callbacks.onTool(session.id, assistantMsgId, toolRecord);
        }
      }

      let finalContent = '';
      let thinkingSummary = `Mode: ${params.mode.toUpperCase()} · Effort: ${params.reasoningEffort}`;

      if (commandOutput) {
        finalContent = commandOutput;
        callbacks.onDelta(session.id, assistantMsgId, { contentDelta: finalContent, status: 'streaming' });
      } else if (model?.endpoint) {
        emitLive('streaming', `Streaming from ${model.providerLabel}`, 0.55);
        const result = await this.streamOpenAICompatible(model, session, params, controller.signal, (chunk) => {
          callbacks.onDelta(session.id, assistantMsgId, { contentDelta: chunk, status: 'streaming' });
        });
        finalContent = result.content;
        if (result.thinking) thinkingSummary = result.thinking;
      } else {
        emitLive('streaming', 'Dispatched to Cursor IDE', 0.7);
        const attachmentNote = savedAttachments.length
          ? `\n\nSaved ${savedAttachments.length} attachment(s): ${savedAttachments.map((a) => `\`${a.savedWorkspacePath ?? a.fileName}\``).join(', ')}`
          : '';
        finalContent =
          `Dispatched to **Cursor IDE** in **${params.workspaceName}** using **${model?.displayName ?? params.modelId}** (${params.mode} mode, ${params.reasoningEffort} reasoning).${attachmentNote}` +
          `\n\nTip: Configure any OpenAI-compatible proxy or custom model endpoint on your host to stream tokens directly to iOS even when Cursor is minimized.`;
        callbacks.onDelta(session.id, assistantMsgId, {
          thinkingDelta: thinkingSummary,
          contentDelta: finalContent,
          status: 'streaming',
        });
      }

      const completed: ChatMessage = {
        id: assistantMsgId,
        sessionId: session.id,
        role: 'assistant',
        content: finalContent,
        thinkingSummary,
        modelId: params.modelId,
        mode: params.mode,
        toolCalls,
        createdAt: new Date().toISOString(),
        isStreaming: false,
      };

      session.messages.push(completed);
      session.status = 'completed';
      session.contextTokensUsed += Math.ceil((params.prompt.length + finalContent.length) / 4);
      session.updatedAt = completed.createdAt;
      void this.persistSessions();

      callbacks.onCompleted(session.id, completed);
      emitLive('completed', 'Completed', 1.0);
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      const isRateLimit = /429|rate limit|quota/i.test(message);
      session.status = controller.signal.aborted ? 'cancelled' : 'failed';
      void this.persistSessions();
      callbacks.onError(session.id, message, isRateLimit);
      emitLive(session.status, isRateLimit ? 'Rate limit reached' : 'Task halted', 1.0);
    } finally {
      this.activeControllers.delete(session.id);
    }
  }

  private getOrCreateSession(
    params: {
      sessionId: string;
      workspaceId: string;
      prompt: string;
      modelId: string;
      mode: CursorMode;
      reasoningEffort: ReasoningEffort;
      maxMode?: boolean;
    },
    model?: ModelDescriptor
  ): ChatSession {
    const existing = this.sessions.get(params.sessionId);
    if (existing) return existing;
    const created: ChatSession = {
      id: params.sessionId,
      workspaceId: params.workspaceId,
      title: params.prompt.slice(0, 48) || 'New Chat',
      modelId: params.modelId,
      mode: params.mode,
      reasoningEffort: params.reasoningEffort,
      maxMode: Boolean(params.maxMode),
      status: 'idle',
      contextTokensUsed: 0,
      contextTokensLimit: model?.contextWindow ?? 200_000,
      updatedAt: new Date().toISOString(),
      unreadCount: 0,
      isPinned: false,
      messages: [],
    };
    this.sessions.set(created.id, created);
    return created;
  }

  private async streamOpenAICompatible(
    model: ModelDescriptor,
    session: ChatSession,
    params: { prompt: string; reasoningEffort: ReasoningEffort; mode: CursorMode; mentionedPaths?: string[] },
    signal: AbortSignal,
    onChunk: (text: string) => void
  ): Promise<{ content: string; thinking?: string }> {
    const baseUrl = model.endpoint!.replace(/\/$/, '');
    const url = `${baseUrl}/chat/completions`;
    const headers: Record<string, string> = { 'Content-Type': 'application/json' };
    const apiKey = process.env.CURSOR_REMOTE_CUSTOM_API_KEY ?? process.env.OPENCODEX_API_KEY;
    if (apiKey) headers.Authorization = `Bearer ${apiKey}`;

    const contextNote = params.mentionedPaths?.length
      ? `Referenced workspace paths: ${params.mentionedPaths.join(', ')}`
      : '';

    const messages = [
      {
        role: 'system',
        content: `You are Cursor Remote operating in ${params.mode} mode. ${contextNote}`.trim(),
      },
      ...session.messages.slice(-12).map((m) => ({ role: m.role, content: m.content })),
    ];

    const res = await fetch(url, {
      method: 'POST',
      headers,
      signal,
      body: JSON.stringify({
        model: model.id.replace(/^ollama\//, ''),
        messages,
        stream: true,
        ...(model.supportsReasoningEffort ? { reasoning_effort: params.reasoningEffort } : {}),
      }),
    });

    if (!res.ok || !res.body) {
      const bodyText = await res.text().catch(() => '');
      throw new Error(`Model endpoint returned HTTP ${res.status}: ${bodyText.slice(0, 240)}`);
    }

    const reader = res.body.getReader();
    const decoder = new TextDecoder();
    let buffer = '';
    let fullContent = '';

    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });
      const lines = buffer.split(/\r?\n/);
      buffer = lines.pop() ?? '';
      for (const line of lines) {
        const trimmed = line.trim();
        if (!trimmed.startsWith('data:')) continue;
        const payload = trimmed.slice(5).trim();
        if (payload === '[DONE]') break;
        try {
          const json = JSON.parse(payload) as { choices?: Array<{ delta?: { content?: string } }> };
          const delta = json.choices?.[0]?.delta?.content;
          if (delta) {
            fullContent += delta;
            onChunk(delta);
          }
        } catch {
          // Ignore non-JSON keepalive comments.
        }
      }
    }

    return { content: fullContent || '(Empty response)' };
  }
}
