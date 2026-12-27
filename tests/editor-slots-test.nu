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
}
