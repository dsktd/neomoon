#!/usr/bin/env nu
# `neom editor roles` (nu tests/editor-roles-test.nu): the file that names the roles a slot follows.

use std/assert

const RUN = path self | path expand | path dirname | path dirname | path join run.nu

def neom [home: string, ...args: string]: nothing -> record {
    with-env {HOME: $home, NEOMOON_CONTAINERENV: ($home | path join not-a-container), NEOMOON_FLAKE: "1"} {
        ^nu $RUN editor roles ...$args | complete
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
}
