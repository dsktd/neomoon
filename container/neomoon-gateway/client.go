package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"time"
)

// What the gateway serves of Neomoon's tree, container/emacs-next (NEOMOON_ELISP): the new client's
// bundle (bundle.go), the ELPA packages it carries (copied from the Nix store), the fonts the phone
// installs and the proxy's root certificate, so a phone needs nothing but url.el and the pinned CA.

type Client struct {
	src   string   // Neomoon's Elisp directory, container/emacs-next
	ca    string   // the proxy's root certificate
	fonts []string // font files the phone installs (NEOMOON_FONTS), served by base name
	libs  []string // ELPA packages the bundle carries for the load-path
}

var (
	depMu    sync.Mutex
	depDirs  = map[string]string{} // package name to its Nix store directory
	depMiss  = map[string]time.Time{}
	depRetry = 5 * time.Minute
)

// depDir is the newest Nix store directory of the ELPA package name, or "". Globbing /nix/store/*
// takes seconds on a big store, so a found directory is kept while it exists and a missing package
// is looked for again only every few minutes.
func depDir(name string) string {
	depMu.Lock()
	defer depMu.Unlock()
	if d := depDirs[name]; d != "" {
		if _, err := os.Stat(d); err == nil {
			return d
		}
		delete(depDirs, name)
	}
	if t, ok := depMiss[name]; ok && time.Since(t) < depRetry {
		return ""
	}
	dirs, _ := filepath.Glob("/nix/store/*/share/emacs/site-lisp/elpa/" + name + "-[0-9]*")
	if len(dirs) == 0 {
		depMiss[name] = time.Now()
		return ""
	}
	sort.Slice(dirs, func(i, j int) bool { return filepath.Base(dirs[i]) < filepath.Base(dirs[j]) })
	depDirs[name] = dirs[len(dirs)-1]
	delete(depMiss, name)
	return depDirs[name]
}

// warm finds the ELPA directories once, so the first check does not pay for the Nix store glob.
func (c Client) warm() { c.bundle() }

// fontFiles maps the base name of each listed font that exists to its path.
func (c Client) fontFiles() map[string]string {
	out := map[string]string{}
	for _, f := range c.fonts {
		if _, err := os.Stat(f); err == nil {
			out[filepath.Base(f)] = f
		}
	}
	return out
}

// ServeFonts answers GET /fonts: desktop Neomoon's font files, each as "<sha256> <name> <length>\n<bytes>\n",
// in name order. One request, because a phone pays a whole TLS handshake for each.
func (c Client) ServeFonts(w http.ResponseWriter, r *http.Request) {
	files := c.fontFiles()
	if len(files) == 0 {
		http.Error(w, "no fonts listed (NEOMOON_FONTS)", http.StatusNotFound)
		return
	}
	names := make([]string, 0, len(files))
	for n := range files {
		names = append(names, n)
	}
	sort.Strings(names)
	var buf bytes.Buffer
	for _, n := range names {
		body, err := os.ReadFile(files[n])
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		sum := sha256.Sum256(body)
		fmt.Fprintf(&buf, "%s %s %d\n%s\n", hex.EncodeToString(sum[:]), n, len(body), body)
	}
	writeBlob(w, buf.Bytes())
}

func writeBlob(w http.ResponseWriter, b []byte) {
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Write(b)
}

func (c Client) serveCA(w http.ResponseWriter, r *http.Request) {
	body, err := os.ReadFile(c.ca)
	if err != nil {
		http.Error(w, "no root certificate yet: the proxy copies it on its next config", http.StatusNotFound)
		return
	}
	w.Header().Set("Content-Type", "application/x-pem-file")
	w.Write(body)
}
