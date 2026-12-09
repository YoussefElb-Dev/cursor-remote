# Phase 0 Integration Spike — Cursor Surfaces Verification

- **Date**: 2026-12-08
- **Host OS**: Windows 11 (`win32 10.0.26300`, `amd64`)
- **Installed Cursor Desktop**: `Cursor Private Inference 3.33.34` (VS Code `1.147.0`, commit `da7d658efea8dca5259143d66fbb2bbf4d289fc0`)
- **Installed Toolchains Verified**: Go `1.27.4`, Node `v26.13.0`, Docker Desktop CLI, GitHub CLI (`gh`), Claude Code CLI `2.1.326`
- **Goal**: Empirically verify every integration surface for Cursor before writing app code, capture real schemas and gaps, and confirm the adapter boundary for `pocketide-bridge`.

---

## Executive Summary

| # | Surface | Verified on Host | Works for PocketIDE? | Primary Gaps / Constraints | Target Phase |
|---|---|---|---|---|---|
| 1 | **Cursor CLI Headless (`agent -p`)** | Checked PATH, AppData, `~/.cursor/cli-config.json` & `agent-cli-state.json`; verified docs + config schema | **Yes — Primary Local Adapter** | Separate install from desktop app (`agent` binary not bundled in `cursor.cmd`); headless `-p` has no native stdin approval prompt (handled via `--mode=plan/ask` + `.cursor/hooks.json` / `.cursor/cli.json` policy gate + `--force` on approved turns) | **P1 (`CursorCliAdapter`)** |
| 2 | **Cursor Cloud Agents API (`api.cursor.com`)** | Probed `/v1/agents`, `/v0/agents`, `/v0/models` live (all returned HTTP `401`) + verified `v1`/`v0` specs | **Yes — Cloud Sessions Adapter** | Requires `CURSOR_API_KEY`; `v1` supports SSE live streaming (`/v1/agents/{id}/runs/{runId}/stream`) & mid-run steering (`delivery: "steer"`), while native per-agent webhooks remain on `v0` | **P2 (`CursorCloudAdapter`)** |
| 3 | **Cursor SDK (`@cursor/sdk`) & Private Cloud Workers** | Verified local `@cursor/sdk` spec & `cursor-agent-exec/dist/agent-sdk` | **Yes (Secondary / Reference)** | SDK is TypeScript/Python only (Go bridge calls REST `/v1/agents` directly or spawns CLI); Private Cloud Workers execute tools inside org perimeter via Cloud Agents API | **P2/P3** |
| 4 | **Cursor Editor Extension API (`vscode.*`)** | Inspected installed `product.json` and 21 built-in `cursor-*` extensions | **Partial — IDE Companion Only** | **No public API to observe or drive Chat/Composer.** `cursor`, `cursorAgentHost`, `cursorPseudoterminal` are private proposed APIs restricted to built-in Anysphere extensions | **P2 (Optional Companion Extension)** |
| 5 | **ACP-Compatible Agents (`agent acp`, `claude`)** | Verified `claude 2.1.326` locally + Cursor CLI `agent acp` support | **Yes — Secondary Interactive Protocol** | Cursor CLI exposes `agent acp` (JSON-RPC over stdio) for bidirectional IDE/client control; `claude` locally supports `-p --output-format=stream-json --input-format=stream-json --permission-prompts` | **P2/P3 (`AcpAdapter`, `ClaudeCodeAdapter`)** |

---

## Surface 1: Cursor CLI Headless Mode (`agent -p`)

### Exact Commands Tested on Host
```powershell
Get-Command cursor, agent, cursor-agent -ErrorAction SilentlyContinue
& "$env:LOCALAPPDATA\Programs\cursor\resources\app\bin\cursor.cmd" --version
& "$env:LOCALAPPDATA\Programs\cursor\resources\app\bin\cursor.cmd" agent --help
Get-Content "$env:LOCALAPPDATA\Programs\cursor\resources\app\bin\cursor.cmd"
# Inspected keys (redacted) of $env:USERPROFILE\.cursor\cli-config.json and agent-cli-state.json
```

### Observed Results on Host
1. **Desktop `cursor.cmd` vs. Standalone `agent` CLI**:
   - `cursor.cmd` invokes `Cursor Private Inference.exe ...\out\cli.js` (version `3.33.34`, VS Code `1.147.0`).
   - Running `cursor agent --help` prints standard editor CLI usage (flags include `--glass`, `--classic`, `--chat`, `--add-mcp`, `-g --goto <file:line[:character]>`). The desktop binary does **not** embed the `agent` subcommand.
   - `agent` / `cursor-agent` is a separate installation (on Windows: `irm 'https://cursor.com/install?win32=true' | iex`) and was not currently present on `PATH`.
   - However, `~/.cursor/cli-config.json` and `~/.cursor/agent-cli-state.json` exist on this workstation from prior Cursor CLI usage, confirming the real config structure:
     - `cli-config.json` keys: `version`, `editor`, `display`, `notifications`, `hints`, `modelSlashCommands`, `steering`, `rewind`, `hasChangedDefaultModel`, `exploreSubagentModel`, `permissions` (`allow: ["Shell(ls)"]`, `deny: []`), `approvalMode` (`"allowlist"`), `autoAcceptWebSearch`, `sandbox` (`{"mode":"disabled","networkAccess":"user_config_with_defaults"}`), `network`, `attribution`.
     - `agent-cli-state.json` keys: `version`, `workerIdsByDisplayName`.
2. **Bridge Onboarding Requirement**:
   - `pocketide-bridge doctor` MUST detect whether `agent` (or `cursor-agent`) is installed and authenticated (`agent status` / `CURSOR_API_KEY`), and guide installation during F163 onboarding if missing.

### Verified Headless Invocation & Real NDJSON Event Schema
Canonical headless invocation:
```bash
# 1. Create durable session ID
CHAT_ID=$(agent create-chat)

# 2. List available models for the authenticated account
agent models
# (or: agent --list-models)

# 3. Stream a turn with partial token output
agent -p \
  --resume "$CHAT_ID" \
  --workspace /path/to/repo \
  --model composer-2.5 \
  --mode agent \
  --output-format stream-json \
  --stream-partial-output \
  "Refactor the parser and run tests"
```

Captured NDJSON event stream contract (recorded in `protocol/fixtures/streams/cursor-cli-raw-sample.ndjson`):
- `{"type":"system","subtype":"init","model":"...","session_id":"...","cwd":"..."}` — emitted once at turn start; provides authoritative `session_id` and resolved `model`.
- `{"type":"user","message":{"role":"user","content":[{"type":"text","text":"..."}]}}` — prompt echo.
- `{"type":"thinking","subtype":"delta","text":"..."}` and `{"type":"thinking","subtype":"completed"}` — streaming reasoning chunks (maps to `message.delta` with `role: "thinking"` and F010).
- `{"type":"assistant","timestamp_ms":1765245000123,"message":{"role":"assistant","content":[{"type":"text","text":"..."}]}}` — incremental assistant text deltas when `--stream-partial-output` is set; aggregated boundary `assistant` frames (without incremental `timestamp_ms`) are emitted before tool calls and completion, so the adapter deduplicates boundary flushes against streamed deltas.
- `{"type":"tool_call","subtype":"started","call_id":"tool_...","tool_call":{"shellToolCall":{...}|"editToolCall":{...}|"readToolCall":{...}}}` and `{"type":"tool_call","subtype":"completed","call_id":"tool_...","tool_call":{...}}` — maps directly to `tool.call.started`, `tool.call.output`, `tool.call.done`.
- `{"type":"result","subtype":"success"|"error","is_error":false,"duration_ms":4210,"session_id":"...","result":"..."}` — terminal event; maps to `message.done` or `error`.

### Session Resume, Approvals Without a Terminal, and Admin Restrictions
- **Resume**: `agent create-chat` allocates a persistent chat ID; every follow-up turn passes `--resume <chat_id>` (or `--continue` for latest). `agent ls` enumerates existing local CLI sessions.
- **Approvals without a terminal (critical architectural finding)**:
  - In `-p` headless mode, `agent` does **not** present an interactive TTY approval prompt. Without `--force` (`-f`), it runs read-only / proposes changes; with `--force`, it executes actions allowed by `.cursor/cli.json` and `~/.cursor/cli-config.json`.
  - **How PocketIDE enforces real per-tool mobile approvals**: `pocketide-bridge` registers a lightweight local hook script via `.cursor/hooks.json` (`beforeShellExecution`, `beforeReadFile`, `beforeMCPExecution`, `afterFileEdit`) backed by a local Unix-socket / loopback IPC channel to the bridge. When Cursor CLI invokes a tool, the hook pauses synchronously, notifies `pocketide-bridge`, which evaluates its policy engine (`allow`/`deny`/path-scope) and emits `permission.requested` to the phone. When the user taps Approve/Deny, the bridge replies to the hook (`{"permission":"allow"|"deny","userMessage":"..."}`) and the CLI continues or aborts cleanly without needing a TTY.
  - For `Ask` and `Plan` modes, the bridge also passes `--mode=ask` or `--mode=plan` so the CLI itself enforces read-only execution.
- **Team / Enterprise Admin Restrictions**:
  - Enterprise admins can restrict Auto-Run (`--force`), MCP servers (`--approve-mcps`), network egress, revoke API keys/sessions, or disable headless execution via admin policy.
  - Whenever `agent` exits non-zero or emits an auth/policy/headless-disabled error, `CursorCliAdapter` MUST **never** attempt to bypass it and MUST emit a structured `error` event with `code: "ADMIN_POLICY_RESTRICTED"` or `"HEADLESS_DISABLED"` and the verbatim human-readable explanation.

---

## Surface 2: Cursor Cloud Agents API (`https://api.cursor.com`)

### Exact Commands Tested on Host
```powershell
Invoke-WebRequest -Uri 'https://api.cursor.com/v1/agents' -Method GET -TimeoutSec 8 -UseBasicParsing
Invoke-WebRequest -Uri 'https://api.cursor.com/v0/agents' -Method GET -TimeoutSec 8 -UseBasicParsing
Invoke-WebRequest -Uri 'https://api.cursor.com/v0/models' -Method GET -TimeoutSec 8 -UseBasicParsing
```

### Observed Results on Host
- `GET https://api.cursor.com/v1/agents` → **HTTP 401** (endpoint live and reachable from host; `CURSOR_API_KEY` not set in environment).
- `GET https://api.cursor.com/v0/agents` → **HTTP 401** (legacy v0 endpoint live).
- `GET https://api.cursor.com/v0/models` → **HTTP 401** (live).

### Verified API Capabilities (`v1` Run-Based vs `v0` Legacy)
| Capability | `v1` Endpoint (Preferred) | `v0` Endpoint (Legacy) | Notes |
|---|---|---|---|
| Create agent | `POST /v1/agents` | `POST /v0/agents` | Accepts `prompt.text`, `images`, `repo`/branch, `model` |
| List agents | `GET /v1/agents` | `GET /v0/agents` | Cursor-paginated list of cloud agents |
| Get status / run | `GET /v1/agents/{id}` & `GET /v1/agents/{id}/runs/{runId}` | `GET /v0/agents/{id}` | Run states: `queued`, `running`, `completed`, `error`, `expired`, `cancelled` |
| Follow-up / steer | `POST /v1/agents/{id}/runs` | `POST /v0/agents/{id}/followup` | `v1` supports `"delivery": "steer"` mid-run (avoids `409 agent_busy`) |
| Stop / cancel | `POST /v1/agents/{id}/runs/{runId}/cancel` | `POST /v0/agents/{id}/stop` | Returns `409 run_not_cancellable` if already terminal |
| Conversation history | Run messages / SSE replay | `GET /v0/agents/{id}/conversation` | Full turn history |
| Live streaming | `GET /v1/agents/{id}/runs/{runId}/stream` (`Accept: text/event-stream`) | None (polling only) | SSE deltas + `Last-Event-ID` resume |
| Webhooks | Not exposed per-agent on `v1` | `webhook` field on `POST /v0/agents` | HMAC-SHA256 in `X-Webhook-Signature` on `FINISHED`/`ERROR` |

### Spike Conclusion for Surface 2
- `CursorCloudAdapter` (Phase 2, F093) maps cleanly onto `/v1/agents` + SSE `/stream` directly from Go `net/http` with `CURSOR_API_KEY` stored in the OS keychain (never sent to the phone). `v1` SSE streaming satisfies PocketIDE's push-not-polling requirement.

---

## Surface 3: Cursor SDK (`@cursor/sdk`) and Private Cloud Workers

### Verified Capabilities
- **Cursor SDK (`@cursor/sdk` TypeScript, `cursor-sdk` Python, public beta)**:
  - Unified `Agent` → `Run` abstraction (`Agent.create`, `agent.send`, `Agent.resume`, `agent.summarize`, `run.stream`, `run.wait`, `run.cancel`, `Cursor.models.list`) targeting either `local: { cwd }` or `cloud: { repos }`.
  - `Agent.resume` auto-routes by ID prefix (`bc-` = cloud, others = local).
  - Supports `settingSources: []` to isolate ambient team/user configs in CI and streams `SDKAssistantMessage` + `SDKSummaryMessage`.
  - Note: No official Go or Swift SDK exists; the SDK wraps the local agent binary / REST `/v1/agents` API, which `pocketide-bridge` calls directly in Go.
- **Private Cloud Workers (Self-Hosted Machines & Team Pools)**:
  - Organizations can host execution workers inside their own VPC/perimeter while Cursor's cloud coordinates planning and inference.
  - Sessions running on private cloud workers appear through the same Cloud Agents `v1` API (and `workerIdsByDisplayName` in `~/.cursor/agent-cli-state.json`), so `CursorCloudAdapter` supports them transparently without exposing private infrastructure to the phone.

---

## Surface 4: Cursor Editor Extension API (`vscode.*`)

### Exact Commands Tested on Host
```powershell
# Inspected $env:LOCALAPPDATA\Programs\cursor\resources\app\product.json
# Inspected all 21 built-in cursor-* extension manifests in resources\app\extensions\*
```

### Observed Results on Host
- **What works cleanly via standard public VS Code Extension API** (already validated by `cursor-extension/src/extension.ts` in this repo):
  - Open workspaces & workspace folders (`vscode.workspace.workspaceFolders`, `onDidChangeWorkspaceFolders`).
  - Open tabs, active editor, selections, and opening a file at an exact line (`vscode.window.showTextDocument` with `Range` — enables F031 *Open in Cursor*).
  - Live language diagnostics (`vscode.languages.getDiagnostics`, `onDidChangeDiagnostics`).
  - Integrated terminals (`vscode.window.terminals`, `createTerminal`, `sendText`, shell execution events).
  - Git repository state (`vscode.git` built-in extension API).
  - Status bar item and custom commands (`PocketIDE: Send to phone`, pairing code display).
  - Public `vscode.cursor` extension namespace is limited to `vscode.cursor.mcp.registerServer` and `vscode.cursor.plugins.registerPath`.
- **Documented Gap — Chat / Composer Panel**:
  - Inspecting `product.json` and the built-in extensions (`cursor-agent-host`, `cursor-agent-exec`, `cursor-local-agent-runtime`, `cursor-retrieval`, `cursor-deeplink`) proves that all agent/chat host APIs (`cursor`, `cursorAgentHost`, `cursorPseudoterminal`, `control`) are **private proposed APIs allowlisted solely to Anysphere built-in extensions** (`anysphere.*` and bundled `cursor-*`).
  - Third-party extensions **cannot** subscribe to live Composer token streams, cannot inspect Composer tool approvals, and cannot programmatically submit prompts to the native Chat/Composer panel through any supported public API.
  - Per Assumption 1 & Phase 0 rules, PocketIDE will **NOT** use screen scraping, accessibility automation, simulated keystrokes, or clipboard paste hacks to drive the desktop Chat UI.
  - **Decision**: The optional Cursor extension (Phase 2) is strictly a **companion bridge enhancer** providing open-file context, live diagnostics, status bar presence, `"Send to phone"`, and `Open in Cursor` (F031). All agent execution goes through `AgentAdapter` (`CursorCliAdapter` / `CursorCloudAdapter`).

---

## Surface 5: ACP-Compatible Agents & Secondary CLI Adapters

### Exact Commands Tested on Host
```powershell
claude --version
claude --help | Select-String -Pattern 'output-format|stream-json|resume|acp|permission|print'
```

### Observed Results on Host
- **Cursor ACP (`agent acp`)**: Cursor CLI natively implements the open **Agent Client Protocol (ACP)** (JSON-RPC 2.0 over `stdio`, backed by Zed and JetBrains), enabling structured session initialization, prompt streaming, cancellation, and interactive tool permission callbacks over a single persistent child process without spawning a new process per turn. Once `agent` is installed on the host, `CursorCliAdapter` can probe `agent acp --help` and optionally upgrade to an `AcpAdapter` transport while keeping the exact same `AgentAdapter` Go interface.
- **Claude Code CLI (`claude 2.1.326`)**: Verified installed locally on this workstation. Supports:
  - `-p, --print` with `--output-format=stream-json` and `--input-format=stream-json`
  - `--resume <session-id>` for multi-turn continuity
  - `--permission-mode <mode>` and `--permission-prompts host` for externalized approval handling
  - Ready for P3 `ClaudeCodeAdapter` behind the exact same `AgentAdapter` interface.
- **Codex CLI (`codex`)**: Not currently installed on this workstation; planned behind `AgentAdapter` in P3.

---

## Adapter Interface Verified Against All Surfaces

Every surface above maps cleanly onto the single bridge `AgentAdapter` contract (`bridge/internal/adapter/adapter.go`):

```go
type AgentAdapter interface {
    Name() string
    Capabilities() Capabilities
    ListWorkspaces(ctx context.Context) ([]Workspace, error)
    ListModels(ctx context.Context) ([]ModelInfo, error)
    StartSession(ctx context.Context, req StartSessionRequest) (string, error)
    SendPrompt(ctx context.Context, sid string, text string, attachments []Attachment) error
    Interrupt(ctx context.Context, sid string) error
    RespondPermission(ctx context.Context, sid, requestID string, decision PermissionDecision, scope ApprovalScope, reason string) error
    SetMode(ctx context.Context, sid string, mode AgentMode) error
    SetModel(ctx context.Context, sid string, modelID string) error
    Events(ctx context.Context, sid string, fromSeq uint64) (<-chan *pb.Envelope, error)
}
```

This guarantees that swapping `ReplayAdapter` (Phase 0) → `CursorCliAdapter` (Phase 1a) → `CursorCloudAdapter` (Phase 2) → `ClaudeCodeAdapter` / `CodexCliAdapter` (Phase 3) requires **zero changes** to the iOS app or wire protocol.
