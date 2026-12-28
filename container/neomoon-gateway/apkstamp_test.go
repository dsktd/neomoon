package main

import (
	"bytes"
	"html"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// synthAPK builds entries + signing block (one fake scheme pair and, when
// pad, a verity padding pair to 4096) + central directory + EOCD.
func synthAPK(pad bool) []byte {
	entries := []byte("ENTRIES-ENTRIES-ENTRIES")
	cd := []byte("PK\x01\x02central-directory-bytes")
	pairs := encodePair(sigPair{0x7109871a, []byte("fake v2 signature")})
	if pad {
		n := (blockAlign - (len(pairs)+32)%blockAlign) % blockAlign
		pairs = append(pairs, encodePair(sigPair{verityPadID, make([]byte, n-12)})...)
	}
	bs := uint64(len(pairs) + 24)
	var b bytes.Buffer
	b.Write(entries)
	blk := le.AppendUint64(nil, bs)
	blk = append(blk, pairs...)
	blk = le.AppendUint64(blk, bs)
	blk = append(blk, sigBlockMagic...)
	b.Write(blk)
	cdAt := b.Len()
	b.Write(cd)
	eocd := make([]byte, 22)
	copy(eocd, "PK\x05\x06")
	le.PutUint32(eocd[12:], uint32(len(cd)))
	le.PutUint32(eocd[16:], uint32(cdAt))
	b.Write(eocd)
	return b.Bytes()
}

func TestStampAPKSynthetic(t *testing.T) {
	for _, pad := range []bool{false, true} {
		src := synthAPK(pad)
		var out bytes.Buffer
		if err := StampAPK(bytes.NewReader(src), int64(len(src)), stampPairID, []byte("one"), &out); err != nil {
			t.Fatal(err)
		}
		// stamping again replaces, not adds
		var out2 bytes.Buffer
		b := out.Bytes()
		if err := StampAPK(bytes.NewReader(b), int64(len(b)), stampPairID, []byte("second link"), &out2); err != nil {
			t.Fatal(err)
		}
		b2 := out2.Bytes()
		v, ok, err := ReadStamp(bytes.NewReader(b2), int64(len(b2)), stampPairID)
		if err != nil || !ok || string(v) != "second link" {
			t.Fatalf("pad=%v read: %q %v %v", pad, v, ok, err)
		}
		l, err := readLayout(bytes.NewReader(b2), int64(len(b2)))
		if err != nil {
			t.Fatal(err)
		}
		n := 0
		for _, p := range l.pairs {
			if p.id == stampPairID {
				n++
			}
			if p.id == 0x7109871a && string(p.val) != "fake v2 signature" {
				t.Fatal("scheme pair changed")
			}
		}
		if n != 1 || l.hadPadding != pad {
			t.Fatalf("pad=%v: %d stamp pairs, padding %v", pad, n, l.hadPadding)
		}
		if pad && (l.cdAt-l.blockAt)%blockAlign != 0 {
			t.Fatalf("block not aligned: %d", l.cdAt-l.blockAt)
		}
		if !bytes.HasPrefix(b2, []byte("ENTRIES-ENTRIES-ENTRIES")) || !bytes.Contains(b2[l.cdAt:], []byte("central-directory-bytes")) {
			t.Fatal("entries or central directory damaged")
		}
	}
}

func TestStampAPKRejectsUnsigned(t *testing.T) {
	src := append([]byte("data"), make([]byte, 40)...)
	if err := StampAPK(bytes.NewReader(src), int64(len(src)), 1, nil, &bytes.Buffer{}); err == nil {
		t.Fatal("want error")
	}
}

// NEOMOON_TEST_APK=/path/to.apk stamps a real APK and reads it back.
func TestStampAPKReal(t *testing.T) {
	path := os.Getenv("NEOMOON_TEST_APK")
	if path == "" {
		t.Skip("NEOMOON_TEST_APK not set")
	}
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	st, _ := f.Stat()
	var out bytes.Buffer
	want := "neomoon://pair?gw=https://example/&code=TEST&pin=abc"
	if err := StampAPK(f, st.Size(), stampPairID, []byte(want), &out); err != nil {
		t.Fatal(err)
	}
	b := out.Bytes()
	v, ok, err := ReadStamp(bytes.NewReader(b), int64(len(b)), stampPairID)
	if err != nil || !ok || string(v) != want {
		t.Fatalf("read back: %q %v %v", v, ok, err)
	}
	if dir := os.Getenv("NEOMOON_TEST_APK_OUT"); dir != "" {
		if err := os.WriteFile(dir, b, 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

// The QR code's address: a live, unspent code gets the page and its download, the APK stamped with
// the link, and still has its code afterwards; a bad, expired or missing code is refused; no APK is
// a 404.
func TestPairAPKRoute(t *testing.T) {
	s, _, _ := setup(t)
	path := filepath.Join(t.TempDir(), apkName)
	s.apk = &APK{path: path}
	id := "abcdefghijklmnop"
	link := "neomoon://pair?" + url.Values{"gw": {"https://example/"}, "code": {id + ".s3cret"}, "pin": {"abc"}}.Encode()
	get := func(link string) *httptest.ResponseRecorder {
		return do(t, s, "", "GET", "/client/pair/neomoon.apk?get=1&link="+url.QueryEscape(link), "")
	}
	addPairing(t, s, id, "s3cret", "phone", time.Now().Add(time.Minute))
	if rec := get(link); rec.Code != 404 {
		t.Fatalf("no APK: %d", rec.Code)
	}
	apk := synthAPK(true)
	os.WriteFile(path, apk, 0o644)
	rec := get(link)
	if rec.Code != 200 || rec.Header().Get("Content-Type") != apkMIME ||
		!strings.Contains(rec.Header().Get("Content-Disposition"), apkName) {
		t.Fatalf("stamped APK: %d %v", rec.Code, rec.Header())
	}
	b := rec.Body.Bytes()
	if v, ok, err := ReadStamp(bytes.NewReader(b), int64(len(b)), stampPairID); err != nil || !ok || string(v) != link {
		t.Fatalf("stamp: %q %v %v", v, ok, err)
	}
	os.WriteFile(path+".app-id", []byte("net.example.app\n"), 0o644)
	rec = do(t, s, "", "GET", "/client/pair/neomoon.apk?link="+url.QueryEscape(link), "")
	page := html.UnescapeString(rec.Body.String())
	if rec.Code != 200 || !strings.HasPrefix(rec.Header().Get("Content-Type"), "text/html") {
		t.Fatalf("page: %d %v", rec.Code, rec.Header())
	}
	if strings.Contains(page, "package=") {
		t.Fatalf("the page names an app: %s", page)
	}
	for _, want := range []string{
		"intent://pair?" + strings.TrimPrefix(link, "neomoon://pair?") + "#Intent;scheme=neomoon;end",
		"?get=1&link=" + url.QueryEscape(link)} {
		if !strings.Contains(page, `href="`+want+`"`) {
			t.Fatalf("no %q in the page: %s", want, page)
		}
	}
	if !s.pairs.Valid(id + ".s3cret") {
		t.Fatal("the page or the download spent the code")
	}
	for _, bad := range []string{
		"neomoon://pair?code=" + id + ".wrong", "neomoon://pair?code=zzzzzzzzzzzzzzzz.s3cret",
		"neomoon://pair?gw=x", "https://pair?code=" + id + ".s3cret", ""} {
		if rec := get(bad); rec.Code != 403 {
			t.Fatalf("%q: %d", bad, rec.Code)
		}
		if rec := do(t, s, "", "GET", "/client/pair/neomoon.apk?link="+url.QueryEscape(bad), ""); rec.Code != 403 {
			t.Fatalf("page of %q: %d", bad, rec.Code)
		}
	}
	addPairing(t, s, id, "s3cret", "phone", time.Now().Add(-time.Minute))
	if rec := get(link); rec.Code != 403 {
		t.Fatalf("expired: %d", rec.Code)
	}
}
