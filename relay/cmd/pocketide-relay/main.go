package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"flag"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/pocketide/pocketide/relay/router"
)

func main() {
	addr := flag.String("addr", envOr("POCKETIDE_RELAY_ADDR", ":8443"), "listen address")
	tlsCert := flag.String("tls-cert", os.Getenv("POCKETIDE_TLS_CERT"), "path to TLS certificate PEM (optional)")
	tlsKey := flag.String("tls-key", os.Getenv("POCKETIDE_TLS_KEY"), "path to TLS private key PEM (optional)")
	clientCA := flag.String("tls-client-ca", os.Getenv("POCKETIDE_TLS_CLIENT_CA"), "optional client CA PEM for mTLS")
	flag.Parse()

	logger := log.New(os.Stdout, "[pocketide-relay] ", log.LstdFlags)
	r := router.New(logger)

	srv := &http.Server{
		Addr:              *addr,
		Handler:           r.Handler(),
		ReadHeaderTimeout: 10 * time.Second,
	}

	if *tlsCert != "" && *tlsKey != "" {
		tlsCfg := &tls.Config{
			MinVersion: tls.VersionTLS13,
		}
		if *clientCA != "" {
			caPEM, err := os.ReadFile(*clientCA)
			if err != nil {
				logger.Fatalf("read client CA: %v", err)
			}
			pool := x509.NewCertPool()
			if !pool.AppendCertsFromPEM(caPEM) {
				logger.Fatalf("invalid client CA PEM")
			}
			tlsCfg.ClientCAs = pool
			tlsCfg.ClientAuth = tls.RequireAndVerifyClientCert
		}
		srv.TLSConfig = tlsCfg
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	go func() {
		logger.Printf("zero-knowledge relay listening on %s (tls=%v)", *addr, srv.TLSConfig != nil)
		var err error
		if srv.TLSConfig != nil {
			err = srv.ListenAndServeTLS(*tlsCert, *tlsKey)
		} else {
			err = srv.ListenAndServe()
		}
		if err != nil && err != http.ErrServerClosed {
			logger.Fatalf("listen failed: %v", err)
		}
	}()

	<-ctx.Done()
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_ = srv.Shutdown(shutdownCtx)
	logger.Printf("relay stopped")
}

func envOr(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}
