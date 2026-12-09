# PocketIDE Wire Protocol Specification (v1)

## 1. Design Principles
- **Single multiplexed connection** carrying all sessions, commands, approvals, diffs, and terminals.
- **Push-only**: zero polling; every state transition arrives as a sequenced `Envelope`.
- **At-least-once delivery with `seq` deduplication**: every bridge-emitted event carries a strictly monotonic per-session `seq` (`1, 2, 3, ...`). Commands carry a client-generated UUID (`idempotency_key`) so retries are idempotent.
- **Transport-agnostic**: identical framing runs over direct LAN TCP/TLS (Bonjour), direct P2P (WebRTC/QUIC), and WSS relay.
- **Forward-compatible**: negotiated protocol version `v` at handshake; unknown event types are preserved (`UnknownPayload`) and ignored without breaking the stream.

## 2. Framing

### Stream Transports (TCP / TLS / QUIC)
Every frame is length-prefixed:
```
+---------------------+-------------+---------------------------+
| uint32_be length    | uint8 tag   | payload (length - 1 B)    |
+---------------------+-------------+---------------------------+
```
- `length` includes the 1-byte `tag` and must be `>= 1` and `<= 16 MiB` (`16_777_216`).
- `tag` values:
  - `0x01`: Unencrypted Protobuf binary (`pocketide.v1.Envelope`) — used for local tests, mock bridge, or inside an already-encrypted tunnel.
  - `0x02`: Unencrypted UTF-8 JSON (`Envelope` JSON representation) — human-readable debug mode.
  - `0x03`: Encrypted Protobuf binary (`pocketide.v1.EncryptedFrame`) — mandatory over LAN/P2P/Relay in production.

### WebSocket Transport
Binary WebSocket messages carry `[uint8 tag][payload]` directly (WebSocket already provides message boundaries).

## 3. Envelope Format
JSON debug example:
```json
{
  "v": 1,
  "sid": "s_42",
  "seq": 1873,
  "type": "message.delta",
  "ts_origin": 1765245000123,
  "payload": { "message_id": "m_12", "role": "assistant", "text": "Refactoring the parser" }
}
```

### Canonical Bridge -> Phone Events (16 + Control)
`session.started`, `session.status`, `message.delta`, `message.done`, `tool.call.started`, `tool.call.output`, `tool.call.done`, `permission.requested`, `permission.resolved`, `diff.proposed`, `file.changed`, `terminal.data`, `test.result`, `screenshot`, `usage.updated`, `error`.

### Canonical Phone -> Bridge Commands (12 + Control)
`session.start`, `session.stop`, `prompt.send`, `prompt.interrupt`, `permission.respond`, `mode.set`, `model.set`, `terminal.input`, `file.read`, `git.status`, `git.commit`, `resume`.

### Control Types
`handshake.request`, `handshake.response`, `heartbeat`, `command.ack`, `subscription.set`, `session.list.request`, `session.list.response`.

## 4. Handshake & Clock Offset Estimation
1. Client sends `handshake.request` with `min_v=1`, `max_v=1`, `ts_client_send` (monotonic ms), and `client_ephemeral_pub` (X25519).
2. Bridge responds with `handshake.response` containing `negotiated_v`, `ts_client_send`, `ts_server_recv`, `ts_server_send`, `bridge_ephemeral_pub`, capabilities, workspaces, and models.
3. Client computes RTT `r = (t4 - t1) - (t3 - t2)` and clock offset `theta = ((t2 - t1) + (t3 - t4)) / 2`, updating an EWMA on each 5 s `heartbeat`.

## 5. End-to-End Encryption (E2EE)
- Key agreement: X25519 (paired long-term device identity + ephemeral per-connection keys) -> HKDF-SHA256 deriving directional keys (`k_b2p`, `k_p2b`).
- Cipher: ChaCha20-Poly1305 (RFC 8439).
- Nonce (12 bytes): `uint32_be(key_epoch) || uint64_be(seq)` (with `direction` separated by directional keys).
- AAD: `uint32_be(v) || uint8(direction) || sid || uint64_be(seq)`.
- Replay window: strict monotonic `seq` per direction/session; duplicates or regressions are rejected.

## 6. Resume, Replay, Coalescing & Backpressure
- On reconnect or transport path switch (LAN <-> P2P <-> Relay), the phone sends `resume { sid, last_seq, level }`.
- The bridge replays all persisted events with `seq > last_seq` from the session ring buffer / append-only disk log, then switches seamlessly to live push.
- `message.delta` and `terminal.data` are coalesced every **8 ms** or **1,024 bytes** (whichever comes first).
- Bounded outbound queues drop/compress oldest `terminal.data` frames under backpressure and **never** drop `permission.requested`, `permission.resolved`, `command.ack`, `message.done`, `session.status`, or `error`.

## 7. Subscription Levels
- `live`: full stream of every event.
- `summary`: `session.started`, `session.status`, `permission.requested`, `permission.resolved`, `message.done`, `error`, plus throttled 1-line `message.delta` previews (<= 1/s); suppresses `terminal.data` and `tool.call.output`.
- `none`: session stream muted on this connection.
