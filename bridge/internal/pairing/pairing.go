package pairing

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"sync"
	"time"

	pcrypto "github.com/pocketide/pocketide/bridge/internal/crypto"
)

var (
	ErrInvalidPairingCode = errors.New("invalid or expired pairing code")
	ErrDeviceRevoked      = errors.New("device has been revoked")
)

type PairedDevice struct {
	DeviceID   string `json:"device_id"`
	DeviceName string `json:"device_name"`
	PublicKey  string `json:"public_key_b64"`
	SASCode    string `json:"sas_code"`
	PairedAt   int64  `json:"paired_at_ms"`
	LastSeen   int64  `json:"last_seen_ms"`
	Revoked    bool   `json:"revoked"`
}

type PairingOffer struct {
	MachineID    string `json:"machine_id"`
	MachineName  string `json:"machine_name"`
	BridgePubB64 string `json:"bridge_pub_b64"`
	ShortCode    string `json:"short_code"`
	LANAddr      string `json:"lan_addr"`
	RelayURL     string `json:"relay_url,omitempty"`
	QRURI        string `json:"qr_uri"`
	ExpiresAtMs  int64  `json:"expires_at_ms"`
}

type Manager struct {
	mu           sync.RWMutex
	storePath    string
	machineID    string
	machineName  string
	bridgeKeys   *pcrypto.KeyPair
	activeCode   string
	codeExpires  time.Time
	devices      map[string]*PairedDevice
}

func NewManager(storePath, machineID, machineName string) (*Manager, error) {
	keys, err := pcrypto.GenerateX25519KeyPair()
	if err != nil {
		return nil, err
	}
	m := &Manager{
		storePath:   storePath,
		machineID:   machineID,
		machineName: machineName,
		bridgeKeys:  keys,
		devices:     map[string]*PairedDevice{},
	}
	m.load()
	m.RotatePairingCode()
	return m, nil
}

func (m *Manager) BridgeKeys() *pcrypto.KeyPair {
	return m.bridgeKeys
}

func (m *Manager) RotatePairingCode() string {
	var b [4]byte
	_, _ = rand.Read(b[:])
	code := fmt.Sprintf("%06d", binary.BigEndian.Uint32(b[:])%1_000_000)
	m.mu.Lock()
	m.activeCode = code
	m.codeExpires = time.Now().Add(10 * time.Minute)
	m.mu.Unlock()
	return code
}

func (m *Manager) Offer(lanAddr, relayURL string) PairingOffer {
	m.mu.RLock()
	code := m.activeCode
	exp := m.codeExpires
	m.mu.RUnlock()
	if time.Now().After(exp) {
		code = m.RotatePairingCode()
		exp = time.Now().Add(10 * time.Minute)
	}
	pubB64 := base64.StdEncoding.EncodeToString(m.bridgeKeys.Public)
	q := url.Values{}
	q.Set("mid", m.machineID)
	q.Set("name", m.machineName)
	q.Set("lan", lanAddr)
	if relayURL != "" {
		q.Set("relay", relayURL)
	}
	q.Set("pub", pubB64)
	q.Set("code", code)
	return PairingOffer{
		MachineID:    m.machineID,
		MachineName:  m.machineName,
		BridgePubB64: pubB64,
		ShortCode:    code,
		LANAddr:      lanAddr,
		RelayURL:     relayURL,
		QRURI:        "pocketide://pair?" + q.Encode(),
		ExpiresAtMs:  exp.UnixMilli(),
	}
}

// CompletePairing validates the short code, registers the phone's X25519 public key,
// and derives directional session keys + a matching 6-digit SAS verification code.
func (m *Manager) CompletePairing(deviceID, deviceName string, phonePub []byte, code string) (*PairedDevice, *pcrypto.DirectionalKeys, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if code != m.activeCode || time.Now().After(m.codeExpires) {
		return nil, nil, ErrInvalidPairingCode
	}
	keys, err := pcrypto.DeriveSessionKeys(m.bridgeKeys.Private, phonePub, m.bridgeKeys.Public, phonePub, []byte(code))
	if err != nil {
		return nil, nil, err
	}
	now := time.Now().UnixMilli()
	dev := &PairedDevice{
		DeviceID:   deviceID,
		DeviceName: deviceName,
		PublicKey:  base64.StdEncoding.EncodeToString(phonePub),
		SASCode:    keys.SASCode,
		PairedAt:   now,
		LastSeen:   now,
		Revoked:    false,
	}
	m.devices[deviceID] = dev
	m.saveLocked()
	return dev, keys, nil
}

func (m *Manager) AuthenticateDevice(deviceID string, ephemeralPub []byte) (*pcrypto.DirectionalKeys, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	dev, ok := m.devices[deviceID]
	if !ok || dev.Revoked {
		return nil, ErrDeviceRevoked
	}
	dev.LastSeen = time.Now().UnixMilli()
	keys, err := pcrypto.DeriveSessionKeys(m.bridgeKeys.Private, ephemeralPub, m.bridgeKeys.Public, ephemeralPub, []byte(deviceID))
	if err != nil {
		return nil, err
	}
	m.saveLocked()
	return keys, nil
}

func (m *Manager) ListDevices() []PairedDevice {
	m.mu.RLock()
	defer m.mu.RUnlock()
	out := make([]PairedDevice, 0, len(m.devices))
	for _, d := range m.devices {
		out = append(out, *d)
	}
	return out
}

func (m *Manager) RevokeDevice(deviceID string) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	dev, ok := m.devices[deviceID]
	if !ok {
		return false
	}
	dev.Revoked = true
	m.saveLocked()
	return true
}

// KillSwitch revokes all paired devices immediately (F126).
func (m *Manager) KillSwitch() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	count := 0
	for _, d := range m.devices {
		if !d.Revoked {
			d.Revoked = true
			count++
		}
	}
	m.saveLocked()
	return count
}

func (m *Manager) load() {
	if m.storePath == "" {
		return
	}
	raw, err := os.ReadFile(m.storePath)
	if err != nil {
		return
	}
	var list []*PairedDevice
	if err := json.Unmarshal(raw, &list); err != nil {
		return
	}
	for _, d := range list {
		if d.DeviceID != "" {
			m.devices[d.DeviceID] = d
		}
	}
}

func (m *Manager) saveLocked() {
	if m.storePath == "" {
		return
	}
	_ = os.MkdirAll(filepath.Dir(m.storePath), 0o700)
	list := make([]*PairedDevice, 0, len(m.devices))
	for _, d := range m.devices {
		list = append(list, d)
	}
	if b, err := json.MarshalIndent(list, "", "  "); err == nil {
		_ = os.WriteFile(m.storePath, b, 0o600)
	}
}
