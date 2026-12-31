package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"encoding/xml"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
)

// GET /picture?role=<role>&id=<turn>.<sha256>: a picture that a reply of that turn shows, as
// ![caption](target). The device sends no path, only the hash of the target as the reply has it: the
// session's owner is asked for the turn, and what no reply names is not found. The named path is
// resolved through symlinks before it is checked, so nothing outside the claude root (~/claude) and
// nothing private below it can be reached.

const (
	pictureMax  = 8 << 20
	sandboxRoot = "/home/role/claude/" // as in core/neomoon/src/sandbox.rs
)

var (
	pictureIDRe     = regexp.MustCompile(`\A(t[0-9]{1,9})\.([0-9a-f]{64})\z`)
	pictureTargetRe = regexp.MustCompile(`!\[[^\]\n]*\]\(([^) \t\n]+)\)`) // as neomoon-md--inline-re
	pictureOpenRe   = regexp.MustCompile(`\A[a-z]+:open\?(?:[^#]*&)?path=([^&#]+)`)
	pictureTypes    = map[string]string{".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
		".webp": "image/webp", ".gif": "image/gif", ".svg": "image/svg+xml"}
)

// pictureDeniedDirs are path components that are never served; .services itself, directly below the
// root, is no reason.
var pictureDeniedDirs = map[string]bool{".bare": true, ".services": true, ".git": true, ".config": true, ".claude": true}

// pictureRefusal says why rel (a cleaned, symlink-free path below the root) may not be served, or "".
func pictureRefusal(rel string) string {
	if rel == "." {
		return "not a file"
	}
	parts := strings.Split(strings.TrimPrefix(rel, ".services/"), "/")
	for _, p := range parts {
		if pictureDeniedDirs[p] {
			return "private path"
		}
	}
	base := parts[len(parts)-1]
	if strings.HasSuffix(base, ".token") || strings.HasSuffix(base, ".key") || base == ".env" || strings.HasPrefix(base, ".env.") {
		return "secret file"
	}
	return ""
}

// resolvePicture maps the absolute PATH to a real file under root, or returns the refusal status.
func resolvePicture(root, path string) (string, int, string) {
	if strings.ContainsRune(path, 0) {
		return "", http.StatusBadRequest, "picture: bad path"
	}
	realRoot, err := filepath.EvalSymlinks(root)
	if err != nil {
		return "", http.StatusNotFound, "picture: no root"
	}
	real, err := filepath.EvalSymlinks(filepath.Clean(path))
	if err != nil {
		return "", http.StatusNotFound, "picture: no such file"
	}
	rel, err := filepath.Rel(realRoot, real)
	if err != nil || rel == ".." || strings.HasPrefix(rel, "../") {
		return "", http.StatusForbidden, "picture: outside the claude directory"
	}
	if why := pictureRefusal(filepath.ToSlash(rel)); why != "" {
		return "", http.StatusForbidden, "picture: " + why
	}
	return real, 0, ""
}

// pictureTarget is the target with the sha256 HASH in the text blocks of the owner's answer TURN, or "".
func pictureTarget(turn []byte, hash string) string {
	var t struct {
		Blocks []struct {
			Block struct{ Type, Text string }
		}
	}
	json.Unmarshal(turn, &t)
	for _, b := range t.Blocks {
		if b.Block.Type != "text" {
			continue
		}
		for _, m := range pictureTargetRe.FindAllStringSubmatch(b.Block.Text, -1) {
			if sum := sha256.Sum256([]byte(m[1])); hex.EncodeToString(sum[:]) == hash {
				return m[1]
			}
		}
	}
	return ""
}

// picturePath is the absolute path TARGET names, itself or as an open?path= link, or "". A role in
// 2.0's sandbox names a file under ROOT by the path it has there.
func picturePath(root, target string) string {
	if m := pictureOpenRe.FindStringSubmatch(target); m != nil {
		target, _ = url.PathUnescape(m[1])
	}
	if !filepath.IsAbs(target) {
		return ""
	}
	if rel, ok := strings.CutPrefix(target, sandboxRoot); ok {
		return filepath.Join(root, rel)
	}
	return target
}

// pictureKind is the content type of BODY when it is what the extension EXT says, else "".
func pictureKind(ext string, body []byte) string {
	kind := pictureTypes[strings.ToLower(ext)]
	if kind != "image/svg+xml" {
		if http.DetectContentType(body) != kind {
			return ""
		}
		return kind
	}
	for d := xml.NewDecoder(bytes.NewReader(body)); ; {
		tok, err := d.Token()
		if err != nil {
			return ""
		}
		if e, ok := tok.(xml.StartElement); ok {
			if e.Name.Local != "svg" {
				return ""
			}
			return kind
		}
	}
}

// readPicture reads the picture at PATH, or returns the refusal status.
func (s *Server) readPicture(path string) (body []byte, kind string, code int, msg string) {
	real, code, msg := resolvePicture(s.fileRoot, path)
	if code != 0 {
		return nil, "", code, msg
	}
	// the path is resolved: a link there now was put there since, and a pipe must not hold the request
	f, err := os.OpenFile(real, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, "", http.StatusNotFound, "picture: no such file"
	}
	defer f.Close()
	if fi, err := f.Stat(); err != nil || !fi.Mode().IsRegular() {
		return nil, "", http.StatusNotFound, "picture: not a regular file"
	}
	body, err = io.ReadAll(io.LimitReader(f, pictureMax+1))
	if err != nil {
		return nil, "", http.StatusNotFound, "picture: cannot read"
	}
	if len(body) > pictureMax {
		return nil, "", http.StatusRequestEntityTooLarge, fmt.Sprintf("picture: over the %d MB cap", pictureMax>>20)
	}
	if kind = pictureKind(filepath.Ext(real), body); kind == "" {
		return nil, "", http.StatusUnsupportedMediaType, "picture: not a picture"
	}
	return body, kind, 0, ""
}

func (s *Server) pictureRoute(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "GET only", http.StatusMethodNotAllowed)
		return
	}
	dev, ok := s.auth(w, r)
	if !ok {
		return
	}
	// a role of another host is refused: its files are not here, its own gateway has them
	role, id := r.URL.Query().Get("role"), pictureIDRe.FindStringSubmatch(r.URL.Query().Get("id"))
	if !roleRe.MatchString(role) || id == nil {
		http.Error(w, "bad role or id", http.StatusBadRequest)
		return
	}
	turn, err := s.askOwner(r.Context(), dev, role, "turn", id[1])
	if err != nil {
		unreachable(w, err)
		return
	}
	path := picturePath(s.fileRoot, pictureTarget(turn, id[2]))
	if path == "" {
		http.Error(w, "picture: no reply of this turn shows it", http.StatusNotFound)
		return
	}
	body, kind, code, msg := s.readPicture(path)
	if code != 0 {
		log.Printf("picture: %s asked for %s: %s", dev.Name, path, msg)
		http.Error(w, msg, code)
		return
	}
	log.Printf("picture: %s fetched %s (%d bytes)", dev.Name, path, len(body))
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Content-Type", kind)
	w.Header().Set("Content-Length", fmt.Sprint(len(body))) // the device checks it: a cut picture is not kept
	w.Write(body)
}
