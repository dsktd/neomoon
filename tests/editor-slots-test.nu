#!/usr/bin/env nu
# The editor's slots are the declared screen.json (nu tests/editor-slots-test.nu): a slot it adds has
# its own container, which gets the file the switch wrote.

use std/assert

const ROOT = path self | path expand | path dirname | path dirname
const RUN = path self | path expand | path dirname | path dirname | path join run.nu

def plan [home: string, role: string]: nothing -> record {
    with-env {HOME: $home, XDG_CONFIG_HOME: ($home | path join .config), NEOMOON_CONTAINERENV: ($home | path join not-a-container), NEOMOON_FLAKE: "1"} {
        ^nu $RUN container plan $role | complete
    }
}

def main [] {
    hide-env --ignore-errors NEOMOON_SCREEN_JSON
    let home = mktemp -d --suffix -editor-slots
    # a machine before the first login (#108)
    for role in [editor mechanic] {
        let plan = (plan $home $role).stdout | lines
        for hidden in ($plan | parse -r '^--volume=/dev/null:(?<dst>.*)/\.credentials\.json:ro$' | get dst) {
            let src = $plan | parse -r '^--volume=(?<src>[^:]*):(?<dst>[^:]*):ro$' | where dst == $hidden | get 0.src
            assert ($"touch ($src)/.credentials.json" in $plan) $"($role): nothing makes ($src)/.credentials.json"
        }
    }
    assert ((plan $home editor).stdout | str contains "/.credentials.json:ro")
    print "ok   every credentials file that is hidden is made before the start"

    let config = $home | path join .config neomoon screen.json
    mkdir ($config | path dirname)
    let shipped = open ($ROOT | path join container screen.json)
    let scratch = {name: scratch, id: scratch, service: claude-neomacs-scratch, bus: scratch, container: claude-emacs-scratch, code: live, roles: [mechanic]}
    $shipped | update slots {|s| $s.slots | append $scratch } | to json | save $config
    let plan = plan $home editor-scratch
    assert equal $plan.exit_code 0 $plan.stderr
    for want in ["name claude-emacs-scratch" "role editor-scratch" "NEOMOON_SLOT=scratch" "claude-neomacs-scratch/socket" $"($config):/run/neomoon-screen.json:ro"] {
        assert ($plan.stdout | str contains $want) $"the plan lacks ($want): ($plan.stdout)"
    }
    print "ok   a declared slot has its own container, which mounts screen.json"

    # 2.0 runs dev: nothing keeps up, rolls or starts its container
    let bin = $home | path join bin
    mkdir $bin
    "#!/bin/sh\necho \"podman $*\" >>\"$PODMAN_LOG\"\n[ \"$1\" != inspect ] || echo 'exited 0 '\n" | save ($bin | path join podman)
    "#!/bin/sh\nexit 3\n" | save ($bin | path join systemctl)
    chmod +x ($bin | path join podman) ($bin | path join systemctl)
    let log = $home | path join podman.log
    let env_ = {
        HOME: $home, XDG_CONFIG_HOME: ($home | path join .config), XDG_RUNTIME_DIR: $home, NEOMOON_CONTAINERENV: ($home | path join not-a-container)
        PATH: ($env.PATH | prepend $bin), PODMAN_LOG: $log
    }
    let neom = {|...args| with-env $env_ { ^nu $RUN ...$args | complete } }
    let kept = {|| [
        (do $neom internal roles | get stdout | lines | parse "{role} {name}" | get name)
        (with-env $env_ { ^nu ($ROOT | path join bin claude-supervise) show | complete } | get stdout)
    ] }
    let own = $home | path join claude .services claude-neomacs-b
    mkdir $own
    "editor\n" | save ($own | path join only)
    let before = do $kept
    assert ("claude-emacs-b" in $before.0) ($before.0 | str join " ")
    assert ($before.1 | str contains "editor-b") $before.1
    "2.0\n" | save -f ($own | path join only)
    let after = do $kept
    assert ("claude-emacs-b" not-in $after.0) ($after.0 | str join " ")
    assert ("claude-emacs" in $after.0) "the first slot's container has the gateway"
    assert not ($after.1 | str contains "editor-b") $after.1
    rm -f $log
    for cmd in [[start dev] [restart dev] [internal recreate editor-dev]] {
        let r = do $neom ...$cmd
        assert ($r.exit_code != 0) ($cmd | str join " ")
        assert ($r.stderr | str contains (if $cmd.0 == internal { "2.0 runs the editor dev" } else { "no good generation" })) $r.stderr
    }
    assert not (($log | path exists) and (open --raw $log | str contains "claude-emacs-b")) "its container was touched"
    # the first slot: its container stays for the gateway, and is not judged by a daemon that is not in it
    mkdir ($home | path join claude .services claude-neomacs)
    "2.0\n" | save ($home | path join claude .services claude-neomacs only)
    assert ((plan $home editor).stdout | str contains "--health-cmd=grep -qa '[r]unsvdir'")
    rm -rf $home
    print "ok   a slot that 2.0 runs is left alone"
}
