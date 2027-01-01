#!/usr/bin/env nu
# The test suite (`just test`): lints every script, then drives run.nu,
# container/start.sh, container/request-update.sh and bin/claude-attach
# against fake podman/systemd-run/systemctl/git/claude in a throwaway HOME and
# asserts on what they tried to run. Nothing real is touched.

use std/assert

const TESTS_DIR: string = path self | path expand | path dirname
const REPO = $TESTS_DIR | path dirname
const RUN = $REPO | path join run.nu
const SERVICES = $REPO | path join container services.sh
const IMPORT = $REPO | path join container services usage-db import.nu
const NAME = "claude-manager"
const FAKES = [podman pgrep pkill neomoond neomacsclient systemd-run systemctl loginctl git xdg-dbus-proxy claude-ns claude-update claude emacsclient cosign]
# What a bare ./run.nu also wants on PATH before it re-runs itself through the flake
const BOOTSTRAP_FAKES = [just nix]

# Every group of checks, or only the named ones: nu tests/run.nu ports attach
def main [...groups: string] {
    # run inside a role's container, the scripts under test must not take its role
    hide-env -i CLAUDE_ROLE CLAUDE_ROLE_PID NEOMOON_HEADLESS
    let all = {
        lint: { test-lint }
        dryrun: { test-dryrun }
        detach: { test-detach }
        mounts: { test-mounts }
        ports: { test-ports }
        host-only: { test-host-only }
        bootstrap: { test-bootstrap }
        start: { test-start }
        container: { test-container }
        attach: { test-attach }
        services: { test-services }
        usage-db: { test-usage-db }
        transcripts: { test-transcripts }
        proxy: { test-proxy }
        emacs-frame: { test-emacs-frame }
        resilience: { test-resilience }
    }
    let unknown = $groups | where $it not-in ($all | columns)
    if ($unknown | is-not-empty) { error make -u {msg: $"no group ($unknown | str join ', '); one of: ($all | columns | str join ', ')"} }
    let results = $all | columns | where {|g| ($groups | is-empty) or $g in $groups } | each {|g| do ($all | get $g) } | flatten

    print ""
    let failed = $results | where status == fail
    let skipped = $results | where status == skip
    print $"($results | length) checks: (($results | length) - ($failed | length) - ($skipped | length)) passed, ($failed | length) failed, ($skipped | length) skipped"
    if ($failed | is-not-empty) { exit 1 }
}

# --- harness -----------------------------------------------------------------

# Run one named check; the closure passes by returning, fails by erroring.
# Helpers here must not shadow builtins (`skip`, `run`): nu-check parses the
# linted files in this scope.
def check [name: string, body: closure]: nothing -> record {
    let result = try { do $body; {status: pass, msg: ""} } catch {|err| {status: fail, msg: $err.msg} }
    if $result.status == pass {
        print $"ok   ($name)"
    } else {
        print $"FAIL ($name)"
        print $"     ($result.msg)"
    }
    $result | insert name $name
}

def skipped [name: string, why: string]: nothing -> record {
    print $"skip ($name) \(($why))"
    {status: skip, msg: $why, name: $name}
}

# A throwaway HOME/XDG tree with the fakes on PATH and an empty call log.
# NEOMOON_CONTAINERENV points run.nu's container check at a missing file
# so host-only subcommands run even when the suite itself is in a container, and
# NEOMOON_FLAKE keeps run.nu from re-running itself through the flake.
def sandbox []: nothing -> record {
    let dir = mktemp -d --suffix -neom-test
    let bin = $dir | path join bin
    let state = $dir | path join state
    mkdir $bin $state ($dir | path join runtime)
    for name in $FAKES { ln -s ($TESTS_DIR | path join fake) ($bin | path join $name) }
    # A Wayland display, for the emacs service's socket mount
    touch ($dir | path join runtime wayland-0)

    {
        dir: $dir
        home: ($dir | path join home)
        env: {
            HOME: ($dir | path join home)
            XDG_CONFIG_HOME: ($dir | path join xdg-config)
            XDG_DATA_HOME: ($dir | path join xdg-data)
            XDG_CACHE_HOME: ($dir | path join xdg-cache)
            XDG_RUNTIME_DIR: ($dir | path join runtime)
            WAYLAND_DISPLAY: wayland-0
            NEOMOON_CONTAINERENV: ($dir | path join not-a-container)
            NEOMOON_FLAKE: "1"
            NEOMOON_ROLES_DIR: ($dir | path join roles) # not the host-local roles of the container the suite runs in
            CLAUDE_PROXY_ADMIN: "127.0.0.1:2919" # never the real proxy's admin API
            DBUS_SESSION_BUS_ADDRESS: "unix:path=/nonexistent/bus"
            PATH: ($env.PATH | prepend $bin)
            FAKE_LOG: ($dir | path join calls.log)
            FAKE_STATE: $state
            FAKE_PID: ($nu.pid | into string)
            NEOMOON_GATE_SECONDS: "5"
            NEOMOON_GATE_POLL: "0"
        }
    }
}

# Run the body with a fresh sandbox, removing it afterwards whatever happens
def with-sandbox [body: closure]: nothing -> list<record> {
    let sb = sandbox
    let results = try { do $body $sb } catch {|err| rm -rf $sb.dir; $err.raw }
    rm -rf $sb.dir
    $results
}

# Run run.nu in the sandbox; returns {exit_code, stdout, stderr}
def --wrapped launch [sb: record, ...args: string]: nothing -> record {
    with-env $sb.env { ^nu $RUN ...$args | complete }
}

# The calls so far; run.nu names claude-ns by its path, which is cut to its name here
def calls [sb: record]: nothing -> list<string> {
    if ($sb.env.FAKE_LOG | path exists) { open --raw $sb.env.FAKE_LOG | str replace --all $"($sb.dir)/bin/" "" | lines } else { [] }
}

def calls-starting-with [sb: record, prefix: string]: nothing -> list<string> {
    calls $sb | where ($it | str starts-with $prefix)
}

def assert-ok [result: record] {
    assert equal $result.exit_code 0 $"run.nu failed: ($result.stderr | str trim)"
}

def assert-fails [result: record] {
    assert ($result.exit_code != 0) $"run.nu succeeded unexpectedly:\n($result.stdout)"
}

# An exact call was logged (for contract strings: unit names, claude-ns and git argv)
def assert-called [sb: record, call: string] {
    let logged = calls $sb
    assert ($call in $logged) $"expected call missing: ($call)\n     calls:\n       ($logged | str join "\n       ")"
}

# Some call of the tool contains every required token (in any order) and ends with tail
def assert-called-with [sb: record, tool: string, required: list<string>, --tail: list<string> = []] {
    let end = $tail | prepend "" | str join " "
    let hits = calls-starting-with $sb $"($tool) "
    let matched = $hits | where {|c| ($required | all {|t| $t in $c }) and ($c | str ends-with $end) }
    assert ($matched | is-not-empty) $"no ($tool) call with ($required) ending in '($end)':\n       ($hits | str join "\n       ")"
}

def assert-not-called [sb: record, prefix: string] {
    let hits = calls-starting-with $sb $prefix
    assert ($hits | is-empty) $"unexpected calls:\n       ($hits | str join "\n       ")"
}

# The systemd unit of a port relay: `in` is host -> container, `out` the reverse
def port-unit [dir: string, proto: string, host: int, container: int]: nothing -> string {
    $"claude-port-($NAME)-($dir)-($proto)-($host)-($container)"
}

# The systemd-run invocation that starts a port relay
def relay-call [sb: record, dir: string, proto: string, host: int, container: int, --lan]: nothing -> string {
    let pid = $sb.env.FAKE_PID
    let unit = port-unit $dir $proto $host $container
    let bind = if $lan { "0.0.0.0" } else { "127.0.0.1" }
    let relay = if $dir == in { $"inbound ($proto) ($host) ($container) ($bind)" } else { $"outbound ($proto) ($container) ($host)" }
    $"systemd-run --user --collect --quiet --property=KillMode=process --unit=($unit) --description=claude port relay ($host):($container)/($proto) on ($bind) pid ($pid) podman unshare claude-ns relay ($pid) ($relay)"
}

def shebang [file: path]: nothing -> string {
    open --raw $file | lines | first | default ""
}

# --- 1. lint -----------------------------------------------------------------

def test-lint []: nothing -> list<record> {
    let scripts = [run.nu] | append (ls ($REPO | path join bin) | get name | path relative-to $REPO)
    | append [container/entrypoint.sh container/start.sh container/request-update.sh container/statusline.sh container/usage-hook.sh container/services.sh container/services/usage-db/run container/services/usage-db/import.nu container/services/proxy/run container/services/status/run container/services/scheduler/run container/services/schedules/run container/services/budget-governor/run container/services/emacs/run container/services/display/run container/mechanic/watch container/wayland-run container/claude-shot tests/fake tests/run.nu]
    let nu_scripts = $scripts | where {|f| (shebang ($REPO | path join $f)) =~ '\bnu$' }
    let sh_scripts = $scripts | where {|f| (shebang ($REPO | path join $f)) =~ '\bsh$' }
    let modules = ls ($REPO | path join lib) | get name | path relative-to $REPO

    [
        ...($nu_scripts | each {|f| check $"nu-check ($f)" { assert (nu-check ($REPO | path join $f)) } })
        ...($modules | each {|f| check $"nu-check --as-module ($f)" { assert (nu-check --as-module ($REPO | path join $f)) } })
        ...($sh_scripts | each {|f| check $"sh -n ($f)" {
            let r = ^sh -n ($REPO | path join $f) | complete
            assert equal $r.exit_code 0 ($r.stderr | str trim)
        } })
    ]
}

# --- 2. container plan -------------------------------------------------------------

def test-dryrun []: nothing -> list<record> {
    with-sandbox {|sb|
        let home = $sb.home
        let r = launch $sb container plan
        let out = $r.stdout | lines
        let args = [
            $"--name=($NAME)"
            $"--workdir=($home)/claude"
            $"HOME=($home)"
            $"--volume=($home)/claude:($home)/claude:rw"
            $"--volume=($home)/claude/.services/approve/answers:($home)/claude/.services/approve/answers:ro"
            $"--volume=($home)/.local/share/claude/claude:($home)/.claude:rw"
            $"--volume=($home)/.local/share/claude/claude.json:($home)/.claude.json:rw"
            $"--volume=($home)/.local/share/claude/gh:($home)/.config/gh:rw"
            $"--volume=($home)/.local/share/claude/scratch:/tmp/claude-0:rw"
            $"--volume=($home)/.local/share/claude/git:($home)/.config/git:rw"
            $"--volume=($REPO)/container:/opt/neomoon:ro"
            ...(if ("/etc/localtime" | path exists) { [$"--volume=('/etc/localtime' | path expand):/etc/localtime:ro"] } else { [] })
            "--volume=claude-nix:/nix"
            ...(if ("/nix/var/nix/db" | path exists) { ["--volume=/nix/store:/host-store/nix/store:ro" "--volume=/nix/var/nix/db:/host-store/nix/var/nix/db:ro" "NIX_CONFIG=include /opt/neomoon/host-store.conf"] } else { [] })
            $"--volume=claude-code:($home)/.local/share/claude"
            "--security-opt=unmask=/proc/*"
        ]

        [
            (check "container plan exits 0" { assert-ok $r })
            ...($args | each {|a| check $"container plan plans ($a)" { assert ($a in $out) $"not in output:\n($r.stdout)" } })
            (check "container plan touches nothing" {
                assert (not ($home | path exists)) "HOME was created"
                assert-not-called $sb "podman"
                assert-not-called $sb "systemd-run"
            })
            (check "container plan passes the runtime the launcher carries, and none without one" {
                assert not ($r.stdout | str contains "NEOMOON_RUNTIME")
                let carried = launch ($sb | upsert env.NEOMOON_RUNTIME_STORE /nix/store/x-neomoon-runtime) container plan
                assert-ok $carried
                let want = if ("/nix/var/nix/db" | path exists) { ["NEOMOON_RUNTIME=/nix/store/x-neomoon-runtime"] } else { [] }
                assert equal ($carried.stdout | lines | where $it =~ NEOMOON_RUNTIME) $want
            })
            (check "the editor's plan leaves the user's requests read-write (no ro mount over ~/claude)" {
                let e = launch $sb container plan editor
                assert-ok $e
                assert (not ($e.stdout | str contains "approve/answers:")) $"ro mount found:\n($e.stdout)"
                assert ($e.stdout | str contains $"($home)/claude:($home)/claude:rw") "root not rw"
            })
        ]
    }
}

# The saved mounts or ports (`key`) of a sandbox: its neomoon.toml
def saved [sb: record, key: string]: nothing -> list {
    open (toml $sb) | get $key
}

# Write a sandbox's neomoon.toml
def toml [sb: record, doc?: record]: nothing -> path {
    let file = $sb.home | path join .config neomoon neomoon.toml
    if $doc != null { mkdir ($file | path dirname); $doc | to toml | save -f $file }
    $file
}

# --- 3. --detach: start the container, forgetting saved mounts and ports ---------------

def test-detach []: nothing -> list<record> {
    with-sandbox {|sb|
        let home = $sb.home
        let config = $home | path join .config claude
        let mounted = $sb.dir | path join shared
        mkdir $config $mounted
        toml $sb {mount: [{path: $mounted, mode: ro}], port: [{host: 8080, container: 3000, proto: tcp, from: container, scope: host} {host: 8443, container: 8443, proto: tcp, from: container, scope: lan}]} | ignore
        {ports: [{host: 9443, container: 9443, scope: lan}]} | to json | save ($config | path join config.json)

        let r = launch $sb start
        let pid = $sb.env.FAKE_PID
        let socket = $sb.env.XDG_RUNTIME_DIR | path join homun-bus bus

        [
            (check "--detach exits 0" { assert-ok $r })
            (check "--detach creates the state directories" {
                for d in [claude claude/.bare .local/share/claude/claude .local/share/claude/gh .local/share/claude/git .local/share/claude/scratch] {
                    assert equal ($home | path join $d | path type) dir $"missing dir ($d)"
                }
                assert (($home | path join .local share claude claude.json | path type) == file) "claude.json not touched"
                assert (($home | path join .local share claude git config | path type) == file) "git/config not touched"
            })
            (check "--detach seeds ~/claude/CLAUDE.md from manager/CLAUDE.md" {
                assert equal (open --raw ($home | path join claude CLAUDE.md)) (open --raw ($REPO | path join manager CLAUDE.md))
            })
            (check "--detach installs and enables the notify proxy's unit" {
                assert-called-with $sb systemctl [--user enable --now claude-dbus-proxy]
                let unit = open --raw ($sb.env.XDG_CONFIG_HOME | path join systemd user claude-dbus-proxy.service)
                assert ($unit | str contains "Restart=always") "no Restart=always"
                assert ($unit | str contains "WantedBy=default.target") "not wanted by the session"
                assert ($unit | str contains $"xdg-dbus-proxy unix:path=/nonexistent/bus ($socket) --filter --talk=org.freedesktop.Notifications") "bad ExecStart"
            })
            (check "--detach runs podman once with the planned arguments" {
                assert equal (calls-starting-with $sb "podman run " | where ($it | str contains $"--name=($NAME)") | length) 1
                assert-called-with $sb "podman run" [
                    --detach --interactive --tty
                    $"--name=($NAME)" $"--hostname=($NAME)" $"--workdir=($home)/claude"
                    $"--env HOME=($home)"
                    "--env DBUS_SESSION_BUS_ADDRESS=unix:path=/run/homun-bus/bus"
                    $"--volume=($home)/claude:($home)/claude:rw"
                    $"--volume=($socket | path dirname):/run/homun-bus:rw"
                            "--volume=claude-nix:/nix"
                ] --tail [claude]
            })
            (check "--detach forgets saved mounts" {
                assert-not-called $sb $"podman unshare claude-ns mount ($pid) ($mounted) ($mounted) --ro"
                assert equal (saved $sb mount) []
            })
            (check "--detach forgets saved ports and opens only the default 8080" {
                assert-not-called $sb (relay-call $sb in tcp 8080 3000)
                assert-not-called $sb (relay-call $sb in tcp 8443 8443 --lan)
                assert-called-with $sb systemd-run [$"--unit=claude-port-($NAME)-in-tcp-8080-8080" "inbound tcp 8080 8080 127.0.0.1"]
                assert equal (calls $sb | where ($it | str contains "inbound udp") or ($it | str contains "NEOMOON_IROH_PORT")) [] "a udp relay or iroh port without remote.iroh_port"
                # the declared 9443 is not saved: it comes from the host config
                assert equal (saved $sb port | get host) [8080]
            })
            (check "--detach reopens the relays the host config declares" {
                assert-called-with $sb systemd-run [$"--unit=claude-port-($NAME)-in-tcp-9443-9443" "inbound tcp 9443 9443 0.0.0.0"]
            })
            (check "--detach does nothing when the container is already running" {
                assert-ok (launch $sb start)
                assert equal (calls-starting-with $sb "podman run " | where ($it | str contains $"--name=($NAME)") | length) 1
            })
            (check "--detach keeps the container (no --rm) and replaces a stopped one" {
                assert-not-called $sb "podman run --detach --interactive --tty --rm"
                rm ($sb.env.FAKE_STATE | path join running)
                assert-ok (launch $sb start)
                assert-called $sb $"podman rm --ignore ($NAME)"
                assert equal (calls-starting-with $sb "podman run " | where ($it | str contains $"--name=($NAME)") | length) 2
            })
            (check "--restart-container stops and removes the running container first" {
                assert-ok (launch $sb restart manager)
                assert-called $sb $"podman stop ($NAME)"
                assert equal (calls-starting-with $sb "podman run " | where ($it | str contains $"--name=($NAME)") | length) 3
                let order = calls $sb | where ($it | str contains $NAME) | where ($it | str starts-with "podman stop ") or ($it | str starts-with "podman rm ") or ($it | str starts-with "podman run ") | last 4 | each { split words | first 2 | str join " " }
                assert equal $order ["podman stop" "podman rm" "podman rm" "podman run"] "expected stop, rm, rm (ensure-container's), run"
            })
            (check "a recreate takes a role and --force" {
                for args in [[manager --force] [--when-changed manager]] {
                    assert-ok (launch $sb internal recreate ...$args)
                }
                assert-fails (launch $sb internal recreate nosuchrole)
                assert-fails (launch $sb internal recreate manager mechanic)
            })
        ]
    } | append (with-sandbox {|sb|
        # Ports saved before `from`/`scope`: `from_host: bool` and no scope
        toml $sb {port: [{host: 8080, container: 3000, proto: tcp, from_host: false} {host: 5432, container: 5433, proto: udp, from_host: true}]} | ignore

        let r = launch $sb start

        [
            (check "--detach forgets ports saved in the old from_host shape" {
                assert-ok $r
                assert-not-called $sb (relay-call $sb in tcp 8080 3000)
                assert-not-called $sb (relay-call $sb out udp 5432 5433)
                assert-called-with $sb systemd-run [$"--unit=claude-port-($NAME)-in-tcp-8080-8080" "inbound tcp 8080 8080 127.0.0.1"]
            })
        ]
    }) | append (with-sandbox {|sb|
        let config = $sb.home | path join .config claude
        mkdir $config
        {remote: {iroh_port: 47614}} | to json | save ($config | path join config.json)
        let r = launch $sb start
        [
            (check "remote.iroh_port relays its udp port from every interface and passes it to the node" {
                assert-ok $r
                assert-called-with $sb systemd-run [$"--unit=claude-port-($NAME)-in-udp-47614-47615" "inbound udp 47614 47615 0.0.0.0"]
                assert-called-with $sb "podman run" ["--env NEOMOON_IROH_PORT=47615"]
            })
        ]
    })
}

# --- 4. mount / unmount / mounts ----------------------------------------------

def test-mounts []: nothing -> list<record> {
    with-sandbox {|sb|
        let pid = $sb.env.FAKE_PID
        let ro = $sb.dir | path join ro
        let rw = $sb.dir | path join rw
        mkdir $ro $rw
        touch ($sb.env.FAKE_STATE | path join running)

        [
            (check "mount add asks for the role, and without a terminal refuses" {
                let r = launch $sb mount add $ro
                assert-fails $r
                assert ("--role" in $r.stderr) $r.stderr
                assert-fails (launch $sb mount add $ro --role nobody)
            })
            (check "mount <path> binds read-only and saves it, until it is taken back" {
                assert-ok (launch $sb mount add $ro --role manager)
                assert-called $sb $"podman unshare claude-ns mount ($pid) ($ro) ($ro) --ro"
                assert-called $sb $"neomoond msg send manager watch The user mounted ($ro) \(ro\)."
                assert equal (saved $sb mount) [{path: $ro, mode: ro, until: forever}]
            })
            (check "mount <path> rw binds read-write" {
                assert-ok (launch $sb mount add $rw rw --role manager)
                assert-called $sb $"podman unshare claude-ns mount ($pid) ($rw) ($rw)"
                assert equal (saved $sb mount | reject until) [{path: $ro, mode: ro} {path: $rw, mode: rw}]
            })
            (check "mount rejects a mode other than ro or rw" {
                for mode in ["--rw" wr "rw extra"] {
                    assert-fails (launch $sb mount add --role manager $rw ...($mode | split row ' '))
                }
                let r = launch $sb mount add --role manager $rw wr
                assert ("ro|rw" in $r.stderr) $r.stderr
                assert equal (calls-starting-with $sb $"podman unshare claude-ns mount ($pid) ($rw)" | length) 1
            })
            (check "mount refuses a missing path" {
                let r = launch $sb mount add --role manager ($sb.dir | path join nope)
                assert-fails $r
                assert ("does not exist" in $r.stderr) $r.stderr
            })
            (check "mounts lists the saved entries" {
                let r = launch $sb mount show
                assert-ok $r
                assert ($ro in $r.stdout) $r.stdout
                assert ($rw in $r.stdout) $r.stdout
            })
            (check "unmount forgets the entry" {
                assert-ok (launch $sb mount del $ro)
                assert equal (saved $sb mount | reject until) [{path: $rw, mode: rw}]
            })
            (check "unmount refuses an unknown path" {
                assert-fails (launch $sb mount del $ro)
            })
            (check "mount works without a running container" {
                rm ($sb.env.FAKE_STATE | path join running)
                let later = $sb.dir | path join later
                mkdir $later
                assert-ok (launch $sb mount add --role manager $later)
                assert-not-called $sb $"podman unshare claude-ns mount ($pid) ($later)"
                assert equal (saved $sb mount | reject until) [{path: $rw, mode: rw} {path: $later, mode: ro}]
            })
            (check "mount ... for <duration> saves an expiry; show says the time left" {
                let b = $sb.dir | path join b
                mkdir $b
                assert-ok (launch $sb mount add --role manager $b --for 7d)
                let got = saved $sb mount | where path == $b
                let at = $got | where path == $b | get 0.until
                assert ($at > ((date now | format date "%s" | into int) + 6 * 86400)) $"until ($at)"
                assert equal ($got | where path == $b | get 0.mode) ro
                let shown = launch $sb mount show
                assert ("forever" in $shown.stdout) $shown.stdout
                assert (($shown.stdout | str contains "7d 0h") or ($shown.stdout | str contains "6d 23h")) $shown.stdout
            })
            (check "mount rejects a bad expiry" {
                for words in ["--for 7x" "--for" "until nonsense" "forever now"] {
                    assert-fails (launch $sb mount add --role manager $rw ...($words | split row ' '))
                }
            })
            (check "a recreate keeps unexpired mounts and drops the rest" {
                let now = 1000
                let kept = [{path: a, mode: ro} {path: b, mode: ro, until: forever} {path: c, mode: ro, until: 500} {path: d, mode: ro, until: 2000}]
                let lib = $REPO | path join lib
                let got = do { cd $lib; ^nu -c $"use mounts.nu; mounts keep ($kept | to nuon) ($now) | get path | to nuon" } | from nuon
                assert equal $got [b d]
            })
        ]
    } | append (with-sandbox {|sb|
        let pid = $sb.env.FAKE_PID
        let nixed = $sb.dir | path join nixed
        mkdir $nixed ($sb.home | path join .config claude)
        {mounts: [{path: $nixed, mode: rw}]} | to json | save ($sb.home | path join .config claude config.json)
        touch ($sb.env.FAKE_STATE | path join running)

        [
            (check "mount show marks a declared mount (nix)" {
                let r = launch $sb mount show
                assert-ok $r
                let line = $r.stdout | lines | where { |l| $nixed in $l }
                assert (($line | length) == 1 and "(nix)" in $line.0) $r.stdout
            })
            (check "mount del and add refuse a declared mount" {
                for args in [[del] [add --role manager]] {
                    let r = launch $sb mount ...$args $nixed
                    assert-fails $r
                    assert ("Nix config" in $r.stderr) $r.stderr
                }
            })
            (check "a start mounts the declared mount and saves nothing" {
                rm ($sb.env.FAKE_STATE | path join running)
                assert-ok (launch $sb start)
                assert-called $sb $"podman unshare claude-ns mount ($pid) ($nixed) ($nixed)"
                assert ((try { saved $sb mount } catch { [] }) | is-empty) "declared mount saved"
            })
        ]
    }) | append ([v2 manager-false] | each {|case| with-sandbox {|sb|
        let shared = $sb.dir | path join shared
        let moved = $sb.home | path join .local state neomoon-v2 moved
        mkdir $shared $moved ($sb.home | path join .config claude)
        if $case == v2 { touch ($moved | path join manager) } else { {manager: false} | to json | save ($sb.home | path join .config claude config.json) }
        touch ($sb.env.FAKE_STATE | path join running)

        [
            (check $"mount add leaves the manager's container alone and del tells no role: ($case)" {
                assert-fails (launch $sb mount add $shared --role manager)
                assert (not (toml $sb | path exists)) "saved"
                toml $sb {mount: [{path: $shared, mode: ro}]} | ignore
                assert-ok (launch $sb mount del $shared)
                assert equal (saved $sb mount) []
                assert equal (calls $sb | where ($it | str starts-with "neomoond msg") or ($it | str contains $"claude-ns mount ($sb.env.FAKE_PID)")) []
            })
        ]
    } } | flatten) | append (with-sandbox {|sb|
        # a role of 2.0, whose program only keeps the grant
        let v2 = $sb.home | path join .local state neomoon-v2
        let shared = $sb.dir | path join shared
        let program = $v2 | path join generations 1 bin neomoon
        mkdir $shared ($v2 | path join moved) ($v2 | path join state) ($v2 | path join mechanic) ($program | path dirname)
        touch ($v2 | path join moved mechanic) ($v2 | path join state store.sqlite) ($v2 | path join mechanic role.json)
        cp ($REPO | path join tests fixtures grants.nu) $program
        chmod +x $program
        [
            (check "a role of 2.0 is given a folder, by its name, and the command says when it has it" {
                let r = launch $sb mount add $shared rw --role mech --for 7d
                assert-ok $r
                assert ($"is given ($shared), rw, until 20" in $r.stdout) $r.stdout
                assert ("restarts for it once it is idle" in $r.stdout) $r.stdout
                let shown = launch $sb mount show
                assert-ok $shown
                # a long path is broken over lines
                assert ("shared" in $shown.stdout and "not yet" in $shown.stdout) $shown.stdout
                assert-not-called $sb "podman unshare"
            })
            (check "what 2.0 refuses is said in one line, and nothing restarts" {
                let bad = $sb.dir | path join refused
                mkdir $bad
                let r = launch $sb mount add $bad --role mechanic
                assert-fails $r
                assert ("it holds ~/.ssh, which no role is given" in $r.stderr and "Caused" not-in $r.stderr) $r.stderr
            })
            (check "mount del finds the role by the path" {
                let r = launch $sb mount del $shared
                assert-ok $r
                assert ("is not given" in $r.stdout) $r.stdout
                assert-fails (launch $sb mount del $shared --role mechanic)
            })
        ]
    })
}

# --- 5. port open / close / ports ---------------------------------------------

def test-ports []: nothing -> list<record> {
    with-sandbox {|sb|
        touch ($sb.env.FAKE_STATE | path join running)

        [
            (check "port open <host>:<container> relays inbound tcp on loopback" {
                assert-ok (launch $sb port add 8080:3000)
                assert-called $sb $"systemctl --user stop (port-unit in tcp 8080 3000).service"
                assert-called $sb (relay-call $sb in tcp 8080 3000)
                assert-called $sb "neomoond msg send manager watch The user opened port 8080:3000."
                assert equal (saved $sb port) [{host: 8080, container: 3000, proto: tcp, from: container, scope: host}]
            })
            (check "port open ... from host relays outbound" {
                assert-ok (launch $sb port add 5432:5433/udp --from-host)
                assert-called $sb (relay-call $sb out udp 5432 5433)
                assert equal (saved $sb port) [
                    {host: 8080, container: 3000, proto: tcp, from: container, scope: host}
                    {host: 5432, container: 5433, proto: udp, from: host, scope: host}
                ]
            })
            (check "port open replaces an existing relay instead of duplicating it" {
                assert-ok (launch $sb port add 8080:3000/tcp)
                assert equal (saved $sb port | length) 2
            })
            (check "port open ... scope lan binds the host side to every interface" {
                assert-ok (launch $sb port add 8080:3000 --lan)
                assert-called $sb (relay-call $sb in tcp 8080 3000 --lan)
                assert equal (saved $sb port | where host == 8080) [{host: 8080, container: 3000, proto: tcp, from: container, scope: lan}]
                assert-ok (launch $sb port add 8082/udp --lan)
                assert-called $sb (relay-call $sb in udp 8082 8082 --lan)
            })
            (check "ports shows the scope" {
                let r = launch $sb port show
                assert-ok $r
                let lan = $r.stdout | lines | where { |l| "8080:3000/tcp" in $l }
                assert (($lan | length) == 1 and "lan" in $lan.0) $r.stdout
            })
            (check "port open without scope lan puts the relay back on loopback" {
                assert-ok (launch $sb port add 8080:3000)
                assert equal (saved $sb port | where host == 8080) [{host: 8080, container: 3000, proto: tcp, from: container, scope: host}]
                assert equal (calls-starting-with $sb (relay-call $sb in tcp 8080 3000) | length) 3
            })
            (check "port open rejects scope lan from host" {
                assert-fails (launch $sb port add 5432:5433/udp --from-host --lan)
                assert-fails (launch $sb port add 5432:5433/udp --lan --from-host)
            })
            (check "port open rejects unknown options and values" {
                let r = launch $sb port add 8083 bogus 1
                assert-fails $r
                for options in [[scope] [scope wan] [from nowhere] [8084] [--lan extra] [--wan]] {
                    assert-fails (launch $sb port add 8083 ...$options)
                }
                assert-not-called $sb (relay-call $sb in tcp 8083 8083)
            })
            (check "port open rejects bad specs" {
                for spec in ["a:b" "0:80" "80:70000" "1:2/sctp" "8080:"] {
                    assert-fails (launch $sb port add $spec)
                }
                assert equal (saved $sb port | length) 3
            })
            (check "port open takes a bare port as host:container" {
                assert-ok (launch $sb port add 8081)
                assert-called $sb (relay-call $sb in tcp 8081 8081)
                assert-ok (launch $sb port del 8081)
            })
            (check "port close stops the unit and forgets it" {
                assert-ok (launch $sb port del 5432:5433/udp --from-host)
                assert-called $sb $"systemctl --user stop (port-unit out udp 5432 5433).service"
                assert-called $sb $"systemctl --user reset-failed (port-unit out udp 5432 5433).service"
                assert-ok (launch $sb port del 8082/udp)
                assert equal (saved $sb port) [{host: 8080, container: 3000, proto: tcp, from: container, scope: host}]
            })
            (check "port close rejects unknown options" {
                assert-fails (launch $sb port del 8080:3000 scope lan)
                assert equal (saved $sb port | length) 1
            })
            (check "port open only saves when the container is not running" {
                rm ($sb.env.FAKE_STATE | path join running)
                assert-ok (launch $sb port add 9000:9000)
                assert-not-called $sb (relay-call $sb in tcp 9000 9000)
                assert equal (saved $sb port | length) 2
            })
        ]
    } | append (with-sandbox {|sb|
        # Ports saved before `from`/`scope`: `from_host: bool` and no scope
        toml $sb {port: [{host: 8080, container: 3000, proto: tcp, from_host: false} {host: 5432, container: 5433, proto: udp, from_host: true}]} | ignore
        touch ($sb.env.FAKE_STATE | path join running)

        [
            (check "ports reads the old from_host shape" {
                let r = launch $sb port show
                assert-ok $r
                assert ("8080:3000/tcp" in $r.stdout) $r.stdout
                assert ("5432:5433/udp" in $r.stdout) $r.stdout
            })
            (check "port close works on the old shape and rewrites the file" {
                assert-ok (launch $sb port del 5432:5433/udp --from-host)
                assert-called $sb $"systemctl --user stop (port-unit out udp 5432 5433).service"
                assert equal (saved $sb port) [{host: 8080, container: 3000, proto: tcp, from: container, scope: host}]
            })
        ]
    }) | append (with-sandbox {|sb|
        mkdir ($sb.home | path join .config claude)
        {ports: [{host: 9443, container: 9443, scope: lan}]} | to json | save ($sb.home | path join .config claude config.json)
        touch ($sb.env.FAKE_STATE | path join running)

        [
            (check "port show marks a declared relay (nix)" {
                let r = launch $sb port show
                assert-ok $r
                let line = $r.stdout | lines | where { |l| "9443:9443/tcp" in $l }
                assert (($line | length) == 1 and "(nix)" in $line.0) $r.stdout
            })
            (check "port del and add refuse a declared relay and never save it" {
                for args in [[del 9443] [add 9443]] {
                    let r = launch $sb port ...$args
                    assert-fails $r
                    assert ("Nix config" in $r.stderr) $r.stderr
                }
                assert-not-called $sb $"systemctl --user stop (port-unit in tcp 9443 9443).service"
                assert-ok (launch $sb port add 8081)
                assert equal (saved $sb port | get host) [8081]
            })
        ]
    }) | append ([v2 manager-false] | each {|case| with-sandbox {|sb|
        let moved = $sb.home | path join .local state neomoon-v2 moved
        mkdir $moved ($sb.home | path join .config claude)
        if $case == v2 { touch ($moved | path join manager) } else { {manager: false} | to json | save ($sb.home | path join .config claude config.json) }
        touch ($sb.env.FAKE_STATE | path join running)

        [
            (check $"port add and del tell no role: ($case)" {
                let r = launch $sb port add 8080:3000
                assert-ok $r
                assert ("the manager's container's port" in $r.stdout) $r.stdout
                assert equal (saved $sb port | get host) [8080]
                assert-ok (launch $sb port del 8080:3000)
                assert equal (saved $sb port) []
                assert equal (calls-starting-with $sb "neomoond msg") []
            })
        ]
    } } | flatten)
}

# --- 7. host-only guard --------------------------------------------------------

def test-host-only []: nothing -> list<record> {
    with-sandbox {|sb|
        let marker = $sb.dir | path join containerenv
        touch $marker
        let sb = $sb | update env.NEOMOON_CONTAINERENV $marker

        [
            (check "host-only subcommands refuse to run in a container" {
                for args in [[mount show] [port add 1:2]] {
                    let r = launch $sb ...$args
                    assert equal $r.exit_code 1 $"($args) ran"
                    assert ("only runs on the host" in $r.stderr) $r.stderr
                }
                assert-not-called $sb "podman"
                assert-not-called $sb "systemd-run"
            })
        ]
    }
}

# --- 8. bootstrap through the flake when tools are missing ----------------------

def test-bootstrap []: nothing -> list<record> {
    with-sandbox {|sb|
        let bin = $sb.dir | path join bin
        for name in $BOOTSTRAP_FAKES { ln -s ($TESTS_DIR | path join fake) ($bin | path join $name) }
        let bare = $sb | reject env.NEOMOON_FLAKE
        let args = [mount add ($sb.dir) rw]
        touch ($sb.env.FAKE_STATE | path join running)

        [
            (check "a missing tool is built through the flake's deps, a second time not" {
                rm ($bin | path join claude-ns)
                let deps = $sb.env.XDG_CACHE_HOME | path join neomoon deps bin
                launch $bare ...$args | ignore   # the stand-in nix builds nothing
                assert-called $sb $"nix build --out-link ($deps | path dirname) path:($REPO)#deps"
                mkdir $deps
                ln -s ($TESTS_DIR | path join fake) ($deps | path join claude-ns)
                rm -f $sb.env.FAKE_LOG
                assert-ok (launch $bare ...$args)
                assert-not-called $sb "nix"
                rm -r ($deps | path dirname)
            })
            (check "in a container it builds nothing" {
                let marker = $sb.dir | path join containerenv
                touch $marker
                rm -f $sb.env.FAKE_LOG
                let r = launch ($bare | update env.NEOMOON_CONTAINERENV $marker) ...$args
                assert equal $r.exit_code 1
                assert ("only runs on the host" in $r.stderr) $r.stderr
                assert-not-called $sb "nix"
            })
            (check "with every tool on PATH it never calls nix" {
                ln -s ($TESTS_DIR | path join fake) ($bin | path join claude-ns)
                rm -f $sb.env.FAKE_LOG
                assert-ok (launch $bare ...$args)
                assert-not-called $sb "nix"
                assert-called $sb $"podman unshare claude-ns mount ($sb.env.FAKE_PID) ($sb.dir) ($sb.dir)"
            })
            (check "without nix it fails pointing at the flake" {
                rm ($bin | path join claude-ns) ($bin | path join nix)
                for t in [id nu] { ln -s (which $t | get path.0) ($bin | path join $t) } # their own directories may have nix
                let r = with-env ($bare.env | update PATH [$bin]) { ^nu -c $"use ($REPO | path join lib need.nu); need claude-ns" | complete }
                assert equal $r.exit_code 1
                assert ("flake.nix" in $r.stderr) $r.stderr
                assert ("claude-ns" in $r.stderr) $r.stderr
            })
        ]
    }
}

# --- 10. container/start.sh: exit 75 when an update was requested --------------

# Run start.sh in the sandbox as the container would (HOME, fakes on PATH)
def start-container [sb: record]: nothing -> record {
    with-env $sb.env { ^sh ($REPO | path join container start.sh) | complete }
}

def test-start []: nothing -> list<record> {
    with-sandbox {|sb|
        [
            (check "start.sh runs claude --continue and exits 0" {
                let r = start-container $sb
                assert equal $r.exit_code 0 ($r.stderr | str trim)
                assert-called-with $sb claude ["--name Manager " " --continue -- "]
            })
            (check "start.sh opens the session pinned in ~/.claude/manager-session" {
                mkdir ($sb.home | path join .claude)
                "aaaaaaaa-pinned\n" | save -f ($sb.home | path join .claude manager-session)
                let r = start-container $sb
                assert equal $r.exit_code 0 ($r.stderr | str trim)
                assert-called-with $sb claude ["--name Manager " " --resume aaaaaaaa-pinned -- "]
                rm ($sb.home | path join .claude manager-session)
            })
            (check "a runtime that cannot be taken leaves the image's tools, with one line (runtime.sh)" {
                let bin = $sb.dir | path join nixbin
                mkdir $bin
                "#!/bin/sh\nexit 1\n" | save -f ($bin | path join nix-store)
                chmod +x ($bin | path join nix-store)
                let left = "/nix/var/nix/profiles/runtime/bin" # what the image's PATH has, maybe another container's
                for case in [[runtime said]; ["" 0] ["/nix/store/x-gone" 1]] {
                    let vars = $sb.env | merge {NEOMOON_RUNTIME: $case.runtime, NEOMOON_NIX_LOCK: ($sb.dir | path join lock), PATH: ($sb.env.PATH | prepend [$bin $left])}
                    let r = with-env $vars { ^sh -c $'. ($REPO)/container/runtime.sh; printf "%s\n%s\n" "$runtime" "$PATH"' | complete }
                    assert equal $r.exit_code 0 $r.stderr
                    assert equal ($r.stderr | lines | length) $case.said $r.stderr
                    let out = $r.stdout | lines
                    assert equal $out.0 ""
                    assert ($out.1 | str starts-with $"/opt/neomoon/shims:($sb.home)/.local/bin:($bin):") $out.1
                    assert ($left not-in ($out.1 | split row ":")) $out.1
                }
            })
            (check "start.sh exits 75 once claude stops after USR1" {
                touch ($sb.env.FAKE_STATE | path join request-update)
                let r = start-container $sb
                assert equal $r.exit_code 75 ($r.stderr | str trim)
                # the signalled claude was the last thing run: no fallback after it
                assert ((calls-starting-with $sb "claude " | last) | str contains " --continue -- ")
            })
        ]
    }
}

# --- 11. request-update.sh end to end, with start.sh as PID 1 -------------------

# unshare -Urpf --mount-proc gives a PID namespace whose PID 1 is the command,
# with a /proc to match, as start.sh is in the container; some sandboxes
# (and kernels) refuse user namespaces, so this test is skipped there
def test-container []: nothing -> list<record> {
    let probe = do { ^unshare -Urpf --mount-proc true } | complete
    if $probe.exit_code != 0 {
        return [(skipped "request-update.sh ends start.sh with 75" $"no unshare -Urpf --mount-proc: ($probe.stderr | str trim)")]
    }
    let script = $REPO | path join container request-update.sh

    with-sandbox {|sb|
        [
            (check "request-update.sh ends start.sh with 75" {
                $script | save ($sb.env.FAKE_STATE | path join request-update-script)
                let r = with-env $sb.env { ^unshare -Urpf --mount-proc sh ($REPO | path join container start.sh) | complete }
                assert equal $r.exit_code 75 ($r.stderr | str trim)
                assert ((calls-starting-with $sb "claude " | last) | str contains " --continue -- ")
            })
            (check "request-update.sh refuses while PID 1 is not start.sh" {
                let r = with-env $sb.env { ^unshare -Urpf --mount-proc sh -c $"sh ($script)" | complete }
                assert equal $r.exit_code 1 $r.stderr
                assert ("still starting" in $r.stderr) $r.stderr
            })
        ]
    }
}

# --- 11b. role containers heal: restart brings a stopped editor back, claude-supervise, stage record ---

def test-resilience []: nothing -> list<record> {
    let supervise = $REPO | path join bin claude-supervise
    let update = $REPO | path join bin claude-update
    let state = {|sb, name, line| $line | save -f ($sb.env.FAKE_STATE | path join $"c-($name)") }
    with-sandbox {|sb|
        let sup = {|...a| with-env $sb.env { ^nu $supervise ...$a | complete } }
        let events = $sb.home | path join claude .services events log.jsonl
        mkdir ($sb.home | path join claude .services events) ($sb.home | path join claude .services update)
        [
            (check "a restart without a name starts a stopped editor" {
                touch ($sb.env.FAKE_STATE | path join running) ($sb.env.FAKE_STATE | path join exists)
                do $state $sb claude-emacs "exited  143"
                assert-ok (launch $sb restart)
                assert ((open --raw ($sb.env.FAKE_STATE | path join c-claude-emacs)) | str starts-with running) "editor not started"
            })
            (check "the role containers get a restart policy (not the Manager) and a health check" {
                let runs = calls-starting-with $sb "podman run "
                let editor = $runs | where ($it | str contains "--name=claude-emacs") | first
                assert ("--restart=on-failure" in $editor) $editor
                assert ("--health-cmd=" in $editor) $editor
                # a Neomacs-only host has no profile of GNU Emacs
                assert ("claude-neomacs/bin)\")/neomacsclient\" -s " in $editor) $editor
                let manager = $runs | where ($it | str contains "--name=claude-manager") | first
                assert ("--restart" not-in $manager) $manager
                assert ("--health-cmd=" in $manager) $manager
            })
            (check "slot b runs in its own container, claude-emacs-b, with its slot in the env and its own health check" {
                let runs = calls-starting-with $sb "podman run "
                let b = $runs | where ($it | str contains "--name=claude-emacs-b") | first
                assert ("NEOMOON_SLOT=b" in $b) $b
                assert ("CLAUDE_ROLE=editor" in $b) $b
                assert ("claude-neomacs-b/socket" in $b) $b
                let a = $runs | where ($it | str contains "--name=claude-emacs ") | first
                assert ("NEOMOON_SLOT" not-in $a) $a
            })
            (check "slot b's container is left out while its service is disabled" {
                mkdir ($sb.home | path join claude .services claude-neomacs-b)
                touch ($sb.home | path join claude .services claude-neomacs-b disabled)
                let roles = (launch $sb internal roles).stdout
                assert ("claude-emacs-b" not-in $roles) $roles
                assert ("editor-a claude-emacs" in $roles) $roles
                rm ($sb.home | path join claude .services claude-neomacs-b disabled)
            })
            (check "a roll takes the idle slot's container first" {
                let order = {|use| $use | save -f ($sb.home | path join claude .services editor use); (launch $sb internal roles).stdout | lines | where ($it | str starts-with editor) | each { split row " " | first } }
                mkdir ($sb.home | path join claude .services editor)
                assert equal (do $order b) [editor-a editor-b]
                assert equal (do $order neomacs) [editor-b editor-a]
            })
            (check "supervise starts an exited editor and logs it" {
                do $state $sb claude-emacs "exited  1"
                let r = do $sup
                assert equal $r.exit_code 0 $r.stderr
                assert-called $sb "podman start claude-emacs"
                assert ((open --raw $events) | str contains '"event":"supervise","role":"editor","action":"start","result":"ok"')
            })
            (check "supervise leaves a running editor without a health check alone" {
                do $state $sb claude-emacs "running  0"
                rm -f $sb.env.FAKE_LOG
                do $sup
                assert-not-called $sb "podman start"
                assert-not-called $sb "podman restart"
            })
            (check "supervise leaves a stopped-on-purpose role and the Manager's exit 75" {
                do $state $sb claude-emacs "exited  143"
                mkdir ($sb.home | path join .config claude)
                $sb.home | path join .config claude stopped-claude-emacs | touch $in
                rm -f ($sb.env.FAKE_STATE | path join running)
                do $state $sb claude-manager "exited  75"
                rm -f $sb.env.FAKE_LOG
                do $sup
                assert-not-called $sb "podman start"
            })
            (check "supervise does nothing while an update runs" {
                rm -f ($sb.home | path join .config claude stopped-claude-emacs)
                $"running (date now | format date '%s')\n" | save -f ($sb.home | path join claude .services update state)
                do $sup
                assert-not-called $sb "podman start"
                rm ($sb.home | path join claude .services update state)
            })
            (check "a third supervise action in 30 minutes raises a supervise alarm" {
                for _ in 1..3 { do $state $sb claude-emacs "exited  1"; do $sup }
                assert equal (calls-starting-with $sb "neomoond msg send user supervise supervise: editor" | length) 1
            })
            (check "claude-update recreate refuses a newer staged image without a record" {
                "sha256:old" | save -f ($sb.env.FAKE_STATE | path join image-claude)
                "sha256:new" | save -f ($sb.env.FAKE_STATE | path join image-claude:staged)
                let r = with-env ($sb.env | merge {CLAUDE_CONTAINER: claude-manager}) { ^nu $update recreate force | complete }
                assert equal $r.exit_code 1 $r.stderr
                assert ("record is missing" in $r.stderr) $r.stderr
            })
            (check "claude-update sync takes the CI image for the rev and builds nothing" {
                rm -f ($sb.env.FAKE_STATE | path join image-claude:staged) ($sb.env.FAKE_STATE | path join running) $sb.env.FAKE_LOG
                "0123456789abcdef0123456789abcdef01234567" | save -f ($sb.env.FAKE_STATE | path join head)
                "sha256:ci" | save -f ($sb.env.FAKE_STATE | path join registry)
                touch ($sb.env.FAKE_STATE | path join signed)
                let r = with-env ($sb.env | merge {CLAUDE_CONTAINER: claude-manager}) { ^nu $update sync force | complete }
                assert equal $r.exit_code 0 $r.stderr
                assert-called $sb "podman pull ghcr.io/dsktd/neomoon:0123456789abcdef0123456789abcdef01234567"
                assert-called-with $sb cosign [verify "--certificate-oidc-issuer https://token.actions.githubusercontent.com" "dsktd/(neomoon|homun)/" "publish" "@refs/heads/main"] --tail ["ghcr.io/dsktd/neomoon@sha256:ci"]
                assert-not-called $sb "podman build"
                assert equal (open --raw ($sb.env.FAKE_STATE | path join image-claude)) "sha256:ci"
            })
            (check "claude-update sync builds locally when the CI image's signature does not verify" {
                rm -f ($sb.env.FAKE_STATE | path join signed) $sb.env.FAKE_LOG
                "1111111111111111111111111111111111111111" | save -f ($sb.env.FAKE_STATE | path join head)
                with-env ($sb.env | merge {CLAUDE_CONTAINER: claude-manager}) { ^nu $update sync force | complete }
                assert ((calls-starting-with $sb "podman tag ghcr.io/" | length) == 0) "an unverified image was tagged"
                assert equal (calls-starting-with $sb "podman build " | length) 1
            })
            (check "claude-update sync builds locally when the CI image cannot be pulled" {
                rm -f ($sb.env.FAKE_STATE | path join registry) $sb.env.FAKE_LOG
                "fedcba9876543210fedcba9876543210fedcba98" | save -f ($sb.env.FAKE_STATE | path join head)
                with-env ($sb.env | merge {CLAUDE_CONTAINER: claude-manager}) { ^nu $update sync force | complete }
                assert-called $sb "podman pull ghcr.io/dsktd/neomoon:fedcba9876543210fedcba9876543210fedcba98"
                assert equal (calls-starting-with $sb "podman build " | length) 1
            })
        ]
    }
}

# --- 12. bin/claude-attach: run claude-update when the container exits 75 -------

# Run claude-attach in the sandbox with the fake podman
def attach [sb: record]: nothing -> record {
    with-env $sb.env { ^sh ($REPO | path join bin claude-attach) --detach-keys= $NAME | complete }
}

def test-attach []: nothing -> list<record> {
    with-sandbox {|sb|
        let marker = $sb.env.XDG_RUNTIME_DIR | path join updating
        let attach_call = $"podman attach --detach-keys= ($NAME)"
        let sb = $sb | upsert env.NEOMOON_UPDATING $marker
        touch ($sb.env.FAKE_STATE | path join running) ($sb.env.FAKE_STATE | path join exists)

        [
            (check "claude-attach exits 0 while the container runs" {
                let r = attach $sb
                assert equal $r.exit_code 0 ($r.stderr | str trim)
                assert equal (calls-starting-with $sb $attach_call | length) 1
                assert-not-called $sb "claude-update"
            })
            (check "claude-attach runs claude-update on 75 and reattaches" {
                touch ($sb.env.FAKE_STATE | path join attach-75)
                let r = attach $sb
                assert equal $r.exit_code 0 ($r.stderr | str trim)
                assert equal (calls-starting-with $sb "claude-update" | length) 1
                assert equal (calls-starting-with $sb $attach_call | length) 3
            })
            (check "claude-attach starts the container again after a failed update" {
                touch ($sb.env.FAKE_STATE | path join update-fails) ($sb.env.FAKE_STATE | path join attach-75)
                let r = attach $sb
                assert equal $r.exit_code 0 ($r.stderr | str trim)
                assert equal (calls-starting-with $sb "claude-update" | length) 2
                assert-called $sb $"podman start ($NAME)"
                assert equal (calls-starting-with $sb $attach_call | length) 5
            })
            (check "claude-attach exits 75 without an update marker" {
                rm ($sb.env.FAKE_STATE | path join update-fails)
                touch ($sb.env.FAKE_STATE | path join running) ($sb.env.FAKE_STATE | path join exists) ($sb.env.FAKE_STATE | path join attach-75)
                let r = attach ($sb | reject env.NEOMOON_UPDATING)
                assert equal $r.exit_code 75 ($r.stderr | str trim)
                assert equal (calls-starting-with $sb "claude-update" | length) 2
            })
        ]
    }
}

# The directory holding runit's sv, runsvdir and chpst: from PATH, else through nix shell; "" when neither
def runit-bindir []: nothing -> string {
    if (which sv runsvdir chpst | length) == 3 { return (which sv | get 0.path | path dirname) }
    if (which nix | is-empty) { return "" }
    let r = ^nix shell nixpkgs#runit -c sh -c 'dirname "$(command -v sv)"' | complete
    if $r.exit_code == 0 { $r.stdout | str trim } else { "" }
}

# The sandbox env plus runit on PATH and a scan directory inside the sandbox
def runit-env [sb: record, bindir: string]: nothing -> record {
    $sb.env | merge {PATH: ($sb.env.PATH | prepend $bindir), CLAUDE_SERVICES_SCAN: ($sb.dir | path join scan)}
}

# Start `claude-services supervise` (runsvdir) in the background; returns its pid
def supervisor-up [vars: record]: nothing -> string {
    let pidfile = $vars.CLAUDE_SERVICES_SCAN + ".pid"
    with-env $vars { ^sh -c $'setsid sh ($SERVICES) supervise </dev/null >/dev/null 2>&1 & echo $! > ($pidfile)' }
    sleep 300ms
    open --raw $pidfile | str trim
}

# HUP makes runsvdir TERM every runsv, which stops its service, and exit
def supervisor-down [pid: string] {
    do { ^sh -c $"kill -HUP ($pid)" } | complete | ignore
    sleep 500ms
}

# --- 13. services.sh ----------------------------------------------------------

def test-services []: nothing -> list<record> {
    let bindir = runit-bindir
    if $bindir == "" { return [(skipped "services.sh" "runit not on PATH and no nix to fetch it")] }
    with-sandbox {|sb|
        let services = $sb.home | path join claude .services
        let svc = $services | path join svc
        let bundle = $sb.dir | path join bundled
        mkdir $svc ($bundle | path join shipped)
        "#!/bin/sh\necho hello $PORT\nexec sleep 300\n" | save ($svc | path join run)
        "PORT=1234\n" | save ($svc | path join env)
        "#!/bin/sh\nexec sleep 300\n" | save ($bundle | path join shipped run)
        "PORT=9\n" | save ($bundle | path join shipped env)
        chmod +x ($svc | path join run) ($bundle | path join shipped run)
        let vars = (runit-env $sb $bindir) | merge {CLAUDE_SERVICES_BUNDLED: $bundle}
        let supervisor = supervisor-up $vars
        let cs = {|...args| with-env $vars { ^sh $SERVICES ...$args | complete } }
        let pidfile = $svc | path join pid
        let alive = {|| (do { ^sh -c $"kill -0 (open --raw $pidfile | str trim)" } | complete).exit_code == 0 }

        let results = try { [
            (check "start runs the service with its env and logs its output" {
                assert-ok (do $cs start svc)
                sleep 300ms
                assert (do $alive) "supervisor pid is not alive"
                let logs = do $cs logs svc
                assert-ok $logs
                assert ("hello 1234" in $logs.stdout) $logs.stdout
            })
            (check "list shows name, port and state" {
                let r = do $cs list
                assert-ok $r
                assert ($r.stdout =~ 'svc\t1234\trunning \d+') $r.stdout
            })
            (check "start is idempotent" {
                let pid = open --raw $pidfile
                assert-ok (do $cs start svc)
                assert equal (open --raw $pidfile) $pid
            })
            (check "stop kills the supervisor and the service" {
                let pid = open --raw $pidfile | str trim
                assert-ok (do $cs stop svc)
                sleep 300ms
                assert (not ($pidfile | path exists)) "pid file left behind"
                assert ((do { ^sh -c $"kill -0 ($pid)" } | complete).exit_code != 0) "supervisor still alive"
                assert ((do $cs list).stdout =~ 'svc\t1234\tstopped') "not listed as stopped"
            })
            (check "a crashed service is restarted after a pause" {
                assert-ok (do $cs start svc)
                let pid = open --raw $pidfile | str trim
                ^sh -c $"kill -KILL ($pid)"
                sleep 3sec
                assert (do $alive) "service not restarted"
                assert ((open --raw $pidfile | str trim) != $pid) "same pid after a crash"
                assert ("exit" in ((do $cs logs svc).stdout)) "exit not logged"
            })
            (check "stop kills the whole process group, even a child that ignores TERM" {
                let hog = $services | path join hog
                mkdir $hog
                "#!/bin/sh\ntrap '' TERM\nsleep 302 &\nwait\n" | save ($hog | path join run)
                chmod +x ($hog | path join run)
                assert-ok (do $cs start hog)
                sleep 500ms # its script starts the child
                assert (ps --long | where command =~ 'sleep 302' | is-not-empty) "child not running"
                assert-ok (do $cs stop hog)
                sleep 300ms
                assert (ps --long | where command =~ 'sleep 302' | is-empty) "child survived stop"
                rm -r $hog # start-all below would start it again, and it outlives the supervisor
                rm -rf $hog
            })
            (check "start refuses bad names and missing run scripts" {
                assert-fails (do $cs start "../svc")
                assert-fails (do $cs start nope)
            })
            (check "install-bundled copies shipped services and marks them" {
                assert-ok (do $cs install-bundled)
                let d = $services | path join shipped
                assert ($d | path join .from-wrapper | path exists) "marker missing"
                assert equal (open --raw ($d | path join env)) "PORT=9\n"
            })
            (check "install-bundled disables a marked copy the wrapper no longer ships" {
                let d = $services | path join retired
                mkdir $d
                "" | save -f ($d | path join .from-wrapper)
                let r = do $cs install-bundled
                assert-ok $r
                assert ($d | path join disabled | path exists) "retired service not disabled"
                assert ("no longer shipped" in $r.stderr) $r.stderr
                rm -r $d
            })
            (check "install-bundled adopts the old directory of a renamed service and leaves a symlink" {
                let old = $services | path join oldname
                mkdir ($old | path join devices)
                "" | save -f ($old | path join devices k.json)
                "" | save -f ($old | path join .from-wrapper)
                mkdir ($bundle | path join renamed)
                "#!/bin/sh\nexec sleep 302\n" | save -f ($bundle | path join renamed run)
                ^chmod +x ($bundle | path join renamed run)
                "oldname\n" | save -f ($bundle | path join renamed replaces)
                assert-ok (do $cs install-bundled)
                assert ($services | path join renamed devices k.json | path exists) "state not carried over"
                assert (($old | path type) == symlink) "old name is not a symlink"
                assert (not ($services | path join renamed replaces | path exists)) "replaces file was copied"
                assert-ok (do $cs install-bundled)
                rm $old
                rm -r ($services | path join renamed) ($bundle | path join renamed)
            })
            (check "install-bundled refreshes a marked copy but keeps its env" {
                let d = $services | path join shipped
                "PORT=10\n" | save -f ($d | path join env)
                "#!/bin/sh\nexec sleep 301\n" | save -f ($bundle | path join shipped run)
                assert-ok (do $cs install-bundled)
                assert equal (open --raw ($d | path join env)) "PORT=10\n"
                assert ("sleep 301" in (open --raw ($d | path join run))) "run not refreshed"
            })
            (check "install-bundled copies the shipped env again when the installed one is missing" {
                let d = $services | path join shipped
                rm ($d | path join env)
                assert-ok (do $cs install-bundled)
                assert equal (open --raw ($d | path join env)) "PORT=9\n"
                "PORT=10\n" | save -f ($d | path join env)
            })
            (check "install-bundled leaves an unmarked service alone" {
                let d = $services | path join shipped
                rm ($d | path join .from-wrapper)
                "#!/bin/sh\nexec sleep 302\n" | save -f ($bundle | path join shipped run)
                let r = do $cs install-bundled
                assert-ok $r
                assert ("not refreshed" in $r.stderr) $r.stderr
                assert ("sleep 301" in (open --raw ($d | path join run))) "run was clobbered"
            })
            (check "start-all skips disabled services" {
                touch ($services | path join shipped disabled)
                assert-ok (do $cs start-all)
                sleep 300ms
                let r = do $cs list
                assert ($r.stdout =~ 'shipped\t10\tdisabled') $r.stdout
                assert ($r.stdout =~ 'svc\t1234\trunning') $r.stdout
            })
            (check "start-all starts the proxy before the other services" {
                let d = $services | path join proxy
                mkdir $d
                "#!/bin/sh\nexec sleep 303\n" | save ($d | path join run)
                chmod +x ($d | path join run)
                let r = with-env {CLAUDE_SERVICES_DELAY: 0} { do $cs start-all }
                assert-ok $r
                let names = $r.stdout | lines | parse "{t} {name} {rest}" | get name
                assert equal ($names | first) proxy $r.stdout
                do $cs stop proxy | ignore
                rm -rf $d
            })
            (check "install-bundled copies a shipped disabled marker only the first time" {
                rm ($services | path join shipped disabled)
                touch ($services | path join shipped .from-wrapper) ($bundle | path join shipped disabled)
                assert-ok (do $cs install-bundled)
                assert (not ($services | path join shipped disabled | path exists)) "disabled added to an installed service"
                rm -rf ($services | path join shipped)
                assert-ok (do $cs install-bundled)
                assert ($services | path join shipped disabled | path exists) "disabled missing on first install"
            })
        ] } finally {
            do $cs stop svc | ignore
            supervisor-down $supervisor
        }
        $results
    }
}

# --- 14. usage-db importer ----------------------------------------------------

def test-usage-db []: nothing -> list<record> {
    with-sandbox {|sb|
        let jsonl = $sb.dir | path join usage.jsonl
        let db = $sb.dir | path join usage.sqlite
        let sample = {|ts, session, cost| {ts: $ts, session_id: $session, model: m, five_hour_used: 10, seven_day_used: 20, context_used_percentage: 30, cost_usd: $cost, cwd: "/x"} | to json --raw }
        [(do $sample 1000 a 0.5) (do $sample 1060 a 1.0) (do $sample 1060 b null) "" (do $sample 1000 a 0.5)] | str join "\n" | save $jsonl
        let count = {|| open $db | query db "select count(*) n from samples" | get 0.n }
        let import = {|| with-env $sb.env { ^nu $IMPORT $jsonl $db | complete } }

        [
            (check "import loads the samples, deduplicated on ts + session_id" {
                assert-ok (do $import)
                assert equal (do $count) 3
                let b = open $db | query db "select cost_usd, model from samples where session_id = 'b'"
                assert equal $b [{cost_usd: null, model: m}]
            })
            (check "message_costs takes the latest price row whose since is not after the message, 1h cache writes at their own rate" {
                open $db | query db "insert into prices values ('claude-fable-5-1', '2026-10-15', 1, 2, 3, 4, 5)" | ignore
                open $db | query db "insert into messages (id, ts, model, input_tokens, output_tokens, cache_creation_input_tokens, cache_read_input_tokens, cache_creation_1h_input_tokens) values ('old', 1791990000, 'claude-fable-5-1', 1000000, 0, 0, 0, 0), ('new', 1792058400, 'claude-fable-5-1', 1000000, 0, 2000000, 0, 1000000)" | ignore
                let c = open $db | query db "select id, since, round(cost_usd, 6) cost_usd from message_costs where id in ('old', 'new') order by id"
                assert equal $c [{id: new, since: "2026-10-15", cost_usd: 8.0} {id: old, since: "2026-01-01", cost_usd: 10.0}]
                open $db | query db "delete from messages where id in ('old', 'new')" | ignore
                assert-ok (do $import) # refresh-prices drops the extra row again
                assert equal (open $db | query db "select count(*) n from prices where family = 'claude-fable-5-1'" | get 0.n) 1
            })
            (check "import again adds nothing" {
                assert-ok (do $import)
                assert equal (do $count) 3
            })
            (check "import picks up appended lines" {
                $"\n(do $sample 1120 b 2.0)\n" | save --append $jsonl
                assert-ok (do $import)
                assert equal (do $count) 4
            })
            (check "import starts over on a rewritten shorter file" {
                [(do $sample 1000 a 0.5) (do $sample 5000 c 0)] | str join "\n" | save -f $jsonl
                assert-ok (do $import)
                assert equal (do $count) 5
            })
            (check "import keeps one meta row and does not re-insert null-session samples" {
                $"\n(do $sample 6000 null 1.0)\n" | save --append $jsonl
                assert-ok (do $import)
                assert-ok (do $import)
                assert equal (do $count) 6
                assert equal (open $db | query db "select count(*) n from meta where key = 'lines'" | get 0.n) 1
                assert equal (open $db | query db "select value from meta where key = 'lines'" | get 0.value) 3
            })
            (check "budget_deltas attributes each rise in five_hour_used to the sample's session, dropping resets" {
                let budget = $sb.dir | path join budget.sqlite
                let s = {|ts, session, used| {ts: $ts, session_id: $session, model: m, five_hour_used: $used} | to json --raw }
                # a: 10 -> 15; b (other session) 15 -> 25; a: 25 -> 40; reset to 5 (left out); b: 5 -> 7
                [(do $s 100 a 10) (do $s 200 a 15) (do $s 300 b 25) (do $s 400 a 40) (do $s 500 a 5) (do $s 600 b 7)] | str join "\n" | save ($sb.dir | path join budget.jsonl)
                assert-ok (with-env $sb.env { ^nu $IMPORT ($sb.dir | path join budget.jsonl) $budget --projects ($sb.dir | path join none) | complete })
                let deltas = open $budget | query db "select ts, session_id, delta from budget_deltas order by ts"
                assert equal $deltas [{ts: 200, session_id: a, delta: 5.0} {ts: 300, session_id: b, delta: 10.0} {ts: 400, session_id: a, delta: 15.0} {ts: 600, session_id: b, delta: 2.0}]
                # sourced rather than run so the result is a table, not an 80-column rendering
                let usage = {|by| with-env $sb.env { ^nu -c $"source '($REPO | path join bin claude-usage)'; main db budget --db '($budget)' --by ($by) | to json" | complete } }
                let r = do $usage session
                assert-ok $r
                assert equal ($r.stdout | from json | select session_id samples five_hour_points) [{session_id: a, samples: 2, five_hour_points: 20.0} {session_id: b, samples: 2, five_hour_points: 12.0}]
                assert equal (do $usage model | get stdout | from json) [{model: m, sessions: 2, samples: 4, five_hour_points: 32.0}]
                assert equal (do $usage hour | get stdout | from json) [{hour: "1970-01-01 00:00", sessions: 2, five_hour_points: 32.0}]
                assert-fails (do $usage day)
            })
            (check "db budgets splits the 7d window's used points by token weight and judges them against share_7d, ignoring a share_5h" {
                let bdb = $sb.dir | path join shares.sqlite
                let bdir = $sb.dir | path join shares
                mkdir $bdir
                let now = date now | into int | $in / 1_000_000_000 | into int
                [{ts: $now, five_hour_used: 40.0, five_hour_resets_at: ($now + 3600), seven_day_used: 10.0, seven_day_resets_at: ($now + 86400)}] | into sqlite $bdb -t samples
                [{session_id: m, name: manager} {session_id: b, name: mechanic}] | into sqlite $bdb -t agent_runs
                [{ts: ($now - 60), session_id: m, agent_id: null, input_tokens: 100, output_tokens: 100, cache_creation_input_tokens: 0} {ts: ($now - 60), session_id: b, agent_id: null, input_tokens: 300, output_tokens: 300, cache_creation_input_tokens: 0}] | into sqlite $bdb -t messages
                {share_5h: 20 share_7d: 5} | to json | save ($bdir | path join mechanic.json)
                {share_5h: 50 share_7d: 12.5} | to json | save ($bdir | path join manager.json)
                let r = with-env $sb.env { ^nu -c $"source '($REPO | path join bin claude-usage)'; main db budgets --dir '($bdir)' --db '($bdb)' | to json" | complete }
                assert-ok $r
                let rows = $r.stdout | from json
                # 10 points of the 7d window split 1:3
                assert equal ($rows | select role used_7d pct state) [{role: manager, used_7d: 2.5, pct: 20, state: ok} {role: mechanic, used_7d: 7.5, pct: 150, state: over}]
                let a = with-env $sb.env { ^nu -c $"source '($REPO | path join bin claude-usage)'; main db budgets alert --dir '($bdir)' --db '($bdb)'" | complete }
                assert equal ($a.stdout | str trim) "budgets: mechanic over 150%"
            })
            (check "import migrates a database whose meta has no primary key" {
                let old = $sb.dir | path join old.sqlite
                [{key: lines, value: 1} {key: lines, value: 2}] | into sqlite $old -t meta
                open $old | query db "create table samples (ts integer not null, session_id text, model text, five_hour_used real, five_hour_resets_at integer, seven_day_used real, seven_day_resets_at integer, context_used_percentage real, context_window_size integer, total_input_tokens integer, total_output_tokens integer, cost_usd real, duration_ms integer, lines_added integer, lines_removed integer, version text, cwd text, unique (ts, session_id))" | ignore
                open $old | query db "insert into samples (ts, session_id) values (1, null), (1, null), (2, 'x')" | ignore
                assert-ok (with-env $sb.env { ^nu $IMPORT $jsonl $old | complete })
                assert equal (open $old | query db "select value from meta where key = 'lines'" | get value) [3]
                assert equal (open $old | query db "select count(*) n from samples" | get 0.n) 3
            })
        ]
    }
}

# --- 15. transcript importer ---------------------------------------------------

# A transcript record the way Claude Code writes assistant messages (one record
# per content block, repeating the usage); `agent` sets the subagent fields
def transcript-record [id: string, uuid: string, ts: string, model: string, usage: record, --agent: string]: nothing -> string {
    {
        type: assistant, uuid: $uuid, timestamp: $ts, sessionId: s1, cwd: "/x", version: "2.1.300"
        message: {id: $id, model: $model, role: assistant, usage: $usage}
    }
    | merge (if $agent == null { {} } else { {agentId: $agent, attributionAgent: general-purpose, isSidechain: true} })
    | to json --raw
}

def test-transcripts []: nothing -> list<record> {
    with-sandbox {|sb|
        let projects = $sb.dir | path join projects
        let db = $sb.dir | path join usage.sqlite
        let main_file = $projects | path join p s1.jsonl
        let agent_file = $projects | path join p s1 subagents agent-a1.jsonl
        let a2 = $projects | path join p s1 subagents agent-a2.jsonl
        mkdir ($agent_file | path dirname)
        let usage = {input_tokens: 100, output_tokens: 10, cache_creation_input_tokens: 1000, cache_read_input_tokens: 10000}
        [
            (transcript-record m1 u1 "2026-10-15T10:00:00.000Z" claude-fable-5-1 $usage)
            (transcript-record m1 u2 "2026-10-15T10:00:00.500Z" claude-fable-5-1 $usage)
            ({type: user, uuid: u3, timestamp: "2026-10-15T10:00:01.000Z", sessionId: s1, message: {role: user, content: "hi"}} | to json --raw)
            "not json {"
            (transcript-record m2 u4 "2026-10-15T11:00:00.000Z" claude-sonnet-5-5 {input_tokens: 1000000, output_tokens: 0, cache_creation_input_tokens: 0, cache_read_input_tokens: 0})
        ] | str join "\n" | $"($in)\n" | save $main_file
        $"(transcript-record m3 u5 "2026-10-15T10:30:00.000Z" claude-fable-5-1 $usage --agent a1)\n" | save $agent_file
        let count = {|| open $db | query db "select count(*) n from messages" | get 0.n }
        let import = {|| with-env $sb.env { ^nu $IMPORT ($sb.dir | path join none.jsonl) $db --projects $projects | complete } }
        let cost = {|...args| with-env $sb.env { ^nu ($REPO | path join bin claude-usage) db cost --db $db --source transcripts ...$args | complete } }

        [
            (check "import loads one row per API message, keyed on message id, with all four token counts" {
                assert-ok (do $import)
                assert equal (do $count) 3
                let m1 = open $db | query db "select uuid, ts, session_id, agent_id, agent_type, model, input_tokens, output_tokens, cache_creation_input_tokens, cache_read_input_tokens from messages where id = 'm1'"
                assert equal $m1 [{uuid: u1, ts: 1792058400, session_id: s1, agent_id: null, agent_type: null, model: claude-fable-5-1, input_tokens: 100, output_tokens: 10, cache_creation_input_tokens: 1000, cache_read_input_tokens: 10000}]
                let m3 = open $db | query db "select agent_id, agent_type from messages where id = 'm3'"
                assert equal $m3 [{agent_id: a1, agent_type: general-purpose}]
            })
            (check "message_costs prices by the longest model family prefix" {
                let c = open $db | query db "select id, family, round(cost_usd, 6) cost_usd from message_costs order by id"
                # fable 5.1: 100 * 10 + 10 * 50 + 1000 * 12.5 + 10000 * 0.25 = 16500 / 1e6
                assert equal $c [{id: m1, family: claude-fable-5-1, cost_usd: 0.0165} {id: m2, family: claude-sonnet-5-5, cost_usd: 2.0} {id: m3, family: claude-fable-5-1, cost_usd: 0.0165}]
            })
            (check "import again adds nothing" {
                let r = do $import
                assert-ok $r
                assert equal (do $count) 3
                assert ($r.stdout =~ "0 new messages, 3 in total") $r.stdout
            })
            (check "import picks up appended records and restarts on a rewritten file" {
                $"\n(transcript-record m4 u6 "2026-10-15T12:00:00.000Z" claude-fable-5-1 $usage)\n" | save --append $main_file
                assert-ok (do $import)
                assert equal (do $count) 4
                $"(transcript-record m5 u7 "2026-10-15T13:00:00.000Z" claude-fable-5-1 $usage)\n" | save -f $main_file
                assert-ok (do $import)
                assert equal (do $count) 5
                # rewritten to the same size: the first line changed, so it is read again from the start
                $"(transcript-record m9 u9 "2026-10-15T13:00:00.000Z" claude-fable-5-1 $usage)\n" | save -f $main_file
                assert-ok (do $import)
                assert equal (do $count) 6
            })
            (check "import transcript <file> imports one file" {
                $"(transcript-record m6 u8 "2026-10-15T13:00:00.000Z" claude-fable-5-1 $usage --agent a2)\n" | save $a2
                let r = with-env $sb.env { ^nu $IMPORT transcript $a2 $db | complete }
                assert-ok $r
                assert ($r.stdout =~ "1 new messages") $r.stdout
                assert equal (do $count) 7
            })
            (check "the Stop hook imports the transcript named on stdin in the background" {
                let hook = {|input, extra = {}| with-env ($sb.env | merge {CLAUDE_USAGE_DB_DIR: $sb.dir, CLAUDE_USAGE_IMPORT: $IMPORT} | merge $extra) { $input | ^sh ($REPO | path join container usage-hook.sh) | complete } }
                let settle = {|n| for _ in 1..20 { if (do $count) == $n { break }; sleep 250ms }; do $count }
                $"\n(transcript-record m7 u9 "2026-10-15T14:00:00.000Z" claude-fable-5-1 $usage --agent a2)\n" | save --append $a2
                assert-ok (do $hook ({agent_transcript_path: $a2, transcript_path: $main_file} | to json))
                assert equal (do $settle 8) 8
                # a record appended without its newline yet is left for the next import
                $"\n(transcript-record m8 u10 "2026-10-15T15:00:00.000Z" claude-fable-5-1 $usage --agent a2)" | save --append $a2
                assert-ok (do $hook ({agent_transcript_path: $a2} | to json))
                sleep 500ms
                assert equal (do $count) 8
                "\n" | save --append $a2
                assert-ok (do $hook ({agent_transcript_path: $a2} | to json))
                assert equal (do $settle 9) 9
                assert ((open --raw ($sb.dir | path join log)) =~ "new messages") "hook output not in the service log"
                # no input, a missing file or no database yet: nothing to do
                assert-ok (do $hook "")
                assert-ok (do $hook ({transcript_path: ($sb.dir | path join nope.jsonl)} | to json))
                mkdir ($sb.dir | path join nodb)
                assert-ok (do $hook ({transcript_path: $main_file} | to json) {CLAUDE_USAGE_DB_DIR: ($sb.dir | path join nodb)})
                sleep 300ms
                assert equal (ls ($sb.dir | path join nodb) | length) 0
            })
            (check "claude-usage db cost --source transcripts groups by day, session, model and agent" {
                let r = do $cost "--by" agent
                assert-ok $r
                assert ($r.stdout =~ 'main\s+│\s+1\s+│\s+5') $r.stdout
                assert ($r.stdout =~ 'general-purpose\s+│\s+2\s+│\s+4') $r.stdout
                for by in [day session model] { assert-ok (do $cost "--by" $by) }
                assert-fails (do $cost "--by" agent "--source" samples)
            })
        ]
    }
}

# --- 16. proxy config ---------------------------------------------------------

def test-proxy []: nothing -> list<record> {
    let bindir = runit-bindir
    if $bindir == "" { return [(skipped "proxy config" "runit not on PATH and no nix to fetch it")] }
    with-sandbox {|sb|
        let services = $sb.home | path join claude .services
        for s in [[name port]; [one 9001] [two 9002] [noport ""] [Upper 9003] [badport 99999] [proxy 8080]] {
            mkdir ($services | path join $s.name)
            "#!/bin/sh\nexec sleep 300\n" | save ($services | path join $s.name run)
            chmod +x ($services | path join $s.name run)
            if $s.port != "" { $"PORT=($s.port)\n" | save ($services | path join $s.name env) }
        }
        let caddyfile = $services | path join proxy Caddyfile
        let renv = runit-env $sb $bindir
        let supervisor = supervisor-up $renv
        let cs = {|...args| with-env $renv { ^sh $SERVICES ...$args | complete } }
        let routes = {|| open --raw $caddyfile | parse -r 'handle_path /(?<name>[^/]+)/\* \{\s*reverse_proxy 127.0.0.1:(?<port>\d+)' }

        let hash = '$2a$14$0ZCHTjueUZA2fhKn4itMdumpUv5wrCLSY87riyJ9/SNngAMWtZsTS'

        let results = try { [
            (check "without a users file the proxy only answers 403" {
                for s in [one two noport] { assert-ok (do $cs start $s) }
                sleep 300ms
                let conf = open --raw $caddyfile
                assert ($conf =~ 'respond ".*claude-services proxy-password.*" 403') $conf
                assert equal (do $routes) []
                assert ("basic_auth" not-in $conf) "basic_auth without users"
                assert ("reverse_proxy" not-in $conf) "a route without users"
                mkdir ($services | path join neomoon-gateway)
                "SOCKET=http.sock\n" | save ($services | path join neomoon-gateway env)
                assert-ok (do $cs proxy-config)
                let open = open --raw $caddyfile | parse -r '(?s)handle (?<path>\S+) \{[^}]*reverse_proxy (?<to>\S+)'
                rm -r ($services | path join neomoon-gateway)
                assert equal $open [{path: "/neomoon-gateway/client/pair/*", to: $"unix/($services)/neomoon-gateway/http.sock"}]
            })
            (check "a users file with no account line is the same as none" {
                "# nothing here\nclaude not-a-hash\n" | save ($services | path join proxy users)
                assert-ok (do $cs proxy-config)
                let conf = open --raw $caddyfile
                assert ($conf =~ 'respond ".*claude-services proxy-password.*" 403') $conf
                assert ("basic_auth" not-in $conf) "basic_auth without accounts"
            })
            (check "start writes a route per running service with a PORT, not the proxy, behind basic_auth" {
                $"claude ($hash)\n" | save -f ($services | path join proxy users)
                assert-ok (do $cs start one)
                let conf = open --raw $caddyfile
                assert equal (do $routes) [{name: one, port: "9001"} {name: two, port: "9002"}]
                assert ("http://:8080, https://:8443 {" in $conf) "proxy port missing"
                assert ("admin 127.0.0.1:2919" in $conf) "admin address not taken from CLAUDE_PROXY_ADMIN"
                assert ($"basic_auth @nosession {\n\t\t\tclaude ($hash)\n\t\t}" in $conf) $conf
                assert ($conf =~ 'header @nosession \+Set-Cookie "claude_session=[0-9a-f]{64};') $conf
                assert ('<a href="/one/">one</a>' in $conf) "index link missing"
                assert ("403" not-in $conf) "403 stub with users"
                assert ("grace_period 5s" in $conf) "grace_period missing"
                assert ($conf =~ 'handle \{\s*respond 404\s*\}\s*\}') "no 404 fallback"
            })
            (if (which caddy nix | is-empty) { skipped "caddy validate accepts the Caddyfile" "neither caddy nor nix on PATH" } else {
                check "caddy validate accepts the Caddyfile" {
                    let args = [validate --config $caddyfile --adapter caddyfile]
                    let r = if (which caddy | is-not-empty) { ^caddy ...$args | complete } else { ^nix shell nixpkgs#caddy -c caddy ...$args | complete }
                    assert equal $r.exit_code 0 $r.stderr
                }
            })
            (check "a name that is not lowercase or a PORT that is not a port gets no route, with a warning" {
                for s in [Upper badport] { assert-ok (do $cs start $s) }
                let r = do $cs proxy-config
                assert-ok $r
                assert equal (do $routes) [{name: one, port: "9001"} {name: two, port: "9002"}]
                assert ("skipping Upper" in $r.stderr) $r.stderr
                assert ("skipping badport" in $r.stderr) $r.stderr
            })
            (check "list tells a service whose name is a prefix of another's apart" {
                mkdir ($services | path join one-two)
                cp ($services | path join one run) ($services | path join one-two run)
                assert-ok (do $cs start one-two)
                assert-ok (do $cs stop one)
                let listed = (do $cs list).stdout | lines | parse "{name}\t{port}\t{state}"
                assert equal ($listed | where name == one | get 0.state) stopped
                assert ($listed | where name == one-two | get 0.state | str starts-with running) "one-two not running"
                assert-ok (do $cs stop one-two)
                assert-ok (do $cs start one)
            })
            (check "stop drops the service's route" {
                assert-ok (do $cs stop one)
                assert equal (do $routes) [{name: two, port: "9002"}]
            })
        ] } finally {
            for s in [one two noport Upper badport] { do $cs stop $s | ignore }
            supervisor-down $supervisor
        }
        $results
    }
}

# --- 18. neom emacs: a frame through the host's client, else in the editor's container ---

def test-emacs-frame []: nothing -> list<record> {
    with-sandbox {|sb|
        let services = $sb.home | path join claude .services
        let socket = $services | path join claude-neomacs socket
        [
            (check "neom emacs opens the frame in the editor's container while the host sees no socket" {
                assert-ok (launch $sb start)
                assert-ok (launch $sb emacs)
                assert-not-called $sb "neomacsclient"
                let opened = calls $sb | where {|c| 'exec "$c" "$@"' in $c and $"-s ($socket) -n -c" in $c }
                assert (($opened | length) == 1 and ($opened.0 | str ends-with "-e t")) ($opened | str join "\n")
            })
            (check "neom emacs <file> <line> asks the host's client first, with +line and the absolute path" {
                mkdir ($socket | path dirname)
                touch $socket
                assert-ok (launch $sb emacs notes.md 7)
                assert-called $sb $"neomacsclient -s ($socket) -n -c +7 (pwd)/notes.md"
            })
            (check "neom emacs with GNU Emacs chosen fails with the reason when its container is not running" {
                mkdir ($services | path join editor)
                "gnu" | save -f ($services | path join editor use)
                rm ($sb.env.FAKE_STATE | path join c-claude-emacs)
                let r = launch $sb emacs
                assert-fails $r
                assert ("could not start it" in $r.stderr) $r.stderr
                assert-not-called $sb "emacsclient"
            })
        ]
    }
}
