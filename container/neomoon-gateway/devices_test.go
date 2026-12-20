package main

import "testing"

func TestDesktopIDIsReserved(t *testing.T) {
	if !reserved("neomoon-desktop") || reserved("neomoon-phone") {
		t.Fatal("reserved names")
	}
}
