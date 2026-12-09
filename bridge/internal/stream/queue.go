package stream

import (
	"strings"
	"sync"
	"time"

	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
	"google.golang.org/protobuf/proto"
)

const DefaultOutboundQueueCapacity = 256

// IsCriticalEvent returns true for events that MUST NEVER be dropped under backpressure.
func IsCriticalEvent(env *pb.Envelope) bool {
	if env == nil {
		return false
	}
	switch env.Type {
	case "permission.requested",
		"permission.resolved",
		"command.ack",
		"message.done",
		"session.started",
		"session.status",
		"error",
		"handshake.response",
		"session.list.response":
		return true
	default:
		return false
	}
}

// BoundedQueue enforces bounded outbound memory per connection.
// Under backpressure, it evicts the oldest terminal.data frames first and annotates
// the next delivered terminal.data frame with DroppedPriorFrames=true and DroppedCount.
// Critical events (permissions, command acks, message.done, status, errors) are never dropped.
type BoundedQueue struct {
	mu            sync.Mutex
	cond          *sync.Cond
	capacity      int
	items         []*pb.Envelope
	droppedTerm   uint32
	droppedOther  uint32
	closed        bool
}

func NewBoundedQueue(capacity int) *BoundedQueue {
	if capacity <= 0 {
		capacity = DefaultOutboundQueueCapacity
	}
	q := &BoundedQueue{
		capacity: capacity,
		items:    make([]*pb.Envelope, 0, capacity),
	}
	q.cond = sync.NewCond(&q.mu)
	return q
}

func (q *BoundedQueue) Push(env *pb.Envelope) bool {
	q.mu.Lock()
	defer q.mu.Unlock()
	if q.closed {
		return false
	}

	// Attach any pending terminal-drop watermark onto the next terminal frame.
	if td := env.GetTerminalData(); td != nil && q.droppedTerm > 0 {
		cloned := proto.Clone(env).(*pb.Envelope)
		cloned.GetTerminalData().DroppedPriorFrames = true
		cloned.GetTerminalData().DroppedCount += q.droppedTerm
		q.droppedTerm = 0
		env = cloned
	}

	if len(q.items) >= q.capacity {
		// First try evicting the oldest terminal.data frame.
		if idx := q.findOldestLocked("terminal.data"); idx >= 0 {
			q.removeAtLocked(idx)
			q.droppedTerm++
		} else if !IsCriticalEvent(env) {
			// If incoming frame itself is non-critical and queue is full, try evicting oldest non-critical.
			if idx := q.findOldestNonCriticalLocked(); idx >= 0 {
				q.removeAtLocked(idx)
				q.droppedOther++
			} else {
				q.droppedOther++
				return false
			}
		} else {
			// Incoming is critical: evict oldest non-critical if any; otherwise allow temporary headroom so critical events are NEVER dropped.
			if idx := q.findOldestNonCriticalLocked(); idx >= 0 {
				q.removeAtLocked(idx)
				q.droppedOther++
			}
		}
	}

	q.items = append(q.items, env)
	q.cond.Signal()
	return true
}

func (q *BoundedQueue) Pop() (*pb.Envelope, bool) {
	q.mu.Lock()
	defer q.mu.Unlock()
	for len(q.items) == 0 && !q.closed {
		q.cond.Wait()
	}
	if len(q.items) == 0 && q.closed {
		return nil, false
	}
	ev := q.items[0]
	copy(q.items, q.items[1:])
	q.items[len(q.items)-1] = nil
	q.items = q.items[:len(q.items)-1]
	return ev, true
}

func (q *BoundedQueue) Close() {
	q.mu.Lock()
	q.closed = true
	q.cond.Broadcast()
	q.mu.Unlock()
}

func (q *BoundedQueue) Stats() (queued int, droppedTerminal uint32, droppedOther uint32) {
	q.mu.Lock()
	defer q.mu.Unlock()
	return len(q.items), q.droppedTerm, q.droppedOther
}

func (q *BoundedQueue) findOldestLocked(eventType string) int {
	for i, it := range q.items {
		if it.Type == eventType {
			return i
		}
	}
	return -1
}

func (q *BoundedQueue) findOldestNonCriticalLocked() int {
	for i, it := range q.items {
		if !IsCriticalEvent(it) {
			return i
		}
	}
	return -1
}

func (q *BoundedQueue) removeAtLocked(idx int) {
	copy(q.items[idx:], q.items[idx+1:])
	q.items[len(q.items)-1] = nil
	q.items = q.items[:len(q.items)-1]
}

// SubscriptionFilter enforces live / summary / none subscription levels per session.
type SubscriptionFilter struct {
	mu              sync.Mutex
	levels          map[string]pb.SubscriptionLevel
	lastSummaryAt   map[string]time.Time
	summaryInterval time.Duration
}

func NewSubscriptionFilter() *SubscriptionFilter {
	return &SubscriptionFilter{
		levels:          map[string]pb.SubscriptionLevel{},
		lastSummaryAt:   map[string]time.Time{},
		summaryInterval: time.Second,
	}
}

func (f *SubscriptionFilter) SetLevel(sid string, level pb.SubscriptionLevel) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.levels[sid] = level
}

func (f *SubscriptionFilter) Level(sid string) pb.SubscriptionLevel {
	f.mu.Lock()
	defer f.mu.Unlock()
	if lvl, ok := f.levels[sid]; ok && lvl != pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_UNSPECIFIED {
		return lvl
	}
	return pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_LIVE
}

// Filter returns the envelope to send (possibly summarized) or nil if suppressed.
func (f *SubscriptionFilter) Filter(env *pb.Envelope) *pb.Envelope {
	if env == nil || env.Sid == "" {
		return env
	}
	f.mu.Lock()
	defer f.mu.Unlock()

	lvl := f.levels[env.Sid]
	if lvl == pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_UNSPECIFIED || lvl == pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_LIVE {
		return env
	}
	if lvl == pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_NONE {
		if env.Type == "command.ack" {
			return env
		}
		return nil
	}

	// Summary mode: always deliver critical status/approval/done/error events,
	// throttle message.delta to a 1-line preview at most once per summaryInterval,
	// and suppress noisy terminal.data / tool.call.output.
	if IsCriticalEvent(env) {
		return env
	}
	if env.Type == "message.delta" {
		now := time.Now()
		if last, ok := f.lastSummaryAt[env.Sid]; ok && now.Sub(last) < f.summaryInterval {
			return nil
		}
		f.lastSummaryAt[env.Sid] = now
		cloned := proto.Clone(env).(*pb.Envelope)
		line := strings.TrimSpace(cloned.GetMessageDelta().Text)
		if nl := strings.IndexByte(line, '\n'); nl >= 0 {
			line = line[:nl]
		}
		if len(line) > 120 {
			line = line[:120]
		}
		cloned.GetMessageDelta().Text = line
		return cloned
	}
	return nil
}
