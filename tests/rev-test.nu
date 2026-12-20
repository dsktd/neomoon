#!/usr/bin/env nu
# lib/rev.nu: NEOMOON_REV wins (the store has no git), else the checkout's HEAD: `nu tests/rev-test.nu`.

use std/assert

const REPO = path self | path dirname | path dirname
const LIB = $REPO | path join lib rev.nu

def rev-of [vars: record]: nothing -> string {
    with-env $vars { ^nu -c $"use ($LIB); rev" | str trim }
}

def main [] {
    hide-env -i NEOMOON_REV
    assert equal (rev-of {NEOMOON_REV: "nar-abc123def456"}) "nar-abc123def456"
    assert equal (rev-of {NEOMOON_REV: ""}) (^git -C $REPO rev-parse HEAD | str trim)
    assert equal (rev-of {}) (^git -C $REPO rev-parse HEAD | str trim)
    # a copy with no git and no NEOMOON_REV has no rev
    let t = mktemp -d --suffix -rev-test
    mkdir ($t | path join lib)
    cp $LIB ($t | path join lib rev.nu)
    let r = with-env {GIT_CEILING_DIRECTORIES: $t} { ^nu -c $"use ($t | path join lib rev.nu); rev" | str trim }
    assert equal $r ""
    rm -rf $t
    print "ok   rev"
}
