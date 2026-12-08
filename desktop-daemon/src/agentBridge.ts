import crypto from 'node:crypto';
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

  constructor(
    private workspaceService: WorkspaceService,
    private permissionManager: PermissionManager,
    private getModels: () => ModelDescriptor[]
  ) {}

  public listSessions(workspaceId?: string): ChatSession[] {
    const all = Array.from(this.sessions.values());
    return workspaceId ? all.filter((s) => s.workspaceId === workspaceId) : all;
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
    }
    return session;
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
    session.messages.push(userMsg);
    session.modelId = params.modelId;
    session.mode = params.mode;
    session.reasoningEffort = params.reasoningEffort;
    session.status = 'thinking';
    session.updatedAt = startedAt;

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

    // Forward to active Cursor IDE extension if attached.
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
          commandOutput = `Started terminal task \`${term.id}\` in \`${params.workspaceName}\`. Check the Terminals tab for live output.`;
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

      callbacks.onCompleted(session.id, completed);
      emitLive('completed', 'Completed', 1.0);
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      const isRateLimit = /429|rate limit|quota/i.test(message);
      session.status = controller.signal.aborted ? 'cancelled' : 'failed';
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
      title: params.prompt.slice(0, 48) || 'New Session',
      modelId: params.modelId,
      mode: params.mode,
      reasoningEffort: params.reasoningEffort,
      maxMode: Boolean(params.maxMode),
      status: 'idle',
      contextTokensUsed: 0,
      contextTokensLimit: model?.contextWindow ?? 200_000,
      updatedAt: new Date().toISOString(),
      unreadCount: 0,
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
