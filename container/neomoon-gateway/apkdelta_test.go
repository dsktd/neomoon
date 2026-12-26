package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math/rand"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// applyDelta is what the phone does with a delta (neomoon-remote-update--apk-rebuild).
func applyDelta(t *testing.T, old, delta []byte) []byte {
	t.Helper()
	head, rest, _ := bytes.Cut(delta, []byte{'\n'})
	var d struct{ Ops [][]int }
	if err := json.Unmarshal(head, &d); err != nil {
		t.Fatal(err)
	}
	var out []byte
	for _, op := range d.Ops {
		if len(op) == 2 {
			out = append(out, old[op[0]:op[0]+op[1]]...)
		} else {
			out, rest = append(out, rest[:op[0]]...), rest[op[0]:]
		}
	}
	return out
}

func TestMakeDelta(t *testing.T) {
	r := rand.New(rand.NewSource(1))
	old := make([]byte, 200000)
	r.Read(old)
	moved := append(append(append([]byte("new head"), old[:70001]...), "in between"...), old[90003:]...)
	for name, c := range map[string]struct {
		new []byte
		max int
	}{
		"same":  {old, 200},
		"moved": {moved, 300},
		"zeros": {make([]byte, 10000), 11000},
		"short": {[]byte("abc"), 100},
		"empty": {nil, 100},
	} {
		d := makeDelta(old, c.new)
		if got := applyDelta(t, old, d); !bytes.Equal(got, c.new) {
			t.Errorf("%s: rebuilt %d bytes, not the %d of the new file", name, len(got), len(c.new))
		}
		if len(d) > c.max {
			t.Errorf("%s: the delta has %d bytes", name, len(d))
		}
	}
}

// Two real builds, by hand: OLD_APK and NEW_APK name them.
func TestMakeDeltaReal(t *testing.T) {
	old, err := os.ReadFile(os.Getenv("OLD_APK"))
	if err != nil {
		t.Skip("no OLD_APK")
	}
	new, err := os.ReadFile(os.Getenv("NEW_APK"))
	if err != nil {
		t.Fatal(err)
	}
	l, err := readLayout(bytes.NewReader(old), int64(len(old)))
	if err != nil {
		t.Fatal(err)
	}
	t0 := time.Now()
	d := makeDelta(old[:l.blockAt], new)
	t.Logf("%d of %d bytes in %v", len(d), len(new), time.Since(t0))
	if !bytes.Equal(applyDelta(t, old, d), new) {
		t.Fatal("the rebuilt APK differs")
	}
	if out := os.Getenv("DELTA_OUT"); out != "" {
		os.WriteFile(out, d, 0o644)
	}
}

// A phone that names the build it runs is offered the difference once that build was served and
// kept; an unknown build, or a version file older than the APK, offers none. Four builds are kept.
func TestAPKDeltaRoute(t *testing.T) {
	s, key, _ := setup(t)
	dir := t.TempDir()
	path := filepath.Join(dir, apkName)
	s.apk = &APK{path: path}
	r := rand.New(rand.NewSource(2))
	body := make([]byte, 100000)
	r.Read(body)
	publish := func(code int) []byte {
		b := append([]byte(fmt.Sprintf("build %d", code)), body...)
		os.WriteFile(path+".tmp", b, 0o644)
		os.Rename(path+".tmp", path)
		os.WriteFile(path+".version", []byte(fmt.Sprint(code)), 0o644)
		return b
	}
	ask := func(from string) (m APKManifest) {
		rec := do(t, s, key, "GET", "/client/apk/manifest"+from, "")
		if err := json.Unmarshal(rec.Body.Bytes(), &m); err != nil || rec.Code != 200 {
			t.Fatalf("manifest: %d %q", rec.Code, rec.Body.String())
		}
		return
	}
	old := publish(1)
	if m := ask("?from=1"); m.Delta != nil {
		t.Fatalf("a delta to the same build: %+v", m.Delta)
	}
	new := publish(2)
	if m := ask(""); m.Delta != nil {
		t.Fatal("a delta nobody asked for")
	}
	if m := ask("?from=../1"); m.Delta != nil {
		t.Fatal("a delta from no version code")
	}
	m := ask("?from=1")
	if m.Delta == nil {
		t.Fatal("no delta from a kept build")
	}
	rec := do(t, s, key, "GET", "/"+m.Delta.URL, "")
	if rec.Code != 200 || int64(rec.Body.Len()) != m.Delta.Size || !bytes.Equal(applyDelta(t, old, rec.Body.Bytes()), new) {
		t.Fatalf("delta: %d, %d bytes", rec.Code, rec.Body.Len())
	}
	if rec := do(t, s, "", "GET", "/"+m.Delta.URL, ""); rec.Code != 401 {
		t.Fatalf("no key: %d", rec.Code)
	}
	if rec := do(t, s, key, "GET", "/client/apk/delta?from=77", ""); rec.Code != 404 {
		t.Fatalf("an unknown build: %d", rec.Code)
	}
	for c := 3; c <= 6; c++ {
		publish(c)
		ask("")
	}
	if kept, _ := filepath.Glob(filepath.Join(dir, "old", "*")); len(kept) != apkKept || filepath.Base(kept[0]) != "3.apk" {
		t.Fatalf("kept: %v", kept)
	}
	publish(7)
	os.Chtimes(path+".version", time.Now(), time.Now().Add(-time.Hour))
	ask("")
	if _, err := os.Stat(s.apk.oldPath(7)); err == nil {
		t.Fatal("kept under a version file older than the APK")
	}
}
