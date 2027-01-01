#!/usr/bin/env nu
# Stands in for 2.0's program in the `mounts` tests: keeps one grant, in $FAKE_STATE/grants
def --wrapped main [object: string, verb: string, dir: string, ...rest: string] {
    let file = $env.FAKE_STATE | path join grants
    if $verb == show { return (print (if ($file | path exists) { open --raw $file } else { "[]" })) }
    if ($rest | any { $in has refused }) {
        print -e "Error: it holds ~/.ssh, which no role is given\n\nCaused by:\n    x"
        exit 1
    }
    if $verb == del { rm $file; return }
    let until = if "--until" in $rest { $rest | last | into int }
    [{role: mechanic, path: $rest.1, rw: ("--rw" in $rest), until: $until, has: false, due: true, why: null}] | to json --raw | save -f $file
}
