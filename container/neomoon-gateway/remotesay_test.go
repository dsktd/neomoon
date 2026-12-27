package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// A remote's say (the new tree's neomoon-remote client) reaches the role through the gateway's compose
// action: tests/contract/remote-say.json is the action the client sends (neomoon-remote-test.el
// checks the client produces exactly it) and the place the role's reader finds the words. A say
// sent as a shim op instead reached the role's socket, whose input is off ("input disabled").
func TestRemoteSayReachesTheRole(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join(contractDir, "remote-say.json"))
	if err != nil {
		t.Fatal(err)
	}
	var c struct {
		Act   map[string]any `json:"act"`
		Inbox string         `json:"inbox"`
	}
	if err := json.Unmarshal(raw, &c); err != nil {
		t.Fatal(err)
	}
	c.Act["ts"] = 1 // the client stamps the time; the gateway does not need it
	body, _ := json.Marshal(c.Act)
	s, key, home := setup(t)
	var res Result
	rec := do(t, s, key, "POST", "/act", string(body))
	json.Unmarshal(rec.Body.Bytes(), &res)
	if rec.Code != 200 || !res.OK {
		t.Fatalf("the gateway refused the client's say: %d %s", rec.Code, rec.Body.String())
	}
	files, _ := os.ReadDir(filepath.Join(home, c.Inbox))
	if len(files) != 1 {
		t.Fatalf("the role's inbox %s holds %d messages, want 1", c.Inbox, len(files))
	}
	got, _ := os.ReadFile(filepath.Join(home, c.Inbox, files[0].Name()))
	if want := c.Act["args"].(map[string]any)["text"]; string(got) != want {
		t.Fatalf("the role got %q, want %q", got, want)
	}
}

// Dictated words are marked for the role, in the envelope the user channel, the queue hook and the
// session daemon take apart (each has a test with this text).
func TestRemoteSaySpoken(t *testing.T) {
	s, key, home := setup(t)
	do(t, s, key, "POST", "/act", `{"id":"v1","kind":"compose","args":{"role":"manager","text":"right it <down>","spoken":"true"}}`)
	files, _ := filepath.Glob(filepath.Join(home, "claude/.services/bus/manager/user/*/*"))
	if len(files) != 1 {
		t.Fatalf("messages: %v", files)
	}
	got, _ := os.ReadFile(files[0])
	var m struct {
		Meta map[string]string
		Text string
	}
	if !strings.HasPrefix(string(got), `{"meta":`) || json.Unmarshal(got, &m) != nil || m.Text != "right it <down>" || m.Meta["spoken"] != spokenNote || len(spokenNote) > 200 || strings.ContainsAny(spokenNote, "<>\"\n") {
		t.Fatalf("the role got %s", got)
	}
}
