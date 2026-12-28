package main

import (
	"bytes"
	"crypto/sha512"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
	"time"
)

const token = "0123456789abcdef0123456789abcdef"

func digest(token string) string { return fmt.Sprintf("%x", sha512.Sum512([]byte(token))) }

func TestKeys(t *testing.T) {
	for _, bad := range []string{
		`{"keys":{}}`, `{"keys":[]}`, `{"keys":{"test":"` + token + `"}}`,
		`{"keys":{"test":"` + strings.Repeat("z", 128) + `"}}`,
		`{"keys":{"":"` + digest(token) + `"}}`,
		`{"keys":{"a":"` + digest(token) + `","a":"` + digest(token+"2") + `"}}`,
		`{"keys":{"a":"` + digest(token) + `","b":"` + digest(token) + `"}}`,
		`{"keys":{"a":"` + digest(token) + `"},"extra":1}`,
	} {
		if _, err := loadKeys([]byte(bad)); err == nil {
			t.Errorf("accepted invalid keys: %s", bad)
		}
	}
}

func request(a *app, method, path, body string, c *http.Cookie, auth string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, "/stream/"+path, strings.NewReader(body))
	req.Header.Set("X-Stream", "1")
	if c != nil {
		req.AddCookie(c)
		if strings.HasPrefix(path, "manage/") {
			a.mu.Lock()
			if p := a.manager(req); p != nil {
				req.Header.Set("If-Match", p.revision)
			}
			a.mu.Unlock()
		}
	}
	if auth != "" {
		req.Header.Set("Authorization", "Bearer "+auth)
	}
	w := httptest.NewRecorder()
	a.ServeHTTP(w, req)
	return w
}

func fixture(t *testing.T, handler http.HandlerFunc) *app {
	t.Helper()
	keys, err := loadKeys([]byte(`{"keys":{"fixture":"` + digest(token) + `","other":"` + digest(token+"2") + `"}}`))
	if err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if user, pass, ok := r.BasicAuth(); !ok || user != "stream" || pass != "internal" || r.Header.Get("Cookie") != "" {
			t.Error("bad relay credentials")
		}
		if strings.HasPrefix(r.URL.Path, "/v3/config/paths/add/") {
			return
		}
		if handler == nil {
			t.Errorf("unexpected upstream request: %s", r.URL.Path)
			return
		}
		handler(w, r)
	}))
	t.Cleanup(server.Close)
	return newApp(keys, &media{server.URL, server.URL, "internal", "signing"}, 10*time.Minute)
}

func login(t *testing.T, a *app, key string) *http.Cookie {
	t.Helper()
	res := request(a, "POST", "", fmt.Sprintf(`{"token":%q}`, key), nil, "")
	if res.Code != 200 {
		t.Fatal("login failed", res.Code)
	}
	c := res.Result().Cookies()[0]
	if !c.HttpOnly || !c.Secure || c.SameSite != http.SameSiteStrictMode || c.Path != "/stream/manage" {
		t.Fatal("unsafe cookie")
	}
	return c
}

type hostState struct {
	Slug, Publisher, Password, Revision string
	Shared                              bool
	Open, Live                          bool
	Invites                             map[string]bool
}

func status(t *testing.T, a *app, c *http.Cookie) hostState {
	t.Helper()
	res := request(a, "POST", "manage/status", "{}", c, "")
	var s hostState
	if res.Code != 200 || json.Unmarshal(res.Body.Bytes(), &s) != nil || s.Slug == "" || s.Revision == "" || s.Publisher != "" || s.Password != "" {
		t.Fatal("bad host status", res.Code)
	}
	s.Publisher = reveal(t, a, c, "bearer", "{}")
	if s.Shared {
		s.Password = reveal(t, a, c, "shared", "{}")
	}
	return s
}

func reveal(t *testing.T, a *app, c *http.Cookie, op, body string) string {
	t.Helper()
	res := request(a, "POST", "manage/"+op, body, c, "")
	var value string
	if res.Code != 200 || json.Unmarshal(res.Body.Bytes(), &value) != nil || value == "" {
		t.Fatal("cannot reveal", op)
	}
	return value
}

func issueInvite(t *testing.T, a *app, c *http.Cookie) (string, string) {
	t.Helper()
	id := reveal(t, a, c, "invite", "{}")
	return id, reveal(t, a, c, "invitation", fmt.Sprintf(`{"invite":%q}`, id))
}

func openRoom(t *testing.T, a *app) (string, *http.Cookie) {
	t.Helper()
	c := login(t, a, token)
	if res := request(a, "POST", "manage/open", "{}", c, ""); res.Code != 200 {
		t.Fatal("open failed", res.Code)
	}
	return status(t, a, c).Slug, c
}

func setPassword(t *testing.T, a *app, manager *http.Cookie, password string) {
	t.Helper()
	if res := request(a, "POST", "manage/password", fmt.Sprintf(`{"password":%q}`, password), manager, ""); res.Code != 200 {
		t.Fatal("password update failed", res.Code)
	}
}

func TestProfile(t *testing.T) {
	a := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "DELETE" {
			t.Errorf("unexpected relay call: %s", r.Method)
		}
	})
	m := login(t, a, token)
	other := login(t, a, token+"2")
	initial := status(t, a, m)
	if initial.Open || initial.Password != "" || len(a.rooms) != 0 || initial.Publisher == status(t, a, other).Publisher {
		t.Fatal("login must create an independent, closed profile")
	}
	action := func(c *http.Cookie, op, body string, want int) {
		t.Helper()
		if got := request(a, "POST", "manage/"+op, body, c, "").Code; got != want {
			t.Fatalf("%s: got %d, want %d", op, got, want)
		}
	}
	for _, op := range []string{"open", "end", "invite", "revoke", "password", "slug", "rotate", "metrics", "status"} {
		action(nil, op, "{}", 401)
	}
	for _, op := range []string{"end", "invite", "revoke", "metrics"} {
		action(m, op, "{}", 409)
	}
	for _, slug := range []string{"ab", "Mixed", "a/b", "app.js", strings.Repeat("a", 33)} {
		action(m, "slug", fmt.Sprintf(`{"slug":%q}`, slug), 400)
	}
	for _, slug := range []string{"manage", "whip"} {
		action(m, "slug", fmt.Sprintf(`{"slug":%q}`, slug), 409)
	}
	const name = `{"slug":"my-room"}`
	action(m, "slug", name, 200)
	action(other, "slug", name, 409)
	if status(t, a, m).Publisher != initial.Publisher {
		t.Fatal("slug changed bearer")
	}
	action(m, "rotate", "{}", 200)
	setPassword(t, a, m, "long password")
	ready := status(t, a, m)
	if ready.Slug != "my-room" || ready.Publisher == initial.Publisher {
		t.Fatal("bad offline changes")
	}
	if request(a, "POST", "whip", "offer", nil, ready.Publisher).Code != 401 {
		t.Fatal("published before open")
	}
	action(m, "open", "{}", 200)
	for _, op := range []string{"rotate", "slug", "open"} {
		action(m, op, "{}", 409)
	}
	if request(a, "POST", "whip", "offer", nil, initial.Publisher).Code != 401 {
		t.Fatal("accepted rotated bearer")
	}
	old := a.rooms[ready.Slug]
	join := func() *httptest.ResponseRecorder {
		return request(a, "POST", "my-room/join", `{"password":"long password"}`, nil, "")
	}
	res := join()
	if res.Code != 200 {
		t.Fatal("offline password lost")
	}
	viewer := res.Result().Cookies()[0]
	action(m, "invite", "{}", 409)
	setPassword(t, a, m, "")
	action(m, "invite", "{}", 200)
	setPassword(t, a, m, "long password")
	action(m, "end", "{}", 200)
	action(other, "slug", name, 409)
	action(m, "open", "{}", 200)
	next := status(t, a, m)
	if next.Slug != ready.Slug || next.Publisher != ready.Publisher || next.Password != "" || len(next.Invites) != 0 ||
		a.rooms[next.Slug].relayPath == old.relayPath || join().Code != 401 || request(a, "POST", "my-room/status", "{}", viewer, "").Code != 401 {
		t.Fatal("reopen should retain only slug and bearer")
	}
	action(m, "end", "{}", 200)
	action(m, "slug", `{"slug":""}`, 200)
	action(other, "slug", name, 200)
}

func TestPasswordChanges(t *testing.T) {
	a := fixture(t, nil)
	id, manager := openRoom(t, a)
	if len(id) != 8 || !validSlug.MatchString(id) {
		t.Fatal(id)
	}
	_, invite := issueInvite(t, a, manager)
	join := func(password string) *httptest.ResponseRecorder {
		return request(a, "POST", id+"/join", fmt.Sprintf(`{"password":%q}`, password), nil, "")
	}
	setPassword(t, a, manager, "first password")
	viewer := join("first password").Result().Cookies()[0]
	setPassword(t, a, manager, "second password")
	if join("first password").Code != 401 || join("second password").Code != 200 {
		t.Fatal("rotation failed")
	}
	setPassword(t, a, manager, "")
	if join("second password").Code != 401 || join("").Code != 401 {
		t.Fatal("removal failed")
	}
	if request(a, "POST", id+"/status", "{}", viewer, "").Code != 200 ||
		join(invite).Code != 200 {
		t.Fatal("password changes revoked viewer or invitation")
	}
}

func TestPrivacyAndRoles(t *testing.T) {
	a := fixture(t, nil)
	if request(a, "POST", "", `{"token":"invalid"}`, nil, "").Code != 401 {
		t.Fatal("invalid key accepted")
	}
	if request(a, "POST", "", `{"token":"`+digest(token)+`"}`, nil, "").Code != 401 {
		t.Fatal("stored digest accepted as host token")
	}
	id, manager := openRoom(t, a)
	setPassword(t, a, manager, "long password")
	if request(a, "GET", id, "", nil, "").Body.String() != request(a, "GET", "missing", "", nil, "").Body.String() {
		t.Fatal("room-specific unauthenticated HTML")
	}
	if request(a, "GET", id+"/metrics", "", nil, "").Body.String() != request(a, "GET", "missing/metrics", "", nil, "").Body.String() {
		t.Fatal("room-specific unauthenticated metrics HTML")
	}
	if request(a, "GET", id+"/other", "", nil, "").Code != 404 {
		t.Fatal("accepted unknown GET subpath")
	}
	for _, path := range []string{"/join", "/status", "/metrics", "/invite", "/end", "/password", "/whip", "/whep"} {
		for _, room := range []string{id, "missing"} {
			w := request(a, "POST", room+path, "{}", nil, "")
			if w.Code != 401 || w.Body.Len() != 0 {
				t.Fatalf("exposed %s", path)
			}
		}
	}
	for range 2 {
		w := request(a, "POST", id+"/join", `{"password":"long password"}`, nil, "")
		if w.Code != 200 {
			t.Fatal("shared password refused")
		}
		viewer := w.Result().Cookies()[0]
		if got := request(a, "POST", id+"/status", "{}", viewer, "").Body.String(); strings.TrimSpace(got) != `{"live":false}` {
			t.Fatalf("viewer saw %s", got)
		}
		for _, path := range []string{"/end", "/invite", "/password", "/whip"} {
			if request(a, "POST", id+path, "{}", viewer, token).Code != 401 {
				t.Fatal("viewer elevated", path)
			}
		}
		if request(a, "POST", "other/status", "{}", viewer, "").Code != 401 {
			t.Fatal("cross-room session")
		}
	}
	if request(a, "POST", id+"/whep", "", manager, "").Code != 401 {
		t.Fatal("manager bypassed viewer login")
	}
}

func TestPasswordLength(t *testing.T) {
	for _, char := range []string{"猫", "😀"} {
		for _, n := range []int{4, 11, 12, 86, 256, 257} {
			a := fixture(t, nil)
			id, manager := openRoom(t, a)
			password := strings.Repeat(char, n)
			if n < 12 || n > 256 {
				body := fmt.Sprintf(`{"password":%q}`, password)
				if request(a, "POST", "manage/password", body, manager, "").Code != 400 {
					t.Fatalf("accepted %d copies of %s", n, char)
				}
				continue
			}
			setPassword(t, a, manager, password)
			if request(a, "POST", id+"/join", fmt.Sprintf(`{"password":%q}`, password), nil, "").Code != 200 {
				t.Fatalf("cannot join with %d copies of %s", n, char)
			}
		}
	}
}

func TestClientIP(t *testing.T) {
	r := httptest.NewRequest("POST", "/", nil)
	r.RemoteAddr = "192.0.2.1:1234"
	for header, want := range map[string]string{
		"": "192.0.2.1", "::ffff:192.0.2.2": "192.0.2.2",
		"2001:db8::1": "2001:db8::/64", "2001:db8::abcd": "2001:db8::/64",
		"2001:db8:0:1::1": "2001:db8:0:1::/64",
	} {
		r.Header.Set("X-Real-IP", header)
		if got := clientIP(r, netip.MustParseAddr("192.0.2.1")); got != want {
			t.Errorf("%q: got %s, want %s", header, got, want)
		}
	}
}

func TestResume(t *testing.T) {
	a := fixture(t, nil)
	id, manager := openRoom(t, a)
	request(a, "POST", "manage/invite", "{}", manager, "")
	setPassword(t, a, manager, "long password")
	before := request(a, "POST", "manage/status", "{}", manager, "").Body.String()
	fresh := login(t, a, token)
	after := request(a, "POST", "manage/status", "{}", fresh, "")
	if after.Code != 200 || after.Body.String() != before {
		t.Fatal("login changed room, grants or expiry")
	}
	if request(a, "POST", id+"/join", `{"password":"long password"}`, nil, "").Code != 200 {
		t.Fatal("lost shared password")
	}
}

func TestRevokeInvitation(t *testing.T) {
	a := fixture(t, nil)
	id, m := openRoom(t, a)
	revokedID, revoked := issueInvite(t, a, m)
	otherID, other := issueInvite(t, a, m)
	setPassword(t, a, m, "long password")
	if !status(t, a, m).Invites[otherID] {
		t.Fatal("pending invite hidden")
	}
	revoke := func(code string) int {
		return request(a, "POST", "manage/revoke", fmt.Sprintf(`{"invite":%q}`, code), m, "").Code
	}
	join := func(code string) *httptest.ResponseRecorder {
		return request(a, "POST", id+"/join", fmt.Sprintf(`{"password":%q}`, code), nil, "")
	}
	if revoke(revokedID) != 200 || join(revoked).Code != 401 {
		t.Fatal("revocation did not invalidate the invitation")
	}
	viewer := join(other)
	if viewer.Code != 200 || revoke(otherID) != 409 {
		t.Fatal("another invitation must remain redeemable but cannot be revoked after use")
	}
	if request(a, "POST", id+"/status", "{}", viewer.Result().Cookies()[0], "").Code != 200 {
		t.Fatal("late revocation disconnected the viewer")
	}
}

func TestSingleRedemption(t *testing.T) {
	a := fixture(t, nil)
	id, m := openRoom(t, a)
	if !strings.Contains(request(a, "POST", "manage/status", "{}", m, "").Body.String(), `"shared":false`) {
		t.Fatal("manager cannot identify invite-only room")
	}
	if request(a, "POST", id+"/join", "{}", nil, "").Code != 401 {
		t.Fatal("invite-only room accepted empty password")
	}
	_, code := issueInvite(t, a, m)
	body := fmt.Sprintf(`{"password":%q}`, code)
	results := make(chan *httptest.ResponseRecorder, 2)
	for range 2 {
		go func() { results <- request(a, "POST", id+"/join", body, nil, "") }()
	}
	first, second := <-results, <-results
	if first.Code != 200 {
		first, second = second, first
	}
	if first.Code != 200 || second.Code != 401 {
		t.Fatal("expected exactly one redemption")
	}
	viewer := first.Result().Cookies()[0]
	for range 2 {
		if request(a, "POST", id+"/status", "{}", viewer, "").Code != 200 {
			t.Fatal("session not reusable")
		}
	}
}

func TestPublisherGrace(t *testing.T) {
	states := make(chan pathState, 1)
	deleted := make(chan string, 1)
	a := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case "GET":
			json.NewEncoder(w).Encode(map[string]any{"items": []pathState{<-states}})
		case "DELETE":
			deleted <- r.URL.Path
		}
	})
	id, m := openRoom(t, a)
	setPassword(t, a, m, "long password")
	relayPath := a.rooms[id].relayPath
	now := time.Now()
	for _, step := range []struct {
		minute int
		online bool
	}{{1, true}, {30, true}, {31, false}, {40, true}, {41, false}, {50, false}, {51, false}} {
		states <- pathState{Readers: []reader{}, Name: a.rooms[id].relayPath, Online: step.online}
		if err := a.refresh(now.Add(time.Duration(step.minute) * time.Minute)); err != nil {
			t.Fatal(err)
		}
		if status(t, a, m).Open != (step.minute < 51) {
			t.Fatal(step)
		}
	}
	if s := status(t, a, m); s.Password != "" || s.Slug != id {
		t.Fatal("expiry did not reset access")
	}
	select {
	case path := <-deleted:
		if path != "/v3/config/paths/delete/"+relayPath {
			t.Fatal(path)
		}
	default:
		t.Fatal("relay not torn down")
	}
}

func TestSnapshotRecovery(t *testing.T) {
	snapshots := make(chan string, 1)
	a := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "DELETE" {
			w.WriteHeader(503)
			return
		}
		if body := <-snapshots; body != "" {
			fmt.Fprint(w, body)
		} else {
			w.WriteHeader(503)
		}
	})
	id, manager := openRoom(t, a)
	path := a.rooms[id].relayPath
	live := fmt.Sprintf(`{"items":[{"name":%q,"readers":[],"online":true}]}`, path)
	missing := fmt.Sprintf(`{"items":[{"name":%q,"readers":[]}]}`, path)
	dup := fmt.Sprintf(`{"items":[{"name":%q,"readers":[],"online":false},{"name":%q,"readers":[],"online":true}]}`, path, path)
	for i, body := range []string{live, "", live, missing, dup, `{"items":[]}`} {
		snapshots <- body
		err := a.refresh(time.Now())
		if (err != nil) != (i == 5) {
			t.Fatalf("poll %d: %v", i, err)
		}
		state := request(a, "POST", "manage/status", "{}", manager, "")
		if state.Code != 200 || !strings.Contains(state.Body.String(), `"live":true`) {
			t.Fatal("snapshot failure changed live state or manager access")
		}
	}
}

func TestFailedExpiryIsFatal(t *testing.T) {
	snapshot := make(chan pathState, 1)
	a := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "DELETE" {
			w.WriteHeader(503)
			return
		}
		json.NewEncoder(w).Encode(map[string]any{"items": []pathState{<-snapshot}})
	})
	id, _ := openRoom(t, a)
	snapshot <- pathState{Readers: []reader{}, Name: a.rooms[id].relayPath}
	if err := a.refresh(time.Now().Add(a.idle)); err == nil {
		t.Fatal("failed revocation treated as a transient snapshot failure")
	}
}

func TestSignal(t *testing.T) {
	paths := make(chan string, 2)
	a := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.URL.Path, "/v3/config/paths/delete/") {
			return
		}
		if r.Method == "POST" {
			paths <- r.URL.Path
			w.Header().Set("Location", r.URL.Path+"/session")
			w.WriteHeader(201)
			return
		}
		w.WriteHeader(204)
	})
	_, m := openRoom(t, a)
	state := status(t, a, m)
	other := login(t, a, token+"2")
	if request(a, "POST", "manage/open", "{}", other, "").Code != 200 {
		t.Fatal("second room failed")
	}
	second := status(t, a, other)
	if request(a, "POST", "whip", "offer", nil, second.Publisher).Code != 201 || <-paths != "/"+a.rooms[second.Slug].relayPath+"/whip" {
		t.Fatal("misrouted second publisher")
	}
	w := request(a, "POST", "whip", "offer", nil, state.Publisher)
	location := strings.TrimPrefix(w.Header().Get("Location"), "/stream/")
	if w.Code != 201 || <-paths != "/"+a.rooms[state.Slug].relayPath+"/whip" || !strings.HasPrefix(location, "whip/session.") {
		t.Fatal("bad session URL")
	}
	if request(a, "DELETE", location+"x", "", nil, state.Publisher).Code != 401 {
		t.Fatal("accepted modified session URL")
	}
	for _, method := range []string{"PATCH", "DELETE"} {
		for _, auth := range []string{"", second.Publisher, state.Publisher} {
			w = request(a, method, location, "", nil, auth)
			if auth != state.Publisher && w.Code != 401 || auth == state.Publisher && w.Code != 204 {
				t.Fatal(method, w.Code)
			}
		}
	}
	for _, op := range []string{"end", "open"} {
		if request(a, "POST", "manage/"+op, "{}", m, "").Code != 200 {
			t.Fatal(op)
		}
	}
	if request(a, "DELETE", location, "", nil, state.Publisher).Code != 401 {
		t.Fatal("old session URL accepted after reopening")
	}
}

func TestMetrics(t *testing.T) {
	var roomID string
	a := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v3/paths/list":
			json.NewEncoder(w).Encode(map[string]any{"items": []any{map[string]any{
				"name":                 roomID,
				"online":               true,
				"onlineTime":           "2026-01-01T00:00:00Z",
				"tracks":               []string{"H264", "Opus"},
				"readers":              []any{map[string]string{"type": "webRTCSession", "id": "read-1"}},
				"inboundBytes":         500000,
				"outboundBytes":        450000,
				"inboundFramesInError": 2,
			}}})
		case "/v3/webrtcsessions/list":
			json.NewEncoder(w).Encode(map[string]any{
				"pageCount": 1, "itemCount": 3,
				"items": []map[string]any{
					{
						"id":                        "pub-1",
						"created":                   "2026-01-01T00:00:00Z",
						"remoteAddr":                "203.0.113.10:54321",
						"peerConnectionEstablished": true,
						"localCandidate":            "host/udp/192.0.2.1/8189",
						"remoteCandidate":           "srflx/udp/203.0.113.10/54321",
						"state":                     "publish",
						"path":                      roomID,
						"inboundBytes":              500000,
						"inboundRTPPackets":         1000,
						"inboundRTPPacketsLost":     5,
						"inboundRTPPacketsJitter":   12.5,
						"inboundRTCPPackets":        40,
					},
					{
						"id":                      "read-1",
						"state":                   "read",
						"path":                    roomID,
						"remoteAddr":              "198.51.100.22:40000",
						"outboundBytes":           450000,
						"outboundRTPPackets":      980,
						"outboundRTCPPackets":     25,
						"outboundFramesDiscarded": 1,
					},
					{
						"id":            "other-room-read",
						"state":         "read",
						"path":          "unrelated",
						"outboundBytes": 999999,
					},
				},
			})
		default:
			w.WriteHeader(404)
		}
	})
	id, manager := openRoom(t, a)
	setPassword(t, a, manager, "long password")
	roomID = a.rooms[id].relayPath
	if err := a.refresh(time.Now()); err != nil {
		t.Fatal(err)
	}
	a.sample(<-a.samples)
	joinRes := request(a, "POST", id+"/join", `{"password":"long password"}`, nil, "")
	if joinRes.Code != 200 {
		t.Fatal("join failed", joinRes.Code)
	}
	viewer := joinRes.Result().Cookies()[0]
	for path, actor := range map[string]*http.Cookie{"manage": manager, id: viewer} {
		w := request(a, "POST", path+"/metrics", "{}", actor, "")
		if w.Code != 200 {
			t.Fatalf("metrics returned %d", w.Code)
		}
		body := w.Body.String()
		for _, ip := range []string{"203.0.113.10", "192.0.2.1", "198.51.100.22"} {
			if strings.Contains(body, ip) {
				t.Fatalf("metrics leaked IP %s: %s", ip, body)
			}
		}
		var m roomMetrics
		if err := json.Unmarshal(w.Body.Bytes(), &m); err != nil {
			t.Fatal(err)
		}
		if !m.Live || m.Viewers != 1 || len(m.Tracks) != 2 || m.Ingest == nil {
			t.Fatalf("unexpected metrics: %+v", m)
		}
		if m.Ingest.RTPPacketsLost != 5 || m.Ingest.Transport != "srflx/udp" || m.Delivery.Sessions != 1 || m.Delivery.FramesDiscarded != 1 || m.Delivery.OutboundBytes != 450000 || m.FramesInError != 2 || m.Ingest.Jitter != 12.5 {
			t.Fatalf("unexpected ingest/delivery metrics: %+v %+v", m.Ingest, m.Delivery)
		}
	}
}

func TestManagementSession(t *testing.T) {
	a := fixture(t, nil)
	id, first := openRoom(t, a)
	other := login(t, a, token+"2")
	_, code := issueInvite(t, a, first)
	setPassword(t, a, first, "long password")
	before := status(t, a, first)
	current := login(t, a, token)
	poll := func(c *http.Cookie) *httptest.ResponseRecorder {
		return request(a, "POST", "manage/status", "{}", c, "")
	}
	if current.MaxAge != 86400 || current.Value == first.Value || poll(first).Code != 401 || poll(other).Code != 200 {
		t.Fatal("bad login rotation")
	}
	for _, secret := range []string{before.Password, before.Publisher, code} {
		if strings.Contains(poll(current).Body.String(), secret) {
			t.Fatal("secret in poll")
		}
	}
	a.profiles["fixture"].expires = time.Now()
	if poll(current).Code != 401 {
		t.Fatal("expired cookie")
	}
	current = login(t, a, token)
	logout := request(a, "POST", "manage/logout", "{}", current, "")
	if logout.Code != 200 || logout.Result().Cookies()[0].MaxAge != -1 || poll(current).Code != 401 || poll(nil).Code != 401 {
		t.Fatal("logout failed")
	}
	after := status(t, a, login(t, a, token))
	if !after.Open || after.Publisher != before.Publisher || after.Password != before.Password || request(a, "POST", id+"/join", fmt.Sprintf(`{"password":%q}`, code), nil, "").Code != 200 {
		t.Fatal("lost broadcast on logout")
	}
}

func TestStaleMutation(t *testing.T) {
	a := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "DELETE" {
			t.Error("unexpected relay request")
		}
	})
	m := login(t, a, token)
	other := login(t, a, token+"2")
	closed := status(t, a, m)
	request(a, "POST", "manage/open", "{}", m, "")
	opened := status(t, a, m)
	request(a, "POST", "manage/end", "{}", m, "")
	stale := func(c *http.Cookie, op, revision, body string) {
		t.Helper()
		r := httptest.NewRequest("POST", "/stream/manage/"+op, strings.NewReader(body))
		r.AddCookie(c)
		r.Header.Set("X-Stream", "1")
		r.Header.Set("If-Match", revision)
		w := httptest.NewRecorder()
		a.ServeHTTP(w, r)
		if w.Code != 412 {
			t.Fatal(op, w.Code)
		}
	}
	stale(m, "open", closed.Revision, "{}")
	stale(other, "open", closed.Revision, "{}")
	request(a, "POST", "manage/open", "{}", m, "")
	stale(m, "end", opened.Revision, "{}")
	stale(m, "password", opened.Revision, `{"password":"old password"}`)
	if s := status(t, a, m); !s.Open || s.Shared {
		t.Fatal("changed new room")
	}
}

func TestOpenLostAcknowledgement(t *testing.T) {
	for _, deleted := range []bool{true, false} {
		a := fixture(t, nil)
		m, other := login(t, a, token), login(t, a, token+"2")
		started, release := make(chan struct{}), make(chan struct{})
		cleaned := make(chan string, 1)
		relay := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Method == "POST" {
				close(started)
				<-release
				w.WriteHeader(503)
				return
			}
			cleaned <- r.URL.Path
			if !deleted {
				w.WriteHeader(503)
			}
		}))
		defer relay.Close()
		a.relay.api = relay.URL
		done := make(chan int, 1)
		go func() { done <- request(a, "POST", "manage/open", "{}", m, "").Code }()
		<-started
		poll := make(chan int, 1)
		go func() { poll <- request(a, "POST", "manage/status", "{}", other, "").Code }()
		select {
		case code := <-poll:
			if code != 200 {
				t.Error(code)
			}
		case <-time.After(time.Second):
			t.Error("control request blocked another profile")
		}
		close(release)
		if <-done != 503 || len(a.rooms) != 0 || len(cleaned) != 1 || !strings.HasPrefix(<-cleaned, "/v3/config/paths/delete/") {
			t.Fatal("did not reconcile uncertain path")
		}
		if (len(a.fatal) > 0) == deleted {
			t.Fatal("wrong restart decision")
		}
	}
}

func TestPlaybackBudgetAndReconnect(t *testing.T) {
	a := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "DELETE" {
			w.WriteHeader(204)
			return
		}
		w.Header().Set("ID", "one")
		w.Header().Set("Location", r.URL.Path+"/resource")
		w.WriteHeader(201)
	})
	id, m := openRoom(t, a)
	_, code := issueInvite(t, a, m)
	viewer := request(a, "POST", id+"/join", fmt.Sprintf(`{"password":%q}`, code), nil, "").Result().Cookies()[0]
	play := func() *httptest.ResponseRecorder { return request(a, "POST", id+"/whep", "offer", viewer, "") }
	first := play()
	if first.Code != 201 || play().Code != 429 {
		t.Fatal("duplicate playback")
	}
	for range cap(a.offers) {
		a.offers <- struct{}{}
	}
	location := strings.TrimPrefix(first.Header().Get("Location"), "/stream/")
	if request(a, "DELETE", location, "", viewer, "").Code != 204 {
		t.Fatal("cleanup starved")
	}
	r := a.rooms[id]
	now := time.Now()
	r.reconcileReaders(now.Add(3*time.Minute), []reader{{ID: "one"}})
	if len(r.viewers) != 1 || r.viewers[viewer.Value].reader != "one" {
		t.Fatal("lost active grant")
	}
	r.reconcileReaders(now.Add(4*time.Minute), nil)
	if play().Code != 429 {
		t.Fatal("global negotiation cap")
	}
	<-a.offers
	if play().Code != 201 {
		t.Fatal("cannot reconnect with spent invitation")
	}
	r.reconcileReaders(now.Add(8*time.Minute), nil)
	if play().Code != 401 || len(r.viewers) != 0 {
		t.Fatal("abandoned grant retained")
	}
}

func TestSampleAcrossRooms(t *testing.T) {
	calls := 0
	a := fixture(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "DELETE" {
			return
		}
		calls++
		if calls > 2 {
			w.WriteHeader(503)
			return
		}
		page := r.URL.Query().Get("page")
		fmt.Fprintf(w, `{"pageCount":2,"itemCount":2,"items":[{"id":%q,"path":%q,"state":"read","outboundBytes":%s}]}`, page, page, page)
	})
	id, m := openRoom(t, a)
	second := login(t, a, token+"2")
	request(a, "POST", "manage/open", "{}", second, "")
	other := status(t, a, second).Slug
	a.rooms[id].relayPath = "0"
	a.rooms[other].relayPath = "1"
	paths := map[string]pathState{"0": {Name: "0"}, "1": {Name: "1"}}
	a.sample(paths)
	done := make(chan bool, 8)
	for i := range 8 {
		go func() {
			var metrics roomMetrics
			c := []*http.Cookie{m, second}[i%2]
			res := request(a, "POST", "manage/metrics", "{}", c, "")
			done <- json.Unmarshal(res.Body.Bytes(), &metrics) == nil && metrics.Delivery.OutboundBytes == uint64(i%2)
		}()
	}
	for range 8 {
		if !<-done {
			t.Fatal("wrong sample")
		}
	}
	if calls != 2 {
		t.Fatal("panel fetched another sample")
	}
	a.rooms[id].metrics.SampledAt = time.Now().Add(-time.Minute)
	a.sample(paths)
	if !strings.Contains(request(a, "POST", "manage/metrics", "{}", m, "").Body.String(), `"stale":true`) || a.failedPolls != 0 {
		t.Fatal("optional telemetry affected lifecycle")
	}
	request(a, "POST", "manage/end", "{}", m, "")
	request(a, "POST", "manage/open", "{}", m, "")
	calls = 0
	a.sample(paths)
	if request(a, "POST", "manage/metrics", "{}", m, "").Code != 503 {
		t.Fatal("old sample crossed broadcast")
	}
}

func TestAdmissionWindows(t *testing.T) {
	a := fixture(t, nil)
	now := time.Now()
	for i := range 10000 {
		if a.joinAttempts.limited(fmt.Sprint(i), now) {
			t.Fatal("early limit", i)
		}
	}
	if request(a, "POST", "missing/join", "{}", nil, "").Code != 429 {
		t.Fatal("join table not bounded")
	}
	login(t, a, token)
	for range 19 {
		if a.joinAttempts.limited("0", now) {
			t.Fatal("existing source blocked")
		}
	}
	if !a.joinAttempts.limited("0", now) || a.joinAttempts.limited("0", now.Add(time.Minute)) || len(a.joinAttempts.attempts) != 1 {
		t.Fatal("window reset")
	}
	r := httptest.NewRequest("POST", "/", nil)
	r.RemoteAddr = "192.0.2.1:1001"
	r.Header.Set("X-Real-IP", "203.0.113.1")
	for _, peer := range []netip.Addr{{}, netip.MustParseAddr("127.0.0.1")} {
		if clientIP(r, peer) != "192.0.2.1" {
			t.Fatal("untrusted header")
		}
	}
}

func TestActionBodiesAndHead(t *testing.T) {
	a := fixture(t, nil)
	id, m := openRoom(t, a)
	for _, body := range []string{`null`, `[]`, `{}{}`, `{} junk`, `{"password":null}`, `{"Password":"long password"}`, `{"password":"long password","password":"long password"}`, `{"password":"long password","token":"x"}`, `{"password":"             "}`, `{"password":"long password"}` + strings.Repeat(" ", 128<<10)} {
		if request(a, "POST", "manage/password", body, m, "").Code != 400 {
			t.Error("accepted malformed password request", len(body))
		}
	}
	if request(a, "POST", "manage/status", `{"password":"test"}`, m, "").Code != 400 {
		t.Fatal("unused field")
	}
	setPassword(t, a, m, "  long password ")
	if request(a, "POST", id+"/join", `{"password":"long password"}`, nil, "").Code != 401 {
		t.Fatal("trimmed password")
	}
	for _, path := range []string{"", "app.js", "style.css", "manage", id, id + "/metrics", id + "/missing"} {
		head := request(a, "HEAD", path, "", nil, "")
		get := request(a, "GET", path, "", nil, "")
		if head.Code != get.Code || head.Body.Len() != 0 || head.Header().Get("Content-Type") != get.Header().Get("Content-Type") {
			t.Error("HEAD mismatch", path)
		}
	}
}

func TestManagementLog(t *testing.T) {
	var out bytes.Buffer
	old := slog.Default()
	defer slog.SetDefault(old)
	slog.SetDefault(slog.New(slog.NewJSONHandler(&out, nil)))
	a := fixture(t, func(w http.ResponseWriter, r *http.Request) {})
	request(a, "POST", "", `{"token":"bad-token"}`, nil, "")
	if !strings.Contains(out.String(), "login denied") || strings.Contains(out.String(), "host") {
		t.Fatal("misattributed failure")
	}
	id, m := openRoom(t, a)
	_, code := issueInvite(t, a, m)
	setPassword(t, a, m, "test password")
	n := out.Len()
	s := status(t, a, m)
	if n != out.Len() {
		t.Fatal("polling logged")
	}
	path := a.rooms[id].relayPath
	request(a, "POST", "manage/end", "{}", m, "")
	request(a, "POST", "manage/logout", "{}", m, "")
	for _, op := range []string{"login", "open", "invite", "password", "end", "logout"} {
		if !strings.Contains(out.String(), `"host":"fixture","action":"`+op+`"`) {
			t.Fatal("missing event", op)
		}
	}
	for _, secret := range []string{token, digest(token), m.Value, s.Publisher, s.Password, path, code, "bad-token"} {
		if strings.Contains(out.String(), secret) {
			t.Fatal("sensitive log data")
		}
	}
}
