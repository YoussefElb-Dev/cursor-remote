package daemon_test

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"github.com/pocketide/pocketide/bridge/internal/automation"
	"github.com/pocketide/pocketide/bridge/internal/config"
	pcrypto "github.com/pocketide/pocketide/bridge/internal/crypto"
	"github.com/pocketide/pocketide/bridge/internal/daemon"
	"github.com/pocketide/pocketide/bridge/internal/policy"
	"github.com/pocketide/pocketide/protocol/codec"
	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
	"github.com/pocketide/pocketide/relay/router"
	"google.golang.org/protobuf/proto"
)

func newTestBridge(t *testing.T, wsDir string) *daemon.Server {
	t.Helper()
	cfg := config.Default()
	cfg.MachineID = "bridge-test-1"
	cfg.MachineName = "Test Workstation"
	cfg.TCPAddr = "127.0.0.1:0"
	cfg.HTTPAddr = "127.0.0.1:0"
	cfg.RelayURL = ""
	cfg.DataDir = t.TempDir()
	cfg.Workspaces = []string{wsDir}
	srv, err := daemon.New(cfg)
	if err != nil {
		t.Fatalf("daemon.New: %v", err)
	}
	if err := srv.Start(context.Background()); err != nil {
		t.Fatalf("daemon.Start: %v", err)
	}
	t.Cleanup(func() {
		_ = srv.Stop(context.Background())
	})
	return srv
}

func TestSecurityPairingMITMAndReplayProtection(t *testing.T) {
	bridgeKeys, err := pcrypto.GenerateX25519KeyPair()
	if err != nil {
		t.Fatal(err)
	}
	phoneKeys, err := pcrypto.GenerateX25519KeyPair()
	if err != nil {
		t.Fatal(err)
	}
	attackerKeys, err := pcrypto.GenerateX25519KeyPair()
	if err != nil {
		t.Fatal(err)
	}

	transcript := []byte("482910")
	bridgeDerived, err := pcrypto.DeriveSessionKeys(bridgeKeys.Private, phoneKeys.Public, bridgeKeys.Public, phoneKeys.Public, transcript)
	if err != nil {
		t.Fatal(err)
	}
	phoneDerived, err := pcrypto.DeriveSessionKeys(phoneKeys.Private, bridgeKeys.Public, bridgeKeys.Public, phoneKeys.Public, transcript)
	if err != nil {
		t.Fatal(err)
	}
	if bridgeDerived.SASCode != phoneDerived.SASCode {
		t.Fatalf("SAS codes must match on honest pairing: %s vs %s", bridgeDerived.SASCode, phoneDerived.SASCode)
	}

	// MITM substitution MUST produce a different SAS verification code.
	mitmDerived, err := pcrypto.DeriveSessionKeys(attackerKeys.Private, phoneKeys.Public, attackerKeys.Public, phoneKeys.Public, transcript)
	if err != nil {
		t.Fatal(err)
	}
	if mitmDerived.SASCode == bridgeDerived.SASCode {
		t.Fatalf("MITM attack unexpectedly matched SAS code %s", mitmDerived.SASCode)
	}

	bridgeCipher, err := pcrypto.NewSessionCipher(bridgeDerived, true, 1)
	if err != nil {
		t.Fatal(err)
	}
	phoneCipher, err := pcrypto.NewSessionCipher(phoneDerived, false, 1)
	if err != nil {
		t.Fatal(err)
	}

	frame1, err := bridgeCipher.SealEnvelope(&pb.Envelope{
		V: 1, Sid: "s_sec", Seq: 1, Type: "message.delta",
		Payload: &pb.Envelope_MessageDelta{MessageDelta: &pb.MessageDelta{Text: "secret code"}},
	})
	if err != nil {
		t.Fatal(err)
	}

	// First decryption succeeds.
	opened, err := phoneCipher.OpenEnvelope(frame1)
	if err != nil || opened.GetMessageDelta().Text != "secret code" {
		t.Fatalf("OpenEnvelope failed: %v", err)
	}

	// Replaying the exact same frame MUST fail.
	if _, err := phoneCipher.OpenEnvelope(frame1); !errors.Is(err, pcrypto.ErrReplayDetected) {
		t.Fatalf("expected ErrReplayDetected on replay, got %v", err)
	}

	// Tampering with AAD (sid) MUST fail AEAD authentication.
	frame2, _ := bridgeCipher.SealEnvelope(&pb.Envelope{V: 1, Sid: "s_sec", Seq: 2, Type: "heartbeat"})
	tampered := proto.Clone(frame2).(*pb.EncryptedFrame)
	tampered.Sid = "s_other"
	if _, err := phoneCipher.OpenEnvelope(tampered); !errors.Is(err, pcrypto.ErrInvalidCiphertext) {
		t.Fatalf("expected ErrInvalidCiphertext on AAD tamper, got %v", err)
	}
}

func TestSecurityPathTraversalAndDestructiveAlwaysGuard(t *testing.T) {
	wsDir := t.TempDir()
	secretOutside := filepath.Join(filepath.Dir(wsDir), "outside-secret.txt")
	_ = os.WriteFile(secretOutside, []byte("TOP_SECRET"), 0o600)
	_ = os.WriteFile(filepath.Join(wsDir, "safe.go"), []byte("package main\n"), 0o600)

	srv := newTestBridge(t, wsDir)

	// 1. Path traversal in file.read MUST be rejected.
	conn, err := net.DialTimeout("tcp", srv.TCPAddr(), 2*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()

	for _, badPath := range []string{"../outside-secret.txt", "../../etc/passwd", secretOutside, "safe.go\x00.txt"} {
		err := codec.WriteStreamFrame(conn, &pb.Envelope{
			V: 1, Type: "file.read", IdempotencyKey: "trav-" + badPath,
			Payload: &pb.Envelope_FileRead{FileRead: &pb.FileReadCommand{WorkspaceId: "ws_1", Path: badPath}},
		}, codec.FrameTagProtobuf)
		if err != nil {
			t.Fatal(err)
		}
		ackEnv, _, err := codec.ReadStreamFrame(conn)
		if err != nil {
			t.Fatal(err)
		}
		if ackEnv.GetCommandAck().Accepted || ackEnv.GetCommandAck().ErrorCode != "PATH_TRAVERSAL_DENIED" {
			t.Fatalf("expected PATH_TRAVERSAL_DENIED for %q, got %+v", badPath, ackEnv.GetCommandAck())
		}
	}

	// Valid file inside workspace succeeds.
	_ = codec.WriteStreamFrame(conn, &pb.Envelope{
		V: 1, Type: "file.read", IdempotencyKey: "safe-1",
		Payload: &pb.Envelope_FileRead{FileRead: &pb.FileReadCommand{WorkspaceId: "ws_1", Path: "safe.go"}},
	}, codec.FrameTagProtobuf)
	safeAck, _, err := codec.ReadStreamFrame(conn)
	if err != nil || !safeAck.GetCommandAck().Accepted {
		t.Fatalf("expected safe.go read to succeed, got %v %+v", err, safeAck.GetCommandAck())
	}

	// 2. Acceptance Criterion #9: destructive commands can NEVER be approved with ALWAYS scope.
	for _, cmd := range []string{"rm -rf ./build", "git push origin main --force", "git reset --hard HEAD~3"} {
		risk, _ := policy.ClassifyRisk("shell", cmd)
		if risk != pb.RiskLevel_RISK_LEVEL_DESTRUCTIVE {
			t.Fatalf("expected %q to classify as DESTRUCTIVE, got %v", cmd, risk)
		}
		for _, sc := range policy.AllowedScopesForRisk(risk) {
			if sc == pb.ApprovalScope_APPROVAL_SCOPE_ALWAYS {
				t.Fatalf("destructive command %q must not advertise ALWAYS scope", cmd)
			}
		}
		err := srv.Policy().ValidateApprovalDecision("s_1", wsDir, "shell", cmd, pb.PermissionDecision_PERMISSION_DECISION_APPROVE, pb.ApprovalScope_APPROVAL_SCOPE_ALWAYS)
		if !errors.Is(err, policy.ErrDestructiveAlways) {
			t.Fatalf("expected ErrDestructiveAlways for %q, got %v", cmd, err)
		}
	}

	// 3. Secret redaction masks API keys & .env secrets.
	raw := "OPENAI_API_KEY=sk-1234567890abcdefghijklmnop and token ghp_1234567890abcdefghij1234"
	redacted := policy.RedactSecrets(raw)
	if strings.Contains(redacted, "sk-12345") || strings.Contains(redacted, "ghp_12345") {
		t.Fatalf("secrets were not redacted: %q", redacted)
	}
}

func TestZeroKnowledgeRelayCiphertextOnlyAndFaultInjectionResume(t *testing.T) {
	wsDir := t.TempDir()
	srv := newTestBridge(t, wsDir)

	// Start stateless zero-knowledge relay with wire observer.
	r := router.New(log.New(&bytes.Buffer{}, "", 0))
	var wireMu sync.Mutex
	var observedFrames [][]byte
	r.SetWireObserver(func(_, _ string, frame []byte) {
		wireMu.Lock()
		cp := make([]byte, len(frame))
		copy(cp, frame)
		observedFrames = append(observedFrames, cp)
		wireMu.Unlock()
	})
	relayHTTP := httptest.NewServer(r.Handler())
	defer relayHTTP.Close()
	relayWSURL := "ws" + strings.TrimPrefix(relayHTTP.URL, "http")

	// Pair phone and bridge via X25519.
	phoneKeys, _ := pcrypto.GenerateX25519KeyPair()
	offer := srv.Pairing().Offer(srv.TCPAddr(), relayWSURL)
	_, bridgeDerived, err := srv.Pairing().CompletePairing("iphone-16", "iPhone 16 Pro", phoneKeys.Public, offer.ShortCode)
	if err != nil {
		t.Fatalf("CompletePairing: %v", err)
	}
	phoneDerived, err := pcrypto.DeriveSessionKeys(phoneKeys.Private, srv.Pairing().BridgeKeys().Public, srv.Pairing().BridgeKeys().Public, phoneKeys.Public, []byte(offer.ShortCode))
	if err != nil {
		t.Fatalf("DeriveSessionKeys: %v", err)
	}

	if err := srv.ConnectRelay(context.Background(), relayWSURL, "iphone-16", bridgeDerived); err != nil {
		t.Fatalf("ConnectRelay: %v", err)
	}

	// Publish 15 events containing sensitive canary text.
	const canary = "SUPER_SECRET_PROPRIETARY_ALGORITHM_9981"
	const sid = "s_relay_fault"
	for i := 1; i <= 15; i++ {
		srv.PublishEvent(sid, &pb.Envelope{
			V: 1, Sid: sid, Type: "session.status",
			Payload: &pb.Envelope_SessionStatus{SessionStatus: &pb.SessionStatusEvent{
				State:  pb.SessionState_SESSION_STATE_THINKING,
				Detail: fmt.Sprintf("%s step=%d", canary, i),
			}},
		}, true)
	}

	// Connect phone over relay using matching directional cipher.
	phoneCipher, _ := pcrypto.NewSessionCipher(phoneDerived, false, 1)
	dialPhone := func() *websocket.Conn {
		u := fmt.Sprintf("%s/ws/client?machine_id=%s&device_id=iphone-16&scoped=1", relayWSURL, "bridge-test-1")
		c, _, err := websocket.DefaultDialer.Dial(u, nil)
		if err != nil {
			t.Fatalf("dial relay client: %v", err)
		}
		return c
	}
	sendEnc := func(c *websocket.Conn, env *pb.Envelope) {
		ef, err := phoneCipher.SealEnvelope(env)
		if err != nil {
			t.Fatal(err)
		}
		b, _ := proto.Marshal(ef)
		frame := append([]byte{codec.FrameTagEncrypted}, b...)
		if err := c.WriteMessage(websocket.BinaryMessage, frame); err != nil {
			t.Fatal(err)
		}
	}
	readEnc := func(c *websocket.Conn) *pb.Envelope {
		_ = c.SetReadDeadline(time.Now().Add(3 * time.Second))
		_, data, err := c.ReadMessage()
		if err != nil {
			t.Fatalf("read relay: %v", err)
		}
		if len(data) < 2 || data[0] != codec.FrameTagEncrypted {
			t.Fatalf("expected encrypted frame tag 0x03, got %v", data[:min(len(data), 4)])
		}
		var ef pb.EncryptedFrame
		if err := proto.Unmarshal(data[1:], &ef); err != nil {
			t.Fatal(err)
		}
		env, err := phoneCipher.OpenEnvelope(&ef)
		if err != nil {
			t.Fatalf("decrypt relay frame: %v", err)
		}
		return env
	}

	// Phase 1: receive first 6 events, then cut network abruptly (fault injection).
	collected := map[uint64]*pb.Envelope{}
	var lastSeq uint64
	c1 := dialPhone()
	sendEnc(c1, &pb.Envelope{
		V: 1, Sid: sid, Type: "resume", IdempotencyKey: "r-1",
		Payload: &pb.Envelope_Resume{Resume: &pb.ResumeCommand{Sid: sid, LastSeq: 0, Level: pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_LIVE}},
	})
	for len(collected) < 6 {
		ev := readEnc(c1)
		if ev.Type == "command.ack" {
			continue
		}
		collected[ev.Seq] = ev
		if ev.Seq > lastSeq {
			lastSeq = ev.Seq
		}
	}
	_ = c1.Close() // Abrupt mid-stream cut!

	// Reconnect and resume with overlapping seq (testing deduplication + gapless recovery).
	c2 := dialPhone()
	defer c2.Close()
	sendEnc(c2, &pb.Envelope{
		V: 1, Sid: sid, Type: "resume", IdempotencyKey: "r-2",
		Payload: &pb.Envelope_Resume{Resume: &pb.ResumeCommand{Sid: sid, LastSeq: lastSeq - 2, Level: pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_LIVE}},
	})
	for len(collected) < 15 {
		ev := readEnc(c2)
		if ev.Type == "command.ack" {
			continue
		}
		collected[ev.Seq] = ev
	}

	seqs := make([]uint64, 0, len(collected))
	for k := range collected {
		seqs = append(seqs, k)
	}
	sort.Slice(seqs, func(i, j int) bool { return seqs[i] < seqs[j] })
	for i, seq := range seqs {
		if seq != uint64(i+1) {
			t.Fatalf("gap or duplicate at index %d: seq=%d", i, seq)
		}
	}

	// Acceptance Criterion #5: verify relay wire capture contains ONLY ciphertext (never plaintext canary).
	wireMu.Lock()
	defer wireMu.Unlock()
	if len(observedFrames) == 0 {
		t.Fatalf("expected relay to observe forwarded frames")
	}
	for i, frame := range observedFrames {
		if frame[0] != codec.FrameTagEncrypted {
			t.Fatalf("relay frame %d was not encrypted (tag=0x%02x)", i, frame[0])
		}
		if bytes.Contains(frame, []byte(canary)) {
			t.Fatalf("CRITICAL: relay wire capture leaked plaintext canary in frame %d", i)
		}
	}
}

func TestCustomModelUpsertAndLiveStreaming(t *testing.T) {
	// Stand up a mock OpenAI-compatible custom model endpoint.
	mockLLM := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v1/models":
			_ = json.NewEncoder(w).Encode(map[string]any{"data": []map[string]string{{"id": "my-custom-coder-v1"}}})
		case "/v1/chat/completions":
			w.Header().Set("Content-Type", "text/event-stream")
			flusher, _ := w.(http.Flusher)
			for _, tok := range []string{"Hello ", "from ", "custom model!"} {
				_, _ = fmt.Fprintf(w, "data: {\"choices\":[{\"delta\":{\"content\":%q}}]}\n\n", tok)
				if flusher != nil {
					flusher.Flush()
				}
			}
			_, _ = fmt.Fprint(w, "data: [DONE]\n\n")
		}
	}))
	defer mockLLM.Close()

	srv := newTestBridge(t, t.TempDir())
	conn, err := net.DialTimeout("tcp", srv.TCPAddr(), 2*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()

	// 1. Upsert custom model from phone over wire protocol.
	_ = codec.WriteStreamFrame(conn, &pb.Envelope{
		V: 1, Type: "custom_model.upsert", IdempotencyKey: "cm-1",
		Payload: &pb.Envelope_CustomModelUpsert{CustomModelUpsert: &pb.CustomModelUpsertCommand{
			Model: &pb.ModelInfo{
				Id:                      "my-custom-coder-v1",
				DisplayName:             "My Custom Coder",
				Provider:                "openai-compatible",
				ProviderLabel:           "Local Mock LLM",
				Endpoint:                mockLLM.URL + "/v1",
				ContextWindow:           256000,
				SupportsReasoningEffort: true,
				IsCustom:                true,
				IsEnabled:               true,
				IsPinned:                true,
			},
		}},
	}, codec.FrameTagProtobuf)

	// Expect command.ack and models.sync broadcast.
	sawAck := false
	sawSync := false
	_ = conn.SetReadDeadline(time.Now().Add(3 * time.Second))
	for !sawAck || !sawSync {
		ev, _, err := codec.ReadStreamFrame(conn)
		if err != nil {
			t.Fatalf("read custom model upsert response: %v", err)
		}
		if ev.Type == "command.ack" && ev.GetCommandAck().Accepted {
			sawAck = true
		}
		if ev.Type == "models.sync" {
			for _, m := range ev.GetModelsSync().Models {
				if m.Id == "my-custom-coder-v1" && m.IsCustom {
					sawSync = true
				}
			}
		}
	}

	// 2. Start a session using the custom model and verify live streamed completion.
	_ = codec.WriteStreamFrame(conn, &pb.Envelope{
		V: 1, Type: "session.start", IdempotencyKey: "cm-start",
		Payload: &pb.Envelope_SessionStart{SessionStart: &pb.SessionStartCommand{
			WorkspaceId: "ws_1",
			Model:       "my-custom-coder-v1",
			Prompt:      "Say hi",
			Mode:        pb.AgentMode_AGENT_MODE_ASK,
		}},
	}, codec.FrameTagProtobuf)

	var fullText string
	for {
		ev, _, err := codec.ReadStreamFrame(conn)
		if err != nil {
			t.Fatalf("read custom model stream: %v", err)
		}
		if ev.Type == "message.done" {
			fullText = ev.GetMessageDone().FullText
			break
		}
	}
	if fullText != "Hello from custom model!" {
		t.Fatalf("unexpected custom model response: %q", fullText)
	}
}

func TestLatencyBudgetsAndWebhookSignature(t *testing.T) {
	srv := newTestBridge(t, t.TempDir())
	conn, err := net.DialTimeout("tcp", srv.TCPAddr(), 2*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()

	const samples = 50
	rtts := make([]time.Duration, 0, samples)
	for i := 0; i < samples; i++ {
		t0 := time.Now()
		_ = codec.WriteStreamFrame(conn, &pb.Envelope{
			V: 1, Type: "heartbeat", TsOrigin: t0.UnixMilli(),
			Payload: &pb.Envelope_Heartbeat{Heartbeat: &pb.Heartbeat{TsClientSend: t0.UnixMilli()}},
		}, codec.FrameTagProtobuf)
		_, _, err := codec.ReadStreamFrame(conn)
		if err != nil {
			t.Fatal(err)
		}
		rtts = append(rtts, time.Since(t0))
	}
	sort.Slice(rtts, func(i, j int) bool { return rtts[i] < rtts[j] })
	p50 := rtts[len(rtts)/2]
	if p50 > 30*time.Millisecond {
		t.Fatalf("direct p50 latency budget exceeded: got %v, budget <= 30ms", p50)
	}

	// Verify HMAC webhook signature helper.
	body := []byte(`{"prompt":"run tests"}`)
	if automation.VerifyWebhookSignature("topsecret", body, "sha256=deadbeef") {
		t.Fatalf("invalid webhook signature must fail")
	}
}
