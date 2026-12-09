package crypto

import (
	"crypto/ecdh"
	"crypto/rand"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"sync"

	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
	"golang.org/x/crypto/chacha20poly1305"
	"golang.org/x/crypto/hkdf"
	"google.golang.org/protobuf/proto"
)

const (
	DirectionBridgeToPhone uint32 = 1
	DirectionPhoneToBridge uint32 = 2

	replayWindowSize uint64 = 64
)

var (
	ErrReplayDetected    = errors.New("replayed or regressed frame sequence number")
	ErrInvalidCiphertext = errors.New("AEAD authentication failed")
	ErrInvalidDirection  = errors.New("invalid frame direction")
)

type KeyPair struct {
	Private *ecdh.PrivateKey
	Public  []byte
}

func GenerateX25519KeyPair() (*KeyPair, error) {
	priv, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		return nil, fmt.Errorf("generate x25519 key: %w", err)
	}
	return &KeyPair{
		Private: priv,
		Public:  priv.PublicKey().Bytes(),
	}, nil
}

func ParsePrivateKey(raw []byte) (*KeyPair, error) {
	priv, err := ecdh.X25519().NewPrivateKey(raw)
	if err != nil {
		return nil, fmt.Errorf("parse x25519 private key: %w", err)
	}
	return &KeyPair{Private: priv, Public: priv.PublicKey().Bytes()}, nil
}

// VerificationCode derives a 6-digit Short Authentication String (SAS) from both public keys
// and an optional pairing nonce/transcript so both screens display an identical code.
func VerificationCode(bridgePub, phonePub, transcript []byte) string {
	h := sha256.New()
	h.Write([]byte("pocketide-sas-v1"))
	h.Write(bridgePub)
	h.Write(phonePub)
	h.Write(transcript)
	digest := h.Sum(nil)
	val := binary.BigEndian.Uint32(digest[:4]) % 1_000_000
	return fmt.Sprintf("%06d", val)
}

type DirectionalKeys struct {
	BridgeToPhone []byte
	PhoneToBridge []byte
	SASCode       string
}

// DeriveSessionKeys runs X25519 ECDH + HKDF-SHA256 to derive independent directional keys
// and a matching 6-digit SAS verification code.
func DeriveSessionKeys(localPriv *ecdh.PrivateKey, remotePubBytes, bridgePub, phonePub, transcript []byte) (*DirectionalKeys, error) {
	remotePub, err := ecdh.X25519().NewPublicKey(remotePubBytes)
	if err != nil {
		return nil, fmt.Errorf("invalid remote x25519 public key: %w", err)
	}
	shared, err := localPriv.ECDH(remotePub)
	if err != nil {
		return nil, fmt.Errorf("x25519 ecdh: %w", err)
	}

	saltH := sha256.New()
	saltH.Write(bridgePub)
	saltH.Write(phonePub)
	saltH.Write(transcript)
	salt := saltH.Sum(nil)

	kdfB2P := hkdf.New(sha256.New, shared, salt, []byte("pocketide-v1-b2p"))
	kdfP2B := hkdf.New(sha256.New, shared, salt, []byte("pocketide-v1-p2b"))

	b2p := make([]byte, chacha20poly1305.KeySize)
	p2b := make([]byte, chacha20poly1305.KeySize)
	if _, err := io.ReadFull(kdfB2P, b2p); err != nil {
		return nil, err
	}
	if _, err := io.ReadFull(kdfP2B, p2b); err != nil {
		return nil, err
	}

	return &DirectionalKeys{
		BridgeToPhone: b2p,
		PhoneToBridge: p2b,
		SASCode:       VerificationCode(bridgePub, phonePub, transcript),
	}, nil
}

// SessionCipher provides authenticated ChaCha20-Poly1305 encryption with seq-bound AAD
// and sliding-window replay protection.
type SessionCipher struct {
	mu             sync.Mutex
	sendDir        uint32
	recvDir        uint32
	keyEpoch       uint32
	sendAEAD       interface{ Seal(dst, nonce, plaintext, additionalData []byte) []byte }
	recvAEAD       interface{ Open(dst, nonce, ciphertext, additionalData []byte) ([]byte, error) }
	sendSeq        uint64
	maxRecvSeq     uint64
	recvBitmap     uint64
	hasRecv        bool
}

func NewSessionCipher(keys *DirectionalKeys, isBridge bool, keyEpoch uint32) (*SessionCipher, error) {
	var sendKey, recvKey []byte
	var sendDir, recvDir uint32
	if isBridge {
		sendKey, recvKey = keys.BridgeToPhone, keys.PhoneToBridge
		sendDir, recvDir = DirectionBridgeToPhone, DirectionPhoneToBridge
	} else {
		sendKey, recvKey = keys.PhoneToBridge, keys.BridgeToPhone
		sendDir, recvDir = DirectionPhoneToBridge, DirectionBridgeToPhone
	}
	sendAEAD, err := chacha20poly1305.New(sendKey)
	if err != nil {
		return nil, err
	}
	recvAEAD, err := chacha20poly1305.New(recvKey)
	if err != nil {
		return nil, err
	}
	return &SessionCipher{
		sendDir:  sendDir,
		recvDir:  recvDir,
		keyEpoch: keyEpoch,
		sendAEAD: sendAEAD,
		recvAEAD: recvAEAD,
	}, nil
}

func buildNonce(keyEpoch uint32, seq uint64) [chacha20poly1305.NonceSize]byte {
	var nonce [chacha20poly1305.NonceSize]byte
	binary.BigEndian.PutUint32(nonce[0:4], keyEpoch)
	binary.BigEndian.PutUint64(nonce[4:12], seq)
	return nonce
}

func buildAAD(v uint32, direction uint32, sid string, seq uint64) []byte {
	aad := make([]byte, 4+1+len(sid)+8)
	binary.BigEndian.PutUint32(aad[0:4], v)
	aad[4] = byte(direction)
	copy(aad[5:5+len(sid)], sid)
	binary.BigEndian.PutUint64(aad[5+len(sid):], seq)
	return aad
}

// SealEnvelope encrypts an Envelope into an EncryptedFrame binding (v, direction, sid, seq) into AAD.
func (c *SessionCipher) SealEnvelope(env *pb.Envelope) (*pb.EncryptedFrame, error) {
	plain, err := proto.Marshal(env)
	if err != nil {
		return nil, err
	}
	c.mu.Lock()
	c.sendSeq++
	frameSeq := c.sendSeq
	keyEpoch := c.keyEpoch
	dir := c.sendDir
	c.mu.Unlock()

	v := env.V
	if v == 0 {
		v = 1
	}
	nonce := buildNonce(keyEpoch, frameSeq)
	aad := buildAAD(v, dir, env.Sid, frameSeq)
	ciphertext := c.sendAEAD.Seal(nil, nonce[:], plain, aad)

	return &pb.EncryptedFrame{
		V:          v,
		Sid:        env.Sid,
		Seq:        frameSeq,
		Direction:  dir,
		KeyEpoch:   keyEpoch,
		Ciphertext: ciphertext,
	}, nil
}

// OpenEnvelope decrypts and authenticates an EncryptedFrame and rejects replays.
func (c *SessionCipher) OpenEnvelope(frame *pb.EncryptedFrame) (*pb.Envelope, error) {
	if frame == nil {
		return nil, ErrInvalidCiphertext
	}
	if frame.Direction != c.recvDir {
		return nil, ErrInvalidDirection
	}

	nonce := buildNonce(frame.KeyEpoch, frame.Seq)
	aad := buildAAD(frame.V, frame.Direction, frame.Sid, frame.Seq)
	plain, err := c.recvAEAD.Open(nil, nonce[:], frame.Ciphertext, aad)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrInvalidCiphertext, err)
	}

	// Verify replay window only after AEAD authentication succeeds.
	c.mu.Lock()
	if err := c.checkAndRecordReplayLocked(frame.Seq); err != nil {
		c.mu.Unlock()
		return nil, err
	}
	c.mu.Unlock()

	var env pb.Envelope
	if err := proto.Unmarshal(plain, &env); err != nil {
		return nil, fmt.Errorf("unmarshal decrypted envelope: %w", err)
	}
	return &env, nil
}

func (c *SessionCipher) checkAndRecordReplayLocked(seq uint64) error {
	if seq == 0 {
		return ErrReplayDetected
	}
	if !c.hasRecv {
		c.hasRecv = true
		c.maxRecvSeq = seq
		c.recvBitmap = 1
		return nil
	}
	if seq > c.maxRecvSeq {
		shift := seq - c.maxRecvSeq
		if shift >= replayWindowSize {
			c.recvBitmap = 1
		} else {
			c.recvBitmap = (c.recvBitmap << shift) | 1
		}
		c.maxRecvSeq = seq
		return nil
	}
	diff := c.maxRecvSeq - seq
	if diff >= replayWindowSize {
		return ErrReplayDetected
	}
	mask := uint64(1) << diff
	if c.recvBitmap&mask != 0 {
		return ErrReplayDetected
	}
	c.recvBitmap |= mask
	return nil
}
