# What the host service (bin/neom-host) and the scripts that answer its requests share: the clock,
# a request's age, the manager's alarm line and whether an update is running.

use roles.nu

const ROOT = path self | path dirname | path dirname

const REASON_MAX = 200

# Epoch seconds now
export def now []: nothing -> int { date now | format date "%s" | into int }

# Seconds since an epoch-seconds timestamp (negative when it lies in the future)
export def age [ts: int]: nothing -> int { (now) - $ts }

# The request of a host service's handler (bin/claude-restart-on-request, -role-on-request), read from its
# file: a JSON object with an epoch `ts`, `by` a role name and `reason` one printable line; an error names
# what is wrong. The handler checks the fields of its own.
export def checked [file: path]: nothing -> record {
    let row = try { open --raw $file | from json } catch { error make {msg: "not JSON"} }
    if ($row | describe -d | get type) != record { error make {msg: "not a JSON object"} }
    if ($row.ts? | describe) != int or $row.ts <= 0 { error make {msg: "ts is not epoch seconds"} }
    if not (role-name $row.by?) { error make {msg: "by is not a role name"} }
    let reason = $row.reason? | default ""
    if ($reason | describe) != string or ($reason | str trim | is-empty) { error make {msg: "reason is empty"} }
    if ($reason | str length) > $REASON_MAX { error make {msg: $"reason is over ($REASON_MAX) characters"} }
    if ($reason =~ '[\x00-\x1f\x7f]') { error make {msg: "reason has a control character"} }
    $row
}

# Whether a request's word can be a role's name
export def role-name [word: any]: nothing -> bool { ($word | describe) == string and $word =~ '^[a-z][a-z0-9-]{0,19}$' }

# The rows of a limiter's file, one JSON object a line, [] without it
export def granted [file: path]: nothing -> list<record> {
    if not ($file | path exists) { return [] }
    open --raw $file | lines | where ($it | str trim | is-not-empty) | each { from json }
}

# Count a granted request in the limiter's file
export def grant [file: path, row: record] {
    mkdir ($file | path dirname)
    ({ts: (now)} | merge $row | to json --raw) + "\n" | save -a $file
}

# One bus message through `neom-msg send`: null, or why it was not delivered (it exits 0 then too, and says so)
export def bus-send [to: string, name: string, msg: string]: nothing -> any {
    let r = try { ^sh ($ROOT | path join bin neom-msg) send $to $name $msg | complete } catch {|e| {exit_code: 127, stderr: $e.msg} }
    if $r.exit_code != 0 or ($r.stderr | str contains "neom-msg: ") { $r.stderr | str trim }
}

# One fixed line for `to` on the bus; a failure is one line on stderr, never an error
export def alarm-to [to: string, name: string, msg: string] {
    let why = bus-send $to $name $msg
    if $why != null { print -e $"neom-msg send ($to) ($name) failed: ($why)" }
}

# One fixed line for the manager, without its session for the mechanic
export def alarm [name: string, msg: string] { alarm-to (roles speaker) $name $msg }

# When this machine started (epoch seconds)
export def booted []: nothing -> int {
    $env.NEOMOON_BOOTED? | default (try { open --raw /proc/stat | lines | where $it starts-with "btime " | first | split row " " | get 1 } catch { "0" }) | into int
}

# Why the image or the containers are being changed right now, or null: update/state says
# `running` (for under 20 minutes, and since this boot: a reboot ends an update without a word), or
# a claude-update that builds or recreates is in flight
export def updating []: nothing -> any {
    let state = $env.HOME | path join claude .services update state
    if ($state | path exists) {
        let w = open --raw $state | str trim | split row " "
        let began = $w | get -o 1 | default "0" | into int
        if ($w | first) == running and (age $began) < 1200 and $began >= (booted) { return "an update is running" }
    }
    if (^pgrep -f 'bin/[c]laude-update (sync|recreate|retry|rollback)' | complete).exit_code == 0 { return "a claude-update process is running" }
    null
}
