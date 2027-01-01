#!/usr/bin/env nu
# A role whose session 2.0 runs (`session.v2`): `nu tests/v2-words-test.nu`, against a fake podman. The user's words to
# it lie outside ~/claude; the editor's containers alone get them, over the bus's folder, and `neom in` writes there.

use std/assert

const ROOT = path self | path expand | path dirname | path dirname

def main [] {
    let dir = mktemp -d
    let bin = $dir | path join bin
    let home = $dir | path join home
    let local = $home | path join .config neomoon roles
    mkdir $bin $local ($dir | path join runtime) ($home | path join .config claude) ($home | path join claude .services)
    for n in [pgrep pkill systemd-run systemctl git xdg-dbus-proxy claude-ns claude emacsclient] { ln -s ($ROOT | path join tests fake) ($bin | path join $n) }
    "#!/bin/sh\n[ \"$1\" != inspect ] || exit 125\n" | save ($bin | path join podman)
    # a restart builds the containers' programs first, which is not tried here
    "#!/bin/sh\n" | save ($bin | path join nix)
    chmod +x ($bin | path join nix)
    chmod +x ($bin | path join podman)
    {roles: [mechanic]} | to json | save ($home | path join .config claude config.json)
    let env_ = {
        HOME: $home, XDG_CONFIG_HOME: ($home | path join .config), XDG_DATA_HOME: ($home | path join .local share)
        XDG_CACHE_HOME: ($dir | path join cache), XDG_STATE_HOME: ($dir | path join st), XDG_RUNTIME_DIR: ($dir | path join runtime)
        NEOMOON_CONTAINERENV: ($dir | path join no), NEOMOON_CONFIG: ($home | path join .config claude config.json), DBUS_SESSION_BUS_ADDRESS: "unix:path=/nonexistent/bus"
        PATH: ($env.PATH | prepend $bin), FAKE_LOG: ($dir | path join calls.log), FAKE_STATE: $dir, FAKE_PID: ($nu.pid | into string)
    }
    let neom = {|...args| with-env $env_ { "" | ^timeout 60 $nu.current-exe ($ROOT | path join run.nu) ...$args | complete } }
    let plan = {|r| do $neom container plan $r | get stdout | lines }
    let words = $home | path join .local state neomoon-v2 words
    let bus = $home | path join claude .services bus

    # one role without a container
    {name: "Trial", session: {v2: true}} | to json | save ($local | path join trial.json)
    for r in [editor editor-b] {
        let lines = do $plan $r
        assert ($lines | any {|l| $l has $"($words)/trial/user:($bus)/trial/user" }) $r
        assert ($lines | any {|l| $l has $"($words)/trial/user-state:($bus)/trial/user-state:ro" }) $r
        assert ($lines | any {|l| $l == $"mkdir ($words)/trial/user/host" }) $r
        assert ($lines | all {|l| $l not-has $"($words)/mechanic" }) $r
    }
    for r in [manager mechanic] {
        let lines = do $plan $r
        assert ($lines | is-not-empty)
        assert ($lines | all {|l| $l not-has $words }) $r
        assert ($lines | any {|l| $l has $"($bus)/trial/user:($bus)/trial/user:ro" }) $r
    }
    print "ok   the words to a role of 2.0 are in the editor's containers alone"

    let said = {|to| "hello" | with-env $env_ { ^$nu.current-exe ($ROOT | path join run.nu) in --to $to | complete } }
    for to in [trial mechanic] {
        let r = do $said $to
        assert equal $r.exit_code 0 $r.stderr
    }
    assert equal (glob $"($words)/*/user/host/*" | length) 1
    assert equal (glob $"($bus)/*/user/host/*" | each { path split | reverse | get 3 }) [mechanic]
    print "ok   `neom in` puts them there, and those to other roles on the bus"

    # a role with a container: the others read its state in 2.0's home once it is signed in there, never through a link
    let old = $home | path join .local share claude mechanic claude
    let new = $home | path join .local state neomoon-v2 mechanic home .claude
    mkdir $old $new
    {session: {v2: true}} | to json | save ($local | path join mechanic.json)
    let read = {|src| for r in [manager editor] {
        let lines = do $plan $r
        assert ($lines | any {|l| $l has $"($src):/mnt/mechanic-claude:ro" }) $"($r) ($src)"
        assert ($lines | any {|l| $l has "/dev/null:/mnt/mechanic-claude/.credentials.json:ro" }) $r
    } }
    do $read $old
    touch ($new | path join .credentials.json)
    do $read $new
    mv $new $"($new)-moved"
    ln -s $"($new)-moved" $new
    do $read $old
    print "ok   its Claude state is read where 2.0 keeps it"

    # the container with the services has the manager's old state as its own, and gets the new one beside it
    let moved = $home | path join .local state neomoon-v2 manager home .claude
    mkdir $moved
    let mounts = {|r| do $plan $r | where {|l| $l has "/mnt/manager-claude" } }
    touch ($moved | path join .credentials.json)
    assert equal (do $mounts manager) []
    {session: {v2: true}} | to json | save ($local | path join manager.json)
    let lines = do $mounts manager
    assert equal ($lines | length) 2
    assert ($lines.0 has $"($moved):/mnt/manager-claude:ro")
    assert ($lines.1 has "/dev/null:/mnt/manager-claude/.credentials.json:ro")
    assert equal (do $mounts mechanic) []
    # no claude runs in it then: its health is the services' supervisor
    assert (do $plan manager | any {|l| $l has "--health-cmd" and $l has "[r]unsvdir" })
    assert not (do $plan mechanic | any {|l| $l has "[r]unsvdir" })
    assert (open --raw ($ROOT | path join container services usage-db run) | str contains ":/mnt/manager-claude}")
    rm ($local | path join manager.json)
    print "ok   the usage database reads a moved manager's new state too"

    # talk: the stream without control characters, and typed lines as the user's words
    let stream = $home | path join claude .services trial stream
    mkdir $stream
    [{type: assistant, message: {content: [{type: text, text: $"(char -u "1b")]0;x(char -u "7")answer"}]}}] | each { to json -r } | str join "\n" | $"($in)\n" | save ($stream | path join stream.jsonl)
    let typed = {|vars| "typed\n" | with-env $vars { ^sh -c '(sleep 2; cat) | timeout 60 "$0" "$1" talk trial' $nu.current-exe ($ROOT | path join run.nu) | complete } }
    let r = do $typed $env_
    assert equal $r.exit_code 0 $r.stderr
    assert ($r.stdout has "]0;xanswer") $r.stdout
    assert ($r.stdout not-has (char -u "1b"))
    assert (glob $"($words)/trial/user/host/*" | any {|f| (open --raw $f) == "typed" })
    let before = glob $"($words)/trial/user/host/*" | length
    touch ($dir | path join containerenv)
    assert ((do $typed ($env_ | upsert NEOMOON_CONTAINERENV ($dir | path join containerenv))).exit_code != 0)
    assert equal (glob $"($words)/trial/user/host/*" | length) $before
    print "ok   talk follows it and says what is typed, on the host alone"

    assert ((do $neom role mode trial headless).stderr has "2.0")
    print "ok   a session mode is refused for it"

    # a restart of its container is one of its 2.0 session too, once it is signed in there
    rm $new
    mv $"($new)-moved" $new
    rm ($bin | path join podman)
    ln -s ($ROOT | path join tests fake) ($bin | path join podman)
    # the sandbox's scripts: what is asked of which generation, and the session's beat. $FAKE_STATE/dies names one whose session ends at once
    '#!/bin/sh
case "$*" in
*/generations/*)
	gen=${2#*/generations/}; gen=${gen%%/*}
	echo "$(basename "$2" .py) $3 $4 $gen" >>"$FAKE_LOG"
	[ "$3" != list ] || echo docs
	[ "$4" = start ] || exit 0
	echo "$gen" >"$FAKE_STATE/up"
	mkdir -p "$HOME/claude/.services/$3"; : >"$HOME/claude/.services/$3/heartbeat"
	case $(basename "$2") in trial.py) spec=$HOME/.local/state/neomoon-v2/$3 ;; *) spec=$HOME/.local/state/neomoon-v2/services/$3 ;; esac
	mkdir -p "$spec"; echo "{\"ro\":[\"${2%%/share/*}/share\"]}" >"$spec/role.json" ;;
*) exec "$REAL_PYTHON" "$@" ;;
esac
' | save ($bin | path join python3)
    rm ($bin | path join systemctl)
    "#!/bin/sh\n[ \"$2\" != is-active ] || { [ -e \"$FAKE_STATE/up\" ] && [ \"$(cat \"$FAKE_STATE/up\")\" != \"$(cat \"$FAKE_STATE/dies\" 2>/dev/null)\" ]; }\n" | save ($bin | path join systemctl)
    chmod +x ($bin | path join systemctl)
    let env_ = $env_ | merge {REAL_PYTHON: (which python3 | get 0.path), NEOMOON_MOVE_WAIT: "0"}
    let neom = {|...args| with-env $env_ { "" | ^timeout 60 $nu.current-exe ($ROOT | path join run.nu) ...$args | complete } }
    chmod +x ($bin | path join python3)
    # of the generation's copy
    let sandbox = $home | path join .local state neomoon-v2 generations 1 share neomoon core neomoon sandbox
    mkdir $sandbox
    touch ($sandbox | path join trial.py)
    let restarted = {|...how: string|
        "" | save -f ($dir | path join calls.log)
        let r = do $neom ...[internal recreate ...$how --force]
        assert equal $r.exit_code 0 $r.stderr
        open --raw ($dir | path join calls.log) | lines | where $it starts-with "trial " | str trim
    }
    assert equal (do $restarted mechanic) ["trial mechanic start 1"]
    assert equal (do $restarted mechanic "--no-gate") []
    print "ok   a restart asked for by its name restarts its 2.0 session, a roll does not"
    let gens = $home | path join .local state neomoon-v2 generations
    cp -r ($gens | path join 1) ($gens | path join 10)
    assert equal (do $restarted mechanic) ["trial mechanic start 10"]
    {bad: {"10": {reason: "x", time: 1}}, good: [1]} | to json | save ($gens | path join verdicts.json)
    assert equal (do $restarted mechanic) ["trial mechanic start 1"]
    print "ok   the newest generation makes it, but none that is marked bad"

    # the user's words for it
    rm ($gens | path join verdicts.json)
    let said_of = {|...args: string|
        "" | save -f ($dir | path join calls.log)
        let r = do $neom ...$args
        $r | insert calls (open --raw ($dir | path join calls.log) | lines | where $it starts-with "trial " | str trim)
    }
    "10" | save ($dir | path join dies)
    let fell = do $said_of restart mechanic
    assert ($fell.exit_code != 0 and $fell.stderr has "back on version 1") $fell.stderr
    assert equal $fell.calls ["trial mechanic start 10" "trial mechanic start 1"]
    rm ($dir | path join dies)
    print "ok   one that ends at once goes back to the version before"
    assert equal (do $said_of restart mechanic).calls ["trial mechanic start 10"]
    let typo = do $said_of stop mechanik
    assert ($typo.exit_code != 0 and $typo.calls == []) $"a name one letter off: ($typo)"
    let back = do $said_of undo mechanic
    assert equal [$back.exit_code $back.calls] [0 ["trial mechanic start 1"]] $back.stderr
    assert ((do $said_of undo mechanic).stderr has "no good version before")
    print "ok   undo starts it from the generation before, and says when there is none"
    let store = $home | path join .local state neomoon-v2 state store.sqlite
    mkdir ($store | path dirname)
    [{id: mechanic, state: running}] | into sqlite $store --table-name sessions
    [{session: mechanic, what: "reads a log"}] | into sqlite $store --table-name agents
    [{session: other, what: make, listed: 1, kind: local_bash}] | into sqlite $store --table-name jobs
    [{session: mechanic, tasks: 2} {session: other, tasks: 1}] | into sqlite $store --table-name live
    for verb in [restart stop] {
        "10" | save -f ($dir | path join up)
        let r = do $said_of $verb mechanic
        assert ($r.exit_code != 0 and $r.calls == []) $"($verb): ($r)"
        assert ($r.stderr has "a turn" and $r.stderr has "agent: reads a log" and $r.stderr has "2 more in the background" and $r.stderr has "no terminal" and $r.stderr not-has make) $r.stderr
    }
    rm $store
    print "ok   what would cut its work names it, and does nothing without a terminal"
    rm ($new | path join .credentials.json)
    assert equal (do $restarted mechanic) []
    print "ok   one that is not signed in is left alone"

    # its container switched off in the host's config: only the container goes, the rest of the plans is as before
    touch ($new | path join .credentials.json)
    let plans = {|| [manager editor editor-b] | each {|r| do $plan $r } }
    let before = do $plans
    {session: {v2: true}, seat: {kind: none}} | to json | save -f ($local | path join mechanic.json)
    assert equal (do $plans) $before
    assert equal (do $neom internal roles | get stdout | lines | where $it has mechanic) []
    assert equal (with-env $env_ { ^$nu.current-exe ($ROOT | path join bin claude-supervise) show } | lines | where $it has mechanic) []
    assert equal (do $restarted mechanic) ["trial mechanic start 10"]
    assert (open --raw ($dir | path join calls.log) | lines | all {|l| $l not-has claude-mechanic })
    let hello = do $said mechanic
    assert equal $hello.exit_code 0 $hello.stderr
    assert equal (glob $"($words)/mechanic/user/host/*" | length) 1
    rm ($new | path join .credentials.json)
    let refused = do $neom restart mechanic
    assert ($refused.exit_code != 0 and $refused.stderr has "not signed in") $refused.stderr
    print "ok   without its container it is restarted, spoken to and read as before, and nothing makes or misses the container"

    # a restart of all, once the manager is on 2.0: what runs in its container goes there, and nothing that was stopped starts
    {session: {v2: true}} | to json | save ($local | path join manager.json)
    for n in [running exists] { touch ($dir | path join $n) }
    for n in [claude-emacs claude-emacs-b] { touch ($home | path join .config claude $"stopped-($n)") }
    touch ($gens | path join 10 share neomoon core neomoon sandbox service.py)
    let docs = $home | path join claude .services docs
    mkdir $docs
    "#!/bin/sh\n" | save ($docs | path join run)
    chmod +x ($docs | path join run)
    let handed = {||
        "" | save -f ($dir | path join calls.log)
        let r = do $neom restart
        assert equal $r.exit_code 0 $r.stderr
        open --raw ($dir | path join calls.log) | lines | where $it starts-with "service docs" | str trim
    }
    assert equal (do $handed) []
    "7" | save ($docs | path join pid)
    assert equal (do $handed) ["service docs start 10"]
    print "ok   a restart of all hands a service that runs to 2.0, and leaves a stopped one"
    rm -rf $dir
}
