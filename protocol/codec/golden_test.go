package codec_test

import (
	"bufio"
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/pocketide/pocketide/protocol/codec"
	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
	"google.golang.org/protobuf/proto"
)

func TestGoldenEventFixtures(t *testing.T) {
	requiredEvents := []string{
		"session.started",
		"session.status",
		"message.delta",
		"message.done",
		"tool.call.started",
		"tool.call.output",
		"tool.call.done",
		"permission.requested",
		"permission.resolved",
		"diff.proposed",
		"file.changed",
		"terminal.data",
		"test.result",
		"screenshot",
		"usage.updated",
		"error",
		"command.ack",
	}

	dir := filepath.Join("..", "fixtures", "events")
	seen := map[string]bool{}

	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatalf("read events fixture dir: %v", err)
	}

	for _, entry := range entries {
		if entry.IsDir() || !strings.HasSuffix(entry.Name(), ".json") {
			continue
		}
		fullPath := filepath.Join(dir, entry.Name())
		t.Run(entry.Name(), func(t *testing.T) {
			raw, err := os.ReadFile(fullPath)
			if err != nil {
				t.Fatalf("read %s: %v", fullPath, err)
			}

			env1, err := codec.UnmarshalJSON(raw)
			if err != nil {
				t.Fatalf("UnmarshalJSON failed: %v", err)
			}
			seen[env1.Type] = true

			// Round-trip through length-prefixed Protobuf stream framing.
			var pbBuf bytes.Buffer
			if err := codec.WriteStreamFrame(&pbBuf, env1, codec.FrameTagProtobuf); err != nil {
				t.Fatalf("WriteStreamFrame(protobuf): %v", err)
			}
			env2, tag, err := codec.ReadStreamFrame(&pbBuf)
			if err != nil {
				t.Fatalf("ReadStreamFrame(protobuf): %v", err)
			}
			if tag != codec.FrameTagProtobuf {
				t.Fatalf("expected protobuf tag, got 0x%02x", tag)
			}
			if !proto.Equal(env1, env2) {
				t.Fatalf("protobuf round-trip mismatch:\nwant: %v\ngot:  %v", env1, env2)
			}

			// Round-trip through JSON debug framing.
			var jsonBuf bytes.Buffer
			if err := codec.WriteStreamFrame(&jsonBuf, env2, codec.FrameTagJSON); err != nil {
				t.Fatalf("WriteStreamFrame(json): %v", err)
			}
			env3, tag3, err := codec.ReadStreamFrame(&jsonBuf)
			if err != nil {
				t.Fatalf("ReadStreamFrame(json): %v", err)
			}
			if tag3 != codec.FrameTagJSON {
				t.Fatalf("expected json tag, got 0x%02x", tag3)
			}
			if !proto.Equal(env1, env3) {
				t.Fatalf("json round-trip mismatch:\nwant: %v\ngot:  %v", env1, env3)
			}
		})
	}

	for _, req := range requiredEvents {
		if !seen[req] {
			t.Errorf("missing required golden event fixture for %q", req)
		}
	}
}

func TestGoldenCommandFixtures(t *testing.T) {
	requiredCommands := []string{
		"session.start",
		"session.stop",
		"prompt.send",
		"prompt.interrupt",
		"permission.respond",
		"mode.set",
		"model.set",
		"terminal.input",
		"file.read",
		"git.status",
		"git.commit",
		"resume",
	}

	dir := filepath.Join("..", "fixtures", "commands")
	seen := map[string]bool{}

	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatalf("read commands fixture dir: %v", err)
	}

	for _, entry := range entries {
		if entry.IsDir() || !strings.HasSuffix(entry.Name(), ".json") {
			continue
		}
		fullPath := filepath.Join(dir, entry.Name())
		t.Run(entry.Name(), func(t *testing.T) {
			raw, err := os.ReadFile(fullPath)
			if err != nil {
				t.Fatalf("read %s: %v", fullPath, err)
			}
			env1, err := codec.UnmarshalJSON(raw)
			if err != nil {
				t.Fatalf("UnmarshalJSON failed: %v", err)
			}
			seen[env1.Type] = true

			framed, err := codec.EncodeEnvelopeFrame(env1, codec.FrameTagProtobuf)
			if err != nil {
				t.Fatalf("EncodeEnvelopeFrame: %v", err)
			}
			env2, _, err := codec.DecodeEnvelopeFrame(framed)
			if err != nil {
				t.Fatalf("DecodeEnvelopeFrame: %v", err)
			}
			if !proto.Equal(env1, env2) {
				t.Fatalf("command protobuf round-trip mismatch")
			}
		})
	}

	for _, req := range requiredCommands {
		if !seen[req] {
			t.Errorf("missing required golden command fixture for %q", req)
		}
	}
}

func TestUnknownEventForwardCompatibility(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("..", "fixtures", "events", "unknown.event.json"))
	if err != nil {
		t.Fatalf("read unknown.event.json: %v", err)
	}
	env, err := codec.UnmarshalJSON(raw)
	if err != nil {
		t.Fatalf("expected unknown event to parse without error, got: %v", err)
	}
	u, ok := env.Payload.(*pb.Envelope_Unknown)
	if !ok || u.Unknown == nil {
		t.Fatalf("expected UnknownPayload carrier, got %T", env.Payload)
	}
	if !strings.Contains(u.Unknown.RawJson, "prefetch_ast") {
		t.Fatalf("expected raw_json preserved, got %q", u.Unknown.RawJson)
	}
}

func TestSampleCodingSessionStreamFixture(t *testing.T) {
	f, err := os.Open(filepath.Join("..", "fixtures", "streams", "sample-coding-session.ndjson"))
	if err != nil {
		t.Fatalf("open sample stream: %v", err)
	}
	defer f.Close()

	scanner := bufio.NewScanner(f)
	var lastSeq uint64
	count := 0
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		env, err := codec.UnmarshalJSON([]byte(line))
		if err != nil {
			t.Fatalf("line %d unmarshal error: %v", count+1, err)
		}
		if env.Seq != lastSeq+1 {
			t.Fatalf("expected monotonic seq %d, got %d", lastSeq+1, env.Seq)
		}
		lastSeq = env.Seq
		count++
	}
	if err := scanner.Err(); err != nil {
		t.Fatalf("scan stream: %v", err)
	}
	if count < 20 {
		t.Fatalf("expected at least 20 events in sample stream, got %d", count)
	}
}

func TestMalformedFrameRejection(t *testing.T) {
	if _, _, err := codec.DecodeEnvelopeFrame([]byte{}); err == nil {
		t.Fatalf("expected error on empty frame")
	}
	if _, _, err := codec.DecodeEnvelopeFrame([]byte{0x99, 0x01, 0x02}); err == nil {
		t.Fatalf("expected error on unknown tag")
	}
	if _, _, err := codec.DecodeEnvelopeFrame([]byte{codec.FrameTagJSON, '{', 'b', 'a', 'd'}); err == nil {
		t.Fatalf("expected error on malformed json")
	}
	// Frame length header exceeding 16 MiB must fail before allocation.
	oversized := []byte{0x02, 0x00, 0x00, 0x00, 0x01, 0x00}
	if _, _, err := codec.ReadStreamFrame(bytes.NewReader(oversized)); err != codec.ErrFrameTooLarge {
		t.Fatalf("expected ErrFrameTooLarge, got %v", err)
	}
}
