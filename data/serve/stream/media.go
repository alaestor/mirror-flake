package main

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"strings"
	"time"
)

type media struct{ api, signal, secret string }

var client = &http.Client{Timeout: 18 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}

func (m *media) control(method, path string, out any) error {
	var body io.Reader
	if method == "POST" {
		body = strings.NewReader(`{"overridePublisher":false}`)
	}
	// Control calls serialize room changes. Don't let them block all rooms
	// for the longer signaling timeout.
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, method, m.api+"/v3/"+path, body)
	if err != nil {
		return err
	}
	req.SetBasicAuth("stream", m.secret)
	req.Header.Set("Content-Type", "application/json")
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return fmt.Errorf("MediaMTX API returned HTTP %d", resp.StatusCode)
	}
	if out != nil {
		return json.NewDecoder(resp.Body).Decode(out)
	}
	_, err = io.Copy(io.Discard, resp.Body)
	return err
}

type pathState struct {
	Name    string
	Online  bool
	Readers []json.RawMessage
}

func (m *media) paths() ([]pathState, error) {
	var list struct {
		Items     []pathState
		PageCount int
	}
	err := m.control("GET", "paths/list?itemsPerPage=1000", &list)
	if list.PageCount > 1 {
		return nil, errors.New("incomplete path list")
	}
	return list.Items, err
}

var sessionID = regexp.MustCompile("^[a-zA-Z0-9_-]{1,128}$")

// The relay sees one service account. Bind its session URL to the room,
// operation and original participant without keeping a second session table.
func (m *media) tag(path, participant string) string {
	mac := hmac.New(sha256.New, []byte(m.secret))
	io.WriteString(mac, path+"\x00"+participant)
	return base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
}

// Relay only SDP and ICE operations. Never forward client credentials.
func (m *media) proxy(w http.ResponseWriter, r *http.Request, id, kind, sid, participant string) {
	base := "/" + id + "/" + kind
	path := base
	if sid != "" {
		resource, tag, _ := strings.Cut(sid, ".")
		path += "/" + resource
		if !sessionID.MatchString(resource) || !hmac.Equal([]byte(tag), []byte(m.tag(path, participant))) {
			w.WriteHeader(401)
			return
		}
	}
	req, err := http.NewRequestWithContext(r.Context(), r.Method, m.signal+path, r.Body)
	if err != nil {
		w.WriteHeader(502)
		return
	}
	req.SetBasicAuth("stream", m.secret)
	req.ContentLength = r.ContentLength
	for _, h := range []string{"Content-Type", "If-Match"} {
		if v := r.Header.Get(h); v != "" {
			req.Header.Set(h, v)
		}
	}
	resp, err := client.Do(req)
	if err != nil {
		w.WriteHeader(502)
		return
	}
	defer resp.Body.Close()
	if resp.StatusCode == 201 {
		loc, err := resp.Location()
		if err != nil || !strings.HasPrefix(loc.Path, base+"/") || !sessionID.MatchString(strings.TrimPrefix(loc.Path, base+"/")) {
			w.WriteHeader(502)
			return
		}
		w.Header().Set("Location", "/stream"+loc.Path+"."+m.tag(loc.Path, participant))
	}
	for _, h := range []string{"Content-Type", "ETag", "Accept-Patch", "Accept-Post", "Link"} {
		for _, v := range resp.Header.Values(h) {
			w.Header().Add(h, v)
		}
	}
	w.WriteHeader(resp.StatusCode)
	io.Copy(w, resp.Body)
}
