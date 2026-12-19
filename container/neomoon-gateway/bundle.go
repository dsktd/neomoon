package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

// The new client's bundle (design/neomoon-next/PLAN.md, "Update that cannot half-load"): the
// files of emacs-next/, its apps/, remote/ and phone/, flat, as one version with one load order.
//
//	GET /client/bundle/manifest   "neomoon-bundle 1 <version>", then one "<sha256> <name> <length>"
//	                              line per file, in load order
//	GET /client/bundle/version    the version alone, then "upgrade" when an upgrade command is queued for the
//	                              device; ?wait=N (at most 30) holds while nothing differs from
//	                              ?have=VERSION and no upgrade waits
//	GET /client/bundle            every file framed as "<sha256> <name> <length>\n<bytes>\n", in load order;
//	                              ?files=a.el,b.el only those
//	GET|POST /client/bundle/tree the device's tree, {"tree":"stable"|"dev"}; POST sets it
//	GET /client/boot.el           nm-boot.el alone: the file the init.el block loads
//	GET /client/boot              the init.el block; configured (address, device) on the tunnel door
//
// The load order is remote/bundle.order, written by bin/neomoon-next-bundle with the dependency
// sort the desktop's reload uses (neomoon-reload-order) and held current by the gate. The gateway
// never sorts: a tree whose files and order disagree is not served, because a device loads the
// whole set in that order. The version is the first 12 hex digits of the SHA-256 of the file
// lines, so a device can check a manifest against the version it names.

const (
	bundleOrder = "remote/bundle.order"
	bundleMagic = "neomoon-bundle 1 "
	bootFile    = "nm-boot.el"
	// The init.el block as nm-boot.el writes it (nm-boot-block there; the two are held equal by
	// tests/contract/nm-boot-block.txt). The verbs: the address, the device's name and the key header's name.
	bootBlock = `;; -*- lexical-binding: t; -*-
;; nm-boot begin: Neomoon's remote client.  Delete this block to remove it.
(setq nm-boot-conf '(:url %q :device %q))
(let* ((file (locate-user-emacs-file "nm-remote/nm-boot.el"))
       (ca (locate-user-emacs-file "nm-remote/ca.pem"))
       (url (plist-get nm-boot-conf :url)) (key (plist-get nm-boot-conf :key)))
  (condition-case err
      (progn
        (unless (or (file-exists-p file)
                    (locate-library "nm-boot")
                    (not (or (string-prefix-p "http:" url) (file-exists-p ca))))
          (make-directory (file-name-directory file) t)
          (require 'url)
          (require 'gnutls)
          (let ((gnutls-trustfiles (list ca)) (gnutls-verify-error t)
                (url-request-extra-headers (and key (string-prefix-p "https:" url) (list (cons %q key)))))
            (url-copy-file (concat url "client/boot.el") file)))
        (load (if (file-exists-p file) file "nm-boot") nil t)
        (nm-boot))
    (error (message "nm-boot: %%s" (error-message-string err)))))
;; nm-boot end
`
)

// clientFor is the client of the tree DEV chose: stable is the promoted checkout, dev the live one.
// The choice is the file treeFile (a JSON object, device to "dev"; absent is stable), read at every
// request so an edit on the host takes effect at once. To undo it: rm that file.
func (s *Server) clientFor(dev string) Client {
	c := s.client
	if s.devSrc != "" && s.treeOf(dev) == "dev" {
		c.src = s.devSrc
	}
	return c
}

func (s *Server) treeOf(dev string) string {
	var m map[string]string
	if b, err := os.ReadFile(s.treeFile); err == nil && json.Unmarshal(b, &m) == nil && m[dev] == "dev" {
		return "dev"
	}
	return "stable"
}

// treeRoute answers GET with the device's tree and sets it on POST {"tree":"stable"|"dev"}.
func (s *Server) treeRoute(w http.ResponseWriter, r *http.Request, dev Device) {
	if r.Method == http.MethodPost {
		var in struct{ Tree string }
		if json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<10)).Decode(&in) != nil || in.Tree != "stable" && in.Tree != "dev" {
			http.Error(w, `tree must be "stable" or "dev"`, http.StatusBadRequest)
			return
		}
		s.treeMu.Lock()
		defer s.treeMu.Unlock()
		m := map[string]string{}
		if b, err := os.ReadFile(s.treeFile); err == nil {
			json.Unmarshal(b, &m)
		}
		if in.Tree == "dev" {
			m[dev.Name] = "dev"
		} else {
			delete(m, dev.Name)
		}
		body, _ := json.Marshal(m)
		if err := writeAtomic(s.treeFile, body); err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
	} else if r.Method != http.MethodGet {
		http.Error(w, "GET or POST", http.StatusMethodNotAllowed)
		return
	}
	writeBlob(w, []byte(`{"tree":"`+s.treeOf(dev.Name)+`"}`))
}

// bundleGlobs are the patterns of the tree whose files the bundle serves flat.
var bundleGlobs = []string{"*.el", "apps/*.el", "remote/*.el", "phone/*.el"}

// bundle is the new tree's files by name and their names in load order.
func (c Client) bundle() (map[string]string, []string, error) {
	files := map[string]string{}
	for _, pat := range bundleGlobs {
		hits, _ := filepath.Glob(filepath.Join(c.src, pat))
		for _, f := range hits {
			// the host daemon's init.el stays: the device's neomoon.el is the package itself
			if b := filepath.Base(f); b != "init.el" && !strings.HasPrefix(b, ".") {
				files[b] = f
			}
		}
	}
	body, err := os.ReadFile(filepath.Join(c.src, bundleOrder))
	if err != nil {
		return nil, nil, errors.New("no load order in " + c.src + ": run bin/neomoon-next-bundle")
	}
	order := strings.Fields(string(body))
	seen := map[string]bool{}
	for _, n := range order {
		if _, ok := files[n]; !ok || seen[n] {
			return nil, nil, fmt.Errorf("the load order names %s, which is no file or is named twice: run bin/neomoon-next-bundle", n)
		}
		seen[n] = true
	}
	if len(order) != len(files) {
		var missing []string
		for n := range files {
			if !seen[n] {
				missing = append(missing, n)
			}
		}
		sort.Strings(missing)
		return nil, nil, fmt.Errorf("the load order lacks %s: run bin/neomoon-next-bundle", strings.Join(missing, ", "))
	}
	// Libraries the client only puts on its load-path (nm-boot-library-p skips loading them).
	var libs []string
	for _, name := range c.libs {
		dir := depDir(name)
		if dir == "" {
			continue
		}
		hits, _ := filepath.Glob(filepath.Join(dir, "*.el"))
		sort.Strings(hits)
		for _, f := range hits {
			b := filepath.Base(f)
			if _, dup := files[b]; dup || strings.HasPrefix(b, ".") || strings.HasSuffix(b, "-autoloads.el") || strings.HasSuffix(b, "-pkg.el") {
				continue
			}
			files[b] = f
			libs = append(libs, b)
		}
	}
	return files, append(order, libs...), nil
}

// bundleLibs are the ELPA packages the new client's bundle carries beside its own files.
var bundleLibs = []string{"evil", "goto-chg"}

// bundleWrite writes the frame lines of NAMES, with the bodies when BODIES.
func bundleWrite(buf *bytes.Buffer, files map[string]string, names []string, bodies bool) error {
	for _, n := range names {
		body, err := os.ReadFile(files[n])
		if err != nil {
			return err
		}
		sum := sha256.Sum256(body)
		fmt.Fprintf(buf, "%s %s %d\n", hex.EncodeToString(sum[:]), n, len(body))
		if bodies {
			buf.Write(body)
			buf.WriteByte('\n')
		}
	}
	return nil
}

// versionHold is how often a held /client/bundle/version looks again.
const versionHold = 500 * time.Millisecond

// bundleVersion is the version of the new tree's bundle: what its manifest names.
func (c Client) bundleVersion() (string, error) {
	files, order, err := c.bundle()
	if err != nil {
		return "", err
	}
	var buf bytes.Buffer
	if err = bundleWrite(&buf, files, order, false); err != nil {
		return "", err
	}
	sum := sha256.Sum256(buf.Bytes())
	return hex.EncodeToString(sum[:])[:12], nil
}

// versionRoute answers a new-tree client's cheap check. An upgrade command queued for the device is
// taken here (the device has no stream to send it over) and shows as a second line.
func (s *Server) versionRoute(w http.ResponseWriter, r *http.Request, dev Device) {
	wait, _ := strconv.Atoi(r.URL.Query().Get("wait"))
	deadline := time.Now().Add(time.Duration(min(max(wait, 0), 30)) * time.Second)
	have := r.URL.Query().Get("have")
	for {
		version, err := s.clientFor(dev.Name).bundleVersion()
		if err != nil {
			http.Error(w, err.Error(), http.StatusServiceUnavailable)
			return
		}
		upgrade := s.devlog != nil && s.devlog.TakeCmd(dev.Name, "upgrade")
		if upgrade || version != have || !time.Now().Before(deadline) {
			text := version + "\n"
			if upgrade {
				text += "upgrade\n"
			}
			writeBlob(w, []byte(text))
			return
		}
		select {
		case <-r.Context().Done():
			return
		case <-time.After(versionHold):
		}
	}
}

func (s *Server) bundleRoute(w http.ResponseWriter, r *http.Request) {
	dev, ok := s.auth(w, r)
	if !ok {
		return
	}
	if r.URL.Path == "/client/bundle/version" {
		s.versionRoute(w, r, dev)
		return
	}
	if r.URL.Path == "/client/bundle/tree" {
		s.treeRoute(w, r, dev)
		return
	}
	files, order, err := s.clientFor(dev.Name).bundle()
	if err != nil {
		http.Error(w, err.Error(), http.StatusServiceUnavailable)
		return
	}
	var buf bytes.Buffer
	switch strings.TrimPrefix(r.URL.Path, "/client/bundle") {
	case "/manifest":
		if err = bundleWrite(&buf, files, order, false); err == nil {
			sum := sha256.Sum256(buf.Bytes())
			writeBlob(w, append([]byte(bundleMagic+hex.EncodeToString(sum[:])[:12]+"\n"), buf.Bytes()...))
			return
		}
	case "":
		names := order
		if q := r.URL.Query().Get("files"); q != "" {
			want := map[string]bool{}
			for _, n := range strings.Split(q, ",") {
				want[n] = true
			}
			names = nil
			for _, n := range order {
				if want[n] {
					names = append(names, n)
				}
			}
		}
		if err = bundleWrite(&buf, files, names, true); err == nil {
			writeBlob(w, buf.Bytes())
			return
		}
	default:
		http.NotFound(w, r)
		return
	}
	http.Error(w, err.Error(), http.StatusInternalServerError)
}

// bootFileRoute serves nm-boot.el as it is in the tree.
func (s *Server) bootFileRoute(w http.ResponseWriter, r *http.Request) {
	dev, ok := s.auth(w, r)
	if !ok {
		return
	}
	body, err := os.ReadFile(filepath.Join(s.clientFor(dev.Name).src, "remote", bootFile))
	if err != nil {
		http.Error(w, "no "+bootFile+" in the tree", http.StatusServiceUnavailable)
		return
	}
	writeBlob(w, body)
}

// bootRoute serves the init.el block of the new client. A tunnel device gets it configured for
// the address it asked on, with no key: the connection is its login. A device with a key gets
// the address as it asked for it too, but its key is its own to add (nm-boot-install).
func (s *Server) bootRoute(w http.ResponseWriter, r *http.Request) {
	dev, ok := s.auth(w, r)
	if !ok {
		return
	}
	if !tunnelHost.MatchString(r.Host) {
		http.Error(w, "bad Host", http.StatusBadRequest)
		return
	}
	url := "http://" + r.Host + "/"
	if _, tunnel := tunnelDevice(r); !tunnel {
		url = "https://" + r.Host + "/neomoon-gateway/"
	}
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	fmt.Fprintf(w, bootBlock, url, dev.Name, keyHeader)
}
