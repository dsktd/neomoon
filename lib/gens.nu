# What 2.0 runs on this host, {name, kind}: a role's session (kind `role`, its spec made by trial.py) or a service, an
# editor slot too (kind `service`, by service.py). Each starts from a spec that names the generation it was made by: that
# is its version, whichever generation looks after it. So one alone goes back by a start from an older one.

const ROOT = path self | path dirname | path dirname
const SANDBOX = [share neomoon core neomoon sandbox]
# seconds that a session has to run after its start, and that 2.0 has to take it up
const STEADY = 10
const PATIENCE = 60

# 2.0's folder
export def home []: nothing -> path { $env.HOME | path join .local state neomoon-v2 }

# The folders of the generations, the newest last
def known []: nothing -> list<path> {
    glob (home | path join generations "*") | where {|f| ($f | path basename) =~ '^[0-9]+$' } | sort-by {|f| number $f }
}

def number [gen: path]: nothing -> int { $gen | path basename | into int }

# What the starter found, {bad, good}. Verdicts that cannot be read count as none, as they do for the starter
def verdicts []: nothing -> record {
    let said = try { open (home | path join generations verdicts.json) } catch { {} }
    {bad: ($said.bad? | default {}), good: ($said.good? | default [])}
}

# Those that the starter has not marked bad
def good []: nothing -> list<path> {
    let bad = (verdicts).bad | columns
    known | where {|f| ($f | path basename) not-in $bad }
}

# The one the starter runs
export def newest []: nothing -> path {
    let good = good
    if ($good | is-empty) { error make {msg: $"2.0 has no good generation: `neomoon-v2-add ($ROOT)`"} }
    $good | last
}

# The same once it has proved good (ten minutes after it began), null before that
export def proved []: nothing -> any {
    let last = good | last 1 | get -o 0
    if $last != null and (number $last) in (verdicts).good { $last }
}

# 2.0's program, of a bad generation too where there is no other: what runs must be stopped then as well
export def --wrapped neomoon [...args: string] { ^(try { newest } catch { known | last } | path join bin neomoon) ...$args }

def sandbox [gen: path, file: string, ...args: string] {
    let script = $gen | path join ...$SANDBOX $file
    if not ($script | path exists) {
        error make {msg: $"generation ($gen | path basename) of 2.0 has only the program and cannot make a sandbox: `neomoon-v2-add ($ROOT)`, then again"}
    }
    ^python3 -I $script ...$args
}

# The newest generation's trial.py for a role, and its service.py for a service
export def trial [role: string, verb: string] { sandbox (newest) trial.py $role $verb }
export def service [name: string] { sandbox (newest) service.py $name start }

# The services of the manager's container that 2.0 can run
export def services []: nothing -> list<string> { sandbox (newest) service.py list | lines }

# Ask 2.0's program for something about the grants (core/neomoon/src/grant.rs), which are in its store
def grant [verb: string, ...args: string]: nothing -> string {
    let r = neomoon grant $verb (home | path join state) ...$args | complete
    if $r.exit_code != 0 {
        let why = $r.stderr | str trim | lines | get -o 0 | default "2.0 gave no reason" | str replace -r '^Error: ' ''
        let old = $"the version of 2.0 that this host runs knows no mounts yet: `neomoon-v2-add ($ROOT)`, then again"
        error make {msg: (if $why has "unrecognized subcommand" { $old } else { $why })}
    }
    $r.stdout
}

# What the user gave the roles of 2.0, {role, path, rw, until, has, due, why}: whether the session that runs has it, whether a
# restart would change that, and why it cannot be had
export def grants []: nothing -> table {
    if (home | path join state store.sqlite | path exists) { grant show | from json } else { [] }
}

# Give a role a folder until it is taken back or that time (epoch seconds) has come
export def give [role: string, path: string, rw: bool, until: any] {
    let spec = home | path join $role role.json
    if not ($spec | path exists) { error make {msg: $"($role) was never started on 2.0: neom start ($role)"} }
    grant add $spec $path ...(if $rw { [--rw] } else { [] }) ...(if $until == null { [] } else { [--until ($until | into string)] }) | ignore
}

export def take-back [role: string, path: string] { grant del $role $path | ignore }

export def signed-in [role: string]: nothing -> bool { home | path join $role home .claude .credentials.json | path exists }

# Its unit, as a pattern for systemd: after the name is a hash of 2.0's state folder (core/neomoon/src/start.rs)
export def unit [name: string]: nothing -> string { $"neomoon-($name | str replace -ra '[@:]' '_')-????????????????.service" }

export def runs [name: string]: nothing -> bool { (^systemctl --user is-active (unit $name) | complete).exit_code == 0 }

# Ask 2.0's store; nothing where there is none yet
def ask [sql: string, ...params: string]: nothing -> table {
    let store = home | path join state store.sqlite
    if ($store | path exists) { open $store | query db $sql --params $params } else { [] }
}

# Whether it shall run: one that rests does too
export def wanted [name: string]: nothing -> bool { ask "SELECT 1 FROM wanted WHERE session = ?" $name | is-not-empty }

# What a stop of a role's session cuts. What cannot be read counts as work
export def work [role: string]: nothing -> list<string> {
    try {
        if not (runs $role) { return [] }
        let turn = ask "SELECT 1 FROM sessions WHERE id = ? AND state = 'running'" $role | each { "a turn" }
        let agents = ask "SELECT what FROM agents WHERE session = ?" $role | each {|r| $"agent: ($r.what)" }
        let commands = ask "SELECT what FROM jobs WHERE session = ? AND listed = 1 AND kind = 'local_bash'" $role | each {|r| $"command: ($r.what)" }
        # a monitor or a workflow has no row of its own, claude only counts it
        let others = ask "SELECT tasks - (SELECT count(*) FROM jobs WHERE session = ?1 AND listed = 1) AS n FROM live WHERE session = ?1" $role | where n > 0 | each {|r| $"($r.n) more in the background" }
        [...$turn ...$agents ...$commands ...$others]
    } catch {|err| [$"unknown: ($err.msg)"] }
}

# Whether a restart of a role's session would cut nothing and come between nothing: it runs, has no work, all that was said to
# it has reached claude, and claude has written nothing for so long. What cannot be read counts as not idle
export def idle [role: string, quiet: duration]: nothing -> bool {
    try {
        if not (runs $role) or (work $role | is-not-empty) { return false }
        if (ask "SELECT 1 FROM messages WHERE session = ? AND state != 'confirmed'" $role | is-not-empty) { return false }
        let run = ask "SELECT max(n) AS n FROM runs WHERE session = ?" $role | get 0.n
        (date now) - (ls -D (home | path join state sessions $role $"($run).journal") | get 0.modified) >= $quiet
    } catch { false }
}

# The generation that made its spec, null where that is not known
export def version [t: record]: nothing -> any {
    let spec = home | path join ...(if $t.kind == role { [$t.name] } else { [services $t.name] }) role.json
    if not ($spec | path exists) { return null }
    let text = open --raw $spec
    known | where {|g| $text has $"($g | path expand)/" } | last 1 | get -o 0
}

# Whether it shall run and its spec is from another generation than the newest good one
export def is-old [t: record]: nothing -> bool { (wanted $t.name) and (version $t) != (newest) }

# The newest good generation before the one it runs, null where there is none
export def older [t: record]: nothing -> any {
    let now = version $t
    if $now == null { return null }
    good | where {|g| (number $g) < (number $now) } | last 1 | get -o 0
}

# Why a script of 2.0 failed: it has said so itself, unless it was never run
def reason [err: record]: nothing -> string { if $err.msg has "non-zero exit code" { "why is above" } else { $err.msg } }

# Start a role's session from `gen` and see it run: null, or why not. Nothing is said to it, as that would cost a turn: it
# answers when claude stays up and 2.0 beats for it, which it does for none that fails
def begin [gen: path, role: string]: nothing -> any {
    let beat = $env.HOME | path join claude .services $role heartbeat
    # made due in place: 2.0's services have a mount of this file, and 2.0 renews what is older than 2 minutes
    ^touch --no-create --no-dereference --date "3 minutes ago" $beat
    let asked = date now
    try { sandbox $gen trial.py $role start } catch {|err| return $"its start was refused: (reason $err)" }
    let steady = $env.NEOMOON_MOVE_WAIT? | default $STEADY | into int
    let began = date now
    loop {
        let age = (date now) - $began
        if not (runs $role) { return $"it ended at once \(neom log ($role))" }
        if $age >= ($steady * 1sec) and (try { ls -D $beat | get 0.modified } catch { $asked }) > $asked { return null }
        if $age > ($PATIENCE * 1sec) { return "2.0 does not look after it (journalctl --user -u neomoon-v2-trial)" }
        sleep 500ms
    }
}

# Start it, or start it again, from the newest good generation or `at`, and wait for its answer: the version that runs.
# One that does not answer goes back: a session to the version before, a service to its container (service.py does that)
export def start [t: record, at?: path]: nothing -> string {
    if $t.kind == role and not (signed-in $t.name) {
        error make {msg: $"($t.name) is not signed in on 2.0; sign it in: python3 -I (home | path join generations '<n>' ...$SANDBOX trial.py) ($t.name)"}
    }
    let gen = $at | default (newest)
    if $t.kind == service {
        try { sandbox $gen service.py $t.name start } catch {|err| error make {msg: $"($t.name) does not work with version ($gen | path basename): (reason $err)"} }
        return ($gen | path basename)
    }
    let before = version $t
    let why = begin $gen $t.name
    if $why != null { back $t $gen $before $why }
    $gen | path basename
}

# Put a session that does not answer from `gen` back to the version it ran before, and fail with why
def back [t: record, gen: path, before: any, why: string] {
    if $why starts-with "its start" and (runs $t.name) { error make {msg: $"($t.name): ($why); it goes on as it was"} }
    let back = if $before not-in [null $gen] { $before } else { older $t }
    if $back == null { error make {msg: $"($t.name): ($why), and there is no version before to go back to"} }
    let failed = begin $back $t.name
    error make {msg: $"($t.name): version ($gen | path basename): ($why); (if $failed == null { 'back on' } else { $'($failed) with' }) version ($back | path basename)"}
}

# Stop it until it is started again. What a service has under way may end first, as at its restart (`between` in service.py)
export def stop [name: string] {
    let busy = $env.HOME | path join claude .services $name busy
    if ($busy | path exists) { ^flock --wait 45 $busy true | complete | ignore }
    neomoon stop (home | path join state) $name
    # of a service: who reads it takes it for one that runs
    rm -f ($env.HOME | path join claude .services $name pid)
}
