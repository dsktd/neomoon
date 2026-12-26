#!/usr/bin/env nu
# `neom --help` lists every command the person can type (and neither `internal` nor the units' entry
# points), every object prints its verbs, and every command prints its own help: `nu tests/neom-help-test.nu`.

use std/assert

const RUN = path self | path dirname | path dirname | path join run.nu

def --wrapped neom [...args: string]: nothing -> record { ^nu $RUN ...$args | complete }

def main [] {
    let names = ^nu -c $"source ($RUN); scope commands | where name =~ '^main ' | get name | to json" | from json | each { str replace "main " "" } | where $it != main
    let hidden = $names | where {|n| $n starts-with internal or $n in ["host run" "service run"] }
    let shown = $names | where {|n| $n not-in $hidden }
    # a word with commands under it is an object: it prints its verbs, the others are leaves
    let objects = $shown | where {|n| $shown | any {|m| $m starts-with $"($n) " } }
    let leaves = $shown | where {|n| $n not-in $objects }

    let top = neom --help
    assert equal $top.exit_code 0 $top.stderr
    for l in $leaves {
        assert ($top.stdout | str contains $"neom ($l)") $"neom --help lacks ($l)"
    }
    for h in $hidden {
        assert (not ($top.stdout | str contains $"neom ($h) ")) $"neom --help shows ($h)"
    }

    for o in $objects {
        let r = neom ...($o | split row ' ') --help
        assert equal $r.exit_code 0 $"neom ($o) --help: ($r.stderr)"
        let want = if $o == help { "Usage: neom <command> --help" } else { $"Usage: neom ($o) <command> --help" }
        assert ($r.stdout | str contains $want) $"neom ($o) --help: ($r.stdout)"
        assert (not ($r.stdout =~ "run.nu|Subcommands")) $"neom ($o) --help is Nushell's: ($r.stdout)"
        if $o in [container session role editor internal] {
            # the bare object word prints its list (the others run their default command, which needs the host)
            let bare = neom ...($o | split row ' ')
            assert equal $bare.exit_code 0 $"neom ($o): ($bare.stderr)"
            assert (not ($bare.stdout =~ "run.nu|Subcommands")) $"neom ($o) is Nushell's: ($bare.stdout)"
        }
    }
    # rows read cleanly: no cut sentence, no double space in a description, no internal names
    for row in ($top.stdout | lines | skip 2) {
        let what = $row | str replace -r '^  neom .*?  +(\S)' '$1'
        assert (not ($what | str contains "...")) $"cut row: ($row)"
        assert (not ($what =~ '\S  \S')) $"double space: ($row)"
        assert (($what | split chars | where $it == "(" | length) == ($what | split chars | where $it == ")" | length)) $"cut in parentheses: ($row)"
        assert (not ($row =~ '\[\.?\.?\.?\w+_\w+')) $"internal name: ($row)"
    }
    for n in ($leaves | append $hidden) {
        let r = neom ...($n | split row ' ') --help
        assert equal $r.exit_code 0 $"neom ($n) --help: ($r.stderr)"
        assert ($r.stdout =~ "Usage:") $"neom ($n) --help: ($r.stdout)"
    }

    # strict: an unknown word is an error, never a guess
    for args in [[nosuch] [mount nosuch] [container restart --nosuch] [version extra]] {
        let r = neom ...$args
        assert ($r.exit_code != 0) $"neom ($args | str join ' ') ran"
    }
    print $"ok: ($objects | length) objects, ($leaves | length) commands in `neom --help`, ($hidden | length) hidden"
}
