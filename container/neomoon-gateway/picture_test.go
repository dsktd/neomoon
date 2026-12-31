package main

import (
	"bufio"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"testing"
)

func TestPictureServesOnlyWhatAReplyShows(t *testing.T) {
	s, key, _ := relaySetup(t)
	root := t.TempDir()
	s.fileRoot = root
	const png = "\x89PNG\r\n\x1a\nrest"
	put := func(rel, body string) string {
		p := filepath.Join(root, rel)
		os.MkdirAll(filepath.Dir(p), 0o755)
		os.WriteFile(p, []byte(body), 0o644)
		return p
	}
	outside := filepath.Join(t.TempDir(), "o.png")
	os.WriteFile(outside, []byte(png), 0o644)
	esc := filepath.Join(root, "esc.png")
	os.Symlink(outside, esc)
	shot, unnamed := put(".services/shots/a b.png", png), put("unnamed.png", png)
	link := "neomoon:open?path=" + url.PathEscape(shot)
	text, git, svg, big := put("text.png", "words"), put("r/.git/a.png", png), put("a.svg", "<?xml version=\"1.0\"?>\n<svg/>"), put("big.png", png+string(make([]byte, pictureMax)))
	user := put("user.png", png)
	secret := filepath.Join(root, "secret.png")
	os.Symlink(put("x/api.token", png), secret)
	const sandboxed, climbs = "/home/role/claude/.services/shots/s.png", "/home/role/claude/../o.png"
	put(".services/shots/s.png", png)
	os.WriteFile(filepath.Join(filepath.Dir(root), "o.png"), []byte(png), 0o644)

	reply := "see"
	for _, p := range []string{link, text, esc, git, svg, big, "rel.png", sandboxed, climbs, secret} {
		reply += fmt.Sprintf("\n![c](%s)", p)
	}
	block := func(kind, text string) any {
		return map[string]any{"i": 0, "block": map[string]any{"id": "b", "type": kind, "text": text}}
	}
	answer, _ := json.Marshal(map[string]any{"type": "turn", "id": "t3", "turn": map[string]any{"id": "t3"},
		"blocks": []any{block("user", "![c]("+user+")"), block("text", reply)}})
	os.MkdirAll(filepath.Dir(s.sock("session/manager")), 0o700)
	ln, err := net.Listen("unix", s.sock("session/manager"))
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			bufio.NewReader(c).ReadString('\n')
			c.Write(append(answer, '\n'))
			c.Close()
		}
	}()

	for name, c := range map[string]struct {
		key, role, target string
		code              int
		kind              string
	}{
		"a link into .services": {"view", "manager", link, 200, "image/png"}, // read-only is enough
		"a sandbox's path":      {key, "manager", sandboxed, 200, "image/png"},
		"out of the sandbox's":  {key, "manager", climbs, 403, ""},
		"svg":                   {key, "manager", svg, 200, "image/svg+xml"},
		"no key":                {"", "manager", link, 401, ""},
		"not named":             {key, "manager", unnamed, 404, ""},
		"named by the user":     {key, "manager", user, 404, ""},
		"relative":              {key, "manager", "rel.png", 404, ""},
		"text named .png":       {key, "manager", text, 415, ""},
		"symlink out":           {key, "manager", esc, 403, ""},
		"git":                   {key, "manager", git, 403, ""},
		"a link to a secret":    {key, "manager", secret, 403, ""},
		"too big":               {key, "manager", big, 413, ""},
		"another host's role":   {key, "laptop:manager", link, 400, ""},
	} {
		path := fmt.Sprintf("/picture?role=%s&id=t3.%x", url.QueryEscape(c.role), sha256.Sum256([]byte(c.target)))
		rec := do(t, s, c.key, "GET", path, "")
		if rec.Code != c.code {
			t.Errorf("%s: %d %.80s, want %d", name, rec.Code, rec.Body.String(), c.code)
		}
		if c.code == 200 && (rec.Header().Get("Content-Type") != c.kind || rec.Header().Get("Content-Length") != fmt.Sprint(rec.Body.Len())) {
			t.Errorf("%s: headers %v for %d bytes", name, rec.Header(), rec.Body.Len())
		}
	}
}
