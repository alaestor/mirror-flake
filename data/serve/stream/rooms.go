package main

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/sha512"
	"crypto/subtle"
	"encoding/base32"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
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
	label                              string
	changing                           bool
	slug, manager, publisher, revision string
	expires                            time.Time
	password                           string // Can be prepared before opening; cleared on every teardown.
}

type room struct {
	host         *profile
	relayPath    string            // Fresh even when the same host reopens the same slug.
	invites      map[string]string // public invitation ID -> private code
	viewers      map[string]*grant
	metrics      roomMetrics
	offlineSince time.Time
	readers      int
}

// A grant survives a short disconnect. MediaMTX's ID header identifies
// the reader in path snapshots, not the secret resource in Location.
type grant struct {
	lastSeen, started time.Time
	pending           bool
	reader            string
}

func (r *room) reconcileReaders(now time.Time, readers []reader) {
	r.readers = len(readers)
	active := map[string]bool{}
	for _, v := range readers {
		active[v.ID] = true
	}
	for key, g := range r.viewers {
		switch {
		case g.pending:
			g.lastSeen = now
		case active[g.reader]:
			g.started = time.Time{} // Once observed, disappearance means disconnected.
			g.lastSeen = now
		case now.Sub(g.lastSeen) >= 2*time.Minute:
			delete(r.viewers, key)
		case now.Sub(g.started) >= 20*time.Second:
			g.reader = ""
		}
	}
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
	Stale         bool            `json:"stale"`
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
	offers                      chan struct{}
	samples                     chan map[string]pathState
	pathsMu                     sync.Mutex // serialize lifecycle snapshots and path mutations, never normal traffic
	fatal                       chan error
	webDir                      string
	mu                          sync.Mutex
	keys                        hostKeys
	profiles                    map[string]*profile // by host label
	rooms                       map[string]*room
	relay                       *media
	idle                        time.Duration
	failedPolls                 int
	loginAttempts, joinAttempts window
	proxy                       netip.Addr
}

func newApp(keys hostKeys, m *media, idle time.Duration) *app {
	return &app{
		offers:  make(chan struct{}, 8),
		samples: make(chan map[string]pathState, 1),
		fatal:   make(chan error, 1),
		keys:    keys, profiles: map[string]*profile{}, rooms: map[string]*room{},
		relay: m, idle: idle,
	}
}

// Serialize path mutations with snapshots. A failed deletion must not leave
// participants connected to an orphan path; systemd tears down both processes.
func (a *app) remove(id string) error {
	path := a.rooms[id].relayPath
	a.rooms[id].host.password = ""
	a.rooms[id].host.revision = rand.Text()
	delete(a.rooms, id)
	return a.deletePath(path)
}

// Called with pathsMu and mu held, in that order. The room is already
// inaccessible. Do not block other profiles while the relay disconnects it.
func (a *app) deletePath(path string) error {
	a.mu.Unlock()
	defer a.mu.Lock()
	return a.relay.control("DELETE", "config/paths/delete/"+path, nil)
}

func (a *app) refresh(now time.Time) error {
	a.pathsMu.Lock()
	defer a.pathsMu.Unlock()
	a.mu.Lock()
	defer a.mu.Unlock()
	if len(a.rooms) == 0 {
		a.failedPolls = 0
		return nil
	}
	a.mu.Unlock()
	paths, err := a.relay.paths()
	a.mu.Lock()
	// Never apply a partial snapshot or infer a disconnect from an API outage.
	snapshot := make(map[string]pathState, len(paths))
	for _, p := range paths {
		if _, dup := snapshot[p.Name]; dup {
			err = errors.New("duplicate path in MediaMTX snapshot")
		}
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
			slog.Warn("relay snapshot unavailable", "attempt", a.failedPolls)
			return nil
		}
		return err
	}
	a.failedPolls = 0
	for id, room := range a.rooms {
		p := snapshot[room.relayPath]
		room.reconcileReaders(now, p.Readers)
		switch {
		case p.Online:
			if !room.offlineSince.IsZero() {
				slog.Info("publisher connected", "host", room.host.label)
			}
			room.offlineSince = time.Time{}
		case room.offlineSince.IsZero():
			slog.Info("publisher disconnected", "host", room.host.label)
			room.offlineSince = now
		case now.Sub(room.offlineSince) >= a.idle:
			if err := a.remove(id); err != nil {
				slog.Error("expiry cleanup failed", "host", room.host.label)
				return err
			}
			slog.Info("room expired", "host", room.host.label)
		}
	}
	// Telemetry is optional. Never delay lifecycle work for a busy sampler.
	if len(a.rooms) > 0 {
		select {
		case a.samples <- snapshot:
		default:
		}
	}
	return nil
}

func cookie(id, name, value string) *http.Cookie {
	c := &http.Cookie{Name: "__Secure-stream-" + name, Value: value, Path: "/stream/" + id, Secure: true, HttpOnly: true, SameSite: http.SameSiteStrictMode}
	if name == "manager" {
		c.MaxAge = 86400
		if value == "" {
			c.MaxAge = -1
		}
	}
	return c
}

func credential(r *http.Request, name string) string {
	c, err := r.Cookie("__Secure-stream-" + name)
	if err != nil {
		return ""
	}
	return c.Value
}

type result struct {
	host   string
	status int
	body   any
	cookie *http.Cookie
}

func failure(status int) result { return result{status: status} }
func success(body any) result   { return result{body: body} }

func (res result) write(w http.ResponseWriter) {
	if res.status != 0 {
		w.WriteHeader(res.status)
		return
	}
	if res.cookie != nil {
		http.SetCookie(w, res.cookie)
	}
	reply(w, res.body)
}

func reply(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(v)
}

// Caddy overwrites X-Real-IP. Group temporary IPv6 addresses by network.
func clientIP(r *http.Request, proxy netip.Addr) string {
	host, _, _ := net.SplitHostPort(r.RemoteAddr)
	ip, _ := netip.ParseAddr(host)
	if proxy.IsValid() && ip.Unmap() == proxy {
		if forwarded, err := netip.ParseAddr(r.Header.Get("X-Real-IP")); err == nil {
			ip = forwarded
		}
	}
	ip = ip.Unmap()
	if ip.Is6() {
		return netip.PrefixFrom(ip, 64).Masked().String()
	}
	return ip.String()
}

type window struct {
	attempts map[string]int
	reset    time.Time
}

// Count attempts before room lookup, including nonexistent IDs. Keep login
// capacity independent of join traffic, even when a table fills.
func (w *window) limited(ip string, now time.Time) bool {
	if !now.Before(w.reset) {
		w.attempts = make(map[string]int)
		w.reset = now.Add(time.Minute)
	}
	if w.attempts[ip] >= 20 || (w.attempts[ip] == 0 && len(w.attempts) >= 10000) {
		return true
	}
	w.attempts[ip]++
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

func (a *app) login(token string) result {
	owner, ok := a.keys[sha512.Sum512([]byte(token))]
	if !ok || !validHostToken.MatchString(token) {
		return failure(401)
	}
	p := a.profiles[owner]
	if p == nil {
		p = &profile{label: owner, slug: a.randomSlug(), revision: rand.Text(), publisher: rand.Text()}
		a.profiles[owner] = p
	}
	p.manager = rand.Text()
	p.expires = time.Now().Add(24 * time.Hour)
	return result{host: owner, body: true, cookie: cookie("manage", "manager", p.manager)}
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

// Each action takes at most one string field. Reading the tokens directly
// rejects duplicate members, case aliases, nulls and trailing input.
func decodeAction(r io.Reader, op string) (*string, bool) {
	dec := json.NewDecoder(r)
	take := func(want any) bool { t, err := dec.Token(); return err == nil && t == want }
	if !take(json.Delim('{')) {
		return nil, false
	}
	var value *string
	if dec.More() {
		key := map[string]string{"login": "token", "join": "password", "password": "password", "slug": "slug", "revoke": "invite", "invitation": "invite"}[op]
		if key == "" || !take(key) || dec.Decode(&value) != nil || value == nil {
			return nil, false
		}
	}
	if !take(json.Delim('}')) {
		return nil, false
	}
	_, err := dec.Token()
	return value, err == io.EOF
}

func (a *app) action(w http.ResponseWriter, r *http.Request, id, op string) {
	if r.Method != "POST" || r.Header.Get("X-Stream") != "1" {
		w.WriteHeader(403)
		return
	}
	input, ok := decodeAction(r.Body, op)
	if !ok {
		w.WriteHeader(400)
		return
	}
	res := a.perform(r, id, op, input)
	// Only constant operation names and configured labels belong in logs.
	if id == "" && res.status == 401 {
		slog.Warn("login denied")
	} else if res.host != "" {
		switch op {
		case "login", "logout", "open", "end", "password", "slug", "rotate", "invite", "revoke":
			if res.status == 0 {
				slog.Info("management", "host", res.host, "action", op)
			} else {
				slog.Warn("management denied", "host", res.host, "action", op, "status", res.status)
			}
		}
	}
	res.write(w)
}

func (a *app) perform(r *http.Request, id, op string, input *string) result {
	if id == "manage" && (op == "open" || op == "end") {
		a.pathsMu.Lock()
		defer a.pathsMu.Unlock()
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	if id == "" {
		if a.loginAttempts.limited(clientIP(r, a.proxy), time.Now()) {
			return failure(429)
		}
		if input == nil {
			return failure(400)
		}
		return a.login(*input)
	}
	if op == "join" && a.joinAttempts.limited(clientIP(r, a.proxy), time.Now()) {
		return failure(429)
	}
	room := a.rooms[id]
	if id == "manage" {
		p := a.manager(r)
		if p == nil {
			return failure(401)
		}
		room = a.rooms[p.slug]
		if op != "metrics" {
			if op != "status" && r.Header.Get("If-Match") != p.revision {
				return failure(412)
			}
			if p.changing && op != "status" {
				return failure(409)
			}
			res := a.manage(p, room, op, input)
			res.host = p.label
			return res
		}
		if room == nil {
			return failure(409)
		}
	} else {
		if room == nil {
			return failure(401)
		}
		if op == "join" {
			return room.join(input)
		}
		g := room.viewers[credential(r, "viewer")]
		if g == nil {
			return failure(401)
		}
		g.lastSeen = time.Now()
		if op == "status" {
			return success(map[string]bool{"live": room.offlineSince.IsZero()})
		}
		if op != "metrics" {
			return failure(401)
		}
	}
	sample := room.metrics
	if sample.SampledAt.IsZero() {
		return failure(503)
	}
	sample.Stale = time.Since(sample.SampledAt) > 5*time.Second
	return success(sample)
}

func (room *room) join(password *string) result {
	if password == nil {
		return failure(401)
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
		return failure(401)
	}
	if len(room.viewers) >= 1000 {
		return failure(429)
	}
	delete(room.invites, invite)
	session := rand.Text()
	room.viewers[session] = &grant{lastSeen: time.Now()}
	return result{body: true, cookie: cookie(room.host.slug, "viewer", session)}
}

func (a *app) manage(p *profile, active *room, op string, input *string) result {
	needsClosed := op == "slug" || op == "rotate" || op == "open"
	needsOpen := op == "invite" || op == "revoke" || op == "invitation" || op == "end"
	if (needsClosed && active != nil) || (needsOpen && active == nil) {
		return failure(409)
	}

	if (op == "invitation" || op == "revoke") && input == nil {
		return failure(400)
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
		return success(state)
	case "logout":
		p.manager = ""
		return result{body: true, cookie: cookie("manage", "manager", "")}
	case "bearer":
		return success(p.publisher)
	case "shared":
		return success(p.password)
	case "invitation":
		code, ok := active.invites[*input]
		if !ok {
			return failure(409)
		}
		return success(code)
	case "password":
		if input == nil {
			return failure(400)
		}
		if n := utf8.RuneCountInString(*input); n != 0 && (n < 12 || n > 256 || strings.TrimSpace(*input) == "") {
			return failure(400)
		}
		p.password = *input
	case "slug":
		if input == nil || (*input != "" && !validSlug.MatchString(*input)) {
			return failure(400)
		}
		slug := *input
		if slug == "" {
			slug = a.randomSlug()
		}
		if slug != p.slug && a.reserved(slug) {
			return failure(409)
		}
		p.slug = slug
	case "rotate":
		p.publisher = rand.Text()
	case "open":
		if len(a.rooms) >= 100 {
			return failure(429)
		}
		path := rand.Text()
		p.changing = true
		a.mu.Unlock()
		err := a.relay.control("POST", "config/paths/add/"+path, nil)
		a.mu.Lock()
		p.changing = false
		if err != nil {
			// An unacknowledged POST might have committed. Never leave an
			// untracked broadcast alive if cleanup cannot be confirmed.
			if err := a.deletePath(path); err != nil {
				a.stop(err)
			}
			return failure(503)
		}
		a.rooms[p.slug] = &room{
			host: p, relayPath: path, offlineSince: time.Now(),
			invites: map[string]string{}, viewers: map[string]*grant{},
		}
	case "end":
		if err := a.remove(p.slug); err != nil {
			a.stop(err)
			return failure(503)
		}
		return success(true)
	case "revoke":
		if active.invites[*input] == "" {
			return failure(409)
		}
		delete(active.invites, *input)
	case "invite":
		if p.password != "" {
			return failure(409)
		}
		if len(active.invites) >= 100 {
			return failure(429)
		}
		var b [10]byte
		rand.Read(b[:])
		code := base32.StdEncoding.EncodeToString(b[:])
		id := rand.Text()
		active.invites[id] = code
		p.revision = rand.Text()
		return success(id)
	default:
		return failure(404)
	}
	p.revision = rand.Text()
	return success(true)
}

func (a *app) stop(err error) {
	select {
	case a.fatal <- err:
	default:
	}
}

func (a *app) sample(paths map[string]pathState) {
	now := time.Now().UTC()
	sessions, err := a.relay.sessions()
	if err != nil {
		return
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	for _, r := range a.rooms {
		if p, ok := paths[r.relayPath]; ok {
			r.metrics = aggregate(now, p, sessions[r.relayPath])
		}
	}
}

func aggregate(now time.Time, p pathState, sessions []webrtcSession) roomMetrics {
	tracks := p.Tracks
	if tracks == nil {
		tracks = []string{}
	}
	out := roomMetrics{
		SampledAt:     now,
		Live:          p.Online,
		OnlineSince:   p.OnlineTime,
		Tracks:        tracks,
		Viewers:       len(p.Readers),
		InboundBytes:  p.InboundBytes,
		OutboundBytes: p.OutboundBytes,
		FramesInError: p.InboundFramesInError,
	}
	for _, s := range sessions {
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
	return out
}
