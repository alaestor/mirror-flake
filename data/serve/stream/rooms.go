package main

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/sha512"
	"crypto/subtle"
	"encoding/base32"
	"encoding/json"
	"errors"
	"log"
	"net"
	"net/http"
	"net/netip"
	"regexp"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

// Profiles live only for this process. If slug and publisher are ever cached
// for convenience, discard incompatible data instead of migrating it. Never
// restore management sessions, passwords or open broadcasts from that cache.
type profile struct {
	slug, manager, publisher, revision string
	expires                            time.Time
	password                           string // Can be prepared before opening; cleared on every teardown.
}

type room struct {
	host         *profile
	relayPath    string            // Fresh even when the same host reopens the same slug.
	invites      map[string]string // public invitation ID -> private code
	viewers      map[string]bool
	offlineSince time.Time
	readers      int
}

type ingestMetrics struct {
	ConnectedSince *time.Time `json:"connectedSince,omitempty"`
	Established    bool       `json:"established"`
	Transport      string     `json:"transport,omitempty"`
	InboundBytes   uint64     `json:"inboundBytes"`
	RTPPackets     uint64     `json:"rtpPackets"`
	RTPPacketsLost uint64     `json:"rtpPacketsLost"`
	Jitter         float64    `json:"jitter"`
	RTCPPackets    uint64     `json:"rtcpPackets"`
}

type deliveryMetrics struct {
	Sessions        int    `json:"sessions"`
	OutboundBytes   uint64 `json:"outboundBytes"`
	RTPPackets      uint64 `json:"rtpPackets"`
	RTCPPackets     uint64 `json:"rtcpPackets"`
	FramesDiscarded uint64 `json:"framesDiscarded"`
}

type roomMetrics struct {
	SampledAt     time.Time       `json:"sampledAt"`
	Live          bool            `json:"live"`
	OnlineSince   *time.Time      `json:"onlineSince,omitempty"`
	Tracks        []string        `json:"tracks"`
	Viewers       int             `json:"viewers"`
	InboundBytes  uint64          `json:"inboundBytes"`
	OutboundBytes uint64          `json:"outboundBytes"`
	FramesInError uint64          `json:"framesInError"`
	Ingest        *ingestMetrics  `json:"ingest,omitempty"`
	Delivery      deliveryMetrics `json:"delivery"`
}

type app struct {
	webDir      string
	mu          sync.Mutex
	keys        hostKeys
	profiles    map[string]*profile // by host label
	rooms       map[string]*room
	relay       *media
	idle        time.Duration
	failedPolls int
	attempts    map[string]int
	reset       time.Time
}

func newApp(keys hostKeys, m *media, idle time.Duration) *app {
	return &app{
		keys: keys, profiles: map[string]*profile{}, rooms: map[string]*room{},
		relay: m, idle: idle, attempts: map[string]int{},
	}
}

// Serialize path mutations with snapshots. A failed deletion must not leave
// participants connected to an orphan path; systemd tears down both processes.
func (a *app) remove(id string) error {
	path := a.rooms[id].relayPath
	a.rooms[id].host.password = ""
	a.rooms[id].host.revision = rand.Text()
	delete(a.rooms, id)
	return a.relay.control("DELETE", "config/paths/delete/"+path, nil)
}

func (a *app) refresh(now time.Time) error {
	a.mu.Lock()
	defer a.mu.Unlock()
	if len(a.rooms) == 0 {
		a.failedPolls = 0
		return nil
	}
	paths, err := a.relay.paths()
	// Never apply a partial snapshot or infer a disconnect from an API outage.
	snapshot := make(map[string]pathState, len(paths))
	for _, p := range paths {
		snapshot[p.Name] = p
	}
	for _, room := range a.rooms {
		if _, ok := snapshot[room.relayPath]; !ok && err == nil {
			err = errors.New("missing room in MediaMTX path list")
		}
	}
	if err != nil {
		a.failedPolls++
		if a.failedPolls < 3 {
			log.Printf("MediaMTX snapshot unavailable, retrying: %v", err)
			return nil
		}
		return err
	}
	a.failedPolls = 0
	for id, room := range a.rooms {
		p := snapshot[room.relayPath]
		room.readers = len(p.Readers)
		switch {
		case p.Online:
			room.offlineSince = time.Time{}
		case room.offlineSince.IsZero():
			room.offlineSince = now
		case now.Sub(room.offlineSince) >= a.idle:
			if err := a.remove(id); err != nil {
				return err
			}
		}
	}
	return nil
}

func cookie(w http.ResponseWriter, id, name, value string) {
	c := &http.Cookie{Name: "__Secure-stream-" + name, Value: value, Path: "/stream/" + id, Secure: true, HttpOnly: true, SameSite: http.SameSiteStrictMode}
	if name == "manager" {
		c.MaxAge = 86400
		if value == "" {
			c.MaxAge = -1
		}
	}
	http.SetCookie(w, c)
}

func credential(r *http.Request, name string) string {
	c, err := r.Cookie("__Secure-stream-" + name)
	if err != nil {
		return ""
	}
	return c.Value
}

func reply(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(v)
}

// Caddy overwrites X-Real-IP. Group temporary IPv6 addresses by network.
func clientIP(r *http.Request) string {
	ip, err := netip.ParseAddr(r.Header.Get("X-Real-IP"))
	if err != nil {
		host, _, _ := net.SplitHostPort(r.RemoteAddr)
		ip, _ = netip.ParseAddr(host)
	}
	ip = ip.Unmap()
	if ip.Is6() {
		return netip.PrefixFrom(ip, 64).Masked().String()
	}
	return ip.String()
}

// Count attempts before room lookup, including nonexistent IDs, so
// throttling doesn't reveal room existence.
func (a *app) limited(ip string) bool {
	if now := time.Now(); now.After(a.reset) {
		clear(a.attempts)
		a.reset = now.Add(time.Minute)
	}
	if a.attempts[ip] >= 20 || (a.attempts[ip] == 0 && len(a.attempts) >= 10000) {
		return true
	}
	a.attempts[ip]++
	return false
}

var validHostToken = regexp.MustCompile("^[!-~]{32,256}$")
var validSlug = regexp.MustCompile("^[a-z0-9-]{3,32}$")

func (a *app) reserved(slug string) bool {
	if slug == "manage" || slug == "whip" {
		return true
	}
	for _, p := range a.profiles {
		if p.slug == slug {
			return true
		}
	}
	return false
}

func (a *app) randomSlug() string {
	for {
		var b [5]byte
		rand.Read(b[:])
		slug := strings.ToLower(base32.StdEncoding.EncodeToString(b[:]))
		if !a.reserved(slug) {
			return slug
		}
	}
}

func (a *app) login(w http.ResponseWriter, token string) {
	owner, ok := a.keys[sha512.Sum512([]byte(token))]
	if !ok || !validHostToken.MatchString(token) {
		w.WriteHeader(401)
		return
	}
	p := a.profiles[owner]
	if p == nil {
		p = &profile{slug: a.randomSlug(), revision: rand.Text(), publisher: rand.Text()}
		a.profiles[owner] = p
	}
	p.manager = rand.Text()
	p.expires = time.Now().Add(24 * time.Hour)
	cookie(w, "manage", "manager", p.manager)
	reply(w, true)
}

func (a *app) manager(r *http.Request) *profile {
	key := credential(r, "manager")
	for _, p := range a.profiles {
		if key != "" && time.Now().Before(p.expires) && subtle.ConstantTimeCompare([]byte(key), []byte(p.manager)) == 1 {
			return p
		}
	}
	return nil
}

type actionInput struct {
	Token, Invite  string
	Slug, Password *string
}

func (a *app) action(w http.ResponseWriter, r *http.Request, id, op string) {
	if r.Method != "POST" || r.Header.Get("X-Stream") != "1" {
		w.WriteHeader(403)
		return
	}
	var input actionInput
	if json.NewDecoder(r.Body).Decode(&input) != nil {
		w.WriteHeader(400)
		return
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	if (id == "" || op == "join") && a.limited(clientIP(r)) {
		w.WriteHeader(429)
		return
	}
	if id == "" {
		if input.Password != nil || input.Slug != nil {
			w.WriteHeader(400)
			return
		}
		a.login(w, input.Token)
		return
	}
	room := a.rooms[id]
	if id == "manage" {
		p := a.manager(r)
		if p == nil {
			w.WriteHeader(401)
			return
		}
		room = a.rooms[p.slug]
		if op != "metrics" {
			if op != "status" && r.Header.Get("If-Match") != p.revision {
				w.WriteHeader(412)
				return
			}
			a.manage(w, p, room, op, input)
			return
		}
		if room == nil {
			w.WriteHeader(409)
			return
		}
	} else {
		if room == nil {
			w.WriteHeader(401)
			return
		}
		if op == "join" {
			room.join(w, input.Password)
			return
		}
		if !room.viewers[credential(r, "viewer")] {
			w.WriteHeader(401)
			return
		}
		if op == "status" {
			reply(w, map[string]bool{"live": room.offlineSince.IsZero()})
			return
		}
		if op != "metrics" {
			w.WriteHeader(401)
			return
		}
	}
	// The immutable relay path remains scoped to this broadcast after unlock.
	a.mu.Unlock()
	defer a.mu.Lock()
	a.serveMetrics(w, room.relayPath)
}

func (room *room) join(w http.ResponseWriter, password *string) {
	if password == nil {
		w.WriteHeader(401)
		return
	}
	got := sha256.Sum256([]byte(*password))
	want := sha256.Sum256([]byte(room.host.password))
	var invite string
	for id, code := range room.invites {
		if code == *password {
			invite = id
			break
		}
	}
	if invite == "" && (room.host.password == "" || subtle.ConstantTimeCompare(want[:], got[:]) != 1) {
		w.WriteHeader(401)
		return
	}
	if len(room.viewers) >= 1000 {
		w.WriteHeader(429)
		return
	}
	delete(room.invites, invite)
	session := rand.Text()
	room.viewers[session] = true
	cookie(w, room.host.slug, "viewer", session)
	reply(w, true)
}

func (a *app) manage(w http.ResponseWriter, p *profile, active *room, op string, input actionInput) {
	needsClosed := op == "slug" || op == "rotate" || op == "open"
	needsOpen := op == "invite" || op == "revoke" || op == "invitation" || op == "end"
	if (needsClosed && active != nil) || (needsOpen && active == nil) {
		w.WriteHeader(409)
		return
	}

	switch op {
	case "status":
		state := map[string]any{
			"slug": p.slug, "revision": p.revision, "open": active != nil,
			"shared": p.password != "",
		}
		if active != nil {
			state["live"] = active.offlineSince.IsZero()
			state["viewers"] = active.readers
			pending := make(map[string]bool, len(active.invites))
			for id := range active.invites {
				pending[id] = true
			}
			state["invites"] = pending
			if !active.offlineSince.IsZero() {
				state["expires"] = active.offlineSince.Add(a.idle)
				state["idleSeconds"] = a.idle.Seconds()
			}
		}
		reply(w, state)
		return
	case "logout":
		p.manager = ""
		cookie(w, "manage", "manager", "")
	case "bearer":
		reply(w, p.publisher)
		return
	case "shared":
		reply(w, p.password)
		return
	case "invitation":
		code, ok := active.invites[input.Invite]
		if !ok {
			w.WriteHeader(409)
			return
		}
		reply(w, code)
		return
	case "password":
		if input.Password == nil {
			w.WriteHeader(400)
			return
		}
		if n := utf8.RuneCountInString(*input.Password); n != 0 && (n < 12 || n > 256) {
			w.WriteHeader(400)
			return
		}
		p.password = *input.Password
	case "slug":
		if input.Slug == nil || (*input.Slug != "" && !validSlug.MatchString(*input.Slug)) {
			w.WriteHeader(400)
			return
		}
		slug := *input.Slug
		if slug == "" {
			slug = a.randomSlug()
		}
		if slug != p.slug && a.reserved(slug) {
			w.WriteHeader(409)
			return
		}
		p.slug = slug
	case "rotate":
		p.publisher = rand.Text()
	case "open":
		if len(a.rooms) >= 100 {
			w.WriteHeader(429)
			return
		}
		path := rand.Text()
		if err := a.relay.control("POST", "config/paths/add/"+path, nil); err != nil {
			w.WriteHeader(503)
			return
		}
		a.rooms[p.slug] = &room{
			host: p, relayPath: path, offlineSince: time.Now(),
			invites: map[string]string{}, viewers: map[string]bool{},
		}
	case "end":
		if err := a.remove(p.slug); err != nil {
			log.Fatalf("could not terminate room: %v", err)
		}
	case "revoke":
		if active.invites[input.Invite] == "" {
			w.WriteHeader(409)
			return
		}
		delete(active.invites, input.Invite)
	case "invite":
		if p.password != "" {
			w.WriteHeader(409)
			return
		}
		if len(active.invites) >= 100 {
			w.WriteHeader(429)
			return
		}
		var b [10]byte
		rand.Read(b[:])
		code := base32.StdEncoding.EncodeToString(b[:])
		id := rand.Text()
		active.invites[id] = code
		p.revision = rand.Text()
		reply(w, id)
		return
	default:
		w.WriteHeader(404)
		return
	}
	p.revision = rand.Text()
	reply(w, true)
}

func (a *app) serveMetrics(w http.ResponseWriter, id string) {
	p, err := a.relay.path(id)
	if err != nil {
		w.WriteHeader(503)
		return
	}
	sessions, err := a.relay.sessions()
	if err != nil {
		w.WriteHeader(503)
		return
	}
	tracks := p.Tracks
	if tracks == nil {
		tracks = []string{}
	}
	out := roomMetrics{
		SampledAt:     time.Now().UTC(),
		Live:          p.Online,
		OnlineSince:   p.OnlineTime,
		Tracks:        tracks,
		Viewers:       len(p.Readers),
		InboundBytes:  p.InboundBytes,
		OutboundBytes: p.OutboundBytes,
		FramesInError: p.InboundFramesInError,
	}
	for _, s := range sessions {
		if s.Path != id {
			continue
		}
		switch s.State {
		case "publish":
			transport := candidateTransport(s.RemoteCandidate)
			if transport == "" {
				transport = candidateTransport(s.LocalCandidate)
			}
			var since *time.Time
			if !s.Created.IsZero() {
				t := s.Created
				since = &t
			}
			out.Ingest = &ingestMetrics{
				ConnectedSince: since,
				Established:    s.PeerConnectionEstablished,
				Transport:      transport,
				InboundBytes:   s.InboundBytes,
				RTPPackets:     s.InboundRTPPackets,
				RTPPacketsLost: s.InboundRTPPacketsLost,
				Jitter:         s.InboundRTPPacketsJitter,
				RTCPPackets:    s.InboundRTCPPackets,
			}
		case "read":
			out.Delivery.Sessions++
			out.Delivery.OutboundBytes += s.OutboundBytes
			out.Delivery.RTPPackets += s.OutboundRTPPackets
			out.Delivery.RTCPPackets += s.OutboundRTCPPackets
			out.Delivery.FramesDiscarded += s.OutboundFramesDiscarded
		}
	}
	reply(w, out)
}
