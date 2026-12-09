package stream

import (
	"bufio"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"

	"github.com/pocketide/pocketide/protocol/codec"
	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
	"google.golang.org/protobuf/proto"
)

const DefaultRingCapacity = 2048

// SessionLog maintains an in-memory ring buffer backed by an append-only disk log
// so `resume { sid, last_seq }` replays every event after last_seq with zero gaps.
type SessionLog struct {
	mu       sync.RWMutex
	sid      string
	ringCap  int
	ring     []*pb.Envelope
	lastSeq  uint64
	logPath  string
	file     *os.File
}

func NewSessionLog(sid string, logDir string, ringCap int) (*SessionLog, error) {
	if ringCap <= 0 {
		ringCap = DefaultRingCapacity
	}
	sl := &SessionLog{
		sid:     sid,
		ringCap: ringCap,
		ring:    make([]*pb.Envelope, 0, min(ringCap, 128)),
	}
	if logDir != "" {
		if err := os.MkdirAll(logDir, 0o700); err != nil {
			return nil, fmt.Errorf("create log dir: %w", err)
		}
		safeName := strings.NewReplacer("/", "_", "\\", "_", ":", "_").Replace(sid)
		sl.logPath = filepath.Join(logDir, safeName+".ndjson")
		if err := sl.loadExisting(); err != nil {
			return nil, err
		}
		f, err := os.OpenFile(sl.logPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
		if err != nil {
			return nil, fmt.Errorf("open session log: %w", err)
		}
		sl.file = f
	}
	return sl, nil
}

func (s *SessionLog) loadExisting() error {
	f, err := os.Open(s.logPath)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("read existing session log: %w", err)
	}
	defer f.Close()

	scanner := bufio.NewScanner(f)
	scanner.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		env, err := codec.UnmarshalJSON([]byte(line))
		if err != nil {
			continue
		}
		s.appendRingLocked(env)
		if env.Seq > s.lastSeq {
			s.lastSeq = env.Seq
		}
	}
	return scanner.Err()
}

// Append assigns the next strictly monotonic sequence number (unless preserveSeq is set
// and strictly greater than lastSeq), persists to disk, and pushes to the ring buffer.
func (s *SessionLog) Append(env *pb.Envelope) (*pb.Envelope, error) {
	s.mu.Lock()
	defer s.mu.Unlock()

	cloned := proto.Clone(env).(*pb.Envelope)
	if cloned.V == 0 {
		cloned.V = codec.ProtocolVersion
	}
	if cloned.Sid == "" {
		cloned.Sid = s.sid
	}
	s.lastSeq++
	cloned.Seq = s.lastSeq

	s.appendRingLocked(cloned)
	if s.file != nil {
		line, err := codec.MarshalJSON(cloned)
		if err != nil {
			return nil, err
		}
		line = append(line, '\n')
		if _, err := s.file.Write(line); err != nil {
			return nil, fmt.Errorf("append session log: %w", err)
		}
	}
	return cloned, nil
}

func (s *SessionLog) appendRingLocked(env *pb.Envelope) {
	if len(s.ring) >= s.ringCap {
		copy(s.ring, s.ring[1:])
		s.ring[len(s.ring)-1] = env
	} else {
		s.ring = append(s.ring, env)
	}
}

// ReplayAfter returns all events with seq > lastSeq in strictly ascending order.
// Falls back to reading the on-disk log if the requested sequence predates the ring buffer.
func (s *SessionLog) ReplayAfter(lastSeq uint64) ([]*pb.Envelope, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	if lastSeq >= s.lastSeq {
		return nil, nil
	}

	// Fast path: ring covers (lastSeq, s.lastSeq].
	if len(s.ring) > 0 && s.ring[0].Seq <= lastSeq+1 {
		out := make([]*pb.Envelope, 0, len(s.ring))
		for _, ev := range s.ring {
			if ev.Seq > lastSeq {
				out = append(out, proto.Clone(ev).(*pb.Envelope))
			}
		}
		return out, nil
	}

	// Slow path: stream from on-disk append-only log.
	if s.logPath != "" {
		f, err := os.Open(s.logPath)
		if err != nil {
			return nil, fmt.Errorf("open session log for replay: %w", err)
		}
		defer f.Close()

		var out []*pb.Envelope
		scanner := bufio.NewScanner(f)
		scanner.Buffer(make([]byte, 64*1024), 4*1024*1024)
		for scanner.Scan() {
			env, err := codec.UnmarshalJSON(scanner.Bytes())
			if err != nil {
				continue
			}
			if env.Seq > lastSeq {
				out = append(out, env)
			}
		}
		return out, scanner.Err()
	}

	// Ring-only fallback when no disk path is configured.
	out := make([]*pb.Envelope, 0, len(s.ring))
	for _, ev := range s.ring {
		if ev.Seq > lastSeq {
			out = append(out, proto.Clone(ev).(*pb.Envelope))
		}
	}
	return out, nil
}

func (s *SessionLog) LastSeq() uint64 {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.lastSeq
}

func (s *SessionLog) Close() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.file != nil {
		err := s.file.Close()
		s.file = nil
		return err
	}
	return nil
}
