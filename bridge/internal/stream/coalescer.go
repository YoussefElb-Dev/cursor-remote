package stream

import (
	"sync"
	"time"

	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
	"google.golang.org/protobuf/proto"
)

const (
	DefaultCoalesceWindow = 8 * time.Millisecond
	DefaultCoalesceBytes  = 1024
)

// Coalescer merges adjacent message.delta or terminal.data events within an 8 ms window
// or 1 KB byte budget (whichever comes first) to keep SwiftUI at 120 Hz without losing ordering.
type Coalescer struct {
	mu       sync.Mutex
	window   time.Duration
	maxBytes int
	emit     func(*pb.Envelope)

	pending      *pb.Envelope
	pendingBytes int
	timer        *time.Timer
	closed       bool
}

func NewCoalescer(window time.Duration, maxBytes int, emit func(*pb.Envelope)) *Coalescer {
	if window <= 0 {
		window = DefaultCoalesceWindow
	}
	if maxBytes <= 0 {
		maxBytes = DefaultCoalesceBytes
	}
	return &Coalescer{
		window:   window,
		maxBytes: maxBytes,
		emit:     emit,
	}
}

func (c *Coalescer) Push(env *pb.Envelope) {
	c.mu.Lock()
	if c.closed {
		c.mu.Unlock()
		return
	}

	var toEmit []*pb.Envelope

	switch p := env.Payload.(type) {
	case *pb.Envelope_MessageDelta:
		if c.pending != nil {
			if prev, ok := c.pending.Payload.(*pb.Envelope_MessageDelta); ok &&
				c.pending.Sid == env.Sid &&
				prev.MessageDelta.MessageId == p.MessageDelta.MessageId &&
				prev.MessageDelta.Role == p.MessageDelta.Role {
				prev.MessageDelta.Text += p.MessageDelta.Text
				prev.MessageDelta.Coalesced = true
				if prev.MessageDelta.CoalescedCount == 0 {
					prev.MessageDelta.CoalescedCount = 1
				}
				addCount := p.MessageDelta.CoalescedCount
				if addCount == 0 {
					addCount = 1
				}
				prev.MessageDelta.CoalescedCount += addCount
				c.pendingBytes += len(p.MessageDelta.Text)
				if c.pendingBytes >= c.maxBytes {
					toEmit = append(toEmit, c.takePendingLocked())
				}
				c.mu.Unlock()
				for _, e := range toEmit {
					c.emit(e)
				}
				return
			}
			toEmit = append(toEmit, c.takePendingLocked())
		}
		cloned := proto.Clone(env).(*pb.Envelope)
		md := cloned.GetMessageDelta()
		if md.CoalescedCount == 0 {
			md.CoalescedCount = 1
		}
		c.pending = cloned
		c.pendingBytes = len(md.Text)
		if c.pendingBytes >= c.maxBytes {
			toEmit = append(toEmit, c.takePendingLocked())
		} else {
			c.armTimerLocked()
		}

	case *pb.Envelope_TerminalData:
		if c.pending != nil {
			if prev, ok := c.pending.Payload.(*pb.Envelope_TerminalData); ok &&
				c.pending.Sid == env.Sid &&
				prev.TerminalData.TerminalId == p.TerminalData.TerminalId &&
				prev.TerminalData.IsStderr == p.TerminalData.IsStderr {
				prev.TerminalData.Data = append(prev.TerminalData.Data, p.TerminalData.Data...)
				c.pendingBytes += len(p.TerminalData.Data)
				if c.pendingBytes >= c.maxBytes {
					toEmit = append(toEmit, c.takePendingLocked())
				}
				c.mu.Unlock()
				for _, e := range toEmit {
					c.emit(e)
				}
				return
			}
			toEmit = append(toEmit, c.takePendingLocked())
		}
		cloned := proto.Clone(env).(*pb.Envelope)
		c.pending = cloned
		c.pendingBytes = len(cloned.GetTerminalData().Data)
		if c.pendingBytes >= c.maxBytes {
			toEmit = append(toEmit, c.takePendingLocked())
		} else {
			c.armTimerLocked()
		}

	default:
		if c.pending != nil {
			toEmit = append(toEmit, c.takePendingLocked())
		}
		toEmit = append(toEmit, env)
	}

	c.mu.Unlock()
	for _, e := range toEmit {
		c.emit(e)
	}
}

func (c *Coalescer) Flush() {
	c.mu.Lock()
	ev := c.takePendingLocked()
	c.mu.Unlock()
	if ev != nil {
		c.emit(ev)
	}
}

func (c *Coalescer) Close() {
	c.mu.Lock()
	c.closed = true
	ev := c.takePendingLocked()
	c.mu.Unlock()
	if ev != nil {
		c.emit(ev)
	}
}

func (c *Coalescer) armTimerLocked() {
	if c.timer != nil {
		c.timer.Stop()
	}
	c.timer = time.AfterFunc(c.window, func() {
		c.Flush()
	})
}

func (c *Coalescer) takePendingLocked() *pb.Envelope {
	if c.timer != nil {
		c.timer.Stop()
		c.timer = nil
	}
	ev := c.pending
	c.pending = nil
	c.pendingBytes = 0
	return ev
}
