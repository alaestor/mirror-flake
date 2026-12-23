package main

import (
	"errors"
	"io"
	"net"
	"net/http"
	"strings"
	"testing"
	"time"
)

func TestBlockedSocketWrite(t *testing.T) {
	a, b := net.Pipe()
	defer a.Close()
	defer b.Close()
	guard := time.AfterFunc(2*time.Second, func() { b.Close() })
	defer guard.Stop()
	_, err := (writeConn{a, 50 * time.Millisecond}).Write([]byte("data"))
	var netErr net.Error
	if !errors.As(err, &netErr) || !netErr.Timeout() {
		t.Fatalf("expected write timeout, got %v", err)
	}
}

func serveFixture(t *testing.T, g *Gateway) string {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	s := g.server()
	done := make(chan error, 1)
	go func() { done <- s.Serve(gatewayListener{l}) }()
	t.Cleanup(func() {
		s.Close()
		if err := <-done; !errors.Is(err, http.ErrServerClosed) {
			t.Error(err)
		}
	})
	return "http://" + l.Addr().String() + "/v1/responses"
}

func TestStreamCapacity(t *testing.T) {
	for _, mode := range []string{"idle", "disconnect", "active"} {
		t.Run(mode, func(t *testing.T) {
			done := make(chan struct{})
			g := fixtureGateway(t, func(w http.ResponseWriter, r *http.Request) {
				io.Copy(io.Discard, r.Body)
				if r.Header.Get("Accept") != "text/event-stream" {
					io.WriteString(w, "ok")
					return
				}
				defer close(done)
				w.Header().Set("Content-Type", "text/event-stream")
				io.WriteString(w, "data: first\n\n")
				w.(http.Flusher).Flush()
				if mode == "active" {
					for i := 0; i < 8; i++ {
						time.Sleep(50 * time.Millisecond)
						io.WriteString(w, "data: more\n\n")
						w.(http.Flusher).Flush()
					}
					return
				}
				select {
				case <-r.Context().Done():
				case <-time.After(3 * time.Second):
					t.Error("backend request not canceled")
				}
			})
			g.cfg.UpstreamTimeout = 250 * time.Millisecond
			if mode == "disconnect" {
				g.cfg.UpstreamTimeout = 10 * time.Second
			}
			url := serveFixture(t, g)
			post := func(token, accept string, status int) *http.Response {
				r, err := http.NewRequest("POST", url, strings.NewReader(`{"model":"m"}`))
				if err != nil {
					t.Fatal(err)
				}
				r.Header.Set("Authorization", "Bearer "+token)
				r.Header.Set("Accept", accept)
				res, err := testClient.Do(r)
				checkStatus(t, res, err, status)
				return res
			}
			stream := post(fixtureToken, "text/event-stream", 200)
			defer stream.Body.Close()
			first := make([]byte, len("data: first\n\n"))
			if _, err := io.ReadFull(stream.Body, first); err != nil || string(first) != "data: first\n\n" {
				t.Fatalf("initial event: %q, %v", first, err)
			}
			post(fixtureToken+"2", "application/json", 429).Body.Close()
			switch mode {
			case "disconnect":
				stream.Body.Close()
			case "idle":
				if _, err := io.ReadAll(stream.Body); err == nil {
					t.Fatal("idle stream reported clean completion")
				}
			case "active":
				tail, err := io.ReadAll(stream.Body)
				if err != nil || strings.Count(string(tail), "data: more") != 8 {
					t.Fatalf("active stream: %q %v", tail, err)
				}
			}
			select {
			case <-done:
			case <-time.After(2 * time.Second):
				t.Fatal("backend still running")
			}
			deadline := time.Now().Add(time.Second)
			for len(g.uploads) > 0 && time.Now().Before(deadline) {
				time.Sleep(time.Millisecond)
			}
			post(fixtureToken+"2", "application/json", 200).Body.Close()
		})
	}
}
