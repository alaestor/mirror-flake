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

type media struct{ api, signal, secret, signingKey string }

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
	Name                 string            `json:"name"`
	Online               bool              `json:"online"`
	OnlineTime           *time.Time        `json:"onlineTime"`
	Tracks               []string          `json:"tracks"`
	Readers              []json.RawMessage `json:"readers"`
	InboundBytes         uint64            `json:"inboundBytes"`
	OutboundBytes        uint64            `json:"outboundBytes"`
	InboundFramesInError uint64            `json:"inboundFramesInError"`
}

// Missing or null online is not an explicit offline report.
func (p *pathState) UnmarshalJSON(data []byte) error {
	type fields pathState
	v := struct {
		*fields
		Online *bool `json:"online"`
	}{fields: (*fields)(p)}
	if json.Unmarshal(data, &v) != nil || v.Online == nil || p.Name == "" || p.Readers == nil {
		return errors.New("incomplete path state")
	}
	p.Online = *v.Online
	return nil
}

type webrtcSession struct {
	Created                   time.Time `json:"created"`
	PeerConnectionEstablished bool      `json:"peerConnectionEstablished"`
	LocalCandidate            string    `json:"localCandidate"`
	RemoteCandidate           string    `json:"remoteCandidate"`
	State                     string    `json:"state"`
	Path                      string    `json:"path"`
	InboundBytes              uint64    `json:"inboundBytes"`
	InboundRTPPackets         uint64    `json:"inboundRTPPackets"`
	InboundRTPPacketsLost     uint64    `json:"inboundRTPPacketsLost"`
	InboundRTPPacketsJitter   float64   `json:"inboundRTPPacketsJitter"`
	InboundRTCPPackets        uint64    `json:"inboundRTCPPackets"`
	OutboundBytes             uint64    `json:"outboundBytes"`
	OutboundRTPPackets        uint64    `json:"outboundRTPPackets"`
	OutboundRTCPPackets       uint64    `json:"outboundRTCPPackets"`
	OutboundFramesDiscarded   uint64    `json:"outboundFramesDiscarded"`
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

func (m *media) path(id string) (*pathState, error) {
	var p pathState
	if err := m.control("GET", "paths/get/"+id, &p); err != nil {
		return nil, err
	}
	return &p, nil
}

func (m *media) sessions() ([]webrtcSession, error) {
	var list struct {
		Items     []webrtcSession
		PageCount int
	}
	err := m.control("GET", "webrtcsessions/list?itemsPerPage=1000", &list)
	if list.PageCount > 1 {
		return nil, errors.New("incomplete session list")
	}
	return list.Items, err
}

// Extract only candidate type and transport (e.g. "host/udp") without IPs or ports.
func candidateTransport(candidate string) string {
	parts := strings.Split(candidate, "/")
	if len(parts) < 2 {
		return ""
	}
	kind, proto := strings.ToLower(parts[0]), strings.ToLower(parts[1])
	if proto != "udp" && proto != "tcp" {
		return ""
	}
	switch kind {
	case "host", "srflx", "prflx", "relay":
		return kind + "/" + proto
	default:
		return proto
	}
}

var sessionID = regexp.MustCompile("^[a-zA-Z0-9_-]{1,128}$")

// The relay sees one service account. Bind its session URL to the room,
// operation and original participant without keeping a second session table.
func (m *media) tag(path, participant string) string {
	mac := hmac.New(sha256.New, []byte(m.signingKey))
	io.WriteString(mac, path+"\x00"+participant)
	return base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
}

// Relay only SDP and ICE operations. Never forward client credentials.
func (m *media) proxy(w http.ResponseWriter, r *http.Request, relayPath, kind, sid, participant string) {
	base := "/" + relayPath + "/" + kind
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
		w.Header().Set("Location", r.URL.Path+strings.TrimPrefix(loc.Path, base)+"."+m.tag(loc.Path, participant))
	}
	for _, h := range []string{"Content-Type", "ETag", "Accept-Patch", "Accept-Post", "Link"} {
		for _, v := range resp.Header.Values(h) {
			w.Header().Add(h, v)
		}
	}
	w.WriteHeader(resp.StatusCode)
	io.Copy(w, resp.Body)
}
