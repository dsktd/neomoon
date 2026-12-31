package main

import "testing"

func TestStandIn(t *testing.T) {
	t.Setenv("NEOMOON_SPEAKER", "")
	if got := standIn("manager"); got != "manager" {
		t.Fatalf("with a manager: %s", got)
	}
	t.Setenv("NEOMOON_SPEAKER", "mechanic")
	if m, r := standIn("manager"), standIn("reviewer"); m != "mechanic" || r != "reviewer" {
		t.Fatalf("without one: %s, %s", m, r)
	}
}
