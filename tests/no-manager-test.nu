#!/usr/bin/env nu
# A host that runs the manager's container without its Claude session (host config `manager = false`):
# `nu tests/no-manager-test.nu`, against a fake podman. Only its command, its health check and
# NEOMOON_SPEAKER differ, the mechanic is what the user talks to, and a host that does not set it plans what
# it always did.

use std/assert

const ROOT = path self | path expand | path dirname | path dirname
const PODMAN = '#!/bin/sh
for a in "$@"; do case "$a" in --name=*) n=${a#--name=} ;; name=*) n=$(printf %s "${a#name=}" | tr -d "^$") ;; esac; done
case "$1" in
    ps) [ ! -e "$FAKE_STATE/up-$n" ] || echo "$n" ;;
    inspect) exit 125 ;;
    run) printf "%s\n" "$@" > "$FAKE_STATE/run-$n"; touch "$FAKE_STATE/up-$n" ;;
esac
'

def main [] {
    let dir = mktemp -d
    let bin = $dir | path join bin
    let state = $dir | path join state
    let home = $dir | path join home
    let cfg = $home | path join .config claude
    mkdir $bin $state $cfg ($dir | path join runtime) ($home | path join claude .services mechanic)
    for n in [pgrep pkill systemd-run systemctl git xdg-dbus-proxy claude-ns claude emacsclient] { ln -s ($ROOT | path join tests fake) ($bin | path join $n) }
    $PODMAN | save ($bin | path join podman)
    chmod +x ($bin | path join podman)
    let env_ = {
        HOME: $home, XDG_CONFIG_HOME: ($home | path join .config), XDG_DATA_HOME: ($home | path join .local share)
        XDG_CACHE_HOME: ($dir | path join cache), XDG_STATE_HOME: ($dir | path join st), XDG_RUNTIME_DIR: ($dir | path join runtime)
        NEOMOON_CONTAINERENV: ($dir | path join no), NEOMOON_CONFIG: ($cfg | path join config.json), DBUS_SESSION_BUS_ADDRESS: "unix:path=/nonexistent/bus"
        PATH: ($env.PATH | prepend $bin), FAKE_LOG: ($dir | path join calls.log), FAKE_STATE: $state, FAKE_PID: ($nu.pid | into string)
    }
    let config = {|c| $c | to json | save -f ($cfg | path join config.json) }
    let neom = {|...args| with-env $env_ { ^timeout 60 $nu.current-exe ($ROOT | path join run.nu) ...$args | complete } }
    # The plan without its hash and the config file's own mount
    let plan = {|r| do $neom container plan $r | get stdout | lines | where $it !~ '^hash ' }

    do $config {roles: [mechanic]}
    let with = [manager mechanic editor editor-b] | each {|r| {k: $r, v: (do $plan $r)} } | transpose -rd
    assert ($with | values | flatten | all {|l| $l !~ 'NEOMOON_SPEAKER|neomoon/services-container.sh' })
    print "ok   a host that sets nothing knows nothing of it"

    do $config {manager: false}
    let without = do $plan manager
    assert equal ($with.manager | where $it not-in $without) [($with.manager | where $it starts-with "--health-cmd" | first)]
    assert equal ($without | where $it not-in $with.manager) [
        "NEOMOON_SPEAKER=mechanic" "sh" "/opt/neomoon/services-container.sh" "--health-cmd=grep -qa '[r]unsvdir' /proc/[0-9]*/cmdline"
    ]
    print "ok   the manager's container keeps its mounts and state; only the command and the health check change"
    for r in [mechanic editor editor-b] { assert equal (do $plan $r | where $it not-in ($with | get $r)) ["NEOMOON_SPEAKER=mechanic"] $r }
    assert str contains (do $neom internal roles).stdout "mechanic claude-mechanic"
    print "ok   every other container learns who speaks, and the mechanic runs without being listed"

    let attach = do $neom session attach manager
    assert not equal $attach.exit_code 0
    assert str contains $attach.stderr "no session on this host"
    let said = "hello" | with-env $env_ { ^$nu.current-exe ($ROOT | path join run.nu) in | complete }
    assert equal $said.exit_code 0 $said.stderr
    assert equal (glob $"($home)/claude/.services/bus/*/user/host/*" | each { path dirname | path dirname | path dirname | path basename } | uniq) [mechanic]
    assert not equal ("hello" | with-env $env_ { ^$nu.current-exe ($ROOT | path join run.nu) in --to manager | complete }).exit_code 0
    print "ok   the terminal and `neom in` go to the mechanic"
    rm -rf $dir
}
