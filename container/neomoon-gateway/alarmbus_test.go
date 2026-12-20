package main

import (
	"os"
	"path/filepath"
	"testing"
)

// A gateway's alarms land only on the bus it was given, whatever HOME and NEOMOON_BUS say.
func TestAlarmsStayOnConfiguredBus(t *testing.T) {
	live := t.TempDir()
	t.Setenv("HOME", live)
	t.Setenv("NEOMOON_BUS", filepath.Join(live, "claude/.services/bus"))
	bin := t.TempDir()
	// A stand-in bus door: it writes where NEOMOON_BUS points, as neomoond msg does.
	door := "#!/bin/sh\nmkdir -p \"$NEOMOON_BUS/$2\" && echo \"$4\" >>\"$NEOMOON_BUS/$2/inbox.jsonl\"\n"
	if err := os.WriteFile(filepath.Join(bin, "homun-msg"), []byte(door), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin+":"+os.Getenv("PATH"))

	bus := filepath.Join(t.TempDir(), "bus")
	if err := busMsg(bus, []string{"NEOMOON_ROLE=" + gatewayName}, "manager", "test", "boom"); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(bus, "manager", "inbox.jsonl")); err != nil {
		t.Fatalf("alarm not on the configured bus: %v", err)
	}
	if _, err := os.Stat(filepath.Join(live, "claude")); err == nil {
		t.Fatal("alarm reached the live bus")
	}
}
