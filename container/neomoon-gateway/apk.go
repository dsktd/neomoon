package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

// The phone app's runtime update (#439, step 4): the gateway serves the newest Neomoon APK the
// host built, so a phone can see that its runtime is older and hand the file to the system's
// installer. The APK and its version code are the build's output: NEOMOON_APK names the file
// (default apk/neomoon.apk in the service directory) and the build writes the version code beside
// it, as <apk>.version, and the app id it was built as, as <apk>.app-id (absent from builds
// before it). The phone refuses an APK of another id: two hosts' apps live side by side on one
// phone, each updated by its own gateway. The signing key never comes here; Android installs an
// update only over an APK signed with the same key.
//
//	GET /client/apk/manifest   JSON {"version_code", "sha256", "size", "url", "app_id"}, app_id
//	                           only when <apk>.app-id is there; 404 when no APK is there. With
//	                           ?from=<version code> also "delta" {"url", "size"} when that build
//	                           is kept (apkdelta.go)
//	GET /client/apk/delta?from=<version code>  the difference from that build
//	GET /client/apk/neomoon.apk  the APK itself
//	GET /client/pair/neomoon.apk?link=<neomoon://pair link>  what the QR code opens, no key, for a
//	                             live unspent pairing code: a page whose button opens the app with
//	                             the link, or downloads the APK where there is no app (page.go).
//	                             With &get=1 the APK stamped with the link: installing it pairs
const (
	apkName = "neomoon.apk"
	apkMIME = "application/vnd.android.package-archive"
)

// APK is the served APK file and the hash of its last seen state.
type APK struct {
	path string
	mu   sync.Mutex
	seen apkSeen
	last deltaSeen
}

type apkSeen struct {
	size int64
	mod  time.Time
	sum  string
}

// APKManifest is what /client/apk/manifest answers.
type APKManifest struct {
	VersionCode int64     `json:"version_code"`
	SHA256      string    `json:"sha256"`
	Size        int64     `json:"size"`
	URL         string    `json:"url"`
	AppID       string    `json:"app_id,omitempty"`
	Delta       *APKDelta `json:"delta,omitempty"`
}

// manifest reads the version code and hashes the APK, again only when its size or time changed. It
// offers a delta from the build from, the version code the phone runs (0: not named).
func (a *APK) manifest(from int64) (APKManifest, error) {
	st, err := os.Stat(a.path)
	if err != nil {
		return APKManifest{}, err
	}
	text, err := os.ReadFile(a.path + ".version")
	if err != nil {
		return APKManifest{}, err
	}
	code, err := strconv.ParseInt(strings.TrimSpace(string(text)), 10, 64)
	if err != nil {
		return APKManifest{}, err
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.seen.size != st.Size() || !a.seen.mod.Equal(st.ModTime()) || a.seen.sum == "" {
		body, err := os.ReadFile(a.path)
		if err != nil {
			return APKManifest{}, err
		}
		sum := sha256.Sum256(body)
		a.seen = apkSeen{size: st.Size(), mod: st.ModTime(), sum: hex.EncodeToString(sum[:])}
	}
	a.keep(code)
	// The app id is optional: an APK built before it was written is offered without one
	id := ""
	if text, err := os.ReadFile(a.path + ".app-id"); err == nil {
		id = strings.TrimSpace(string(text))
	}
	m := APKManifest{VersionCode: code, SHA256: a.seen.sum, Size: a.seen.size, URL: "client/apk/" + apkName, AppID: id}
	if from > 0 && from < code {
		if body := a.delta(from, a.seen.sum); body != nil {
			m.Delta = &APKDelta{URL: "client/apk/delta?from=" + strconv.FormatInt(from, 10), Size: int64(len(body))}
		}
	}
	return m, nil
}

func (s *Server) apkRoute(w http.ResponseWriter, r *http.Request) {
	if _, ok := s.auth(w, r); !ok {
		return
	}
	if s.apk == nil {
		http.Error(w, "no APK is served", http.StatusNotFound)
		return
	}
	from, _ := strconv.ParseInt(r.URL.Query().Get("from"), 10, 64)
	switch strings.TrimPrefix(r.URL.Path, "/client/apk/") {
	case "manifest":
		m, err := s.apk.manifest(from)
		if err != nil {
			http.Error(w, "no APK is served", http.StatusNotFound)
			return
		}
		w.Header().Set("Cache-Control", "no-cache")
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(m)
	case "delta":
		s.apk.mu.Lock()
		var body []byte
		if s.apk.seen.sum != "" {
			body = s.apk.delta(from, s.apk.seen.sum)
		}
		s.apk.mu.Unlock()
		if body == nil {
			http.Error(w, "no delta from that build", http.StatusNotFound)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Content-Type", "application/octet-stream")
		w.Write(body)
	case apkName:
		f, err := os.Open(s.apk.path)
		if err != nil {
			http.Error(w, "no APK is served", http.StatusNotFound)
			return
		}
		defer f.Close()
		st, err := f.Stat()
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", apkMIME)
		http.ServeContent(w, r, apkName, st.ModTime(), f)
	default:
		http.NotFound(w, r)
	}
}

// pairAPKRoute serves the page of the QR code, and with get=1 the APK with the pairing link stamped
// into its signing block (apkstamp.go), so a phone that installs it finds the link and pairs. It takes no key: the link's code must be
// live and unspent, and is only checked here; the phone spends it when it pairs.
func (s *Server) pairAPKRoute(w http.ResponseWriter, r *http.Request) {
	link := r.URL.Query().Get("link")
	u, err := url.Parse(link)
	if err != nil || u.Scheme != "neomoon" || u.Host != "pair" || !s.pairs.Valid(u.Query().Get("code")) {
		http.Error(w, "a live pairing code is needed", http.StatusForbidden)
		return
	}
	if s.apk == nil {
		http.Error(w, "no APK is served", http.StatusNotFound)
		return
	}
	f, err := os.Open(s.apk.path)
	if err != nil {
		http.Error(w, "no APK is served", http.StatusNotFound)
		return
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	if r.URL.Query().Get("get") == "" {
		id, _ := os.ReadFile(s.apk.path + ".app-id")
		scanPage(w, link, u.RawQuery, strings.TrimSpace(string(id)))
		return
	}
	s.apk.manifest(0) // keeps this build for the installed app's later deltas
	var out bytes.Buffer
	if err := StampAPK(f, st.Size(), stampPairID, []byte(link), &out); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", apkMIME)
	w.Header().Set("Content-Disposition", `attachment; filename="`+apkName+`"`)
	w.Header().Set("Cache-Control", "no-store")
	http.ServeContent(w, r, apkName, st.ModTime(), bytes.NewReader(out.Bytes()))
}
