export type CursorMode = 'agent' | 'ask' | 'plan' | 'debug';

export type ReasoningEffort = 'minimal' | 'low' | 'medium' | 'high' | 'max';

export type ConnectionRoute = 'lan' | 'relay' | 'demo' | 'offline';

export type ModelProviderType =
  | 'cursor-builtin'
  | 'openai-compatible'
  | 'local-proxy'
  | 'ollama'
  | 'lmstudio'
  | 'anthropic'
  | 'openai'
  | 'gemini'
  | 'openrouter'
  | 'custom';

export interface ModelDescriptor {
  id: string;
  displayName: string;
  provider: ModelProviderType;
  providerLabel: string;
  endpoint?: string;
  contextWindow: number;
  supportsReasoningEffort: boolean;
  supportedEfforts?: ReasoningEffort[];
  supportsVision: boolean;
  supportsAudio?: boolean;
  isCustom: boolean;
  isEnabled: boolean;
  isPinned?: boolean;
  source: 'cursor-settings' | 'cursor-db' | 'local-proxy' | 'ollama' | 'env' | 'builtin';
}

export interface HostTelemetry {
  cpuPercent: number;
  memoryUsedGb: number;
  memoryTotalGb: number;
  uptimeSec: number;
  keepAwakeEnabled: boolean;
  cursorIdeConnected: boolean;
  activeWindowCount: number;
}

export interface HostInfo {
  hostId: string;
  hostName: string;
  platform: 'win32' | 'darwin' | 'linux';
  osVersion: string;
  daemonVersion: string;
  lanAddresses: string[];
  lanPort: number;
  relayUrl?: string;
  publicKeyBase64: string;
  fingerprint: string;
  telemetry: HostTelemetry;
}

export interface WorkspaceInfo {
  id: string;
  name: string;
  path: string;
  gitBranch?: string;
  gitDirtyCount: number;
  isActive: boolean;
  openTabs: string[];
  runningTerminals: number;
  activeTasksCount: number;
}

export type AttachmentKind = 'image' | 'document' | 'voice' | 'codeSelection' | 'terminalOutput';

export interface MessageAttachment {
  id: string;
  kind: AttachmentKind;
  fileName: string;
  mimeType: string;
  sizeBytes: number;
  /** Base64-encoded payload for direct E2EE transit or relative workspace path once saved */
  dataBase64?: string;
  savedWorkspacePath?: string;
  transcript?: string;
  durationSec?: number;
  codeContext?: {
    filePath: string;
    startLine: number;
    endLine: number;
  };
}

export type AgentTaskStatus =
  | 'idle'
  | 'thinking'
  | 'streaming'
  | 'runningTool'
  | 'awaitingApproval'
  | 'completed'
  | 'failed'
  | 'cancelled';

export type PermissionRiskLevel = 'readOnly' | 'fileEdit' | 'network' | 'destructiveShell';

export type PermissionDecision = 'approve' | 'approveSession' | 'deny';

export interface PermissionRequest {
  id: string;
  sessionId: string;
  workspaceId: string;
  workspaceName: string;
  toolName: string;
  title: string;
  summary: string;
  commandOrDiff?: string;
  filePaths?: string[];
  riskLevel: PermissionRiskLevel;
  requiresBiometric: boolean;
  createdAt: string;
  expiresAt?: string;
}

export interface AutoApproveRule {
  id: string;
  name: string;
  toolPattern: string;
  commandPattern?: string;
  riskLevels: PermissionRiskLevel[];
  enabled: boolean;
}

export interface AskQuestionOption {
  id: string;
  label: string;
}

export interface AskQuestionPrompt {
  id: string;
  sessionId: string;
  title?: string;
  questions: Array<{
    id: string;
    prompt: string;
    allowMultiple: boolean;
    options: AskQuestionOption[];
  }>;
}

export interface PlanReviewPayload {
  id: string;
  sessionId: string;
  title: string;
  markdown: string;
  todos: Array<{
    id: string;
    content: string;
    status: 'pending' | 'in_progress' | 'completed';
  }>;
}

export interface ToolCallRecord {
  id: string;
  name: string;
  summary: string;
  status: 'running' | 'completed' | 'failed' | 'denied';
  startedAt: string;
  finishedAt?: string;
  outputPreview?: string;
}

export interface ChatMessage {
  id: string;
  sessionId: string;
  role: 'user' | 'assistant' | 'system';
  content: string;
  thinkingSummary?: string;
  modelId?: string;
  mode?: CursorMode;
  attachments?: MessageAttachment[];
  toolCalls?: ToolCallRecord[];
  diffStats?: {
    filesChanged: number;
    additions: number;
    deletions: number;
  };
  createdAt: string;
  isStreaming?: boolean;
}

export interface ChatSession {
  id: string;
  workspaceId: string;
  title: string;
  modelId: string;
  mode: CursorMode;
  reasoningEffort: ReasoningEffort;
  maxMode: boolean;
  status: AgentTaskStatus;
  contextTokensUsed: number;
  contextTokensLimit: number;
  updatedAt: string;
  unreadCount: number;
  isPinned?: boolean;
  messages: ChatMessage[];
}

export interface LiveActivitySnapshot {
  taskId: string;
  sessionId: string;
  workspaceName: string;
  modelName: string;
  status: AgentTaskStatus;
  currentStep: string;
  progress: number;
  activeTasksCount: number;
  pendingApprovalsCount: number;
  pendingApproval?: {
    requestId: string;
    title: string;
    toolName: string;
    riskLevel: PermissionRiskLevel;
  };
  startedAt: string;
  updatedAt: string;
}

export interface FileNode {
  name: string;
  path: string;
  isDirectory: boolean;
  sizeBytes?: number;
  gitStatus?: 'modified' | 'added' | 'deleted' | 'untracked' | 'conflicted';
  children?: FileNode[];
}

export interface GitDiffHunk {
  id: string;
  header: string;
  oldStart: number;
  newStart: number;
  lines: Array<{
    type: 'context' | 'add' | 'delete';
    content: string;
    oldLine?: number;
    newLine?: number;
  }>;
}

export interface GitDiffFile {
  path: string;
  status: 'modified' | 'added' | 'deleted' | 'renamed';
  additions: number;
  deletions: number;
  hunks: GitDiffHunk[];
}

export interface TerminalSessionInfo {
  id: string;
  name: string;
  cwd: string;
  isRunning: boolean;
  lastExitCode?: number;
  recentOutput: string;
}

export interface DiagnosticItem {
  id: string;
  filePath: string;
  line: number;
  column: number;
  severity: 'error' | 'warning' | 'info';
  source: string;
  message: string;
}

export interface McpServerStatus {
  id: string;
  name: string;
  status: 'connected' | 'disconnected' | 'needsAuth' | 'error';
  tools: Array<{ name: string; enabled: boolean }>;
}

export interface CursorRuleInfo {
  id: string;
  name: string;
  path: string;
  scope: 'global' | 'workspace';
  enabled: boolean;
}

export interface PairingQrPayload {
  v: 1;
  hostId: string;
  hostName: string;
  lanUrl: string;
  relayUrl?: string;
  hostPublicKey: string;
  pairingCode: string;
  fingerprint: string;
  expiresAt: string;
}

export interface EncryptedEnvelope {
  v: 1;
  type: 'e2ee';
  sessionId: string;
  senderId: string;
  nonceBase64: string;
  ciphertextBase64: string;
  tagBase64: string;
  ts: number;
}

export type ClientRpcMessage =
  | { type: 'pair.complete'; deviceId: string; deviceName: string; clientPublicKey: string; pairingCode: string }
  | { type: 'host.ping'; ts: number }
  | { type: 'models.list' }
  | { type: 'models.pin'; modelId: string; pinned: boolean }
  | { type: 'workspaces.list' }
  | { type: 'workspaces.open'; path: string }
  | { type: 'sessions.list'; workspaceId?: string }
  | {
      type: 'sessions.create';
      sessionId?: string;
      workspaceId: string;
      title?: string;
      modelId: string;
      mode: CursorMode;
      reasoningEffort: ReasoningEffort;
      maxMode?: boolean;
    }
  | { type: 'sessions.rename'; sessionId: string; title: string }
  | { type: 'sessions.pin'; sessionId: string; pinned: boolean }
  | { type: 'sessions.delete'; sessionId: string }
  | {
      type: 'chat.send';
      sessionId: string;
      workspaceId: string;
      prompt: string;
      modelId: string;
      mode: CursorMode;
      reasoningEffort: ReasoningEffort;
      maxMode?: boolean;
      attachments?: MessageAttachment[];
      mentionedPaths?: string[];
    }
  | {
      type: 'chat.editMessage';
      sessionId: string;
      workspaceId: string;
      messageId: string;
      newContent: string;
      modelId: string;
      mode: CursorMode;
      reasoningEffort: ReasoningEffort;
      maxMode?: boolean;
    }
  | { type: 'chat.steer'; sessionId: string; instruction: string }
  | { type: 'chat.abort'; sessionId: string }
  | { type: 'chat.compact'; sessionId: string }
  | { type: 'permission.respond'; requestId: string; decision: PermissionDecision; reason?: string; biometricVerified?: boolean }
  | { type: 'plan.respond'; planId: string; action: 'approve' | 'revise'; feedback?: string }
  | { type: 'question.respond'; promptId: string; answers: Record<string, string[]> }
  | { type: 'checkpoint.rollback'; sessionId: string; checkpointId: string }
  | { type: 'files.tree'; workspaceId: string; relativePath?: string }
  | { type: 'files.read'; workspaceId: string; relativePath: string }
  | { type: 'files.upload'; workspaceId: string; targetPath: string; dataBase64: string }
  | { type: 'git.diff'; workspaceId: string }
  | { type: 'git.action'; workspaceId: string; action: 'stageAll' | 'commit' | 'push' | 'pull' | 'stash' | 'revertFile'; filePath?: string; message?: string }
  | { type: 'terminal.list'; workspaceId: string }
  | { type: 'terminal.input'; terminalId: string; data: string }
  | { type: 'terminal.run'; workspaceId: string; command: string }
  | { type: 'diagnostics.list'; workspaceId: string }
  | { type: 'ide.command'; workspaceId: string; command: 'saveAll' | 'format' | 'build' | 'test' | 'reloadWindow' | 'desktopPeek' }
  | { type: 'clipboard.sync'; direction: 'toHost' | 'fromHost'; text?: string }
  | { type: 'host.keepAwake'; enabled: boolean }
  | { type: 'apns.register'; deviceToken: string; liveActivityPushToken?: string; pushToStartToken?: string };

export type HostRpcMessage =
  | { type: 'pair.accepted'; host: HostInfo; sessionToken: string }
  | { type: 'pair.rejected'; reason: string }
  | { type: 'host.pong'; ts: number; telemetry: HostTelemetry }
  | { type: 'models.snapshot'; models: ModelDescriptor[] }
  | { type: 'workspaces.snapshot'; workspaces: WorkspaceInfo[] }
  | { type: 'sessions.snapshot'; sessions: ChatSession[] }
  | { type: 'chat.delta'; sessionId: string; messageId: string; contentDelta?: string; thinkingDelta?: string; status: AgentTaskStatus }
  | { type: 'chat.tool'; sessionId: string; messageId: string; toolCall: ToolCallRecord }
  | { type: 'chat.completed'; sessionId: string; message: ChatMessage }
  | { type: 'chat.error'; sessionId: string; error: string; isRateLimit?: boolean }
  | { type: 'permission.requested'; request: PermissionRequest }
  | { type: 'permission.resolved'; requestId: string; decision: PermissionDecision }
  | { type: 'plan.ready'; plan: PlanReviewPayload }
  | { type: 'question.requested'; prompt: AskQuestionPrompt }
  | { type: 'liveActivity.update'; snapshot: LiveActivitySnapshot }
  | { type: 'files.tree.result'; workspaceId: string; nodes: FileNode[] }
  | { type: 'files.read.result'; workspaceId: string; relativePath: string; content: string; language: string }
  | { type: 'git.diff.result'; workspaceId: string; branch: string; files: GitDiffFile[] }
  | { type: 'terminal.list.result'; workspaceId: string; terminals: TerminalSessionInfo[] }
  | { type: 'terminal.output'; terminalId: string; chunk: string }
  | { type: 'diagnostics.result'; workspaceId: string; items: DiagnosticItem[] }
  | { type: 'ide.desktopPeek'; imageBase64: string; width: number; height: number; capturedAt: string }
  | { type: 'clipboard.result'; text: string }
  | { type: 'mcp.snapshot'; servers: McpServerStatus[]; rules: CursorRuleInfo[] };
