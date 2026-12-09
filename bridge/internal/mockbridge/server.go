package mockbridge

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/gorilla/websocket"
	"github.com/pocketide/pocketide/bridge/internal/stream"
	"github.com/pocketide/pocketide/protocol/codec"
	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
	"google.golang.org/protobuf/proto"
)

type Config struct {
	MachineID       string
	MachineName     string
	TCPAddr         string
	WSAddr          string
	LogDir          string
	ReplayInterval  time.Duration
	CoalesceWindow  time.Duration
	CoalesceBytes   int
	OutboundCap     int
	DefaultFraming  byte // codec.FrameTagProtobuf or codec.FrameTagJSON
}

type sessionRecord struct {
	summary   *pb.SessionSummary
	log       *stream.SessionLog
	coalescer *stream.Coalescer
}

type clientConn struct {
	id      string
	framing byte
	queue   *stream.BoundedQueue
	filter  *stream.SubscriptionFilter
	closeFn func()
}

// Server is the Phase 0 mock bridge that replays recorded protocol streams
// over both length-prefixed TCP and WebSocket with coalescing, subscription levels,
// idempotent command acks, and gapless seq-based resume.
type Server struct {
	cfg Config

	mu           sync.RWMutex
	sessions     map[string]*sessionRecord
	clients      map[string]*clientConn
	ackCache     map[string]*pb.CommandAck
	recorded     []*pb.Envelope
	nextClientID uint64

	tcpLn  net.Listener
	wsLn   net.Listener
	httpSv *http.Server
	stopCh chan struct{}
	wg     sync.WaitGroup
}

func NewServer(cfg Config) *Server {
	if cfg.MachineID == "" {
		cfg.MachineID = "mock-bridge-01"
	}
	if cfg.MachineName == "" {
		cfg.MachineName = "Workstation (Mock Bridge)"
	}
	if cfg.CoalesceWindow == 0 {
		cfg.CoalesceWindow = stream.DefaultCoalesceWindow
	}
	if cfg.CoalesceBytes == 0 {
		cfg.CoalesceBytes = stream.DefaultCoalesceBytes
	}
	if cfg.OutboundCap == 0 {
		cfg.OutboundCap = stream.DefaultOutboundQueueCapacity
	}
	if cfg.DefaultFraming == 0 {
		cfg.DefaultFraming = codec.FrameTagProtobuf
	}
	return &Server{
		cfg:      cfg,
		sessions: map[string]*sessionRecord{},
		clients:  map[string]*clientConn{},
		ackCache: map[string]*pb.CommandAck{},
		stopCh:   make(chan struct{}),
	}
}

// LoadRecordedStream loads an NDJSON file of PocketIDE envelopes for replay.
func (s *Server) LoadRecordedStream(path string) (int, error) {
	f, err := os.Open(path)
	if err != nil {
		return 0, fmt.Errorf("open recorded stream: %w", err)
	}
	defer f.Close()

	var loaded []*pb.Envelope
	scanner := bufio.NewScanner(f)
	scanner.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		env, err := codec.UnmarshalJSON([]byte(line))
		if err != nil {
			return 0, fmt.Errorf("parse recorded event: %w", err)
		}
		loaded = append(loaded, env)
	}
	if err := scanner.Err(); err != nil {
		return 0, err
	}

	s.mu.Lock()
	s.recorded = loaded
	s.mu.Unlock()
	return len(loaded), nil
}

func (s *Server) Start() error {
	if s.cfg.TCPAddr != "" {
		ln, err := net.Listen("tcp", s.cfg.TCPAddr)
		if err != nil {
			return fmt.Errorf("listen tcp %s: %w", s.cfg.TCPAddr, err)
		}
		s.tcpLn = ln
		s.wg.Add(1)
		go s.acceptTCP()
	}

	if s.cfg.WSAddr != "" {
		ln, err := net.Listen("tcp", s.cfg.WSAddr)
		if err != nil {
			return fmt.Errorf("listen ws %s: %w", s.cfg.WSAddr, err)
		}
		s.wsLn = ln
		mux := http.NewServeMux()
		mux.HandleFunc("/ws", s.handleWebSocket)
		mux.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) {
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte("ok\n"))
		})
		s.httpSv = &http.Server{
			Handler:           mux,
			ReadHeaderTimeout: 5 * time.Second,
		}
		s.wg.Add(1)
		go func() {
			defer s.wg.Done()
			_ = s.httpSv.Serve(ln)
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

func (s *Server) WSAddr() string {
	if s.wsLn == nil {
		return ""
	}
	return s.wsLn.Addr().String()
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
	if s.httpSv != nil {
		_ = s.httpSv.Shutdown(ctx)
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

// ReplayLoadedStream replays the loaded NDJSON recording into a session.
// If bypassCoalescer is false, events pass through the 8 ms / 1 KB coalescer.
func (s *Server) ReplayLoadedStream(ctx context.Context, sidOverride string, interval time.Duration, bypassCoalescer bool) (string, error) {
	s.mu.RLock()
	recorded := make([]*pb.Envelope, len(s.recorded))
	copy(recorded, s.recorded)
	s.mu.RUnlock()

	if len(recorded) == 0 {
		return "", errors.New("no recorded stream loaded")
	}

	sid := sidOverride
	if sid == "" {
		sid = recorded[0].Sid
	}
	if sid == "" {
		sid = fmt.Sprintf("s_%d", time.Now().UnixMilli())
	}

	rec, err := s.ensureSession(sid)
	if err != nil {
		return "", err
	}

	for i, src := range recorded {
		select {
		case <-ctx.Done():
			return sid, ctx.Err()
		case <-s.stopCh:
			return sid, nil
		default:
		}

		ev := proto.Clone(src).(*pb.Envelope)
		ev.Sid = sid
		ev.TsOrigin = time.Now().UnixMilli()
		if bypassCoalescer {
			s.commitAndBroadcast(rec, ev)
		} else {
			rec.coalescer.Push(ev)
		}

		if interval > 0 && i < len(recorded)-1 {
			timer := time.NewTimer(interval)
			select {
			case <-ctx.Done():
				timer.Stop()
				return sid, ctx.Err()
			case <-s.stopCh:
				timer.Stop()
				return sid, nil
			case <-timer.C:
			}
		}
	}
	rec.coalescer.Flush()
	return sid, nil
}

// PublishEvent pushes a single event into a session through its coalescer (or directly when flushNow is true).
func (s *Server) PublishEvent(sid string, env *pb.Envelope, flushNow bool) error {
	rec, err := s.ensureSession(sid)
	if err != nil {
		return err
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
	return nil
}

func (s *Server) SessionLastSeq(sid string) uint64 {
	s.mu.RLock()
	rec := s.sessions[sid]
	s.mu.RUnlock()
	if rec == nil {
		return 0
	}
	return rec.log.LastSeq()
}

func (s *Server) ensureSession(sid string) (*sessionRecord, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if rec, ok := s.sessions[sid]; ok {
		return rec, nil
	}
	logDir := ""
	if s.cfg.LogDir != "" {
		logDir = filepath.Join(s.cfg.LogDir, "logs")
	}
	sl, err := stream.NewSessionLog(sid, logDir, stream.DefaultRingCapacity)
	if err != nil {
		return nil, err
	}
	rec := &sessionRecord{
		summary: &pb.SessionSummary{
			Sid:           sid,
			MachineId:     s.cfg.MachineID,
			WorkspaceId:   "ws_demo",
			WorkspaceName: "pocketide-demo",
			Title:         "Recorded Session",
			Model:         "composer-2.5",
			Mode:          pb.AgentMode_AGENT_MODE_MANUAL_APPROVE,
			State:         pb.SessionState_SESSION_STATE_IDLE,
			Adapter:       "mock-replay",
			UpdatedAtMs:   time.Now().UnixMilli(),
		},
		log: sl,
	}
	rec.coalescer = stream.NewCoalescer(s.cfg.CoalesceWindow, s.cfg.CoalesceBytes, func(env *pb.Envelope) {
		s.commitAndBroadcast(rec, env)
	})
	s.sessions[sid] = rec
	return rec, nil
}

func (s *Server) commitAndBroadcast(rec *sessionRecord, env *pb.Envelope) {
	committed, err := rec.log.Append(env)
	if err != nil {
		return
	}

	s.mu.Lock()
	s.updateSummaryLocked(rec.summary, committed)
	clients := make([]*clientConn, 0, len(s.clients))
	for _, c := range s.clients {
		clients = append(clients, c)
	}
	s.mu.Unlock()

	for _, c := range clients {
		if filtered := c.filter.Filter(committed); filtered != nil {
			c.queue.Push(filtered)
		}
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
		if line := strings.TrimSpace(p.MessageDelta.Text); line != "" {
			sum.LastLine = line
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

func (s *Server) registerClient(framing byte, closeFn func()) *clientConn {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.nextClientID++
	id := fmt.Sprintf("c_%d", s.nextClientID)
	c := &clientConn{
		id:      id,
		framing: framing,
		queue:   stream.NewBoundedQueue(s.cfg.OutboundCap),
		filter:  stream.NewSubscriptionFilter(),
		closeFn: closeFn,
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
	client := s.registerClient(s.cfg.DefaultFraming, func() { _ = conn.Close() })
	defer s.unregisterClient(client.id)

	// Writer loop
	go func() {
		for {
			ev, ok := client.queue.Pop()
			if !ok {
				return
			}
			s.mu.RLock()
			tag := client.framing
			s.mu.RUnlock()
			if err := codec.WriteStreamFrame(conn, ev, tag); err != nil {
				_ = conn.Close()
				return
			}
		}
	}()

	for {
		env, tag, err := codec.ReadStreamFrame(conn)
		if err != nil {
			if !errors.Is(err, io.EOF) {
				_ = conn.Close()
			}
			return
		}
		s.mu.Lock()
		client.framing = tag
		s.mu.Unlock()
		s.handleIncoming(client, env)
	}
}

var wsUpgrader = websocket.Upgrader{
	CheckOrigin: func(_ *http.Request) bool { return true },
}

func (s *Server) handleWebSocket(w http.ResponseWriter, r *http.Request) {
	conn, err := wsUpgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	defer conn.Close()

	defaultTag := s.cfg.DefaultFraming
	if r.URL.Query().Get("framing") == "json" {
		defaultTag = codec.FrameTagJSON
	}

	client := s.registerClient(defaultTag, func() { _ = conn.Close() })
	defer s.unregisterClient(client.id)

	go func() {
		for {
			ev, ok := client.queue.Pop()
			if !ok {
				return
			}
			s.mu.RLock()
			tag := client.framing
			s.mu.RUnlock()
			framed, err := codec.EncodeEnvelopeFrame(ev, tag)
			if err != nil {
				continue
			}
			if err := conn.WriteMessage(websocket.BinaryMessage, framed); err != nil {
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
			env, tag, err = codec.DecodeEnvelopeFrame(data)
		}
		if err != nil {
			continue
		}
		s.mu.Lock()
		client.framing = tag
		s.mu.Unlock()
		s.handleIncoming(client, env)
	}
}

func (s *Server) handleIncoming(client *clientConn, env *pb.Envelope) {
	receivedAt := time.Now().UnixMilli()

	switch env.Type {
	case "handshake.request":
		req := env.GetHandshakeRequest()
		if req != nil && req.Framing == "json" {
			s.mu.Lock()
			client.framing = codec.FrameTagJSON
			s.mu.Unlock()
		} else if req != nil && req.Framing == "protobuf" {
			s.mu.Lock()
			client.framing = codec.FrameTagProtobuf
			s.mu.Unlock()
		}
		clientSend := int64(0)
		if req != nil {
			clientSend = req.TsClientSend
		}
		resp := &pb.Envelope{
			V:        codec.ProtocolVersion,
			Type:     "handshake.response",
			TsOrigin: time.Now().UnixMilli(),
			Payload: &pb.Envelope_HandshakeResponse{
				HandshakeResponse: &pb.HandshakeResponse{
					NegotiatedV:   codec.ProtocolVersion,
					MachineId:     s.cfg.MachineID,
					MachineName:   s.cfg.MachineName,
					BridgeVersion: "0.1.0-mock",
					TsClientSend:  clientSend,
					TsServerRecv:  receivedAt,
					TsServerSend:  time.Now().UnixMilli(),
					Capabilities:  []string{"replay", "coalesce_8ms", "resume", "protobuf", "json_debug"},
					Workspaces: []*pb.WorkspaceInfo{{
						Id:        "ws_api",
						Name:      "pocketide-api",
						Path:      "/Users/dev/src/pocketide-api",
						GitBranch: "feat/parser-recovery",
						IsDirty:   true,
					}},
					Models: []*pb.ModelInfo{
						{Id: "composer-2.5", DisplayName: "Composer 2.5", SpeedLabel: "Fast", ContextWindow: 200000, CostLabel: "$$", SupportsReasoningEffort: true},
						{Id: "sonnet-4", DisplayName: "Claude Sonnet 4", SpeedLabel: "Balanced", ContextWindow: 200000, CostLabel: "$$", SupportsReasoningEffort: true},
					},
				},
			},
		}
		client.queue.Push(resp)
		return

	case "heartbeat":
		hb := env.GetHeartbeat()
		clientSend := int64(0)
		if hb != nil {
			clientSend = hb.TsClientSend
		}
		s.mu.RLock()
		active := uint32(len(s.sessions))
		s.mu.RUnlock()
		client.queue.Push(&pb.Envelope{
			V:        codec.ProtocolVersion,
			Type:     "heartbeat",
			TsOrigin: time.Now().UnixMilli(),
			Payload: &pb.Envelope_Heartbeat{
				Heartbeat: &pb.Heartbeat{
					TsClientSend:   clientSend,
					TsServerRecv:   receivedAt,
					TsServerSend:   time.Now().UnixMilli(),
					Online:         true,
					ActiveSessions: active,
				},
			},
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
			V:        codec.ProtocolVersion,
			Type:     "session.list.response",
			TsOrigin: time.Now().UnixMilli(),
			Payload: &pb.Envelope_SessionListResponse{
				SessionListResponse: &pb.SessionListResponse{Sessions: list},
			},
		})
		return

	case "subscription.set":
		if sub := env.GetSubscriptionSet(); sub != nil {
			client.filter.SetLevel(sub.Sid, sub.Level)
		}
		s.sendAck(client, env, true, "", "", env.Sid, "", receivedAt)
		return

	case "resume":
		req := env.GetResume()
		if req == nil {
			s.sendAck(client, env, false, "INVALID_RESUME", "missing resume payload", env.Sid, "", receivedAt)
			return
		}
		if req.Level != pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_UNSPECIFIED {
			client.filter.SetLevel(req.Sid, req.Level)
		}
		s.mu.RLock()
		rec := s.sessions[req.Sid]
		s.mu.RUnlock()
		if rec == nil {
			s.sendAck(client, env, false, "SESSION_NOT_FOUND", "unknown session "+req.Sid, req.Sid, "", receivedAt)
			return
		}
		missed, err := rec.log.ReplayAfter(req.LastSeq)
		if err != nil {
			s.sendAck(client, env, false, "REPLAY_ERROR", err.Error(), req.Sid, "", receivedAt)
			return
		}
		s.sendAck(client, env, true, "", "", req.Sid, fmt.Sprintf(`{"replayed":%d}`, len(missed)), receivedAt)
		for _, ev := range missed {
			if filtered := client.filter.Filter(ev); filtered != nil {
				client.queue.Push(filtered)
			}
		}
		return
	}

	// Idempotent command handling for all mutating commands.
	if env.IdempotencyKey != "" {
		s.mu.RLock()
		cached, ok := s.ackCache[env.IdempotencyKey]
		s.mu.RUnlock()
		if ok {
			client.queue.Push(&pb.Envelope{
				V:              codec.ProtocolVersion,
				Sid:            cached.ResultingSid,
				Type:           "command.ack",
				TsOrigin:       time.Now().UnixMilli(),
				IdempotencyKey: cached.IdempotencyKey,
				Payload:        &pb.Envelope_CommandAck{CommandAck: proto.Clone(cached).(*pb.CommandAck)},
			})
			return
		}
	}

	switch env.Type {
	case "session.start":
		sid := fmt.Sprintf("s_%d", time.Now().UnixNano()%1_000_000)
		_, err := s.ensureSession(sid)
		if err != nil {
			s.sendAck(client, env, false, "SESSION_CREATE_FAILED", err.Error(), "", "", receivedAt)
			return
		}
		s.sendAck(client, env, true, "", "", sid, "", receivedAt)
		// Automatically replay the loaded recording into the newly started session if available.
		s.mu.RLock()
		hasRecording := len(s.recorded) > 0
		s.mu.RUnlock()
		if hasRecording {
			go func() {
				_, _ = s.ReplayLoadedStream(context.Background(), sid, s.cfg.ReplayInterval, false)
			}()
		}

	case "permission.respond":
		resp := env.GetPermissionRespond()
		s.sendAck(client, env, true, "", "", env.Sid, "", receivedAt)
		if resp != nil && env.Sid != "" {
			_ = s.PublishEvent(env.Sid, &pb.Envelope{
				V:        codec.ProtocolVersion,
				Sid:      env.Sid,
				Type:     "permission.resolved",
				TsOrigin: time.Now().UnixMilli(),
				Payload: &pb.Envelope_PermissionResolved{
					PermissionResolved: &pb.PermissionResolved{
						RequestId:  resp.RequestId,
						Decision:   resp.Decision,
						Scope:      resp.Scope,
						ResolvedBy: "phone",
						Reason:     resp.Reason,
					},
				},
			}, true)
		}

	case "session.stop", "prompt.interrupt":
		s.sendAck(client, env, true, "", "", env.Sid, "", receivedAt)
		if env.Sid != "" {
			_ = s.PublishEvent(env.Sid, &pb.Envelope{
				V:        codec.ProtocolVersion,
				Sid:      env.Sid,
				Type:     "session.status",
				TsOrigin: time.Now().UnixMilli(),
				Payload: &pb.Envelope_SessionStatus{
					SessionStatus: &pb.SessionStatusEvent{
						State:  pb.SessionState_SESSION_STATE_STOPPED,
						Detail: "Stopped by phone",
					},
				},
			}, true)
		}

	case "prompt.send", "mode.set", "model.set", "terminal.input", "file.read", "git.status", "git.commit":
		payloadJSON, _ := json.Marshal(map[string]any{"mock": true, "command": env.Type})
		s.sendAck(client, env, true, "", "", env.Sid, string(payloadJSON), receivedAt)

	default:
		// Forward compatibility: preserve and ignore unknown command/event types without closing the connection.
		if env.IdempotencyKey != "" {
			s.sendAck(client, env, false, "UNKNOWN_COMMAND", "unrecognized type "+env.Type, env.Sid, "", receivedAt)
		}
	}
}

func (s *Server) sendAck(client *clientConn, cmd *pb.Envelope, accepted bool, errCode, errMsg, resultingSID, respJSON string, recvAt int64) {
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
		V:              codec.ProtocolVersion,
		Sid:            resultingSID,
		Type:           "command.ack",
		TsOrigin:       time.Now().UnixMilli(),
		IdempotencyKey: cmd.IdempotencyKey,
		Payload:        &pb.Envelope_CommandAck{CommandAck: ack},
	})
}
