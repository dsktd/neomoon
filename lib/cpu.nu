# The role containers' CPU limit, enforced by the cgroup and changed on live containers.
#
# `neom cpu <full|half|low|N|CPUSET>` stores the mode in ~/.config/claude/cpu and runs
# `podman update` on the running role containers; a container created later starts with the same
# flags (`flags`). The host service lowers the mode to `low` while a game runs (`effective`) and
# puts it back afterwards. No file means full: the boot default (`cpuset` of the host config).
#   full    no quota, the boot cpuset (all CPUs when the role has none), default weight
#   half    half the host's CPUs (rounded up)
#   low     2 CPUs and a low weight, so that anything else on the host wins a contended CPU
#   N       N CPUs of quota (capped at the host's)
#   CPUSET  pinned to those CPUs, like 0-7 or 0,2,4-5; no quota
# The editor's container is not limited: a slow editor is what the limit is meant to prevent.

use hostcfg.nu
use roles.nu

const SHARES_DEFAULT = 1024
const SHARES_LOW = 256
const LOW_CPUS = 2

export def state-file []: nothing -> path { $env.HOME | path join .config claude cpu }

# The CPUs the host has online, as a cpuset string (0-15), and their number
export def online-cpus []: nothing -> string { open --raw /sys/devices/system/cpu/online | str trim }
export def ncpu []: nothing -> int { ^nproc | into int }

# The chosen mode; "full" when none is set
export def chosen []: nothing -> string {
    if (state-file | path exists) { open --raw (state-file) | str trim | default full | if $in == "" { "full" } else { $in } } else { "full" }
}

# Whether `mode` is one this module knows
export def valid [mode: string]: nothing -> bool {
    $mode in [full half low] or ($mode =~ '^[0-9]+$' and ($mode | into int) > 0) or ($mode =~ '^[0-9]+([-,][0-9]+)*$' and ($mode =~ '[-,]'))
}

# The mode in force: `low` while a game runs, else the chosen one
export def effective [mode: string, game: bool]: nothing -> string { if $game { "low" } else { $mode } }

# What a mode asks of the cgroup: {cpus (0: no quota), shares, cpuset ("": the boot cpuset)}
export def parse [mode: string, ncpu: int]: nothing -> record {
    match $mode {
        full => {cpus: 0, shares: $SHARES_DEFAULT, cpuset: ""}
        half => {cpus: ([1 (($ncpu + 1) // 2)] | math max), shares: $SHARES_DEFAULT, cpuset: ""}
        low => {cpus: ([$LOW_CPUS $ncpu] | math min), shares: $SHARES_LOW, cpuset: ""}
        _ => (if $mode =~ '^[0-9]+$' {
            {cpus: ([($mode | into int) $ncpu] | math min), shares: $SHARES_DEFAULT, cpuset: ""}
        } else {
            {cpus: 0, shares: $SHARES_DEFAULT, cpuset: $mode}
        })
    }
}

# The podman flags of a mode, for `podman create` (only what differs from a container's default)
# or, with --update, for `podman update` (all three, so that the previous mode is undone).
# `boot` is the cpuset the container has when no mode pins it ("" for none).
export def flags [mode: string, boot: string, --update, --ncpu: int = 0, --online: string = ""]: nothing -> list<string> {
    let p = parse $mode (if $ncpu > 0 { $ncpu } else { ncpu })
    let set = if $p.cpuset != "" { $p.cpuset } else { $boot }
    [
        ...(if $p.cpus > 0 { [$"--cpus=($p.cpus)"] } else if $update { ["--cpu-quota=-1"] } else { [] })
        ...(if $p.shares != $SHARES_DEFAULT or $update { [$"--cpu-shares=($p.shares)"] } else { [] })
        ...(if $set != "" { [$"--cpuset-cpus=($set)"] } else if $update { [$"--cpuset-cpus=(if $online == "" { online-cpus } else { $online })"] } else { [] })
    ]
}

# Choose a mode: written, and the flags of every running role container updated. Returns what was done.
export def choose [mode: string, game: bool, containers: list<record>]: nothing -> list<string> {
    mkdir (state-file | path dirname)
    $mode | save --force (state-file)
    apply (effective $mode $game) $containers
}

# `podman update` on every container of `containers` ({name, boot}) that runs; the lines say what was done
export def apply [mode: string, containers: list<record>]: nothing -> list<string> {
    let up = ^podman ps --format '{{.Names}}' | lines
    $containers | where {|c| $c.name in $up } | each {|c|
        let f = flags $mode $c.boot --update
        let r = ^podman update ...$f $c.name | complete
        if $r.exit_code == 0 { $"($c.name): ($f | str join ' ')" } else { $"($c.name): podman update failed: ($r.stderr | str trim | lines | last 1 | str join '')" }
    }
}

# The limit each running container has now, from podman: [{name, cpus, cpuset, shares}]
export def limits [names: list<string>]: nothing -> list<record> {
    let fmt = '{{.Name}}\t{{.HostConfig.NanoCpus}}\t{{.HostConfig.CpuQuota}}\t{{.HostConfig.CpuPeriod}}\t{{.HostConfig.CpusetCpus}}\t{{.HostConfig.CpuShares}}'
    let up = ^podman ps --format '{{.Names}}' | lines
    let want = $names | where {|n| $n in $up }
    if ($want | is-empty) { return [] }
    ^podman inspect --format $fmt ...$want | lines | each {|l| $l | split row "\t" } | where {|w| ($w | length) == 6 } | each {|w|
        let nano = try { $w.1 | into int } catch { 0 }
        let quota = try { $w.2 | into int } catch { 0 }
        let period = try { $w.3 | into int } catch { 0 }
        let cpus = if $nano > 0 { $nano / 1e9 } else if $quota > 0 and $period > 0 { $quota / $period } else { 0 }
        {name: $w.0, cpus: $cpus, cpuset: $w.4, shares: (try { $w.5 | into int } catch { 0 })}
    }
}

# One line of a container's limit
export def limit-line [r: record]: nothing -> string {
    let q = if $r.cpus > 0 { $"($r.cpus | into string) CPUs" } else { "no quota" }
    $"($r.name): ($q), cpuset ($r.cpuset | if $in == '' { 'all' } else { $in }), weight ($r.shares)"
}

# The one line for the status: "half (4 CPUs)", "low (a game runs; chosen: full)"
export def summary [mode: string, game: bool, ncpu: int]: nothing -> string {
    let eff = effective $mode $game
    let p = parse $eff $ncpu
    let what = if $p.cpus > 0 { $"($p.cpus) of ($ncpu) CPUs" } else if $p.cpuset != "" { $"pinned to ($p.cpuset)" } else { "no limit" }
    if $game and $mode != low { $"low, ($what): a game runs, chosen ($mode)" } else { $"($eff), ($what)" }
}

# Whether a game runs, from the status service's file (ts of the probe at most 5 minutes old)
export def game-running []: nothing -> bool {
    let f = $env.HOME | path join claude .services status status.json
    let g = try { open $f | get host.games } catch { return false }
    $g.running? == true and (($g.age_s? | default 0) < 300)
}

# The cpuset a container boots with: `~/.config/claude/cpuset` (empty file: none), else `cpuset` of the host config
export def boot []: nothing -> string {
    let f = $env.HOME | path join .config claude cpuset
    if ($f | path exists) { open --raw $f | str trim } else { hostcfg value cpuset "" }
}

# The role containers this host runs, [{name, boot}]; the editor's is not among them
export def containers []: nothing -> list<record> {
    let b = boot
    roles seated | where {|r| roles enabled $r.role } | each {|r| {name: $r.name, boot: (if ($r.manifest?.access?.cpuset? | default false) { $b } else { "" })} }
}

# For status.json of the host service: {mode, effective, game, ncpu, summary}
export def status []: nothing -> record {
    let mode = chosen
    let game = game-running
    let n = ncpu
    {mode: $mode, effective: (effective $mode $game), game: $game, ncpu: $n, summary: (summary $mode $game $n)}
}
