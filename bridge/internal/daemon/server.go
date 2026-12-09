package daemon

import (
	"context"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/gorilla/websocket"
	"github.com/pocketide/pocketide/bridge/internal/adapter"
	"github.com/pocketide/pocketide/bridge/internal/automation"
	"github.com/pocketide/pocketide/bridge/internal/config"
	pcrypto "github.com/pocketide/pocketide/bridge/internal/crypto"
	"github.com/pocketide/pocketide/bridge/internal/models"
	"github.com/pocketide/pocketide/bridge/internal/pairing"
	"github.com/pocketide/pocketide/bridge/internal/policy"
	"github.com/pocketide/pocketide/bridge/internal/stream"
	"github.com/pocketide/pocketide/bridge/internal/workspace"
	"github.com/pocketide/pocketide/protocol/codec"
	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
	"google.golang.org/protobuf/proto"
)

const BridgeVersion = "1.0.0"

type sessionState struct {
	summary   *pb.SessionSummary
	log       *stream.SessionLog
	coalescer *stream.Coalescer
	adapter   string
}

type peerClient struct {
	id       string
	deviceID string
	framing  byte
	cipher   *pcrypto.SessionCipher
	queue    *stream.BoundedQueue
	filter   *stream.SubscriptionFilter
	closeFn  func()
}

// Server is the production PocketIDE desktop bridge (`pocketide-bridge`).
type Server struct {
	cfg        config.Config
	audit      *policy.AuditLog
	policyEng  *policy.Engine
	pairingMgr *pairing.Manager
	modelReg   *models.Registry
	wsMgr      *workspace.Manager
	autoEng    *automation.Engine
	adapters   map[string]adapter.AgentAdapter
	cliAdapter *adapter.CursorCliAdapter

	mu           sync.RWMutex
	sessions     map[string]*sessionState
	clients      map[string]*peerClient
	ackCache     map[string]*pb.CommandAck
	nextClientID uint64
	extensionDiags []map[string]any
	openFiles    []string

	tcpLn   net.Listener
	httpLn  net.Listener
	httpSrv *http.Server
	stopCh  chan struct{}
	wg      sync.WaitGroup
}

func New(cfg config.Config) (*Server, error) {
	var auditPath, devicesPath, customModelsPath string
	if cfg.DataDir != "" {
		auditPath = filepath.Join(cfg.DataDir, "audit.jsonl")
		devicesPath = filepath.Join(cfg.DataDir, "devices.json")
		customModelsPath = filepath.Join(cfg.DataDir, "custom_models.json")
	}
	auditLog, err := policy.NewAuditLog(auditPath)
	if err != nil {
		return nil, err
	}
	pol := policy.NewEngine(cfg.Policy, auditLog)
	pairMgr, err := pairing.NewManager(devicesPath, cfg.MachineID, cfg.MachineName)
	if err != nil {
		return nil, err
	}
	reg := models.NewRegistry(customModelsPath)
	wsMgr := workspace.NewManager(cfg.Workspaces)

	s := &Server{
		cfg:        cfg,
		audit:      auditLog,
		policyEng:  pol,
		pairingMgr: pairMgr,
		modelReg:   reg,
		wsMgr:      wsMgr,
		adapters:   map[string]adapter.AgentAdapter{},
		sessions:   map[string]*sessionState{},
		clients:    map[string]*peerClient{},
		ackCache:   map[string]*pb.CommandAck{},
		stopCh:     make(chan struct{}),
	}

	emitFn := func(sid string, env *pb.Envelope) {
		s.PublishEvent(sid, env, false)
	}
	s.cliAdapter = adapter.NewCursorCliAdapter(wsMgr, reg, pol, emitFn)
	s.adapters["cursor-cli"] = s.cliAdapter
	s.adapters["cursor-cloud"] = adapter.NewCursorCloudAdapter("", emitFn)
	s.adapters["cursor-acp"] = adapter.NewAcpAdapter(emitFn)
	s.adapters["claude-code"] = adapter.NewClaudeCodeAdapter(emitFn)
	s.adapters["codex-cli"] = adapter.NewCodexCliAdapter(emitFn)

	s.autoEng = automation.NewEngine(cfg.DataDir, func(ctx context.Context, job automation.ScheduledJob) {
		_, _ = s.cliAdapter.StartSession(ctx, adapter.StartSessionRequest{
			WorkspacePath: job.WorkspacePath,
			Prompt:        job.Prompt,
			Model:         job.Model,
			Mode:          pb.AgentMode_AGENT_MODE_MANUAL_APPROVE,
		})
	})
	return s, nil
}

func (s *Server) Pairing() *pairing.Manager     { return s.pairingMgr }
func (s *Server) Models() *models.Registry      { return s.modelReg }
func (s *Server) Policy() *policy.Engine        { return s.policyEng }
func (s *Server) Workspaces() *workspace.Manager { return s.wsMgr }
func (s *Server) Audit() *policy.AuditLog       { return s.audit }
func (s *Server) Automation() *automation.Engine { return s.autoEng }

func (s *Server) Start(ctx context.Context) error {
	// Non-blocking initial model refresh (probes Cursor settings + custom endpoints).
	go s.modelReg.Refresh(ctx, true, s.cfg.CustomEndpoints)
	go s.autoEng.StartScheduler(ctx)

	if s.cfg.TCPAddr != "" {
		ln, err := net.Listen("tcp", s.cfg.TCPAddr)
		if err != nil {
			return fmt.Errorf("listen tcp %s: %w", s.cfg.TCPAddr, err)
		}
		s.tcpLn = ln
		s.wg.Add(1)
		go s.acceptTCP()
	}

	if s.cfg.HTTPAddr != "" {
		ln, err := net.Listen("tcp", s.cfg.HTTPAddr)
		if err != nil {
			return fmt.Errorf("listen http %s: %w", s.cfg.HTTPAddr, err)
		}
		s.httpLn = ln
		s.httpSrv = &http.Server{
			Handler:           s.httpHandler(),
			ReadHeaderTimeout: 10 * time.Second,
		}
		s.wg.Add(1)
		go func() {
			defer s.wg.Done()
			_ = s.httpSrv.Serve(ln)
		}()
	}

	if s.cfg.RelayURL != "" {
		s.wg.Add(1)
		go func() {
			defer s.wg.Done()
			s.runRelayTunnelLoop(ctx, s.cfg.RelayURL)
		}()
	}

	return nil
}

func (s *Server) TCPAddr() string {
	if s.tcpLn == nil {
		return ""
	}
	return s.tcpLn.Addr().String()
}

func (s *Server) HTTPAddr() string {
	if s.httpLn == nil {
		return ""
	}
	return s.httpLn.Addr().String()
}

func (s *Server) Stop(ctx context.Context) error {
	select {
	case <-s.stopCh:
		return nil
	default:
		close(s.stopCh)
	}
	if s.tcpLn != nil {
		_ = s.tcpLn.Close()
	}
	if s.httpSrv != nil {
		_ = s.httpSrv.Shutdown(ctx)
	}
	s.mu.Lock()
	for _, c := range s.clients {
		c.queue.Close()
		if c.closeFn != nil {
			c.closeFn()
		}
	}
	for _, rec := range s.sessions {
		rec.coalescer.Close()
		_ = rec.log.Close()
	}
	s.mu.Unlock()
	s.wg.Wait()
	return nil
}

// ConnectRelay opens a single encrypted outbound WebSocket tunnel to the zero-knowledge relay.
// Every payload sent over the relay is sealed with ChaCha20-Poly1305; the relay only sees ciphertext.
func (s *Server) ConnectRelay(ctx context.Context, relayBaseURL string, deviceID string, keys *pcrypto.DirectionalKeys) error {
	u, err := url.Parse(strings.TrimRight(relayBaseURL, "/") + "/ws/bridge")
	if err != nil {
		return err
	}
	q := u.Query()
	q.Set("machine_id", s.cfg.MachineID)
	if deviceID != "" {
		q.Set("device_id", deviceID)
	}
	u.RawQuery = q.Encode()

	conn, _, err := websocket.DefaultDialer.DialContext(ctx, u.String(), nil)
	if err != nil {
		return err
	}
	cipher, err := pcrypto.NewSessionCipher(keys, true, 1)
	if err != nil {
		_ = conn.Close()
		return err
	}
	s.wg.Add(1)
	go func() {
		defer s.wg.Done()
		s.serveEncryptedWSConn(conn, deviceID, cipher)
	}()
	return nil
}

func (s *Server) runRelayTunnelLoop(ctx context.Context, relayBaseURL string) {
	backoff := time.Second
	for {
		select {
		case <-ctx.Done():
			return
		case <-s.stopCh:
			return
		default:
		}
		u, err := url.Parse(strings.TrimRight(relayBaseURL, "/") + "/ws/bridge")
		if err != nil {
			return
		}
		q := u.Query()
		q.Set("machine_id", s.cfg.MachineID)
		u.RawQuery = q.Encode()
		conn, _, err := websocket.DefaultDialer.DialContext(ctx, u.String(), nil)
		if err != nil {
			timer := time.NewTimer(backoff)
			select {
			case <-ctx.Done():
				timer.Stop()
				return
			case <-s.stopCh:
				timer.Stop()
				return
			case <-timer.C:
			}
			if backoff < 15*time.Second {
				backoff *= 2
			}
			continue
		}
		backoff = time.Second
		s.serveWSConn(conn, codec.FrameTagProtobuf, nil, "")
	}
}

func (s *Server) PublishEvent(sid string, env *pb.Envelope, flushNow bool) {
	rec, err := s.ensureSession(sid)
	if err != nil {
		return
	}
	ev := proto.Clone(env).(*pb.Envelope)
	ev.Sid = sid
	if ev.TsOrigin == 0 {
		ev.TsOrigin = time.Now().UnixMilli()
	}
	rec.coalescer.Push(ev)
	if flushNow {
		rec.coalescer.Flush()
	}
}

func (s *Server) ensureSession(sid string) (*sessionState, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if rec, ok := s.sessions[sid]; ok {
		return rec, nil
	}
	logDir := ""
	if s.cfg.DataDir != "" {
		logDir = filepath.Join(s.cfg.DataDir, "logs")
	}
	sl, err := stream.NewSessionLog(sid, logDir, stream.DefaultRingCapacity)
	if err != nil {
		return nil, err
	}
	rec := &sessionState{
		summary: &pb.SessionSummary{
			Sid:         sid,
			MachineId:   s.cfg.MachineID,
			Title:       "Cursor Session",
			Model:       "composer-2.5",
			Mode:        pb.AgentMode_AGENT_MODE_MANUAL_APPROVE,
			State:       pb.SessionState_SESSION_STATE_IDLE,
			Adapter:     s.cfg.DefaultAdapter,
			UpdatedAtMs: time.Now().UnixMilli(),
		},
		log:     sl,
		adapter: s.cfg.DefaultAdapter,
	}
	rec.coalescer = stream.NewCoalescer(stream.DefaultCoalesceWindow, stream.DefaultCoalesceBytes, func(env *pb.Envelope) {
		s.commitAndBroadcast(rec, env)
	})
	s.sessions[sid] = rec
	return rec, nil
}

func (s *Server) commitAndBroadcast(rec *sessionState, env *pb.Envelope) {
	committed, err := rec.log.Append(env)
	if err != nil {
		return
	}
	s.mu.Lock()
	s.updateSummaryLocked(rec.summary, committed)
	clients := make([]*peerClient, 0, len(s.clients))
	for _, c := range s.clients {
		clients = append(clients, c)
	}
	s.mu.Unlock()

	for _, c := range clients {
		if filtered := c.filter.Filter(committed); filtered != nil {
			c.queue.Push(filtered)
		}
	}
	if committed.Type == "permission.requested" || committed.Type == "message.done" || committed.Type == "error" {
		go s.autoEng.NotifyOutgoing(context.Background(), committed.Type, map[string]any{
			"sid": committed.Sid,
			"seq": committed.Seq,
		})
	}
}

func (s *Server) updateSummaryLocked(sum *pb.SessionSummary, env *pb.Envelope) {
	sum.LastSeq = env.Seq
	sum.UpdatedAtMs = env.TsOrigin
	switch p := env.Payload.(type) {
	case *pb.Envelope_SessionStarted:
		sum.WorkspaceId = p.SessionStarted.WorkspaceId
		sum.WorkspaceName = p.SessionStarted.WorkspaceName
		sum.Title = p.SessionStarted.Title
		sum.Model = p.SessionStarted.Model
		sum.Mode = p.SessionStarted.Mode
		sum.Adapter = p.SessionStarted.Adapter
	case *pb.Envelope_SessionStatus:
		sum.State = p.SessionStatus.State
		sum.PendingApprovals = p.SessionStatus.PendingApprovals
		if p.SessionStatus.Detail != "" {
			sum.LastLine = p.SessionStatus.Detail
		}
	case *pb.Envelope_MessageDelta:
		if t := strings.TrimSpace(p.MessageDelta.Text); t != "" {
			sum.LastLine = t
		}
	case *pb.Envelope_MessageDone:
		sum.LastLine = strings.TrimSpace(p.MessageDone.FullText)
	case *pb.Envelope_PermissionRequested:
		sum.State = pb.SessionState_SESSION_STATE_WAITING_APPROVAL
		sum.PendingApprovals++
	case *pb.Envelope_PermissionResolved:
		if sum.PendingApprovals > 0 {
			sum.PendingApprovals--
		}
	}
}

func (s *Server) registerClient(framing byte, deviceID string, cipher *pcrypto.SessionCipher, closeFn func()) *peerClient {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.nextClientID++
	id := fmt.Sprintf("pc_%d", s.nextClientID)
	c := &peerClient{
		id:       id,
		deviceID: deviceID,
		framing:  framing,
		cipher:   cipher,
		queue:    stream.NewBoundedQueue(stream.DefaultOutboundQueueCapacity),
		filter:   stream.NewSubscriptionFilter(),
		closeFn:  closeFn,
	}
	s.clients[id] = c
	return c
}

func (s *Server) unregisterClient(id string) {
	s.mu.Lock()
	c, ok := s.clients[id]
	delete(s.clients, id)
	s.mu.Unlock()
	if ok {
		c.queue.Close()
	}
}

func (s *Server) acceptTCP() {
	defer s.wg.Done()
	for {
		conn, err := s.tcpLn.Accept()
		if err != nil {
			return
		}
		s.wg.Add(1)
		go func(nc net.Conn) {
			defer s.wg.Done()
			s.serveTCPConn(nc)
		}(conn)
	}
}

func (s *Server) serveTCPConn(conn net.Conn) {
	defer conn.Close()
	client := s.registerClient(codec.FrameTagProtobuf, "", nil, func() { _ = conn.Close() })
	defer s.unregisterClient(client.id)

	go func() {
		for {
			ev, ok := client.queue.Pop()
			if !ok {
				return
			}
			s.mu.RLock()
			c := client.cipher
			tag := client.framing
			s.mu.RUnlock()
			if err := writeStreamPossiblyEncrypted(conn, ev, tag, c); err != nil {
				_ = conn.Close()
				return
			}
		}
	}()

	for {
		env, tag, err := readStreamPossiblyEncrypted(conn, func() *pcrypto.SessionCipher {
			s.mu.RLock()
			defer s.mu.RUnlock()
			return client.cipher
		})
		if err != nil {
			if !errors.Is(err, io.EOF) {
				_ = conn.Close()
			}
			return
		}
		if tag != codec.FrameTagEncrypted {
			s.mu.Lock()
			client.framing = tag
			s.mu.Unlock()
		}
		s.handleEnvelope(client, env)
	}
}

var wsUpgrader = websocket.Upgrader{
	CheckOrigin: func(*http.Request) bool { return true },
}

func (s *Server) serveEncryptedWSConn(conn *websocket.Conn, deviceID string, cipher *pcrypto.SessionCipher) {
	s.serveWSConn(conn, codec.FrameTagEncrypted, cipher, deviceID)
}

func (s *Server) serveWSConn(conn *websocket.Conn, initialTag byte, cipher *pcrypto.SessionCipher, deviceID string) {
	defer conn.Close()
	client := s.registerClient(initialTag, deviceID, cipher, func() { _ = conn.Close() })
	defer s.unregisterClient(client.id)

	go func() {
		for {
			ev, ok := client.queue.Pop()
			if !ok {
				return
			}
			s.mu.RLock()
			c := client.cipher
			tag := client.framing
			s.mu.RUnlock()
			frame, err := encodePossiblyEncrypted(ev, tag, c)
			if err != nil {
				continue
			}
			if err := conn.WriteMessage(websocket.BinaryMessage, frame); err != nil {
				_ = conn.Close()
				return
			}
		}
	}()

	for {
		msgType, data, err := conn.ReadMessage()
		if err != nil {
			return
		}
		var env *pb.Envelope
		var tag byte
		if msgType == websocket.TextMessage {
			env, err = codec.UnmarshalJSON(data)
			tag = codec.FrameTagJSON
		} else {
			s.mu.RLock()
			c := client.cipher
			s.mu.RUnlock()
			env, tag, err = decodePossiblyEncrypted(data, c)
		}
		if err != nil {
			continue
		}
		if tag != codec.FrameTagEncrypted {
			s.mu.Lock()
			client.framing = tag
			s.mu.Unlock()
		}
		s.handleEnvelope(client, env)
	}
}

func encodePossiblyEncrypted(env *pb.Envelope, tag byte, cipher *pcrypto.SessionCipher) ([]byte, error) {
	if cipher != nil {
		ef, err := cipher.SealEnvelope(env)
		if err != nil {
			return nil, err
		}
		b, err := proto.Marshal(ef)
		if err != nil {
			return nil, err
		}
		out := make([]byte, 1+len(b))
		out[0] = codec.FrameTagEncrypted
		copy(out[1:], b)
		return out, nil
	}
	if tag == codec.FrameTagEncrypted || tag == 0 {
		tag = codec.FrameTagProtobuf
	}
	return codec.EncodeEnvelopeFrame(env, tag)
}

func decodePossiblyEncrypted(frame []byte, cipher *pcrypto.SessionCipher) (*pb.Envelope, byte, error) {
	if len(frame) < 2 {
		return nil, 0, codec.ErrEmptyFrame
	}
	if frame[0] == codec.FrameTagEncrypted {
		if cipher == nil {
			return nil, frame[0], errors.New("received encrypted frame without active session cipher")
		}
		var ef pb.EncryptedFrame
		if err := proto.Unmarshal(frame[1:], &ef); err != nil {
			return nil, frame[0], err
		}
		env, err := cipher.OpenEnvelope(&ef)
		return env, frame[0], err
	}
	return codec.DecodeEnvelopeFrame(frame)
}

func writeStreamPossiblyEncrypted(w io.Writer, env *pb.Envelope, tag byte, cipher *pcrypto.SessionCipher) error {
	frame, err := encodePossiblyEncrypted(env, tag, cipher)
	if err != nil {
		return err
	}
	var hdr [4]byte
	binary.BigEndian.PutUint32(hdr[:], uint32(len(frame)))
	if _, err := w.Write(hdr[:]); err != nil {
		return err
	}
	_, err = w.Write(frame)
	return err
}

func readStreamPossiblyEncrypted(r io.Reader, getCipher func() *pcrypto.SessionCipher) (*pb.Envelope, byte, error) {
	var hdr [4]byte
	if _, err := io.ReadFull(r, hdr[:]); err != nil {
		return nil, 0, err
	}
	frameLen := binary.BigEndian.Uint32(hdr[:])
	if frameLen < 2 {
		return nil, 0, codec.ErrEmptyFrame
	}
	if frameLen > codec.MaxFramePayloadBytes {
		return nil, 0, codec.ErrFrameTooLarge
	}
	buf := make([]byte, frameLen)
	if _, err := io.ReadFull(r, buf); err != nil {
		return nil, 0, err
	}
	return decodePossiblyEncrypted(buf, getCipher())
}

func (s *Server) handleEnvelope(client *peerClient, env *pb.Envelope) {
	recvAt := time.Now().UnixMilli()

	switch env.Type {
	case "handshake.request":
		req := env.GetHandshakeRequest()
		var clientSend int64
		if req != nil {
			clientSend = req.TsClientSend
			if req.Framing == "json" {
				s.mu.Lock()
				client.framing = codec.FrameTagJSON
				s.mu.Unlock()
			}
			// If paired device supplied ephemeral X25519 key, upgrade channel to E2EE after sending HandshakeResponse.
			if len(req.ClientEphemeralPub) == 32 && req.ClientId != "" && client.cipher == nil {
				if keys, err := s.pairingMgr.AuthenticateDevice(req.ClientId, req.ClientEphemeralPub); err == nil {
					if c, err := pcrypto.NewSessionCipher(keys, true, 1); err == nil {
						client.queue.Push(s.buildHandshakeResponse(clientSend, recvAt))
						s.mu.Lock()
						client.deviceID = req.ClientId
						client.cipher = c
						s.mu.Unlock()
						return
					}
				}
			}
		}
		client.queue.Push(s.buildHandshakeResponse(clientSend, recvAt))
		return

	case "heartbeat":
		hb := env.GetHeartbeat()
		var clientSend int64
		if hb != nil {
			clientSend = hb.TsClientSend
		}
		s.mu.RLock()
		active := uint32(len(s.sessions))
		s.mu.RUnlock()
		client.queue.Push(&pb.Envelope{
			V: codec.ProtocolVersion, Type: "heartbeat", TsOrigin: time.Now().UnixMilli(),
			Payload: &pb.Envelope_Heartbeat{Heartbeat: &pb.Heartbeat{
				TsClientSend: clientSend, TsServerRecv: recvAt, TsServerSend: time.Now().UnixMilli(),
				Online: true, ActiveSessions: active,
			}},
		})
		return

	case "session.list.request":
		s.mu.RLock()
		list := make([]*pb.SessionSummary, 0, len(s.sessions))
		for _, rec := range s.sessions {
			list = append(list, proto.Clone(rec.summary).(*pb.SessionSummary))
		}
		s.mu.RUnlock()
		client.queue.Push(&pb.Envelope{
			V: codec.ProtocolVersion, Type: "session.list.response", TsOrigin: time.Now().UnixMilli(),
			Payload: &pb.Envelope_SessionListResponse{SessionListResponse: &pb.SessionListResponse{Sessions: list}},
		})
		return

	case "subscription.set":
		if sub := env.GetSubscriptionSet(); sub != nil {
			client.filter.SetLevel(sub.Sid, sub.Level)
		}
		s.sendAck(client, env, true, "", "", env.Sid, "", recvAt)
		return

	case "resume":
		req := env.GetResume()
		if req == nil {
			s.sendAck(client, env, false, "INVALID_RESUME", "missing resume payload", env.Sid, "", recvAt)
			return
		}
		if req.Level != pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_UNSPECIFIED {
			client.filter.SetLevel(req.Sid, req.Level)
		}
		s.mu.RLock()
		rec := s.sessions[req.Sid]
		s.mu.RUnlock()
		if rec == nil {
			s.sendAck(client, env, false, "SESSION_NOT_FOUND", "unknown session "+req.Sid, req.Sid, "", recvAt)
			return
		}
		missed, err := rec.log.ReplayAfter(req.LastSeq)
		if err != nil {
			s.sendAck(client, env, false, "REPLAY_ERROR", err.Error(), req.Sid, "", recvAt)
			return
		}
		s.sendAck(client, env, true, "", "", req.Sid, fmt.Sprintf(`{"replayed":%d}`, len(missed)), recvAt)
		for _, ev := range missed {
			if filtered := client.filter.Filter(ev); filtered != nil {
				client.queue.Push(filtered)
			}
		}
		return
	}

	// Idempotency deduplication.
	if env.IdempotencyKey != "" {
		s.mu.RLock()
		cached, ok := s.ackCache[env.IdempotencyKey]
		s.mu.RUnlock()
		if ok {
			client.queue.Push(&pb.Envelope{
				V: codec.ProtocolVersion, Sid: cached.ResultingSid, Type: "command.ack",
				TsOrigin: time.Now().UnixMilli(), IdempotencyKey: cached.IdempotencyKey,
				Payload: &pb.Envelope_CommandAck{CommandAck: proto.Clone(cached).(*pb.CommandAck)},
			})
			return
		}
	}

	_ = s.audit.Record(policy.AuditEntry{
		Kind:      "command",
		SessionID: env.Sid,
		DeviceID:  client.deviceID,
		Summary:   env.Type,
	})

	switch env.Type {
	case "session.start":
		cmd := env.GetSessionStart()
		if cmd == nil {
			s.sendAck(client, env, false, "INVALID_PAYLOAD", "missing session.start", "", "", recvAt)
			return
		}
		// Select adapter: default cursor-cli, or cloud if requested.
		ad := s.adapters[s.cfg.DefaultAdapter]
		if ad == nil {
			ad = s.cliAdapter
		}
		sid, err := ad.StartSession(context.Background(), adapter.StartSessionRequest{
			WorkspaceID:        cmd.WorkspaceId,
			Prompt:             cmd.Prompt,
			Model:              cmd.Model,
			Mode:               cmd.Mode,
			ReasoningEffort:    cmd.ReasoningEffort,
			CreateWorktree:     cmd.CreateWorktree,
			Branch:             cmd.Branch,
			Attachments:        cmd.Attachments,
			CustomInstructions: cmd.CustomInstructions,
		})
		if err != nil {
			s.sendAck(client, env, false, "SESSION_START_FAILED", err.Error(), "", "", recvAt)
			return
		}
		s.sendAck(client, env, true, "", "", sid, "", recvAt)

	case "prompt.send":
		cmd := env.GetPromptSend()
		if cmd == nil {
			s.sendAck(client, env, false, "INVALID_PAYLOAD", "missing prompt.send", env.Sid, "", recvAt)
			return
		}
		if s.policyEng.Rules().BlockSecrets && policy.ContainsSecret(cmd.Text) {
			s.sendAck(client, env, false, "SECRET_BLOCKED", policy.ErrSecretBlocked.Error(), env.Sid, "", recvAt)
			return
		}
		if cmd.Model != "" {
			_ = s.cliAdapter.SetModel(context.Background(), env.Sid, cmd.Model)
		}
		if cmd.Mode != pb.AgentMode_AGENT_MODE_UNSPECIFIED {
			_ = s.cliAdapter.SetMode(context.Background(), env.Sid, cmd.Mode)
		}
		s.sendAck(client, env, true, "", "", env.Sid, "", recvAt)
		go func() {
			_ = s.cliAdapter.SendPrompt(context.Background(), env.Sid, cmd.Text, cmd.Attachments)
		}()

	case "prompt.interrupt", "session.stop":
		_ = s.cliAdapter.Interrupt(context.Background(), env.Sid)
		s.sendAck(client, env, true, "", "", env.Sid, "", recvAt)

	case "permission.respond":
		cmd := env.GetPermissionRespond()
		if cmd == nil {
			s.sendAck(client, env, false, "INVALID_PAYLOAD", "missing permission.respond", env.Sid, "", recvAt)
			return
		}
		if err := s.cliAdapter.RespondPermission(context.Background(), env.Sid, cmd.RequestId, cmd.Decision, cmd.Scope, cmd.Reason); err != nil {
			s.sendAck(client, env, false, "POLICY_REJECTED", err.Error(), env.Sid, "", recvAt)
			return
		}
		s.sendAck(client, env, true, "", "", env.Sid, "", recvAt)

	case "mode.set":
		if cmd := env.GetModeSet(); cmd != nil {
			_ = s.cliAdapter.SetMode(context.Background(), env.Sid, cmd.Mode)
		}
		s.sendAck(client, env, true, "", "", env.Sid, "", recvAt)

	case "model.set":
		if cmd := env.GetModelSet(); cmd != nil {
			_ = s.cliAdapter.SetModel(context.Background(), env.Sid, cmd.Model)
		}
		s.sendAck(client, env, true, "", "", env.Sid, "", recvAt)

	case "terminal.input":
		cmd := env.GetTerminalInput()
		if cmd == nil {
			s.sendAck(client, env, false, "INVALID_PAYLOAD", "missing terminal.input", env.Sid, "", recvAt)
			return
		}
		if err := s.wsMgr.SendTerminalInput(cmd.TerminalId, cmd.Data); err != nil {
			s.sendAck(client, env, false, "TERMINAL_ERROR", err.Error(), env.Sid, "", recvAt)
			return
		}
		s.sendAck(client, env, true, "", "", env.Sid, "", recvAt)

	case "file.read":
		cmd := env.GetFileRead()
		if cmd == nil {
			s.sendAck(client, env, false, "INVALID_PAYLOAD", "missing file.read", env.Sid, "", recvAt)
			return
		}
		res, err := s.wsMgr.ReadFile(cmd.WorkspaceId, cmd.Path, cmd.StartLine, cmd.EndLine)
		if err != nil {
			code := "FILE_READ_ERROR"
			if errors.Is(err, policy.ErrPathTraversal) {
				code = "PATH_TRAVERSAL_DENIED"
			}
			s.sendAck(client, env, false, code, err.Error(), env.Sid, "", recvAt)
			return
		}
		b, _ := json.Marshal(res)
		s.sendAck(client, env, true, "", "", env.Sid, string(b), recvAt)

	case "git.status":
		cmd := env.GetGitStatus()
		if cmd == nil {
			s.sendAck(client, env, false, "INVALID_PAYLOAD", "missing git.status", env.Sid, "", recvAt)
			return
		}
		res, err := s.wsMgr.GitStatus(context.Background(), cmd.WorkspaceId)
		if err != nil {
			s.sendAck(client, env, false, "GIT_ERROR", err.Error(), env.Sid, "", recvAt)
			return
		}
		b, _ := json.Marshal(res)
		s.sendAck(client, env, true, "", "", env.Sid, string(b), recvAt)

	case "git.commit":
		cmd := env.GetGitCommit()
		if cmd == nil {
			s.sendAck(client, env, false, "INVALID_PAYLOAD", "missing git.commit", env.Sid, "", recvAt)
			return
		}
		out, err := s.wsMgr.GitCommit(context.Background(), cmd.WorkspaceId, cmd.Message, cmd.Paths, cmd.StageAll)
		if err != nil {
			s.sendAck(client, env, false, "GIT_COMMIT_ERROR", err.Error(), env.Sid, "", recvAt)
			return
		}
		b, _ := json.Marshal(map[string]string{"output": out})
		s.sendAck(client, env, true, "", "", env.Sid, string(b), recvAt)

	case "custom_model.upsert":
		cmd := env.GetCustomModelUpsert()
		if cmd == nil || cmd.Model == nil {
			s.sendAck(client, env, false, "INVALID_PAYLOAD", "missing custom model", env.Sid, "", recvAt)
			return
		}
		updated, err := s.modelReg.UpsertCustom(cmd.Model, cmd.ApiKeyEnv)
		if err != nil {
			s.sendAck(client, env, false, "MODEL_UPSERT_ERROR", err.Error(), env.Sid, "", recvAt)
			return
		}
		s.sendAck(client, env, true, "", "", env.Sid, fmt.Sprintf(`{"count":%d}`, len(updated)), recvAt)
		s.broadcastModelsSync(updated)

	case "custom_model.delete":
		cmd := env.GetCustomModelDelete()
		if cmd == nil {
			s.sendAck(client, env, false, "INVALID_PAYLOAD", "missing model_id", env.Sid, "", recvAt)
			return
		}
		updated, _ := s.modelReg.DeleteCustom(cmd.ModelId)
		s.sendAck(client, env, true, "", "", env.Sid, fmt.Sprintf(`{"count":%d}`, len(updated)), recvAt)
		s.broadcastModelsSync(updated)

	case "models.refresh":
		probe := true
		if cmd := env.GetModelsRefresh(); cmd != nil {
			probe = cmd.ProbeLocalEndpoints
		}
		updated := s.modelReg.Refresh(context.Background(), probe, s.cfg.CustomEndpoints)
		s.sendAck(client, env, true, "", "", env.Sid, fmt.Sprintf(`{"count":%d}`, len(updated)), recvAt)
		s.broadcastModelsSync(updated)

	default:
		if env.IdempotencyKey != "" {
			s.sendAck(client, env, false, "UNKNOWN_COMMAND", "unrecognized command "+env.Type, env.Sid, "", recvAt)
		}
	}
}

func (s *Server) broadcastModelsSync(list []*pb.ModelInfo) {
	ev := &pb.Envelope{
		V:        codec.ProtocolVersion,
		Type:     "models.sync",
		TsOrigin: time.Now().UnixMilli(),
		Payload:  &pb.Envelope_ModelsSync{ModelsSync: &pb.ModelsSyncEvent{Models: list}},
	}
	s.mu.RLock()
	clients := make([]*peerClient, 0, len(s.clients))
	for _, c := range s.clients {
		clients = append(clients, c)
	}
	s.mu.RUnlock()
	for _, c := range clients {
		c.queue.Push(ev)
	}
}

func (s *Server) buildHandshakeResponse(clientSend, recvAt int64) *pb.Envelope {
	return &pb.Envelope{
		V: codec.ProtocolVersion, Type: "handshake.response", TsOrigin: time.Now().UnixMilli(),
		Payload: &pb.Envelope_HandshakeResponse{HandshakeResponse: &pb.HandshakeResponse{
			NegotiatedV:        codec.ProtocolVersion,
			MachineId:          s.cfg.MachineID,
			MachineName:        s.cfg.MachineName,
			BridgeVersion:      BridgeVersion,
			TsClientSend:       clientSend,
			TsServerRecv:       recvAt,
			TsServerSend:       time.Now().UnixMilli(),
			BridgeEphemeralPub: s.pairingMgr.BridgeKeys().Public,
			Capabilities:       []string{"e2ee", "protobuf", "json_debug", "custom_models", "coalesce_8ms", "resume", "hooks_approval", "worktrees", "cloud_agents"},
			Workspaces:         s.wsMgr.ListWorkspaces(),
			Models:             s.modelReg.List(),
		}},
	}
}

func (s *Server) sendAck(client *peerClient, cmd *pb.Envelope, accepted bool, errCode, errMsg, resultingSID, respJSON string, recvAt int64) {
	ack := &pb.CommandAck{
		IdempotencyKey: cmd.IdempotencyKey,
		CommandType:    cmd.Type,
		Accepted:       accepted,
		ErrorCode:      errCode,
		ErrorMessage:   errMsg,
		ResultingSid:   resultingSID,
		TsBridgeRecv:   recvAt,
		ResponseJson:   respJSON,
	}
	if cmd.IdempotencyKey != "" && cmd.Type != "resume" && cmd.Type != "subscription.set" {
		s.mu.Lock()
		s.ackCache[cmd.IdempotencyKey] = proto.Clone(ack).(*pb.CommandAck)
		s.mu.Unlock()
	}
	client.queue.Push(&pb.Envelope{
		V: codec.ProtocolVersion, Sid: resultingSID, Type: "command.ack",
		TsOrigin: time.Now().UnixMilli(), IdempotencyKey: cmd.IdempotencyKey,
		Payload: &pb.Envelope_CommandAck{CommandAck: ack},
	})
}

func (s *Server) httpHandler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, map[string]any{"status": "ok", "version": BridgeVersion, "machine_id": s.cfg.MachineID})
	})
	mux.HandleFunc("/ws", func(w http.ResponseWriter, r *http.Request) {
		conn, err := wsUpgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		tag := codec.FrameTagProtobuf
		if r.URL.Query().Get("framing") == "json" {
			tag = codec.FrameTagJSON
		}
		s.serveWSConn(conn, tag, nil, "")
	})
	mux.HandleFunc("/pairing", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, s.pairingMgr.Offer(s.TCPAddr(), s.cfg.RelayURL))
	})
	mux.HandleFunc("/pair/complete", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		var body struct {
			DeviceID     string `json:"device_id"`
			DeviceName   string `json:"device_name"`
			PublicKeyB64 string `json:"public_key_b64"`
			Code         string `json:"code"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		pub, err := base64.StdEncoding.DecodeString(body.PublicKeyB64)
		if err != nil {
			http.Error(w, "invalid base64 public key", http.StatusBadRequest)
			return
		}
		dev, _, err := s.pairingMgr.CompletePairing(body.DeviceID, body.DeviceName, pub, body.Code)
		if err != nil {
			http.Error(w, err.Error(), http.StatusUnauthorized)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"device":         dev,
			"sas_code":       dev.SASCode,
			"bridge_pub_b64": base64.StdEncoding.EncodeToString(s.pairingMgr.BridgeKeys().Public),
			"machine_id":     s.cfg.MachineID,
			"machine_name":   s.cfg.MachineName,
		})
	})
	mux.HandleFunc("/devices", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, s.pairingMgr.ListDevices())
	})
	mux.HandleFunc("/devices/revoke", func(w http.ResponseWriter, r *http.Request) {
		var body struct{ DeviceID string `json:"device_id"` }
		_ = json.NewDecoder(r.Body).Decode(&body)
		ok := s.pairingMgr.RevokeDevice(body.DeviceID)
		writeJSON(w, http.StatusOK, map[string]any{"revoked": ok})
	})
	mux.HandleFunc("/kill-switch", func(w http.ResponseWriter, _ *http.Request) {
		count := s.pairingMgr.KillSwitch()
		s.mu.RLock()
		for _, c := range s.clients {
			if c.closeFn != nil {
				c.closeFn()
			}
		}
		s.mu.RUnlock()
		writeJSON(w, http.StatusOK, map[string]any{"revoked_devices": count})
	})
	mux.HandleFunc("/models", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, s.modelReg.List())
	})
	mux.HandleFunc("/models/refresh", func(w http.ResponseWriter, r *http.Request) {
		list := s.modelReg.Refresh(r.Context(), true, s.cfg.CustomEndpoints)
		s.broadcastModelsSync(list)
		writeJSON(w, http.StatusOK, list)
	})
	mux.HandleFunc("/doctor", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, automation.RunDoctor(r.Context(), s.cfg.DataDir, s.cfg.RelayURL))
	})
	mux.HandleFunc("/audit", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, s.audit.Recent(200))
	})
	// Cursor hooks.json IPC endpoint: blocks until the mobile user approves or denies a tool call.
	mux.HandleFunc("/hook/permission", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			SessionID     string `json:"session_id"`
			WorkspacePath string `json:"workspace_path"`
			ToolName      string `json:"tool_name"`
			Title         string `json:"title"`
			Command       string `json:"command"`
			DiffPreview   string `json:"diff_preview"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		dec, _, reason, err := s.cliAdapter.RequestPermission(r.Context(), req.SessionID, req.WorkspacePath, req.ToolName, req.Title, req.Command, req.DiffPreview)
		if err != nil {
			writeJSON(w, http.StatusOK, map[string]string{"permission": "deny", "userMessage": err.Error()})
			return
		}
		perm := "deny"
		if dec == pb.PermissionDecision_PERMISSION_DECISION_APPROVE {
			perm = "allow"
		}
		writeJSON(w, http.StatusOK, map[string]string{"permission": perm, "userMessage": reason})
	})
	// Optional Cursor IDE companion extension feed (open files + live diagnostics).
	mux.HandleFunc("/extension/ipc", func(w http.ResponseWriter, r *http.Request) {
		var payload struct {
			OpenFiles   []string         `json:"open_files"`
			Diagnostics []map[string]any `json:"diagnostics"`
		}
		if err := json.NewDecoder(r.Body).Decode(&payload); err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		s.mu.Lock()
		s.openFiles = payload.OpenFiles
		s.extensionDiags = payload.Diagnostics
		s.mu.Unlock()
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	})
	// Incoming signed webhook trigger (F148).
	mux.HandleFunc("/webhooks/incoming", func(w http.ResponseWriter, r *http.Request) {
		body, err := io.ReadAll(io.LimitReader(r.Body, 1<<20))
		if err != nil {
			http.Error(w, "read error", http.StatusBadRequest)
			return
		}
		secret := s.autoEng.WebhookSettings().IncomingSecret
		if !automation.VerifyWebhookSignature(secret, body, r.Header.Get("X-PocketIDE-Signature")) {
			http.Error(w, "invalid signature", http.StatusUnauthorized)
			return
		}
		var hook struct {
			WorkspaceID string `json:"workspace_id"`
			Prompt      string `json:"prompt"`
			Model       string `json:"model"`
		}
		_ = json.Unmarshal(body, &hook)
		sid, err := s.cliAdapter.StartSession(r.Context(), adapter.StartSessionRequest{
			WorkspaceID: hook.WorkspaceID,
			Prompt:      hook.Prompt,
			Model:       hook.Model,
			Mode:        pb.AgentMode_AGENT_MODE_MANUAL_APPROVE,
		})
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		writeJSON(w, http.StatusAccepted, map[string]string{"sid": sid})
	})
	return mux
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}
