package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha512"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"io"
	"log"
	"log/slog"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/exec"
	"os/signal"
	"syscall"
	"time"
)

type hostKeys map[[sha512.Size]byte]string

// Read members individually: decoding into a map would silently overwrite
// duplicate labels. Keep only token digests and administrative labels.
func loadKeys(data []byte) (hostKeys, error) {
	dec := json.NewDecoder(bytes.NewReader(data))
	take := func(want any) bool {
		v, err := dec.Token()
		return err == nil && v == want
	}
	invalid := errors.New("invalid host keys")
	if !take(json.Delim('{')) || !take("keys") || !take(json.Delim('{')) {
		return nil, invalid
	}
	keys := hostKeys{}
	ids := map[string]bool{}
	for dec.More() {
		label, err := dec.Token()
		id, ok := label.(string)
		var encoded string
		if err != nil || !ok || id == "" || ids[id] || dec.Decode(&encoded) != nil || len(encoded) != sha512.Size*2 {
			return nil, invalid
		}
		var digest [sha512.Size]byte
		if _, err := hex.Decode(digest[:], []byte(encoded)); err != nil || keys[digest] != "" {
			return nil, invalid
		}
		keys[digest] = id
		ids[id] = true
	}
	if len(keys) == 0 || !take(json.Delim('}')) || !take(json.Delim('}')) || dec.Decode(new(any)) != io.EOF {
		return nil, invalid
	}
	return keys, nil
}

func main() {
	slog.SetDefault(slog.New(slog.NewJSONHandler(os.Stderr, nil)))
	listen := flag.String("listen", "", "HTTP address")
	file := flag.String("keys", "", "host keys file")
	binary := flag.String("mediamtx", "", "MediaMTX executable")
	config := flag.String("config", "", "MediaMTX JSON config")
	idle := flag.Duration("idle", 10*time.Minute, "publisher grace period")
	webDir := flag.String("web-dir", "", "serve local UI files instead of embedded assets")
	proxy := flag.String("proxy", "", "trusted X-Real-IP peer")
	flag.Parse()
	raw, err := os.ReadFile(*file)
	if err != nil {
		log.Fatal(err)
	}
	keys, err := loadKeys(raw)
	if err != nil {
		log.Fatal(err)
	}
	var cfg struct{ APIAddress, WebRTCAddress string }
	raw, err = os.ReadFile(*config)
	if err != nil || json.Unmarshal(raw, &cfg) != nil || cfg.APIAddress == "" || cfg.WebRTCAddress == "" || *listen == "" || *idle <= 0 {
		log.Fatal("invalid stream configuration")
	}

	relay := &media{api: "http://" + cfg.APIAddress, signal: "http://" + cfg.WebRTCAddress, secret: rand.Text(), signingKey: rand.Text()}
	app := newApp(keys, relay, *idle)
	app.webDir = *webDir
	if *proxy != "" {
		app.proxy, err = netip.ParseAddr(*proxy)
		if err != nil {
			log.Fatal("invalid proxy address")
		}
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err := app.run(ctx, *listen, *binary, *config); err != nil {
		log.Fatal(err)
	}
}

// The preview has no systemd cgroup. Reap the relay on every return path.
func (a *app) run(ctx context.Context, listen, binary, config string) error {
	ln, err := net.Listen("tcp", listen)
	if err != nil {
		return err
	}
	defer ln.Close()
	child := exec.Command(binary, config)
	child.Env = []string{"MTX_AUTHINTERNALUSERS_0_PASS=" + a.relay.secret}
	// Relay output includes private paths and candidate addresses. Report
	// its lifecycle here instead of forwarding unfiltered child logs.
	if err := child.Start(); err != nil {
		return err
	}
	exited := make(chan struct{})
	go func() { child.Wait(); close(exited) }()
	defer func() {
		child.Process.Kill()
		<-exited
	}()
	for i := 0; ; i++ {
		if _, err := a.relay.paths(); err == nil {
			break
		}
		if i >= 50 {
			return errors.New("MediaMTX API unavailable")
		}
		select {
		case <-ctx.Done():
			return nil
		case <-exited:
			return errors.New("MediaMTX exited during startup")
		case <-time.After(100 * time.Millisecond):
		}
	}
	server := http.Server{Handler: a, ReadTimeout: 10 * time.Second, WriteTimeout: 30 * time.Second, IdleTimeout: 60 * time.Second, MaxHeaderBytes: 16384}
	defer server.Close()
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	go func() {
		for {
			select {
			case <-ctx.Done():
				return
			case paths := <-a.samples:
				a.sample(paths)
			}
		}
	}()
	served := make(chan error, 1)
	go func() { served <- server.Serve(ln) }()
	tick := time.NewTicker(2 * time.Second)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return nil
		case <-exited:
			return errors.New("MediaMTX exited")
		case err := <-served:
			return err
		case <-a.fatal:
			return errors.New("relay path cleanup failed")
		case now := <-tick.C:
			if err := a.refresh(now); err != nil {
				return errors.New("relay reconciliation failed")
			}
		}
	}
}
