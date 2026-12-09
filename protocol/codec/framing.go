package codec

import (
	"encoding/binary"
	"errors"
	"fmt"
	"io"

	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
)

const (
	FrameTagProtobuf  byte = 0x01
	FrameTagJSON      byte = 0x02
	FrameTagEncrypted byte = 0x03

	MaxFramePayloadBytes uint32 = 16 * 1024 * 1024 // 16 MiB cap
)

var (
	ErrFrameTooLarge = errors.New("frame exceeds maximum size")
	ErrEmptyFrame    = errors.New("empty frame")
	ErrUnknownTag    = errors.New("unknown frame encoding tag")
)

// EncodeEnvelopeFrame serializes an Envelope into [uint8 tag][payload] (used for WebSocket binary messages).
func EncodeEnvelopeFrame(env *pb.Envelope, tag byte) ([]byte, error) {
	var body []byte
	var err error
	switch tag {
	case FrameTagProtobuf:
		body, err = MarshalProtobuf(env)
	case FrameTagJSON:
		body, err = MarshalJSON(env)
	default:
		return nil, fmt.Errorf("%w: 0x%02x", ErrUnknownTag, tag)
	}
	if err != nil {
		return nil, err
	}
	if uint32(len(body)+1) > MaxFramePayloadBytes {
		return nil, ErrFrameTooLarge
	}
	out := make([]byte, 1+len(body))
	out[0] = tag
	copy(out[1:], body)
	return out, nil
}

// DecodeEnvelopeFrame parses a [uint8 tag][payload] buffer into an Envelope.
func DecodeEnvelopeFrame(frame []byte) (*pb.Envelope, byte, error) {
	if len(frame) < 2 {
		return nil, 0, ErrEmptyFrame
	}
	if uint32(len(frame)) > MaxFramePayloadBytes {
		return nil, 0, ErrFrameTooLarge
	}
	tag := frame[0]
	body := frame[1:]
	switch tag {
	case FrameTagProtobuf:
		env, err := UnmarshalProtobuf(body)
		return env, tag, err
	case FrameTagJSON:
		env, err := UnmarshalJSON(body)
		return env, tag, err
	default:
		return nil, tag, fmt.Errorf("%w: 0x%02x", ErrUnknownTag, tag)
	}
}

// WriteStreamFrame writes a 5-byte length-prefixed frame: [uint32_be len][uint8 tag][payload].
func WriteStreamFrame(w io.Writer, env *pb.Envelope, tag byte) error {
	framed, err := EncodeEnvelopeFrame(env, tag)
	if err != nil {
		return err
	}
	var hdr [4]byte
	binary.BigEndian.PutUint32(hdr[:], uint32(len(framed)))
	if _, err := w.Write(hdr[:]); err != nil {
		return err
	}
	_, err = w.Write(framed)
	return err
}

// ReadStreamFrame reads a 5-byte length-prefixed frame from a stream.
func ReadStreamFrame(r io.Reader) (*pb.Envelope, byte, error) {
	var hdr [4]byte
	if _, err := io.ReadFull(r, hdr[:]); err != nil {
		return nil, 0, err
	}
	frameLen := binary.BigEndian.Uint32(hdr[:])
	if frameLen < 2 {
		return nil, 0, ErrEmptyFrame
	}
	if frameLen > MaxFramePayloadBytes {
		return nil, 0, ErrFrameTooLarge
	}
	buf := make([]byte, frameLen)
	if _, err := io.ReadFull(r, buf); err != nil {
		return nil, 0, err
	}
	return DecodeEnvelopeFrame(buf)
}
