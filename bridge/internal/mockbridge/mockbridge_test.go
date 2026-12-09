package mockbridge_test

import (
	"bufio"
	"context"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"github.com/pocketide/pocketide/bridge/internal/adapter"
	"github.com/pocketide/pocketide/bridge/internal/mockbridge"
	"github.com/pocketide/pocketide/bridge/internal/stream"
	"github.com/pocketide/pocketide/protocol/codec"
	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
)

func fixturePath(parts ...string) string {
	base := append([]string{"..", "..", "..", "protocol", "fixtures"}, parts...)
	return filepath.Join(base...)
}

func TestMockBridgeTCPHandshakeAndReplay(t *testing.T) {
	srv := mockbridge.NewServer(mockbridge.Config{
		TCPAddr:        "127.0.0.1:0",
		LogDir:         t.TempDir(),
		ReplayInterval: 2 * time.Millisecond,
		CoalesceWindow: 4 * time.Millisecond,
	})
	count, err := srv.LoadRecordedStream(fixturePath("streams", "sample-coding-session.ndjson"))
	if err != nil {
		t.Fatalf("LoadRecordedStream: %v", err)
	}
	if count < 20 {
		t.Fatalf("expected >=20 recorded events, got %d", count)
	}
	if err := srv.Start(); err != nil {
		t.Fatalf("Start: %v", err)
	}
	defer srv.Stop(context.Background())

	conn, err := net.DialTimeout("tcp", srv.TCPAddr(), 2*time.Second)
	if err != nil {
		t.Fatalf("dial tcp: %v", err)
	}
	defer conn.Close()

	// 1. Handshake with clock-offset timestamps.
	t1 := time.Now().UnixMilli()
	err = codec.WriteStreamFrame(conn, &pb.Envelope{
		V:        1,
		Type:     "handshake.request",
		TsOrigin: t1,
		Payload: &pb.Envelope_HandshakeRequest{
			HandshakeRequest: &pb.HandshakeRequest{
				MinV:         1,
				MaxV:         1,
				ClientId:     "iphone-test-1",
				ClientName:   "iPhone 16 Pro",
				TsClientSend: t1,
				Framing:      "protobuf",
			},
		},
	}, codec.FrameTagProtobuf)
	if err != nil {
		t.Fatalf("write handshake: %v", err)
	}

	hsEnv, tag, err := codec.ReadStreamFrame(conn)
	if err != nil {
		t.Fatalf("read handshake: %v", err)
	}
	if tag != codec.FrameTagProtobuf || hsEnv.Type != "handshake.response" {
		t.Fatalf("unexpected handshake response: tag=0x%02x type=%s", tag, hsEnv.Type)
	}
	if hsEnv.GetHandshakeResponse().NegotiatedV != 1 {
		t.Fatalf("expected negotiated_v=1")
	}
	if hsEnv.GetHandshakeResponse().TsServerRecv == 0 || hsEnv.GetHandshakeResponse().TsServerSend == 0 {
		t.Fatalf("expected server clock timestamps in handshake")
	}

	// 2. Start session (idempotent command) and verify duplicate key returns cached ack.
	startCmd := &pb.Envelope{
		V:              1,
		Type:           "session.start",
		TsOrigin:       time.Now().UnixMilli(),
		IdempotencyKey: "idem-start-1",
		Payload: &pb.Envelope_SessionStart{
			SessionStart: &pb.SessionStartCommand{
				WorkspaceId: "ws_api",
				Prompt:      "Refactor parser",
				Model:       "composer-2.5",
				Mode:        pb.AgentMode_AGENT_MODE_MANUAL_APPROVE,
			},
		},
	}
	if err := codec.WriteStreamFrame(conn, startCmd, codec.FrameTagProtobuf); err != nil {
		t.Fatalf("write session.start: %v", err)
	}

	var ackSID string
	var receivedTypes []string
	var lastSeq uint64
	deadline := time.Now().Add(3 * time.Second)
	_ = conn.SetReadDeadline(deadline)

	for {
		ev, _, err := codec.ReadStreamFrame(conn)
		if err != nil {
			t.Fatalf("read replayed frame: %v (received=%v)", err, receivedTypes)
		}
		if ev.Type == "command.ack" {
			ack := ev.GetCommandAck()
			if !ack.Accepted || ack.IdempotencyKey != "idem-start-1" {
				t.Fatalf("unexpected ack: %+v", ack)
			}
			ackSID = ack.ResultingSid
			continue
		}
		if ev.Seq != lastSeq+1 {
			t.Fatalf("expected strictly monotonic seq %d, got %d (type=%s)", lastSeq+1, ev.Seq, ev.Type)
		}
		lastSeq = ev.Seq
		receivedTypes = append(receivedTypes, ev.Type)
		if ev.Type == "future.experimental_hint" {
			break
		}
	}

	if ackSID == "" {
		t.Fatalf("never received command.ack with resulting_sid")
	}

	// Re-sending the exact same idempotency key must return the exact same resulting_sid.
	if err := codec.WriteStreamFrame(conn, startCmd, codec.FrameTagProtobuf); err != nil {
		t.Fatalf("write duplicate session.start: %v", err)
	}
	dupAck, _, err := codec.ReadStreamFrame(conn)
	if err != nil {
		t.Fatalf("read dup ack: %v", err)
	}
	if dupAck.GetCommandAck().ResultingSid != ackSID {
		t.Fatalf("idempotent replay returned different sid: want %s, got %s", ackSID, dupAck.GetCommandAck().ResultingSid)
	}
}

func TestMockBridgeDisconnectResumeZeroGapsZeroDuplicates(t *testing.T) {
	srv := mockbridge.NewServer(mockbridge.Config{
		WSAddr:         "127.0.0.1:0",
		LogDir:         t.TempDir(),
		CoalesceWindow: 2 * time.Millisecond,
		DefaultFraming: codec.FrameTagJSON,
	})
	if _, err := srv.LoadRecordedStream(fixturePath("streams", "sample-coding-session.ndjson")); err != nil {
		t.Fatalf("LoadRecordedStream: %v", err)
	}
	if err := srv.Start(); err != nil {
		t.Fatalf("Start: %v", err)
	}
	defer srv.Stop(context.Background())

	// Populate session s_resume cleanly on bridge (bypass coalescer so every fixture line has deterministic seq 1..23).
	const sid = "s_resume"
	if _, err := srv.ReplayLoadedStream(context.Background(), sid, 0, true); err != nil {
		t.Fatalf("ReplayLoadedStream: %v", err)
	}
	totalEvents := srv.SessionLastSeq(sid)
	if totalEvents != 23 {
		t.Fatalf("expected 23 logged events, got %d", totalEvents)
	}

	dialWS := func() *websocket.Conn {
		c, _, err := websocket.DefaultDialer.Dial(fmt.Sprintf("ws://%s/ws?framing=json", srv.WSAddr()), nil)
		if err != nil {
			t.Fatalf("dial ws: %v", err)
		}
		return c
	}

	sendResume := func(c *websocket.Conn, lastSeq uint64) {
		f, err := codec.EncodeEnvelopeFrame(&pb.Envelope{
			V:              1,
			Sid:            sid,
			Type:           "resume",
			TsOrigin:       time.Now().UnixMilli(),
			IdempotencyKey: fmt.Sprintf("resume-%d", lastSeq),
			Payload: &pb.Envelope_Resume{
				Resume: &pb.ResumeCommand{
					Sid:     sid,
					LastSeq: lastSeq,
					Level:   pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_LIVE,
				},
			},
		}, codec.FrameTagJSON)
		if err != nil {
			t.Fatalf("encode resume: %v", err)
		}
		if err := c.WriteMessage(websocket.BinaryMessage, f); err != nil {
			t.Fatalf("write resume: %v", err)
		}
	}

	readWS := func(c *websocket.Conn) *pb.Envelope {
		_ = c.SetReadDeadline(time.Now().Add(2 * time.Second))
		_, data, err := c.ReadMessage()
		if err != nil {
			t.Fatalf("ws read: %v", err)
		}
		env, _, err := codec.DecodeEnvelopeFrame(data)
		if err != nil {
			t.Fatalf("decode ws frame: %v", err)
		}
		return env
	}

	// Client connects, pulls events 1..10, then drops the connection abruptly (simulating Wi-Fi -> Cellular switch).
	collected := map[uint64]*pb.Envelope{}
	var lastSeq uint64

	c1 := dialWS()
	sendResume(c1, 0)
	for len(collected) < 10 {
		ev := readWS(c1)
		if ev.Type == "command.ack" {
			continue
		}
		collected[ev.Seq] = ev
		if ev.Seq > lastSeq {
			lastSeq = ev.Seq
		}
	}
	_ = c1.Close() // Abrupt mid-stream cut!

	// Also publish 2 brand new live events while disconnected.
	for i := 0; i < 2; i++ {
		_ = srv.PublishEvent(sid, &pb.Envelope{
			V:    1,
			Type: "session.status",
			Payload: &pb.Envelope_SessionStatus{
				SessionStatus: &pb.SessionStatusEvent{State: pb.SessionState_SESSION_STATE_THINKING, Detail: fmt.Sprintf("live-%d", i)},
			},
		}, true)
	}
	expectedTotal := totalEvents + 2

	// Client reconnects and sends resume with lastSeq (also testing duplicate overlap by requesting lastSeq-2).
	c2 := dialWS()
	defer c2.Close()
	sendResume(c2, lastSeq-2)

	for uint64(len(collected)) < expectedTotal {
		ev := readWS(c2)
		if ev.Type == "command.ack" {
			continue
		}
		// Client-side deduplication by seq.
		if _, dup := collected[ev.Seq]; dup {
			continue
		}
		collected[ev.Seq] = ev
	}

	seqs := make([]uint64, 0, len(collected))
	for k := range collected {
		seqs = append(seqs, k)
	}
	sort.Slice(seqs, func(i, j int) bool { return seqs[i] < seqs[j] })
	if uint64(len(seqs)) != expectedTotal {
		t.Fatalf("expected %d unique events, got %d", expectedTotal, len(seqs))
	}
	for i, seq := range seqs {
		if seq != uint64(i+1) {
			t.Fatalf("gap or disorder at index %d: got seq %d", i, seq)
		}
	}
}

func TestCoalescer8msAnd1KBThreshold(t *testing.T) {
	var emitted []*pb.Envelope
	done := make(chan struct{}, 10)
	c := stream.NewCoalescer(8*time.Millisecond, 1024, func(env *pb.Envelope) {
		emitted = append(emitted, env)
		done <- struct{}{}
	})
	defer c.Close()

	// 5 rapid small deltas should coalesce into 1 frame on the 8 ms timer.
	for i := 0; i < 5; i++ {
		c.Push(&pb.Envelope{
			V:    1,
			Sid:  "s_1",
			Type: "message.delta",
			Payload: &pb.Envelope_MessageDelta{
				MessageDelta: &pb.MessageDelta{MessageId: "m_1", Role: "assistant", Text: "tok "},
			},
		})
	}
	select {
	case <-done:
	case <-time.After(100 * time.Millisecond):
		t.Fatalf("coalescer did not flush within timer")
	}
	if len(emitted) != 1 {
		t.Fatalf("expected 1 coalesced frame, got %d", len(emitted))
	}
	if emitted[0].GetMessageDelta().Text != "tok tok tok tok tok " || !emitted[0].GetMessageDelta().Coalesced {
		t.Fatalf("unexpected coalesced payload: %+v", emitted[0].GetMessageDelta())
	}

	// Exceeding 1 KB must flush immediately without waiting for timer.
	big := strings.Repeat("x", 600)
	start := time.Now()
	c.Push(&pb.Envelope{V: 1, Sid: "s_1", Type: "message.delta", Payload: &pb.Envelope_MessageDelta{MessageDelta: &pb.MessageDelta{MessageId: "m_1", Role: "assistant", Text: big}}})
	c.Push(&pb.Envelope{V: 1, Sid: "s_1", Type: "message.delta", Payload: &pb.Envelope_MessageDelta{MessageDelta: &pb.MessageDelta{MessageId: "m_1", Role: "assistant", Text: big}}})
	select {
	case <-done:
		if elapsed := time.Since(start); elapsed > 6*time.Millisecond {
			t.Fatalf("1KB flush took too long (%v), expected immediate flush", elapsed)
		}
	case <-time.After(50 * time.Millisecond):
		t.Fatalf("1KB threshold did not trigger flush")
	}
}

func TestBoundedQueueBackpressurePreservesCriticalEvents(t *testing.T) {
	q := stream.NewBoundedQueue(16)
	defer q.Close()

	// Fill queue with 30 terminal frames interleaved with critical permission + message.done events.
	for i := 0; i < 30; i++ {
		q.Push(&pb.Envelope{
			V: 1, Sid: "s_1", Seq: uint64(i + 1), Type: "terminal.data",
			Payload: &pb.Envelope_TerminalData{TerminalData: &pb.TerminalData{TerminalId: "t1", Data: []byte("line\n")}},
		})
		if i == 10 {
			q.Push(&pb.Envelope{
				V: 1, Sid: "s_1", Seq: 1001, Type: "permission.requested",
				Payload: &pb.Envelope_PermissionRequested{PermissionRequested: &pb.PermissionRequested{RequestId: "perm_crit"}},
			})
		}
		if i == 25 {
			q.Push(&pb.Envelope{
				V: 1, Sid: "s_1", Seq: 1002, Type: "message.done",
				Payload: &pb.Envelope_MessageDone{MessageDone: &pb.MessageDone{MessageId: "m_crit", FullText: "done"}},
			})
		}
	}
	q.Close()

	var sawPerm, sawDone, sawDropFlag bool
	for {
		ev, ok := q.Pop()
		if !ok {
			break
		}
		switch ev.Type {
		case "permission.requested":
			sawPerm = true
		case "message.done":
			sawDone = true
		case "terminal.data":
			if ev.GetTerminalData().DroppedPriorFrames {
				sawDropFlag = true
			}
		}
	}
	if !sawPerm || !sawDone {
		t.Fatalf("critical events dropped under backpressure: sawPerm=%v sawDone=%v", sawPerm, sawDone)
	}
	if !sawDropFlag {
		t.Fatalf("expected terminal.data DroppedPriorFrames flag to be set under backpressure")
	}
}

func TestParseCursorCLIRawFixture(t *testing.T) {
	f, err := os.Open(fixturePath("streams", "cursor-cli-raw-sample.ndjson"))
	if err != nil {
		t.Fatalf("open cursor cli fixture: %v", err)
	}
	defer f.Close()

	counts := map[string]int{}
	scanner := bufio.NewScanner(f)
	for scanner.Scan() {
		evs, err := adapter.ParseCursorCLILine("s_cli", "m_cli", scanner.Bytes())
		if err != nil {
			t.Fatalf("ParseCursorCLILine error: %v", err)
		}
		for _, ev := range evs {
			counts[ev.Type]++
		}
	}
	if counts["message.delta"] != 3 {
		t.Fatalf("expected 3 deltas (1 thinking + 2 assistant), got %d", counts["message.delta"])
	}
	if counts["tool.call.started"] != 2 || counts["tool.call.done"] != 2 {
		t.Fatalf("expected 2 tool start + 2 tool done, got %+v", counts)
	}
	if counts["message.done"] != 1 {
		t.Fatalf("expected 1 message.done, got %d", counts["message.done"])
	}
}

func BenchmarkDirectAckRoundTrip(b *testing.B) {
	srv := mockbridge.NewServer(mockbridge.Config{TCPAddr: "127.0.0.1:0"})
	if err := srv.Start(); err != nil {
		b.Fatal(err)
	}
	defer srv.Stop(context.Background())

	conn, err := net.Dial("tcp", srv.TCPAddr())
	if err != nil {
		b.Fatal(err)
	}
	defer conn.Close()

	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		cmd := &pb.Envelope{
			V:              1,
			Sid:            "s_bench",
			Type:           "prompt.interrupt",
			TsOrigin:       time.Now().UnixMilli(),
			IdempotencyKey: fmt.Sprintf("bench-%d", i),
			Payload:        &pb.Envelope_PromptInterrupt{PromptInterrupt: &pb.PromptInterruptCommand{Reason: "bench"}},
		}
		if err := codec.WriteStreamFrame(conn, cmd, codec.FrameTagProtobuf); err != nil {
			b.Fatal(err)
		}
		if _, _, err := codec.ReadStreamFrame(conn); err != nil {
			b.Fatal(err)
		}
	}
}
