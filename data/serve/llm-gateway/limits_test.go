package main

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

const fixtureToken = "fixture-key-0123456789abcdef"

func fixtureGateway(t *testing.T, handler http.HandlerFunc) *Gateway {
	t.Helper()
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/v1/models" {
			io.WriteString(w, `{"data":[{"id":"m"}]}`)
			return
		}
		handler(w, r)
	}))
	t.Cleanup(backend.Close)
	cfg, err := ParseConfig([]byte(`{"backends":[{"name":"b","url":"` + backend.URL + `","maxConcurrent":1}]}`))
	if err != nil {
		t.Fatal(err)
	}
	keys, err := ParseKeys([]byte(`{"keys":[{"name":"test","token":"` + fixtureToken + `","models":["*"],"maxConcurrent":1},
		{"name":"other","token":"` + fixtureToken + `2","models":["*"]}]}`))
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	g := NewGateway(ctx, cfg, keys, discardLogger())
	g.refresh(ctx, true)
	return g
}

func fixturePost(target string, body io.Reader) *http.Request {
	r := httptest.NewRequest(http.MethodPost, target, body)
	r.Header.Set("Authorization", "Bearer "+fixtureToken)
	return r
}

func TestAdmissionBeforeRead(t *testing.T) {
	g := fixtureGateway(t, func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(200) })
	const path = "/v1/completions"
	const payload = `{"model":"m"}`
	g.cfg.MaxRequestBytes = int64(len(payload))
	for _, gate := range []slots{g.uploads, g.keys[0].uploads} {
		for gate.acquire() {
		}
		body := strings.NewReader(payload)
		w := httptest.NewRecorder()
		g.Handler().ServeHTTP(w, fixturePost(path, body))
		if w.Code != 429 || body.Len() != len(payload) {
			t.Fatalf("busy: %d, unread=%d", w.Code, body.Len())
		}
		for len(gate) > 0 {
			<-gate
		}
	}
	for _, tc := range []struct {
		body   string
		size   int64
		status int
	}{
		{payload + " ", int64(len(payload) + 1), 413},
		{payload + " ", -1, 413},
		{"{", -1, 400},
		{payload, -1, 200},
	} {
		r := fixturePost(path, strings.NewReader(tc.body))
		r.ContentLength = tc.size
		w := httptest.NewRecorder()
		g.Handler().ServeHTTP(w, r)
		if w.Code != tc.status || len(g.uploads) != 0 || len(g.keys[0].uploads) != 0 {
			t.Fatalf("status=%d, want %d with all slots released", w.Code, tc.status)
		}
	}
	if n := len(g.keys[0].timestamps); n != 1 {
		t.Fatalf("charged %d attempts, want 1", n)
	}
}

func TestCatalogHasIndependentCapacity(t *testing.T) {
	g := fixtureGateway(t, nil)
	key := g.keys[0]
	get := func(path string) int {
		r := httptest.NewRequest("GET", path, nil)
		r.Header.Set("Authorization", "Bearer "+fixtureToken)
		w := httptest.NewRecorder()
		g.Handler().ServeHTTP(w, r)
		return w.Code
	}
	for key.catalog.acquire() {
	}
	if get("/v1/models") != 429 {
		t.Fatal("catalog admission not enforced")
	}
	<-key.catalog
	if get("/v1/models/m") != 200 || get("/v1/models/b/m") != 404 || len(key.timestamps) != 0 {
		t.Fatal("detail lookup must use advertised IDs without charging inference")
	}
}
