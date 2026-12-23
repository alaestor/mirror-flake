package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestImageContract(t *testing.T) {
	for _, tc := range []struct {
		name   string
		body   string
		status int
	}{
		{"base64", `{"created":1,"data":[{"b64_json":"YWJj","extra":"internal"}],"metadata":"internal"}`, 200},
		{"url only", `{"data":[{"url":"internal"}]}`, 502},
		{"malformed", `{"data":[{"b64_json":"?"}]}`, 502},
		{"empty", `{"data":[]}`, 502},
		{"partial", `{"data":[{"b64_json":"YWJj"},{}]}`, 502},
	} {
		t.Run(tc.name, func(t *testing.T) {
			g := fixtureGateway(t, func(w http.ResponseWriter, r *http.Request) {
				if r.Header.Get("X-Client") != "" || r.Header.Get("Cookie") != "" {
					t.Error("client metadata forwarded")
				}
				if r.URL.Path == "/v1/images/edits" {
					if err := r.ParseMultipartForm(1024); err != nil {
						t.Error(err)
						return
					}
					if r.FormValue("model") != "m" || len(r.MultipartForm.Value["response_format"]) != 1 || r.FormValue("response_format") != "b64_json" {
						t.Error("unexpected edit policy")
					}
				} else {
					var fields map[string]string
					if err := json.NewDecoder(r.Body).Decode(&fields); err != nil || fields["model"] != "m" || fields["response_format"] != "b64_json" {
						t.Errorf("generation: %v %v", fields, err)
					}
				}
				w.Header().Set("Content-Type", "application/json")
				w.Header().Set("Set-Cookie", "internal")
				io.WriteString(w, tc.body)
			})
			edit, ct := makeEditMultipart(t, map[string]string{"model": "b/m"}, []byte("image"))
			editReq := fixturePost("/v1/images/edits", edit)
			editReq.Header.Set("Content-Type", ct)
			for _, r := range []*http.Request{editReq, fixturePost("/v1/images/generations", strings.NewReader(`{"model":"m"}`))} {
				r.Header.Set("Cookie", "client")
				r.Header.Set("X-Client", "client")
				w := httptest.NewRecorder()
				g.Handler().ServeHTTP(w, r)
				if w.Code != tc.status || w.Header().Get("Set-Cookie") != "" || strings.Contains(w.Body.String(), "internal") {
					t.Fatalf("unexpected reply: %d %v %s", w.Code, w.Header(), w.Body)
				}
				if w.Code == 200 && w.Body.String() != `{"created":1,"data":[{"b64_json":"YWJj"}]}` {
					t.Fatalf("image envelope: %s", w.Body)
				}
			}
		})
	}
}

func TestImageReplyLimit(t *testing.T) {
	body := []byte(`{"data":[{"b64_json":"YWJj"}]}`)
	for _, length := range []int64{-1, int64(len(body))} {
		for _, extra := range []int64{0, 1} {
			resp := &http.Response{Header: make(http.Header), ContentLength: length, Body: io.NopCloser(bytes.NewReader(body))}
			err := imageReply(resp, int64(len(body))-extra)
			if (err != nil) != (extra == 1) {
				t.Errorf("length=%d excess=%d err=%v", length, extra, err)
			}
			resp.Body.Close()
		}
	}
}

func TestNoDiscoveryRedirect(t *testing.T) {
	b := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v1/models" {
			t.Error("unexpected redirect follow")
			return
		}
		http.Redirect(w, r, "/catalog", http.StatusFound)
	}))
	defer b.Close()
	cfg, err := ParseConfig([]byte(`{"backends":[{"name":"b","url":"` + b.URL + `"}]}`))
	if err != nil {
		t.Fatal(err)
	}
	g := NewGateway(context.Background(), cfg, nil, discardLogger())
	if state := g.probeBackend(context.Background(), cfg.Backends[0]); state.Online || state.LastError != "HTTP 302" {
		t.Fatalf("unexpected state: %+v", state)
	}
}

func TestInferenceProtocol(t *testing.T) {
	g := fixtureGateway(t, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v1/completions" || r.Header.Get("Content-Type") != "application/json" {
			t.Error("unexpected wire request")
		}
		http.Redirect(w, r, "/elsewhere", http.StatusFound)
	})
	for _, tc := range []struct {
		path, typ string
		status    int
	}{
		{"/v1/completions", "application/json", 502},
		{"/v1/completions", "text/plain", 400},
		{"/v1/completions?extra=1", "application/json", 400},
	} {
		r := fixturePost(tc.path, strings.NewReader(`{"model":"m"}`))
		r.Header.Set("Content-Type", tc.typ)
		w := httptest.NewRecorder()
		g.Handler().ServeHTTP(w, r)
		if w.Code != tc.status || w.Header().Get("Location") != "" {
			t.Fatalf("status=%d headers=%v", w.Code, w.Header())
		}
	}
}

func TestPublicCatalog(t *testing.T) {
	b := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, `{"data":[{"id":"org/demo","created":12,"private":"internal","owned_by":"internal"}]}`)
	}))
	defer b.Close()
	cfg, err := ParseConfig([]byte(`{"backends":[{"name":"b","url":"` + b.URL + `"}]}`))
	if err != nil {
		t.Fatal(err)
	}
	keys, err := ParseKeys([]byte(`{"keys":[{"name":"user","token":"` + fixtureToken + `","models":["*"]}]}`))
	if err != nil {
		t.Fatal(err)
	}
	g := NewGateway(context.Background(), cfg, keys, discardLogger())
	for _, path := range []string{"/v1/models", "/v1/models/org/demo"} {
		r := httptest.NewRequest("GET", path, nil)
		r.Header.Set("Authorization", "Bearer "+fixtureToken)
		w := httptest.NewRecorder()
		g.Handler().ServeHTTP(w, r)
		if w.Code != 200 || strings.Contains(w.Body.String(), "internal") || !strings.Contains(w.Body.String(), `"id":"org/demo"`) {
			t.Fatalf("unexpected catalog: %s", w.Body)
		}
	}
	keys[0].Backends = []string{"other"}
	for _, id := range []string{"org/demo", "other"} {
		r := fixturePost("/v1/responses", strings.NewReader(`{"model":"`+id+`"}`))
		w := httptest.NewRecorder()
		g.Handler().ServeHTTP(w, r)
		if w.Code != 404 {
			t.Errorf("unavailable model %s: got %d", id, w.Code)
		}
	}
}
