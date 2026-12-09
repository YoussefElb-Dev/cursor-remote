package router

import (
	"encoding/json"
	"log"
	"net/http"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/gorilla/websocket"
)

const (
	maxRelayFrameBytes = 16*1024*1024 + 4096
	sendQueueCapacity  = 256
	writeWait          = 10 * time.Second
	pongWait           = 60 * time.Second
	pingPeriod         = 25 * time.Second
)

// Stats reports zero-knowledge operational metrics (no payload inspection).
type Stats struct {
	ActiveBridges   int    `json:"active_bridges"`
	ActiveClients   int    `json:"active_clients"`
	ForwardedFrames uint64 `json:"forwarded_frames"`
	ForwardedBytes  uint64 `json:"forwarded_bytes"`
	DroppedFrames   uint64 `json:"dropped_frames"`
	ZeroKnowledge   bool   `json:"zero_knowledge"`
}

type peerConn struct {
	id     string
	conn   *websocket.Conn
	sendCh chan []byte
	closed atomic.Bool
}

func newPeerConn(id string, conn *websocket.Conn) *peerConn {
	return &peerConn{
		id:     id,
		conn:   conn,
		sendCh: make(chan []byte, sendQueueCapacity),
	}
}

func (p *peerConn) enqueue(frame []byte) bool {
	if p.closed.Load() {
		return false
	}
	select {
	case p.sendCh <- frame:
		return true
	default:
		return false
	}
}

func (p *peerConn) close() {
	if p.closed.CompareAndSwap(false, true) {
		close(p.sendCh)
		_ = p.conn.Close()
	}
}

func (p *peerConn) writeLoop() {
	ticker := time.NewTicker(pingPeriod)
	defer func() {
		ticker.Stop()
		p.close()
	}()
	for {
		select {
		case frame, ok := <-p.sendCh:
			_ = p.conn.SetWriteDeadline(time.Now().Add(writeWait))
			if !ok {
				_ = p.conn.WriteMessage(websocket.CloseMessage, []byte{})
				return
			}
			if err := p.conn.WriteMessage(websocket.BinaryMessage, frame); err != nil {
				return
			}
		case <-ticker.C:
			_ = p.conn.SetWriteDeadline(time.Now().Add(writeWait))
			if err := p.conn.WriteMessage(websocket.PingMessage, nil); err != nil {
				return
			}
		}
	}
}

type machineRoom struct {
	bridge  *peerConn
	clients map[string]*peerConn
}

// Router is a stateless, zero-knowledge WebSocket ciphertext relay.
// It forwards opaque binary frames strictly between bridge and mobile peers
// without decrypting, inspecting, storing, or logging payload bytes.
type Router struct {
	mu       sync.RWMutex
	rooms    map[string]*machineRoom
	upgrader websocket.Upgrader
	logger   *log.Logger

	forwardedFrames atomic.Uint64
	forwardedBytes  atomic.Uint64
	droppedFrames   atomic.Uint64

	// Optional wire observer for automated ciphertext-only test assertions.
	onWireFrame func(direction, machineID string, frame []byte)
}

// New creates a new stateless zero-knowledge relay router.
func New(logger *log.Logger) *Router {
	return &Router{
		rooms:  make(map[string]*machineRoom),
		logger: logger,
		upgrader: websocket.Upgrader{
			ReadBufferSize:  64 * 1024,
			WriteBufferSize: 64 * 1024,
			CheckOrigin:     func(*http.Request) bool { return true },
		},
	}
}

// SetWireObserver attaches an optional callback used in tests to verify ciphertext-only forwarding.
func (r *Router) SetWireObserver(fn func(direction, machineID string, frame []byte)) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.onWireFrame = fn
}

// Handler returns the HTTP handler for the relay.
func (r *Router) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", r.handleHealthz)
	mux.HandleFunc("/stats", r.handleStats)
	mux.HandleFunc("/ws/bridge", r.handleBridgeWS)
	mux.HandleFunc("/ws/client", r.handleClientWS)
	mux.HandleFunc("/v1/wake", r.handleWake)
	return mux
}

// Stats returns aggregate counts without any session payload data.
func (r *Router) Stats() Stats {
	r.mu.RLock()
	defer r.mu.RUnlock()
	s := Stats{
		ForwardedFrames: r.forwardedFrames.Load(),
		ForwardedBytes:  r.forwardedBytes.Load(),
		DroppedFrames:   r.droppedFrames.Load(),
		ZeroKnowledge:   true,
	}
	for _, room := range r.rooms {
		if room.bridge != nil {
			s.ActiveBridges++
		}
		s.ActiveClients += len(room.clients)
	}
	return s
}

func (r *Router) handleHealthz(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"status":         "ok",
		"service":        "pocketide-relay",
		"zero_knowledge": true,
	})
}

func (r *Router) handleStats(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(r.Stats())
}

// handleWake accepts minimal, code-free wake notifications (max 1 KB) for APNs dispatch.
func (r *Router) handleWake(w http.ResponseWriter, req *http.Request) {
	if req.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	req.Body = http.MaxBytesReader(w, req.Body, 1024)
	var payload struct {
		MachineID string `json:"machine_id"`
		DeviceID  string `json:"device_id"`
		Category  string `json:"category"`
	}
	if err := json.NewDecoder(req.Body).Decode(&payload); err != nil {
		http.Error(w, "invalid wake payload", http.StatusBadRequest)
		return
	}
	if strings.TrimSpace(payload.MachineID) == "" || strings.TrimSpace(payload.Category) == "" {
		http.Error(w, "machine_id and category required", http.StatusBadRequest)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"accepted": true,
		"category": payload.Category,
	})
}

func (r *Router) getOrCreateRoomLocked(machineID string) *machineRoom {
	room, ok := r.rooms[machineID]
	if !ok {
		room = &machineRoom{
			clients: make(map[string]*peerConn),
		}
		r.rooms[machineID] = room
	}
	return room
}

func (r *Router) cleanupRoomLocked(machineID string) {
	room, ok := r.rooms[machineID]
	if !ok {
		return
	}
	if room.bridge == nil && len(room.clients) == 0 {
		delete(r.rooms, machineID)
	}
}

func (r *Router) handleBridgeWS(w http.ResponseWriter, req *http.Request) {
	machineID := strings.TrimSpace(req.URL.Query().Get("machine_id"))
	if machineID == "" {
		http.Error(w, "machine_id is required", http.StatusBadRequest)
		return
	}
	channelKey := machineID
	if devID := strings.TrimSpace(req.URL.Query().Get("device_id")); devID != "" {
		channelKey = machineID + ":" + devID
	}

	conn, err := r.upgrader.Upgrade(w, req, nil)
	if err != nil {
		return
	}
	conn.SetReadLimit(maxRelayFrameBytes)
	_ = conn.SetReadDeadline(time.Now().Add(pongWait))
	conn.SetPongHandler(func(string) error {
		return conn.SetReadDeadline(time.Now().Add(pongWait))
	})

	peer := newPeerConn(channelKey, conn)
	r.mu.Lock()
	room := r.getOrCreateRoomLocked(channelKey)
	if room.bridge != nil {
		room.bridge.close()
	}
	room.bridge = peer
	r.mu.Unlock()

	go peer.writeLoop()
	defer func() {
		r.mu.Lock()
		if cur, ok := r.rooms[channelKey]; ok && cur.bridge == peer {
			cur.bridge = nil
			r.cleanupRoomLocked(channelKey)
		}
		r.mu.Unlock()
		peer.close()
	}()

	for {
		msgType, data, err := conn.ReadMessage()
		if err != nil {
			return
		}
		if msgType != websocket.BinaryMessage {
			continue
		}
		r.forwardBridgeToClients(channelKey, data)
	}
}

func (r *Router) handleClientWS(w http.ResponseWriter, req *http.Request) {
	machineID := strings.TrimSpace(req.URL.Query().Get("machine_id"))
	deviceID := strings.TrimSpace(req.URL.Query().Get("device_id"))
	if machineID == "" || deviceID == "" {
		http.Error(w, "machine_id and device_id are required", http.StatusBadRequest)
		return
	}
	channelKey := machineID
	if strings.EqualFold(req.URL.Query().Get("scoped"), "1") {
		channelKey = machineID + ":" + deviceID
	}

	conn, err := r.upgrader.Upgrade(w, req, nil)
	if err != nil {
		return
	}
	conn.SetReadLimit(maxRelayFrameBytes)
	_ = conn.SetReadDeadline(time.Now().Add(pongWait))
	conn.SetPongHandler(func(string) error {
		return conn.SetReadDeadline(time.Now().Add(pongWait))
	})

	peer := newPeerConn(deviceID, conn)
	r.mu.Lock()
	room := r.getOrCreateRoomLocked(channelKey)
	if old, ok := room.clients[deviceID]; ok {
		old.close()
	}
	room.clients[deviceID] = peer
	r.mu.Unlock()

	go peer.writeLoop()
	defer func() {
		r.mu.Lock()
		if cur, ok := r.rooms[channelKey]; ok {
			if cur.clients[deviceID] == peer {
				delete(cur.clients, deviceID)
			}
			r.cleanupRoomLocked(channelKey)
		}
		r.mu.Unlock()
		peer.close()
	}()

	for {
		msgType, data, err := conn.ReadMessage()
		if err != nil {
			return
		}
		if msgType != websocket.BinaryMessage {
			continue
		}
		r.forwardClientToBridge(channelKey, data)
	}
}

func (r *Router) forwardBridgeToClients(channelKey string, frame []byte) {
	r.mu.RLock()
	room := r.rooms[channelKey]
	observer := r.onWireFrame
	var targets []*peerConn
	if room != nil {
		for _, c := range room.clients {
			targets = append(targets, c)
		}
	}
	r.mu.RUnlock()

	if observer != nil {
		observer("bridge_to_client", channelKey, frame)
	}
	for _, c := range targets {
		if c.enqueue(frame) {
			r.forwardedFrames.Add(1)
			r.forwardedBytes.Add(uint64(len(frame)))
		} else {
			r.droppedFrames.Add(1)
		}
	}
}

func (r *Router) forwardClientToBridge(channelKey string, frame []byte) {
	r.mu.RLock()
	room := r.rooms[channelKey]
	observer := r.onWireFrame
	var target *peerConn
	if room != nil {
		target = room.bridge
	}
	r.mu.RUnlock()

	if observer != nil {
		observer("client_to_bridge", channelKey, frame)
	}
	if target == nil {
		r.droppedFrames.Add(1)
		return
	}
	if target.enqueue(frame) {
		r.forwardedFrames.Add(1)
		r.forwardedBytes.Add(uint64(len(frame)))
	} else {
		r.droppedFrames.Add(1)
	}
}
