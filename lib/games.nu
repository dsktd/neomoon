# Whether a game runs on this host: the one signal, which the host service writes into its status.json.

use hostcfg.nu
use request.nu

const ROOT = path self | path expand | path dirname | path dirname
# One look costs half a second of CPU (bin/neom-games.mjs), so it is taken at every second supervise tick
const LOOK_S = 55
# A status file older than this says nothing about now
const STALE_S = 300

# {running, name, ts}; null on a host that declares no `games`; `running` is null, with an `error`, when
# the look failed. `last` is the answer before, returned again until the next look is due
export def look [last: any]: nothing -> any {
    let c = hostcfg value games null
    if $c == null { return null }
    let now = request now
    if $last != null and $now - $last.ts < $LOOK_S { return $last }
    let lists = {allow: ($c.allow? | default []), deny: ($c.deny? | default [])} | to json --raw
    let r = try { ^$c.node ($ROOT | path join bin neom-games.mjs) $c.arrpc $lists | complete } catch {|e| {exit_code: 127, stdout: "", stderr: $e.msg} }
    if $r.exit_code != 0 {
        return {running: null, name: null, ts: $now, error: ($r.stderr | lines | where $it =~ '\S' | last 1 | str join "" | str substring 0..200)}
    }
    $r.stdout | from json | insert ts $now
}

# Whether the host service's status file says that a game runs
export def running []: nothing -> bool {
    let s = try { open ($env.HOME | path join claude .services host status.json) } catch { return false }
    $s.game?.running? == true and (request age $s.ts) < $STALE_S
}
