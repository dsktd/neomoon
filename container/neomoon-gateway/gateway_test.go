package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

// isolateDeps hides this machine's Nix store from the ELPA lookups: no package is found, none
// stays cached from another test, and both maps come back as they were.
func isolateDeps(t *testing.T) {
	t.Helper()
	depMu.Lock()
	dirs, miss := depDirs, depMiss
	depDirs, depMiss = map[string]string{}, map[string]time.Time{}
	for _, d := range bundleLibs {
		depMiss[d] = time.Now()
	}
	depMu.Unlock()
	t.Cleanup(func() { depMu.Lock(); depDirs, depMiss = dirs, miss; depMu.Unlock() })
}

func setup(t *testing.T) (*Server, string, string) {
	t.Helper()
	isolateDeps(t)
	home := t.TempDir()
	bus := filepath.Join(home, "claude/.services/bus")
	os.MkdirAll(filepath.Join(bus, "user"), 0o700)
	os.MkdirAll(filepath.Join(home, "claude/.services/approve/requests"), 0o700)
	here := filepath.Join(home, "gw")
	srcs, err := ParseSources(defaultSources, home)
	if err != nil {
		t.Fatal(err)
	}
	devs := Devices{dir: filepath.Join(here, "devices")}
	key := "k3y"
	os.MkdirAll(devs.dir, 0o700)
	os.WriteFile(devs.path("neomoon-phone"), []byte(`{"name":"neomoon-phone","sha256":"`+hashKey(key)+`"}`), 0o600)
	j := NewJournal(42)
	pairs := Pairings{dir: filepath.Join(here, "pair"), devices: devs, now: time.Now}
	s := &Server{devices: devs, pairs: pairs, journal: j, beat: time.Hour, client: Client{src: "../emacs-next", ca: filepath.Join(home, "ca.crt")}, actor: &Actor{
		bus: bus, approve: filepath.Join(home, "claude/.services/approve"), emacs: []string{"false"},
		logFile: filepath.Join(here, "actions.jsonl"), now: time.Now, done: map[string]Result{},
		sendHook: func(Device, string, string, string) error { return nil },
	}}
	inbox := filepath.Join(bus, "user", "inbox.jsonl")
	os.WriteFile(inbox, []byte(`{"id":"1","alarm":"a","msg":"one"}`+"\n"), 0o600)
	j.Scan(srcs)
	return s, key, home
}

func do(t *testing.T, s *Server, key, method, path, body string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	if key != "" {
		req.Header.Set("X-Homun-Key", key)
	}
	rec := httptest.NewRecorder()
	s.Handler().ServeHTTP(rec, req)
	return rec
}

func TestKeyRefusedAtOnce(t *testing.T) {
	s, key, _ := setup(t)
	if do(t, s, "nope", "GET", "/roles", "").Code != 401 {
		t.Fatal("a wrong key must be refused")
	}
	if rec := do(t, s, key, "GET", "/roles", ""); rec.Code != 200 {
		t.Fatal("the key must work")
	}
	os.Remove(s.devices.path("neomoon-phone"))
	if do(t, s, key, "GET", "/roles", "").Code != 401 {
		t.Fatal("a deleted device must be refused at once")
	}
}

func TestKeyHeaderNewAndOld(t *testing.T) {
	s, key, _ := setup(t)
	for _, name := range []string{"X-Neomoon-Key", "X-Homun-Key"} {
		req := httptest.NewRequest("GET", "/roles", nil)
		req.Header.Set(name, key)
		rec := httptest.NewRecorder()
		s.Handler().ServeHTTP(rec, req)
		if rec.Code != 200 {
			t.Fatalf("%s must carry the key: %d", name, rec.Code)
		}
	}
}

func TestCursorResumesAndResets(t *testing.T) {
	s, _, home := setup(t)
	recs, reset, _ := s.journal.Since("42-0")
	if reset || len(recs) != 1 || recs[0].Source != "user" {
		t.Fatalf("since 0: %v %v", recs, reset)
	}
	f, _ := os.OpenFile(filepath.Join(home, "claude/.services/bus/user/inbox.jsonl"), os.O_APPEND|os.O_WRONLY, 0)
	f.WriteString(`{"id":"2","msg":"two"}` + "\n" + `{"id":"3","msg":"par`)
	f.Close()
	srcs, _ := ParseSources(defaultSources, home)
	s.journal.Scan(srcs)
	recs, _, _ = s.journal.Since("42-1")
	if len(recs) != 1 || !strings.Contains(string(recs[0].Data), "two") {
		t.Fatalf("a partial line must wait: %v", recs)
	}
	if _, reset, _ := s.journal.Since("41-1"); !reset {
		t.Fatal("a cursor of another run must reset")
	}
}

func TestComposeOnceAndPermissions(t *testing.T) {
	s, key, home := setup(t)
	act := `{"id":"c1","ts":1,"kind":"compose","args":{"role":"manager","text":"hi"}}`
	var r1, r2 Result
	json.Unmarshal(do(t, s, key, "POST", "/act", act).Body.Bytes(), &r1)
	json.Unmarshal(do(t, s, key, "POST", "/act", act).Body.Bytes(), &r2)
	files, _ := os.ReadDir(filepath.Join(home, "claude/.services/bus/manager/user/neomoon-phone"))
	if !r1.OK || !r2.Again || len(files) != 1 {
		t.Fatalf("compose once: %+v %+v %d files", r1, r2, len(files))
	}
	secret := `{"id":"c2","kind":"compose","args":{"role":"manager","text":"pw","secret":"true"}}`
	if do(t, s, key, "POST", "/act", secret).Code != 403 {
		t.Fatal("a secret needs the secrets permission")
	}
	if strings.Contains(do(t, s, key, "POST", "/act", `{"id":"a1","kind":"approve","args":{"id":"x","answer":"allow"}}`).Body.String(), `"ok":true`) {
		t.Fatal("allowing a prompt from a device stays refused")
	}
	if do(t, s, key, "POST", "/act", `{"id":"e1","kind":"api","argv":["load","file","x"]}`).Code != 403 {
		t.Fatal("api outside the allow-list must be refused")
	}
}

func TestApiAllowsTrackerShowAndStateOnly(t *testing.T) {
	s, key, _ := setup(t)
	s.actor.emacs = []string{"true"}
	for id, argv := range map[string]string{
		"t1": `["tracker","show","id","7"]`,
		"t2": `["tracker","state","id","7","state","done"]`,
		"h1": `["term","propose","text","df -h","asked","1"]`, // the Run on host button
	} {
		body := `{"id":"` + id + `","kind":"api","argv":` + argv + `}`
		if c := do(t, s, key, "POST", "/act", body).Code; c != 200 {
			t.Fatalf("%s: status %d", argv, c)
		}
	}
	for id, argv := range map[string]string{
		"n1": `["tracker","add","title","x"]`,
		"n2": `["tracker","note","id","7","text","x"]`,
		"n3": `["term","read"]`, // the screen reaches a device only as the relayed document
	} {
		body := `{"id":"` + id + `","kind":"api","argv":` + argv + `}`
		if c := do(t, s, key, "POST", "/act", body).Code; c != 403 {
			t.Fatalf("%s must be refused, status %d", argv, c)
		}
	}
}

func TestRecreateFilesOnlyTheCockpitRequest(t *testing.T) {
	s, _, home := setup(t)
	spool := filepath.Join(home, "claude/.services/host/requests/cockpit")
	s.actor.spool = spool
	plain := Device{Name: "phone"}
	if r := s.actor.Do(plain, Action{ID: "r1", Kind: "recreate"}); r.OK {
		t.Fatal("recreate needs the approve permission")
	}
	dev := Device{Name: "phone"}
	if r := s.actor.Do(dev, Action{ID: "r2", Kind: "recreate"}); r.OK {
		t.Fatal("no spool must fail")
	}
	os.MkdirAll(spool, 0o700)
	if r := s.actor.Do(dev, Action{ID: "r3", Kind: "recreate", Args: map[string]string{"force": "true"}}); !r.OK {
		t.Fatalf("recreate: %+v", r)
	}
	files, _ := os.ReadDir(spool)
	if len(files) != 1 {
		t.Fatalf("one request file, got %d", len(files))
	}
	b, _ := os.ReadFile(filepath.Join(spool, files[0].Name()))
	var req struct {
		Kind string
		From string
		Args map[string]bool
	}
	json.Unmarshal(b, &req)
	if req.Kind != "recreate" || req.From != "cockpit" || req.Args["force"] {
		t.Fatalf("request: %s", b)
	}
}

func TestLiveFilesOnlyTheCockpitRequest(t *testing.T) {
	s, _, home := setup(t)
	spool := filepath.Join(home, "claude/.services/host/requests/cockpit")
	s.actor.spool = spool
	os.MkdirAll(spool, 0o700)
	rev := strings.Repeat("ab", 20)
	if r := s.actor.Do(Device{Name: "phone", ReadOnly: true}, Action{ID: "v1", Kind: "live", Args: map[string]string{"action": "off"}}); r.OK {
		t.Fatal("a read-only device cannot use live")
	}
	dev := Device{Name: "phone"}
	bad := []map[string]string{{"action": "rm"}, {"action": "on", "rev": rev}, {"action": "to"},
		{"action": "to", "rev": "main"}, {"action": "to", "rev": rev[:39]}, {}}
	for i, args := range bad {
		if r := s.actor.Do(dev, Action{ID: fmt.Sprintf("b%d", i), Kind: "live", Args: args}); r.OK {
			t.Fatalf("%v must be refused", args)
		}
	}
	if files, _ := os.ReadDir(spool); len(files) != 0 {
		t.Fatalf("a refused action wrote %d files", len(files))
	}
	for i, args := range []map[string]string{{"action": "on"}, {"action": "off"}, {"action": "to", "rev": rev}} {
		if r := s.actor.Do(dev, Action{ID: fmt.Sprintf("g%d", i), Kind: "live", Args: args}); !r.OK {
			t.Fatalf("%v: %+v", args, r)
		}
	}
	files, _ := os.ReadDir(spool)
	if len(files) != 3 {
		t.Fatalf("three request files, got %d", len(files))
	}
	for _, f := range files {
		b, _ := os.ReadFile(filepath.Join(spool, f.Name()))
		var req struct {
			Kind string
			From string
			Args map[string]string
		}
		json.Unmarshal(b, &req)
		if req.Kind != "live" || req.From != "cockpit" || len(req.Args) > 2 {
			t.Fatalf("request: %s", b)
		}
	}
}

func TestApproveAnswersOnceAndJournals(t *testing.T) {
	s, key, home := setup(t)
	dev := Device{Name: "phone"}
	approve := filepath.Join(home, "claude/.services/approve")
	if err := s.actor.answer(dev, "1-1", "deny", ""); err == nil {
		t.Fatal("no request, no answer")
	}
	os.WriteFile(filepath.Join(approve, "requests", "1-1.json"), []byte(`{"id":"1-1"}`), 0o600)
	if err := s.actor.answer(dev, "1-1", "allow", ""); err == nil {
		t.Fatal("a device may not allow: allowing is the terminal's alone")
	}
	if err := s.actor.answer(dev, "1-1", "deny", ""); err != nil {
		t.Fatal(err)
	}
	got, _ := os.ReadFile(filepath.Join(approve, "answers", "1-1"))
	line, _ := os.ReadFile(filepath.Join(approve, "journal.jsonl"))
	if string(got) != "deny" || strings.Count(string(line), "\n") != 1 || !strings.Contains(string(line), `"via":"phone"`) {
		t.Fatalf("answer %q journal %q", got, line)
	}
	_ = key
}

func TestDenyCarriesTheReason(t *testing.T) {
	s, _, home := setup(t)
	dev := Device{Name: "phone"}
	approve := filepath.Join(home, "claude/.services/approve")
	os.WriteFile(filepath.Join(approve, "requests", "1-2.json"), []byte(`{"id":"1-2"}`), 0o600)
	if err := s.actor.answer(dev, "1-2", "deny", `not "main"`); err != nil {
		t.Fatal(err)
	}
	got, _ := os.ReadFile(filepath.Join(approve, "answers", "1-2"))
	if string(got) != `{"behavior":"deny","message":"not \"main\""}` {
		t.Fatalf("answer %s", got)
	}
}

// Every scene the neomoond store keeps reaches the phone, not only approvals.
func TestScenesAndClosesAreRecords(t *testing.T) {
	_, _, home := setup(t)
	stage := filepath.Join(home, "claude/.homun/state/stage")
	os.MkdirAll(filepath.Join(stage, "closed"), 0o700)
	os.WriteFile(filepath.Join(stage, "approve-1-1.json"), []byte(`{"id":"approve-1-1"}`), 0o600)
	os.WriteFile(filepath.Join(stage, "other.json"), []byte(`{"id":"other"}`), 0o600)
	os.WriteFile(filepath.Join(stage, "closed", "approve-0-0.json"), []byte(`{"id":"approve-0-0"}`), 0o600)
	srcs, _ := ParseSources(defaultSources, home)
	j := NewJournal(1)
	j.Scan(srcs)
	var kinds []string
	for _, r := range j.Tail(10, 1<<20) {
		kinds = append(kinds, r.Kind+":"+r.Source)
	}
	if strings.Join(kinds, " ") != "bus:user scene:approve-1-1.json scene:other.json closed:approve-0-0.json" {
		t.Fatalf("records %v", kinds)
	}
}

// A snapshot carries the whole transcript stretch the ring holds, not only the newest records,
// so a phone that was away or reset does not keep a hole in its transcript.
func TestSnapshotKeepsTranscriptHistory(t *testing.T) {
	j := NewJournal(1)
	for i := 0; i < 1000; i++ {
		j.add("transcript", "s", []byte(fmt.Sprintf(`{"n":%d}`, i)))
	}
	j.add("bus", "user", []byte(`{"id":"b"}`))
	got := j.Snapshot(400, 512<<10)
	if len(got) != 1001 || got[0].Seq != 1 || got[len(got)-1].Kind != "bus" {
		t.Fatalf("snapshot has %d records, first seq %d", len(got), got[0].Seq)
	}
}

func TestPinnedTranscript(t *testing.T) {
	home := t.TempDir()
	dir := filepath.Join(home, ".claude/projects", strings.ReplaceAll(filepath.Join(home, "claude"), "/", "-"))
	os.MkdirAll(dir, 0o700)
	os.WriteFile(filepath.Join(dir, "old.jsonl"), []byte(`{"n":1}`+"\n"), 0o600)
	os.WriteFile(filepath.Join(dir, "pin.jsonl"), []byte(`{"n":2}`+"\n"), 0o600)
	os.WriteFile(filepath.Join(home, ".claude/manager-session"), []byte("pin\n"), 0o600)
	srcs, err := ParseSources("transcript pinned "+filepath.Join(home, "claude"), home)
	if err != nil {
		t.Fatal(err)
	}
	j := NewJournal(1)
	j.Scan(srcs)
	f, _ := os.OpenFile(filepath.Join(dir, "pin.jsonl"), os.O_APPEND|os.O_WRONLY, 0)
	f.WriteString(`{"n":3}` + "\n")
	f.Close()
	j.Scan(srcs)
	recs := j.Tail(10, 1<<20)
	if len(recs) != 2 || recs[1].Source != "pin" || string(recs[1].Data) != `{"n":3}` {
		t.Fatalf("records %+v", recs)
	}
}

// Every other role's Claude state mounted at /mnt/<role>-claude: its pinned session (else its
// newest) is followed too, under the source <role>/<session>, so the phone can show that role.
func TestRoleTranscripts(t *testing.T) {
	home := t.TempDir()
	mnt := filepath.Join(home, "mnt")
	pinned := filepath.Join(mnt, "beta-claude/projects/-a")
	other := filepath.Join(mnt, "gamma-claude/projects/-b")
	os.MkdirAll(pinned, 0o700)
	os.MkdirAll(other, 0o700)
	os.WriteFile(filepath.Join(pinned, "newer.jsonl"), []byte(`{"n":0}`+"\n"), 0o600)
	os.WriteFile(filepath.Join(pinned, "s1.jsonl"), []byte(`{"n":1}`+"\n"), 0o600)
	os.Chtimes(filepath.Join(pinned, "s1.jsonl"), time.Unix(1, 0), time.Unix(1, 0))
	os.WriteFile(filepath.Join(mnt, "beta-claude/beta-session"), []byte("s1\n"), 0o600)
	os.WriteFile(filepath.Join(other, "s2.jsonl"), []byte(`{"n":2}`+"\n"), 0o600)
	srcs, err := ParseSources("transcript roles ~/mnt/*-claude", home)
	if err != nil {
		t.Fatal(err)
	}
	j := NewJournal(1)
	j.Scan(srcs)
	var got []string
	for _, r := range j.Tail(10, 1<<20) {
		got = append(got, r.Kind+":"+r.Source+":"+string(r.Data))
	}
	if strings.Join(got, " ") != `transcript:beta/s1:{"n":1} transcript:gamma/s2:{"n":2}` {
		t.Fatalf("records %v", got)
	}
}

func TestFontsServedFramedAndAuthed(t *testing.T) {
	s, key, home := setup(t)
	f := filepath.Join(home, "Mono.ttf")
	os.WriteFile(f, []byte("fontbytes"), 0o600)
	s.client.fonts = []string{f, filepath.Join(home, "missing.ttf")}
	if do(t, s, "", "GET", "/fonts", "").Code != 401 {
		t.Fatal("fonts need a device key")
	}
	rec := do(t, s, key, "GET", "/fonts", "")
	sum := sha256.Sum256([]byte("fontbytes"))
	want := hex.EncodeToString(sum[:]) + " Mono.ttf 9\nfontbytes\n"
	if rec.Code != 200 || rec.Body.String() != want {
		t.Fatalf("got %d %q", rec.Code, rec.Body.String())
	}
	s.client.fonts = nil
	if do(t, s, key, "GET", "/fonts", "").Code != 404 {
		t.Fatal("no list, no fonts")
	}
}

func TestComposeHeadlessGoesToStream(t *testing.T) {
	s, key, home := setup(t)
	base := filepath.Join(home, "claude/.services/mechanic")
	os.MkdirAll(filepath.Join(base, "stream"), 0o700)
	os.WriteFile(filepath.Join(base, "session-mode"), []byte("headless\n"), 0o600)
	fifo := filepath.Join(base, "stream", "in")
	if err := syscall.Mkfifo(fifo, 0o600); err != nil {
		t.Fatal(err)
	}
	act := `{"id":"h1","kind":"compose","args":{"role":"mechanic","text":"to mechanic"}}`
	if r := do(t, s, key, "POST", "/act", act); !strings.Contains(r.Body.String(), "not reading") {
		t.Fatalf("no reader must fail: %s", r.Body.String())
	}
	got := make(chan string, 1)
	go func() {
		f, _ := os.Open(fifo)
		b, _ := io.ReadAll(f)
		got <- string(b)
	}()
	time.Sleep(100 * time.Millisecond)
	act = `{"id":"h2","kind":"compose","args":{"role":"mechanic","text":"to mechanic"}}`
	do(t, s, key, "POST", "/act", act)
	var turn struct {
		Message struct{ Content []struct{ Text string } }
	}
	if err := json.Unmarshal([]byte(<-got), &turn); err != nil || len(turn.Message.Content) != 1 {
		t.Fatalf("stream turn: %v %+v", err, turn)
	}
	if text := turn.Message.Content[0].Text; !strings.Contains(text, `source="user" device="neomoon-phone"`) || !strings.HasSuffix(text, "to mechanic</channel>") {
		t.Fatalf("stream turn: %q", text)
	}
	if _, err := os.Stat(filepath.Join(base, "../bus/mechanic/user/phone")); err == nil {
		t.Fatal("a headless role's words must not sit in the bus")
	}
}

func TestGlanceFileIsStreamedOncePerChange(t *testing.T) {
	home := t.TempDir()
	srcs, err := ParseSources(defaultSources, home)
	if err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(home, "claude/.homun/state/phone")
	os.MkdirAll(dir, 0o700)
	file := filepath.Join(dir, "glance.json")
	os.WriteFile(file, []byte(`{"tasks":[]}`), 0o600)
	j := NewJournal(1)
	j.Scan(srcs)
	j.Scan(srcs)
	n := 0
	for _, r := range j.ring {
		if r.Kind == "glance" {
			n++
		}
	}
	if n != 1 {
		t.Fatalf("glance records = %d, want 1", n)
	}
}

func TestWidgetAnswerIsSharedAndSentOnce(t *testing.T) {
	s, key, home := setup(t)
	dir := filepath.Join(home, "claude/.homun/state/widgets")
	s.actor.widgets = dir
	text := "[clicked later on u1] homun:click/later?state=done"
	act := func(id string) Result {
		var r Result
		body := `{"id":"` + id + `","kind":"compose","args":{"role":"manager","text":` + fmt.Sprintf("%q", text) + `}}`
		json.Unmarshal(do(t, s, key, "POST", "/act", body).Body.Bytes(), &r)
		return r
	}
	act("w1")
	r := act("w2") // another action, same widget: the second answer is not sent
	files, _ := os.ReadDir(filepath.Join(home, "claude/.services/bus/manager/user/neomoon-phone"))
	if !r.OK || len(files) != 1 {
		t.Fatalf("one answer sent: %+v, %d files", r, len(files))
	}
}
