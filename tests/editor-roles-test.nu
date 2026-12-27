#!/usr/bin/env nu
# `neom editor roles` (nu tests/editor-roles-test.nu): the file that names the roles a slot follows,
# and the slots the host config adds.

use std/assert

const RUN = path self | path expand | path dirname | path dirname | path join run.nu

def neom [home: string, ...args: string]: nothing -> record {
    with-env {HOME: $home, NEOMOON_CONTAINERENV: ($home | path join not-a-container), NEOMOON_FLAKE: "1"} {
        ^nu $RUN editor roles ...$args | complete
    }
}

def plan [home: string, role: string]: nothing -> record {
    with-env {HOME: $home, NEOMOON_CONTAINERENV: ($home | path join not-a-container), NEOMOON_FLAKE: "1"} {
        ^nu $RUN container plan $role | complete
    }
}

def file [home: string, dir: string]: nothing -> string { $home | path join claude .services $dir roles }

def main [] {
    let home = mktemp -d --suffix -editor-roles
    mkdir ($home | path join claude .services claude-neomacs) ($home | path join claude .services claude-neomacs-b)
    assert ((neom $home).stdout | str contains "slot stable: roles manager")
    assert ((neom $home).stdout | str contains "slot dev: roles manager")
    print "ok   without the file a slot follows the manager"
    assert equal (neom $home stable manager,mechanic).exit_code 0
    assert equal (open --raw (file $home claude-neomacs)) "manager,mechanic\n"
    assert (not ((file $home claude-neomacs-b) | path exists))
    assert equal (neom $home dev none).exit_code 0
    assert equal (open --raw (file $home claude-neomacs-b)) "\n"
    assert ((neom $home dev).stdout | str contains "slot dev: roles none")
    assert ((neom $home stable).stdout | str contains "slot stable: roles manager,mechanic")
    print "ok   a slot word and roles write the file, none follows no role, a slot word shows it"
    assert ((neom $home c manager).exit_code != 0)
    assert ((neom $home stable dev c).exit_code != 0)
    print "ok   a bad slot or too many words are refused"

    let config = $home | path join config.json
    {neomoon: {slots: [{name: scratch}]}} | to json | save $config
    with-env {NEOMOON_CONFIG: $config} {
        assert ((neom $home).stdout | str contains "slot scratch: roles manager")
        assert equal (neom $home scratch mechanic).exit_code 0
        assert equal (open --raw (file $home claude-neomacs-scratch)) "mechanic\n"
        let plan = plan $home editor-scratch
        assert equal $plan.exit_code 0 $plan.stderr
        for want in ["name claude-emacs-scratch" "role editor-scratch" "NEOMOON_SLOT=scratch" "claude-neomacs-scratch/socket"] {
            assert ($plan.stdout | str contains $want) $"the plan lacks ($want): ($plan.stdout)"
        }
    }
    print "ok   a slot the host config adds has its own roles file and container plan"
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
    for bad in ["../x" "b" "dev" "Up" "gnu" "good"] {
        {neomoon: {slots: [{name: $bad}]}} | to json | save -f $config
        let out = with-env {NEOMOON_CONFIG: $config} { neom $home }
        assert ($out.exit_code != 0) $"($bad) was accepted"
        assert ($out.stderr | str contains "neomoon.slots") $out.stderr
    }
    print "ok   an invalid or taken slot name in the host config is refused"
}
