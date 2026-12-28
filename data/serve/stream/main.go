package main

import (
	"bytes"
	"crypto/rand"
	"crypto/sha512"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"io"
	"log"
	"net/http"
	"os"
	"os/exec"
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
	listen := flag.String("listen", "", "HTTP address")
	file := flag.String("keys", "", "host keys file")
	binary := flag.String("mediamtx", "", "MediaMTX executable")
	config := flag.String("config", "", "MediaMTX JSON config")
	idle := flag.Duration("idle", 10*time.Minute, "publisher grace period")
	webDir := flag.String("web-dir", "", "serve local UI files instead of embedded assets")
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

	// One systemd cgroup: neither process can outlive the other's room state.
	relay := &media{api: "http://" + cfg.APIAddress, signal: "http://" + cfg.WebRTCAddress, secret: rand.Text(), signingKey: rand.Text()}
	child := exec.Command(*binary, *config)
	child.Env = append(os.Environ(), "MTX_AUTHINTERNALUSERS_0_PASS="+relay.secret)
	child.Stdout = os.Stdout
	child.Stderr = os.Stderr
	if err := child.Start(); err != nil {
		log.Fatal(err)
	}
	go func() { log.Fatalf("MediaMTX exited: %v", child.Wait()) }()
	for i := 0; ; i++ {
		_, err := relay.paths()
		if err == nil {
			break
		}
		if i >= 50 {
			log.Fatalf("MediaMTX API unavailable: %v", err)
		}
		time.Sleep(100 * time.Millisecond)
	}
	app := newApp(keys, relay, *idle)
	app.webDir = *webDir
	go func() {
		for now := range time.Tick(2 * time.Second) {
			if err := app.refresh(now); err != nil {
				log.Fatalf("MediaMTX reconciliation failed: %v", err)
			}
		}
	}()
	server := http.Server{Addr: *listen, Handler: app, ReadTimeout: 10 * time.Second, WriteTimeout: 30 * time.Second, IdleTimeout: 60 * time.Second, MaxHeaderBytes: 16384}
	log.Fatal(server.ListenAndServe())
}
