package main

import (
	"testing"
)

// A found ELPA directory is kept and not globbed for again.
func TestDepDirIsKept(t *testing.T) {
	dir := t.TempDir()
	depMu.Lock()
	depDirs["zz-pkg"] = dir
	depMu.Unlock()
	if depDir("zz-pkg") != dir {
		t.Fatal("found dependency directory not kept")
	}
}
