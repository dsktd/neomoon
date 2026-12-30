package main

import (
	"encoding/json"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// A fake unit neomoon-run on both its sockets. It knows four hosts: laptop, which lets devices in; off,
// which never answers; old, from before `devices`, which ends the connection; and shut, which refuses.
type fakeUnit struct {
	mu    sync.Mutex
	asked []map[string]any // the first line of each connection
	say   string           // what the words socket answers; "" ends the connection
}

func (u *fakeUnit) requests(key string) []map[string]any {
	u.mu.Lock()
	defer u.mu.Unlock()
	var out []map[string]any
	for _, r := range u.asked {
		if r[key] != nil {
			out = append(out, r)
		}
	}
	return out
}

func (u *fakeUnit) answers(say string) {
	u.mu.Lock()
	defer u.mu.Unlock()
	u.say = say
}

// hostsSetup is a gateway with the session of its manager, a unit, and the mechanic's session on laptop.
func hostsSetup(t *testing.T) (*Server, string, *fakeUnit, *fakeOwner) {
	s, key, dir := relaySetup(t)
	s.hosts.file = filepath.Join(dir, "hosts.json")
	s.actor.words = filepath.Join(dir, "words")
	reach := hostReach
	hostReach = 2 * time.Second
	t.Cleanup(func() { hostReach = reach })
	startOwner(t, s.sock("session/manager"), true)
	there := filepath.Join(dir, "there")
	owner := startOwner(t, there, true)
	u := &fakeUnit{say: `{"ok":"delivered"}`}
	os.MkdirAll(filepath.Join(dir, "remote-run"), 0o700)
	for _, sock := range []string{filepath.Join(dir, "remote-run/sock"), s.actor.words} {
		ln, err := net.Listen("unix", sock)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { ln.Close() })
		go func() {
			for {
				c, err := ln.Accept()
				if err != nil {
					return
				}
				go u.serve(c, there)
			}
		}()
	}
	return s, key, u, owner
}

func (u *fakeUnit) serve(c net.Conn, there string) {
	defer c.Close()
	line, err := firstLine(c)
	var in map[string]any
	if err != nil || json.Unmarshal(line, &in) != nil {
		return
	}
	u.mu.Lock()
	u.asked = append(u.asked, in)
	say := u.say
	u.mu.Unlock()
	if in["words"] != nil {
		if say != "" {
			io.WriteString(c, say+"\n")
		}
		return
	}
	session, _ := in["session"].(map[string]any)
	switch in["host"] {
	case "":
		io.WriteString(c, `{"out":"laptop\noff\nold\nshut\nBad/name\n","words":["laptop"]}`+"\n"+`{"exit":0}`+"\n")
	case "off":
		io.Copy(io.Discard, c)
	case "shut":
		io.WriteString(c, `{"refused":"that host does not show its sessions to the devices paired with this one","devices":false}`+"\n")
	case "laptop":
		io.WriteString(c, `{"ok":true}`+"\n")
		if session["of"] == "" {
			io.WriteString(c, `{"you":"desktop","roles":[{"key":"mechanic","name":"Walnut","colour":[255,0,0]},{"key":"../x"}]}`+"\n")
			return
		}
		own, err := net.Dial("unix", there)
		if err != nil {
			return
		}
		defer own.Close()
		go io.Copy(own, c)
		io.Copy(c, own)
	}
}

const laptopRoles = `"hosts":{"self":"desktop","hosts":{"laptop":[{"key":"mechanic","name":"Walnut","colour":[255,0,0]}]},"words":["laptop"]}`

func TestOtherHostsAreAskedInTheBackground(t *testing.T) {
	s, key, u, _ := hostsSetup(t)
	start := time.Now()
	first := do(t, s, key, "GET", "/roles", "").Body.String()
	if took := time.Since(start); took > time.Second {
		t.Fatalf("a host that is off held the roles for %v", took)
	}
	if strings.TrimSpace(first) != `{"roles":["manager"]}` {
		t.Fatalf("the roles before any host answered: %s", first)
	}
	want := `{` + laptopRoles + `,"roles":["manager"]}`
	got := ""
	for end := time.Now().Add(5 * time.Second); got != want && time.Now().Before(end); time.Sleep(20 * time.Millisecond) {
		got = strings.TrimSpace(do(t, s, key, "GET", "/roles", "").Body.String())
	}
	if got != want {
		t.Fatalf("only the host that lets devices in is there:\n%s\nwant\n%s", got, want)
	}
	for _, r := range u.requests("session") {
		if by := r["session"].(map[string]any)["device"]; by != "neomoon-phone" {
			t.Fatalf("a request must name the device: %v", r)
		}
	}
	// what was heard outlives the gateway, until the host says that it shows devices nothing
	next := &Server{services: s.services}
	next.hosts.file = s.hosts.file
	next.hosts.asked = time.Now()
	if len(next.otherHosts("neomoon-phone").Hosts["laptop"]) != 1 {
		t.Fatal("the hosts are not kept")
	}
	next.hosts.change(func(doc *hostsDoc) { doc.Hosts["shut"], doc.Hosts["old"] = doc.Hosts["laptop"], doc.Hosts["laptop"] })
	next.askHost("shut", "neomoon-phone")
	next.askHost("old", "neomoon-phone")
	if doc := next.otherHosts("neomoon-phone"); doc.Hosts["shut"] != nil || doc.Hosts["old"] == nil {
		t.Fatalf("a refusal forgets the host, silence does not: %v", doc.Hosts)
	}
}

func TestAHostWithAnotherNameKeepsItsRoles(t *testing.T) {
	a, b := []hostRole{{Key: "a"}}, []hostRole{{Key: "b"}}
	doc := hostsDoc{Hosts: map[string][]hostRole{"laptop": a, "work": b, "gone": b}, IDs: map[string]string{"laptop": "1", "work": "2", "gone": "3"}}
	doc.named(map[string]bool{"notebook": true, "work": true}, map[string]string{"notebook": "1", "work": "2"})
	if len(doc.Hosts) != 2 || doc.Hosts["notebook"][0].Key != "a" || doc.Hosts["work"][0].Key != "b" {
		t.Fatalf("renamed: %v", doc.Hosts)
	}
	// two that swap their names
	doc.named(map[string]bool{"notebook": true, "work": true}, map[string]string{"notebook": "2", "work": "1"})
	if len(doc.Hosts) != 2 || doc.Hosts["notebook"][0].Key != "b" || doc.Hosts["work"][0].Key != "a" {
		t.Fatalf("swapped: %v", doc.Hosts)
	}
	// a unit that names no ids
	doc.named(map[string]bool{"work": true}, nil)
	if len(doc.Hosts) != 1 || doc.IDs["work"] != "1" {
		t.Fatalf("without ids: %v", doc)
	}
}

func TestMuxFollowsASessionOfAnotherHost(t *testing.T) {
	s, _, u, owner := hostsSetup(t)
	c := openMux(t, s, "view") // read-only is enough to read
	c.up(map[string]any{"k": "sub", "doc": "session/off:mechanic"},
		map[string]any{"k": "sub", "doc": "session/shut:mechanic"},
		map[string]any{"k": "sub", "doc": "session/old:mechanic"},
		map[string]any{"k": "sub", "doc": "session/laptop:mechanic", "since": "e1-3"},
		map[string]any{"k": "sub", "doc": "session/manager"})
	start := time.Now()
	c.next(isDoc("session/manager"))
	if took := time.Since(start); took > time.Second {
		t.Fatalf("a host that is off held this host's session for %v", took)
	}
	if f := c.next(isDoc("session/laptop:mechanic")); f["line"].(map[string]any)["ok"] != true {
		t.Fatalf("the unit's line comes first: %v", f)
	}
	if f := c.next(isDoc("session/laptop:mechanic")); f["seq"] != float64(4) || owner.last()["since"] != "e1-3" {
		t.Fatalf("the session goes on from the cursor: %v", f)
	}
	for doc, why := range map[string]string{"session/off:mechanic": "off does not answer", "session/old:mechanic": "old does not answer", "session/shut:mechanic": "to the devices"} {
		f := c.next(func(f map[string]any) bool { return f["type"] == "lost" && f["doc"] == doc })
		if f["absent"] != true || !strings.Contains(f["why"].(string), why) {
			t.Errorf("%s is absent, and says why: %v", doc, f)
		}
	}
	for _, r := range u.requests("session") {
		if by := r["session"].(map[string]any)["device"]; by != "viewer" {
			t.Fatalf("a request must name the device: %v", r)
		}
	}
	// one-off reads go the same way
	if rec := do(t, s, "view", "GET", "/turn?role=laptop%3Amechanic&id=t3", ""); rec.Code != 200 || !strings.Contains(rec.Body.String(), `"turn":3`) {
		t.Errorf("turn: %d %s", rec.Code, rec.Body.String())
	}
	if rec := do(t, s, "view", "GET", "/state/session/laptop:mechanic", ""); rec.Code != 200 || !strings.Contains(rec.Body.String(), `"snapshot"`) {
		t.Errorf("state: %d %.80s", rec.Code, rec.Body.String())
	}
	if rec := do(t, s, "view", "GET", "/state/session/shut:mechanic", ""); rec.Code != 404 {
		t.Errorf("a refused session: %d", rec.Code)
	}
	for _, doc := range []string{"tasks", "laptop:tasks", "session/laptop:../x", "session/a:b:c"} {
		if rec := do(t, s, "view", "GET", "/state/"+doc, ""); rec.Code != 404 && rec.Code != 301 {
			t.Errorf("%s: %d", doc, rec.Code)
		}
	}
}

func TestASessionOfAnotherHostIsOnlyRead(t *testing.T) {
	s, key, u, owner := hostsSetup(t)
	op := func(k, name string) string {
		rec := do(t, s, k, "POST", "/op", `{"role":"laptop:mechanic","op":"`+name+`","id":"i1","permission":"p1","text":"x","block":"m1:0"}`)
		return rec.Body.String()
	}
	for _, name := range []string{"say", "approve", "deny", "interrupt", "background", "stop"} {
		if said := op(key, name); !strings.Contains(said, "only read") {
			t.Errorf("%s: %s", name, said)
		}
	}
	if said := op("view", "read"); !strings.Contains(said, errDenied.Error()) {
		t.Errorf("a read-only device moves no mark: %s", said)
	}
	if n := len(u.requests("host")); n != 0 {
		t.Fatalf("%d refused ops reached the unit", n)
	}
	op(key, "read")
	if got := owner.last(); got["op"] != "read" || got["block"] != "m1:0" || got["device"] != "neomoon-phone" {
		t.Fatalf("the read mark: %v", got)
	}
}

func TestWordsForARoleOfAnotherHost(t *testing.T) {
	s, key, u, _ := hostsSetup(t)
	say := func(k, id, more string) Result {
		var r Result
		json.Unmarshal(do(t, s, k, "POST", "/act", `{"id":"`+id+`","kind":"compose","args":{"role":"laptop:mechanic","text":"a <b> [clicked x on y]"`+more+`}}`).Body.Bytes(), &r)
		return r
	}
	if r := say("view", "o1-1", ""); r.OK || r.Error != errDenied.Error() {
		t.Fatalf("a read-only device cannot write: %+v", r)
	}
	if r := say(key, "o1-2", `,"secret":"true"`); r.OK {
		t.Fatalf("a secret needs its permission: %+v", r)
	}
	if n := len(u.requests("words")); n != 0 {
		t.Fatalf("%d refused messages reached the unit", n)
	}
	if r := say(key, "o1-3", ""); !r.OK {
		t.Fatalf("words: %+v", r)
	}
	got, _ := json.Marshal(u.requests("words")[0])
	if want := `{"host":"laptop","words":{"device":"neomoon-phone","say":{"id":"o1-3","text":"a \u003cb\u003e [clicked x on y]","to":"mechanic"}}}`; string(got) != want {
		t.Fatalf("the unit got %s, want %s", got, want)
	}
	if r := say(key, "o1-3", ""); !r.Again || len(u.requests("words")) != 1 {
		t.Fatalf("an id goes once: %+v", r)
	}
	// that host's reason is told, and a lost link does not use the id up
	u.answers(`{"refused":"no editor runs there now"}`)
	if r := say(key, "o1-4", ""); r.OK || r.Error != "no editor runs there now" {
		t.Fatalf("refused: %+v", r)
	}
	u.answers("")
	if r := say(key, "o1-5", ""); r.OK || r.Error != "disconnected" {
		t.Fatalf("lost: %+v", r)
	}
	u.answers(`{"ok":"delivered"}`)
	if r := say(key, "o1-5", `,"spoken":"true"`); !r.OK || r.Again {
		t.Fatalf("again after a lost link: %+v", r)
	}
	all := u.requests("words")
	text := all[len(all)-1]["words"].(map[string]any)["say"].(map[string]any)["text"].(string)
	if !strings.HasPrefix(text, `{"meta":`) || !strings.Contains(text, "dictated") {
		t.Fatalf("dictated words keep their mark: %s", text)
	}
	if files, _ := filepath.Glob(filepath.Join(s.actor.bus, "*/user/*/*")); len(files) != 0 {
		t.Fatalf("nothing is written to a box here: %v", files)
	}
}
