package main

import (
	"context"
	"flag"
	"fmt"
	"log"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/pocketide/pocketide/bridge/internal/mockbridge"
	"github.com/pocketide/pocketide/protocol/codec"
)

func main() {
	tcpAddr := flag.String("tcp", "127.0.0.1:49100", "length-prefixed TCP listen address")
	wsAddr := flag.String("ws", "127.0.0.1:49101", "WebSocket listen address (/ws)")
	streamPath := flag.String("stream", "protocol/fixtures/streams/sample-coding-session.ndjson", "recorded NDJSON stream to replay")
	interval := flag.Duration("interval", 40*time.Millisecond, "delay between replayed events")
	logDir := flag.String("log-dir", "", "optional directory for append-only session resume logs")
	framing := flag.String("framing", "protobuf", "default framing mode: protobuf or json")
	flag.Parse()

	tag := codec.FrameTagProtobuf
	if *framing == "json" {
		tag = codec.FrameTagJSON
	}

	srv := mockbridge.NewServer(mockbridge.Config{
		TCPAddr:        *tcpAddr,
		WSAddr:         *wsAddr,
		LogDir:         *logDir,
		ReplayInterval: *interval,
		DefaultFraming: tag,
	})

	n, err := srv.LoadRecordedStream(*streamPath)
	if err != nil {
		log.Fatalf("load stream %s: %v", *streamPath, err)
	}
	if err := srv.Start(); err != nil {
		log.Fatalf("start mock bridge: %v", err)
	}

	fmt.Fprintf(os.Stdout, "pocketide-mock-bridge ready | tcp=%s ws=ws://%s/ws | loaded=%d events (%s)\n",
		srv.TCPAddr(), srv.WSAddr(), n, *streamPath)

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, os.Interrupt, syscall.SIGTERM)
	<-sigCh

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	_ = srv.Stop(ctx)
}
