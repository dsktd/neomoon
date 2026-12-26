#!/usr/bin/env nu
# The memory limit in a role's container plan (run.nu, memory-flags): `nu tests/memory-limit-test.nu`

use std/assert

const RUN = path self | path dirname | path dirname | path join run.nu

def limit [home: path, role: string]: nothing -> list<string> {
    let r = with-env {HOME: $home, XDG_RUNTIME_DIR: ($home | path join run), XDG_CONFIG_HOME: ($home | path join .config)} { ^nu $RUN container plan $role | complete }
    if $r.exit_code != 0 { return [$r.stderr] }
    $r.stdout | lines | where $it starts-with "--memory"
}

def main [] {
    let home = mktemp -d --suffix -memory-test
    let config = $home | path join .config claude config.json
    mkdir ($config | path dirname)
    let gb = open --raw /proc/meminfo | parse -r 'MemTotal:\s+(?<kb>\d+)' | get 0.kb | into int | $in * 0.6 / 1024 / 1024 | math floor | [2 $in] | math max
    for role in [manager mechanic] { assert equal (limit $home $role) [$"--memory=($gb)g" $"--memory-swap=($gb + 2)g"] $role }
    assert equal (limit $home editor) [] "the editor is never limited"
    '{"memory":"12g"}' | save -f $config
    assert equal (limit $home mechanic) ["--memory=12g" "--memory-swap=14g"]
    '{"memory":"none"}' | save -f $config
    assert equal (limit $home manager) []
    '{"memory":"lots"}' | save -f $config
    assert str contains (limit $home manager | str join) "must be like 12g"
    rm -r $home
    print ok
}
