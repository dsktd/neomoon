package main

// apkdelta.go: a runtime update as the difference from the APK the phone runs. Two builds share
// nearly all their zip entries byte for byte, only moved, so the new file is a list of ranges to
// copy from the old one and the few bytes in between.
//
// The gateway keeps the builds it served as hard links, <dir>/old/<version code>.apk. The phone
// rebuilds from its installed APK and checks the manifest's hash, so a wrong old file here costs a
// full download and nothing else. An installed APK may carry a pairing stamp (apkstamp.go): only
// what is before the signing block is the same in both, so only that is copied from.
//
// The delta is one line of JSON, {"ops":[[offset,length] | [length], ...]}, then the new bytes:
// [offset,length] copies from the old APK, [length] takes the next bytes of the rest.

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

const (
	apkKept    = 4    // old builds kept
	deltaBlock = 2048 // the shortest run looked for in the old APK
)

// APKDelta is the manifest's offer of a delta.
type APKDelta struct {
	URL  string `json:"url"`
	Size int64  `json:"size"`
}

// deltaSeen is the last delta made, for the APK with hash sum.
type deltaSeen struct {
	from int64
	sum  string
	body []byte
}

func (a *APK) oldPath(code int64) string {
	return filepath.Join(filepath.Dir(a.path), "old", strconv.FormatInt(code, 10)+".apk")
}

// keep links the served APK into old/ under its version code and drops all but the newest builds.
// The build publishes the version after the APK: a version file older than the APK is still the
// last build's, so nothing is kept under it.
func (a *APK) keep(code int64) {
	st, err := os.Stat(a.path)
	if err != nil {
		return
	}
	if v, err := os.Stat(a.path + ".version"); err != nil || v.ModTime().Before(st.ModTime()) {
		return
	}
	to := a.oldPath(code)
	if old, err := os.Stat(to); err == nil && os.SameFile(old, st) {
		return
	}
	os.MkdirAll(filepath.Dir(to), 0o755)
	os.Remove(to)
	if os.Link(a.path, to) != nil {
		return
	}
	names, _ := filepath.Glob(filepath.Join(filepath.Dir(to), "*.apk"))
	var codes []int64
	for _, n := range names {
		if c, err := strconv.ParseInt(strings.TrimSuffix(filepath.Base(n), ".apk"), 10, 64); err == nil {
			codes = append(codes, c)
		}
	}
	sort.Slice(codes, func(i, j int) bool { return codes[i] > codes[j] })
	for i := apkKept; i < len(codes); i++ {
		os.Remove(a.oldPath(codes[i]))
	}
}

// delta is the delta from build from to the served APK with hash sum, or nil when that build is
// not kept or little would be saved. The caller holds a.mu.
func (a *APK) delta(from int64, sum string) []byte {
	if a.last.sum == sum && a.last.from == from {
		return a.last.body
	}
	old, err := os.ReadFile(a.oldPath(from))
	if err != nil {
		return nil
	}
	new, err := os.ReadFile(a.path)
	if err != nil {
		return nil
	}
	if l, err := readLayout(bytes.NewReader(old), int64(len(old))); err == nil {
		old = old[:l.blockAt]
	}
	body := makeDelta(old, new)
	if len(body) > len(new)/2 {
		body = nil
	}
	a.last = deltaSeen{from: from, sum: sum, body: body}
	return body
}

// makeDelta finds the runs of new that are in old: old's blocks are indexed by a hash that rolls
// over new byte by byte, and a match is grown both ways.
func makeDelta(old, new []byte) []byte {
	const prime = 1099511628211
	hash := func(b []byte) (h uint64) {
		for _, c := range b {
			h = h*prime + uint64(c)
		}
		return
	}
	top := uint64(1) // prime^(deltaBlock-1), the weight of the byte that leaves
	for i := 1; i < deltaBlock; i++ {
		top *= prime
	}
	at := map[uint64]int{}
	for i := 0; i+deltaBlock <= len(old); i += deltaBlock {
		h := hash(old[i : i+deltaBlock])
		if _, ok := at[h]; !ok {
			at[h] = i
		}
	}
	ops, rest := [][]int{}, []byte{}
	done := 0 // new is covered up to here
	literal := func(end int) {
		if end > done {
			ops = append(ops, []int{end - done})
			rest = append(rest, new[done:end]...)
		}
	}
	var h uint64
	for i, fresh := 0, true; i+deltaBlock <= len(new); {
		if fresh {
			h, fresh = hash(new[i:i+deltaBlock]), false
		}
		o, ok := at[h]
		if !ok || !bytes.Equal(old[o:o+deltaBlock], new[i:i+deltaBlock]) {
			if i+deltaBlock < len(new) {
				h = (h-uint64(new[i])*top)*prime + uint64(new[i+deltaBlock])
			}
			i++
			continue
		}
		end, oend := i+deltaBlock, o+deltaBlock
		for end < len(new) && oend < len(old) && new[end] == old[oend] {
			end, oend = end+1, oend+1
		}
		for i > done && o > 0 && new[i-1] == old[o-1] {
			i, o = i-1, o-1
		}
		literal(i)
		ops = append(ops, []int{o, end - i})
		done, i, fresh = end, end, true
	}
	literal(len(new))
	head, _ := json.Marshal(map[string]any{"ops": ops})
	return append(append(head, '\n'), rest...)
}
