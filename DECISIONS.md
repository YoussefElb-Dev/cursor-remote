# PocketIDE Architectural & Engineering Decisions

This document records every design and implementation choice made autonomously during development.

## D001 — Single Go Codebase for `bridge/` and `relay/`
- **Decision**: Build `pocketide-bridge` and `pocketide-relay` in **Go 1.27** inside one root Go module (`github.com/pocketide/pocketide`, root `go.mod`), with shared protocol and framing packages under `protocol/`.
- **Rationale**: Go (`go1.27.4 windows/amd64`) is natively installed on the target development workstation (Rust/Cargo is not installed), compiles to static single binaries for macOS (`arm64`/`amd64`), Windows (`amd64`/`arm64`), and Linux (`amd64`/`arm64`) with `CGO_ENABLED=0`, has first-class `google.golang.org/protobuf`, `crypto/ecdh` (X25519), `golang.org/x/crypto/chacha20poly1305` / `crypto/aes` (AES-256-GCM), `quic-go`, WebRTC (`pion/webrtc`), and fast sub-second test builds.

## D002 — Repo Layout Alongside Legacy v1/v2 Directories
- **Decision**: Establish the canonical PocketIDE directories at the repository root — `app/`, `bridge/`, `relay/`, `protocol/`, `docs/`, and `DECISIONS.md` — while leaving the prior v1/v2 `Cursor Remote` TypeScript/Swift directories (`ios/`, `desktop-daemon/`, `relay-server/`, `shared/`, `cursor-extension/`) untouched so existing artifacts remain intact.
- **Rationale**: Prevents destructive loss of previously pushed releases while giving PocketIDE a clean, unpolluted module layout matching the specification.

## D003 — Protobuf Toolchain (`buf` + `protoc-gen-go` + `swift-protobuf`)
- **Decision**: Define the canonical wire contract in `protocol/pocketide/v1/pocketide.proto` using Protobuf v3 and compile it with `buf` (`buf.yaml` + `buf.gen.yaml`) using `protoc-gen-go` locally and `protoc-gen-swift` on macOS/CI.
- **Rationale**: `buf` includes a pure-Go Protobuf compiler (`protocompile`) requiring no native `protoc` binary on Windows while enforcing strict schema linting and backward-compatibility checks.

## D004 — Wire Framing Format (Length-Prefixed Binary + JSON Debug Mode)
- **Decision**: Use a compact 5-byte frame header on stream transports (`uint32` big-endian payload length + `uint8` encoding tag: `0x01` = Protobuf binary, `0x02` = UTF-8 JSON debug mode, `0x03` = Encrypted AEAD outer frame). Over WebSocket, binary frames carry the same 1-byte encoding tag + payload.
- **Rationale**: Keeps parsing zero-copy and trivial on both Go and Swift `Network.framework` (`NWProtocolFramer`), enforces hard frame size limits (16 MiB cap), and allows instant switching to human-readable JSON mode during debugging and golden-fixture inspection.

## D005 — End-to-End Encryption Primitives & AAD Binding
- **Decision**: Use X25519 ephemeral + long-term device identity keys (authenticated handshake with 6-digit SAS verification code derived via HKDF-SHA256 from both public keys and handshake transcript hash) and ChaCha20-Poly1305 per frame. Bind `(protocol_version || direction || sid || seq)` into AEAD Additional Authenticated Data (AAD) and construct a deterministic 96-bit nonce from `(key_epoch || seq)` with separate directional keys so frame reordering, replay, or cross-session splicing fails authentication immediately.
- **Rationale**: CryptoKit (`ChaChaPoly`) and Go (`golang.org/x/crypto/chacha20poly1305`) share identical RFC 8439 wire formats, never require extra nonce overhead beyond `seq`, and reject tampered or replayed frames.

## D006 — Primary Cursor Integration Surface & Adapter Ordering
- **Decision**: Follow the Phase 0 empirical spike (`docs/INTEGRATION_SPIKE.md`): implement `CursorCliAdapter` (driving `agent -p --output-format stream-json --stream-partial-output` + `--resume` + `.cursor/hooks.json` / `.cursor/cli.json` policy gate) as the P1 primary adapter, with `CursorAcpAdapter` (`agent acp` JSON-RPC over stdio) tracked as an interactive upgrade, `CursorCloudAdapter` (`https://api.cursor.com/v1/agents` + SSE `/stream`) in P2, and `ClaudeCodeAdapter` / `CodexCliAdapter` in P3.
- **Rationale**: Cursor's desktop editor extension API does not expose public Chat/Composer observation or driving APIs (internal APIs `cursorAgentHost` and `cursor` are gated to Anysphere built-ins). The Cursor CLI (`agent`) and Cloud Agents `v1` API are the officially supported headless and streaming interfaces.

## D007 — Coalescing & Backpressure Policy
- **Decision**: Coalesce consecutive `message.delta` and `terminal.data` events per session inside the bridge on an **8 ms timer or 1,024-byte threshold**, whichever fires first. Under outbound backpressure (bounded per-connection queue of 256 frames), compress/coalesce or drop oldest `terminal.data` frames first, and never drop `permission.requested`, `permission.resolved`, `command.ack`, `message.done`, `session.status`, or `error`.
- **Rationale**: Directly enforces the 120 Hz display cadence (8.3 ms frame budget) and guarantees critical control and approval events survive cellular congestion.

## D008 — Subscription Levels & Battery Protection
- **Decision**: Maintain per-connection, per-session subscription levels (`live`, `summary`, `none`). Under `summary`, the bridge emits `session.started`, `session.status`, `permission.requested`, `permission.resolved`, `message.done`, `error`, and a throttled 1-line preview on `message.delta` (at most once per 1,000 ms), suppressing raw `terminal.data` and `tool.call.output`. Under `none`, non-critical stream events are suppressed.
- **Rationale**: Protects phone battery and cellular bandwidth when monitoring many concurrent sessions.

## D009 — Persistence & Resume Log Architecture
- **Decision**: Assign a strictly monotonic per-session `seq` (`uint64`, starting at 1) on every bridge-emitted event. Store the most recent 2,048 events per session in an in-memory ring buffer backed by an append-only on-disk log under `~/.pocketide/logs/<sid>.log`. On reconnect, the phone sends `resume { sid, last_seq }`, and the bridge replays `(last_seq, current_seq]` atomically before resuming live tailing.
- **Rationale**: Guarantees at-least-once delivery with zero lost events across Wi-Fi/cellular switches and bridge restarts; phone-side deduplication by `seq` guarantees exactly-once UI reduction.

## D010 — Clock Offset Estimation
- **Decision**: Exchange monotonic millisecond timestamps during handshake (`ts_client_send`, `ts_server_recv`, `ts_server_send`) and compute NTP-style offset `offset = ((t2 - t1) + (t3 - t4)) / 2` plus RTT `(t4 - t1) - (t3 - t2)`. Refresh on adaptive 5 s heartbeats with an EWMA filter to power the Debug HUD latency and jitter metrics.
- **Rationale**: Eliminates wall-clock skew between phone and computer when measuring the 30 ms / 50 ms / 120 ms / 150 ms real-time latency budgets.

## D011 — Destructive Command Policy Enforcement
- **Decision**: Classify tool calls on the bridge (`read_only`, `write`, `network`, `destructive`) using command-prefix and pattern rules (e.g., `rm -rf`, `git push --force`, `git reset --hard`, `DROP TABLE`, `dd`, `mkfs`). The bridge policy engine hard-rejects any `always` approval scope for `destructive` commands even if a modified client requests it.
- **Rationale**: Enforces Acceptance Criterion #9 and F121/F127 on the trusted bridge side.

## D012 — Unknown Event Forward Compatibility
- **Decision**: Every `Envelope` preserves both its string `type` and `UnknownPayload` (`raw_json` / `raw_bytes`). Clients and bridge components retain and ignore unrecognized event types without dropping the connection or failing deserialization, while still advancing `last_seq`.
- **Rationale**: Allows newer bridges to add event types without breaking older iOS builds.
