# `neom move` as a whole: `nu tests/v2-move-test.nu`, in throwaway homes against stand-ins for podman, systemd, nix,
# test-role.sh and 2.0's program (trial.py and run.nu are the real ones). What it guards: a host of rivettop's shape
# and an old one move, and after a failure at any step the old session can run and a second run finishes.

use std/assert

const ROOT = path self | path expand | path dirname | path dirname
const ID = "11111111-2222-3333-4444-555555555555"

# The stand-in for a generation's program: what `serve` would then write is written at once. $FAKE_STATE/fail names
# the step that fails
const NEOMOON = r#'
echo "neomoon $*" >>"$FAKE_LOG"
fail=$(cat "$FAKE_STATE/fail" 2>/dev/null)
[ "$fail" != "$1" ] || exit 1
case $1 in
login) home=$(dirname "$3")/home; mkdir -p "$home/.claude"; : >"$home/.claude/.credentials.json" ;;
adopt) echo "$4" >"$FAKE_STATE/adopted-$3" ;;
start)
	runs=$2/sessions/$3; mkdir -p "$runs"; n=$(($(ls "$runs" | wc -l) + 1))
	id=$(cat "$FAKE_STATE/adopted-$3" 2>/dev/null || echo new)
	error=false; [ "$fail" != answer ] || error=true
	[ "$fail" = init ] || printf '{"type":"system","subtype":"init","session_id":"%s"}\n{"type":"result","is_error":%s}\n' "$id" $error >"$runs/$n.journal"
	: >"$HOME/claude/.services/$3/heartbeat" ;;
esac
'#

const STUBS = {
    unshare: "\n"
    test: "\n"
    systemd-run: "\n"
    systemctl: "\n"
    nix: r#'
echo "nix $*" >>"$FAKE_LOG"
case "$*" in
*neomoon-v2-add*)
	[ "$(cat "$FAKE_STATE/fail" 2>/dev/null)" != build ] || exit 1
	gen=$HOME/.local/state/neomoon-v2/generations/1
	[ ! -d "$gen" ] || exit 0
	# as flake.nix makes one, but for the tools
	mkdir -p "$gen/bin" "$gen/share/neomoon/core/neomoon"
	cp "$FAKE_STATE/neomoon" "$gen/bin/neomoon"
	cp -r "$FAKE_ROOT/container" "$FAKE_ROOT/managed-settings.json" "$gen/share/neomoon"
	cp -r "$FAKE_ROOT/core/neomoon/sandbox" "$gen/share/neomoon/core/neomoon" ;;
esac
'#
    sh: r#'
case ${1:-} in
*/generations/1/*/test-role.sh)
	mkdir -p "$2/home"
	printf '{"home":"%s/home","ro":[],"rw":[],"env":{"PATH":""},"links":{},"tools":{"cat":"/bin/cat"},"prompt":[]}' "$2" >"$SPEC" ;;
*) exec /bin/sh "$@" ;;
esac
'#
    podman: r#'
fail=$(cat "$FAKE_STATE/fail" 2>/dev/null)
case "$fail $*" in
"restart run "*--name=claude-mechanic* | "follow exec claude-manager claude-services start "*-follow) exit 1 ;;
esac
exec "$FAKE_STATE/fake/podman" "$@"
'#
}

# A throwaway host: its home, its environment and `neom` in it
def host [config: record, roles_: record]: nothing -> record {
    let dir = mktemp -d
    let home = $dir | path join home
    let bin = $dir | path join bin
    let claude = $home | path join claude
    mkdir $bin ($dir | path join runtime) ($dir | path join fake) ($home | path join .config claude) ($home | path join .config neomoon roles)
    for n in [pgrep pkill xdg-dbus-proxy claude-ns claude emacsclient] { ln -s ($ROOT | path join tests fake) ($bin | path join $n) }
    ln -s ($ROOT | path join tests fake) ($dir | path join fake podman)
    for s in ($STUBS | transpose name text) { "#!/bin/sh" ++ $s.text | save ($bin | path join $s.name); chmod +x ($bin | path join $s.name) }
    "#!/bin/sh" ++ $NEOMOON | save ($dir | path join neomoon)
    chmod +x ($dir | path join neomoon)
    touch ($dir | path join running) ($dir | path join exists)
    $config | to json | save ($home | path join .config claude config.json)
    for r in ($roles_ | transpose key manifest) { $r.manifest | to json | save ($home | path join .config neomoon roles $"($r.key).json") }
    for d in [user manager mechanic] { mkdir ($claude | path join .services bus $d); touch ($claude | path join .services bus $d inbox.jsonl) }
    mkdir ($claude | path join .services host requests restart) ($claude | path join .bare)
    let env_ = {
        HOME: $home, XDG_CONFIG_HOME: ($home | path join .config), XDG_DATA_HOME: ($home | path join .local share)
        XDG_CACHE_HOME: ($dir | path join cache), XDG_STATE_HOME: ($dir | path join st), XDG_RUNTIME_DIR: ($dir | path join runtime)
        NEOMOON_CONTAINERENV: ($dir | path join no), NEOMOON_CONFIG: ($home | path join .config claude config.json), DBUS_SESSION_BUS_ADDRESS: "unix:path=/nonexistent/bus"
        PATH: ($env.PATH | prepend $bin), FAKE_LOG: ($dir | path join calls.log), FAKE_STATE: $dir, FAKE_ROOT: $ROOT, FAKE_PID: ($nu.pid | into string)
        NEOMOON_MOVE_WAIT: "3", NEOMOON_GATE_POLL: "0.1", NEOMOON_ROLES_DIR: ($dir | path join none)
    }
    {
        dir: $dir, home: $home, claude: $claude, env: $env_
        neom: {|...args| with-env $env_ { ^timeout 60 $nu.current-exe ($ROOT | path join run.nu) ...$args | complete } }
    }
}

# The role's 1.0 conversation and memory, where its container keeps them
def old-session [h: record, state: string, role: string, folder: path] {
    let project = $folder | str replace -ra '[^A-Za-z0-9]' '-' # claude's name for it
    let claude = $h.home | path join .local share claude $state claude
    mkdir ($claude | path join projects $project memory)
    $ID | save ($claude | path join $"($role)-session")
    "{}\n" | save ($claude | path join projects $project $"($ID).jsonl")
    "kept" | save ($claude | path join projects $project memory MEMORY.md)
}

def mark [h: record, role: string]: nothing -> any {
    let file = $h.home | path join .local state neomoon-v2 moved $role
    if ($file | path exists) { open --raw $file } else { null }
}

# What 1.0 would start the role's container with
def plan [h: record, role: string]: nothing -> string {
    let r = do $h.neom container plan $role
    assert equal $r.exit_code 0 $r.stderr
    $r.stdout
}

def rivettop []: nothing -> record {
    let h = host {manager: false, roles: [mechanic]} {}
    let checkout = $h.claude | path join _tools neomoon
    mkdir $checkout
    ^git init -q $checkout
    old-session $h mechanic mechanic $checkout
    $h
}

def moved-to-2 [h: record, role: string, r: record] {
    assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
    assert equal (mark $h $role) done
    let new = $h.home | path join .local state neomoon-v2 $role home .claude projects "-home-role"
    assert ($new | path join $"($ID).jsonl" | path exists)
    assert equal (open --raw ($new | path join memory MEMORY.md)) kept
    assert ($r.stdout has "goes on with its conversation") $r.stdout
    let on_v2 = plan $h $role | lines | where {|l| $l has NEOMOON_ON_V2= } | str join
    assert ($on_v2 has $role) $on_v2
    assert ($h.claude | path join .services $"($role)-follow" run | path exists)
}

def main [] {
    let h = rivettop
    # 2.0 has the editor dev and the phone's gateway, and cannot make their sandboxes anew: the move goes on, and says so
    for name in [claude-neomacs-b neomoon-gateway] {
        mkdir ($h.claude | path join .services $name)
        "2.0\n" | save ($h.claude | path join .services $name only)
    }
    let checked = do $h.neom move check
    assert equal $checked.exit_code 0 $"($checked.stdout)($checked.stderr)"
    assert equal (mark $h mechanic) null
    assert not ($h.claude | path join operator | path exists) "a check makes nothing"
    let r = do $h.neom move
    moved-to-2 $h mechanic $r
    assert ($r.stderr has "from which 2.0 runs an editor") $r.stderr
    for name in [claude-neomacs-b neomoon-gateway] { assert ($r.stdout has $"($name) has no new sandbox") $r.stdout }
    # the key is shown once: a gateway that does not start again must not cost it
    let added = do $h.neom device add phone
    assert equal $added.exit_code 0 $added.stderr
    assert ($added.stdout =~ '(?m)^[0-9a-f]{64}$') $added.stdout
    assert ($added.stderr has "did not start again in 2.0") $added.stderr
    let calls = open --raw ($h.dir | path join calls.log) | lines
    assert ($calls | any {|l| ($l has "rm --force") and ($l has claude-emacs-b) }) "a slot given back would run in a container without the folders"
    assert not ($h.claude | path join design | path exists) "no folder the host has no use for"
    let again = do $h.neom move
    assert ($again.stdout has "Nothing to move") $again.stdout
    # also when no generation is good, the likely reason to go back: its session must not run beside the old one
    {bad: {"1": {reason: "x", time: 1}}} | to json | save ($h.home | path join .local state neomoon-v2 generations verdicts.json)
    let back = do $h.neom move back
    assert equal $back.exit_code 0 $"($back.stdout)($back.stderr)"
    assert (open --raw ($h.dir | path join calls.log) | lines | any {|l| $l starts-with "neomoon stop " }) $back.stdout
    assert equal (mark $h mechanic) null
    assert ((plan $h mechanic) not-has NEOMOON_ON_V2)
    assert not ($h.claude | path join .services mechanic-follow run | path exists)
    rm -rf $h.dir
    print "ok   rivettop's shape: checked, moved with its conversation and memory, nothing more to move, and back"

    # each has a host of its own
    [build login restart adopt say start follow init answer] | par-each {|step|
        let h = rivettop
        $step | save ($h.dir | path join fail)
        let r = do $h.neom move
        assert ($r.exit_code != 0) $"($step): ($r.stdout)"
        assert equal (mark $h mechanic) null $"($step): ($r.stdout)($r.stderr)"
        assert ((plan $h mechanic) not-has NEOMOON_ON_V2) $step
        assert not ($h.claude | path join .services mechanic-follow run | path exists) $step
        rm ($h.dir | path join fail)
        moved-to-2 $h mechanic (do $h.neom move)
        rm -rf $h.dir
        print $"ok   a failure at ($step): the old session can run, and a second run finishes"
    }

    # an old host: the manager alone, no checkouts, old names and a link among the clones, a role of its own and one
    # that is a pane
    let h = host {roles: [tester]} {
        tester: {name: "Tester", status: active, container: true, access: {notify: true}}
        side: {name: "Side", status: active, seat: {kind: pane, in: manager}}
    }
    mkdir ($h.claude | path join _tools claude-wrapper) ($h.claude | path join .bare claude-wrapper.git hooks) ($h.claude | path join spike)
    "[core]\n" | save ($h.claude | path join .bare claude-wrapper.git config)
    ln -s claude-wrapper.git ($h.claude | path join .bare neomoon.git)
    "gitdir: x\n" | save ($h.claude | path join spike .git)
    old-session $h "" manager $h.claude
    old-session $h tester tester ($h.claude | path join tester)
    ln -s ($h.claude | path join spike) ($h.claude | path join assistant)
    let faults = do $h.neom move
    assert ($faults.exit_code != 0)
    assert ($faults.stdout has "FAULT: manager:") $faults.stdout
    assert ($faults.stdout has "under a link") $faults.stdout
    assert equal (mark $h manager) null
    assert not ($h.home | path join .local state neomoon-v2 generations | path exists) "nothing is built before the checks pass"
    rm ($h.claude | path join assistant)
    let r = do $h.neom move
    moved-to-2 $h manager $r
    moved-to-2 $h tester $r
    assert ($r.stdout has "note: tester: access.notify") $r.stdout
    assert ($r.stdout has "side stays on 1.0") $r.stdout
    assert ($r.stdout has "spike") $r.stdout
    assert not ($h.claude | path join _tools neomoon | path exists)
    let back = do $h.neom move back tester
    assert equal $back.exit_code 0 $"($back.stdout)($back.stderr)"
    assert equal (mark $h tester) null
    assert ((plan $h tester) has "NEOMOON_ON_V2=manager")
    rm -rf $h.dir
    print "ok   an old host: all faults first, then the manager and its own role move, the pane stays, and the role goes back"

    # a host whose config declares it, as bolttop: nothing changes
    let h = host {roles: [mechanic]} {manager: {session: {v2: true}}, mechanic: {session: {v2: true}}}
    for role in [manager mechanic] {
        let claude = $h.home | path join .local state neomoon-v2 $role home .claude
        mkdir $claude
        touch ($claude | path join .credentials.json)
    }
    let r = do $h.neom move
    assert equal $r.exit_code 0 $r.stderr
    assert ($r.stdout has "Nothing to move") $r.stdout
    assert not ($h.home | path join .local state neomoon-v2 moved | path exists)
    assert not (($h.dir | path join calls.log | path exists) and (open --raw ($h.dir | path join calls.log)) has "nix ")
    # and one with its container switched off has nothing to go back to
    {seat: {kind: none}} | to json | save -f ($h.home | path join .config neomoon roles mechanic.json)
    mkdir ($h.home | path join .local state neomoon-v2 moved)
    "done" | save ($h.home | path join .local state neomoon-v2 moved mechanic)
    assert ((do $h.neom move).stdout has "Nothing to move")
    let back = do $h.neom move back mechanic
    assert ($back.stdout has "switched its container off") $"($back.stdout)($back.stderr)"
    assert equal (mark $h mechanic) done
    rm ($h.home | path join .local state neomoon-v2 mechanic home .claude .credentials.json)
    assert ((do $h.neom move check).stdout has "its container is off")
    rm -rf $h.dir
    print "ok   a moved host is left alone"
}
