package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/pocketide/pocketide/bridge/internal/automation"
	"github.com/pocketide/pocketide/bridge/internal/config"
	"github.com/pocketide/pocketide/bridge/internal/daemon"
	"github.com/pocketide/pocketide/bridge/internal/models"
)

func main() {
	cmd := "serve"
	args := os.Args[1:]
	if len(args) > 0 && args[0][0] != '-' {
		cmd = args[0]
		args = args[1:]
	}

	fs := flag.NewFlagSet(cmd, flag.ExitOnError)
	cfgPath := fs.String("config", config.DefaultConfigPath(), "path to ~/.pocketide/config.toml")
	tcpAddr := fs.String("tcp", "", "override TCP listen address")
	httpAddr := fs.String("http", "", "override HTTP/WS listen address")
	relayURL := fs.String("relay", "", "override zero-knowledge relay URL")
	_ = fs.Parse(args)

	cfg, err := config.Load(*cfgPath)
	if err != nil {
		log.Fatalf("load config: %v", err)
	}
	if *tcpAddr != "" {
		cfg.TCPAddr = *tcpAddr
	}
	if *httpAddr != "" {
		cfg.HTTPAddr = *httpAddr
	}
	if *relayURL != "" {
		cfg.RelayURL = *relayURL
	}

	switch cmd {
	case "version":
		fmt.Printf("pocketide-bridge %s\n", daemon.BridgeVersion)
	case "doctor":
		report := automation.RunDoctor(context.Background(), cfg.DataDir, cfg.RelayURL)
		b, _ := json.MarshalIndent(report, "", "  ")
		fmt.Println(string(b))
		if !report.Healthy {
			os.Exit(1)
		}
	case "models":
		reg := models.NewRegistry(cfg.DataDir + "/custom_models.json")
		list := reg.Refresh(context.Background(), true, cfg.CustomEndpoints)
		b, _ := json.MarshalIndent(list, "", "  ")
		fmt.Println(string(b))
	case "pair", "serve":
		srv, err := daemon.New(cfg)
		if err != nil {
			log.Fatalf("init bridge: %v", err)
		}
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		if err := srv.Start(ctx); err != nil {
			log.Fatalf("start bridge: %v", err)
		}
		offer := srv.Pairing().Offer(srv.TCPAddr(), cfg.RelayURL)
		fmt.Printf("pocketide-bridge %s ready\n", daemon.BridgeVersion)
		fmt.Printf("  TCP (LAN):     %s\n", srv.TCPAddr())
		fmt.Printf("  HTTP / WS:     http://%s\n", srv.HTTPAddr())
		fmt.Printf("  Pairing Code:  %s\n", offer.ShortCode)
		fmt.Printf("  QR URI:        %s\n", offer.QRURI)
		<-ctx.Done()
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Stop(shutdownCtx)
	default:
		fmt.Fprintf(os.Stderr, "unknown command %q (expected serve|pair|doctor|models|version)\n", cmd)
		os.Exit(2)
	}
}
