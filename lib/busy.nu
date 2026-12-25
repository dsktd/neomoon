# The one "work is ongoing" signal, read by the host: claude-busy in the Manager's container
# plus the GPU and Deck deploy locks. A failed probe counts as work; a stopped container is idle.
# `--own` reads one role's container alone: its claude-busy if it has one, and no deploy locks
# (nothing ties a lock to that container's work)
export def ongoing [name: string, --own]: nothing -> list<string> {
    let up = ^podman inspect --format '{{.State.Running}}' $name | complete
    if ($up.stdout | str trim) != "true" { return [] }
    if $own and (^podman exec $name sh -c 'command -v claude-busy' | complete).exit_code != 0 { return [] }
    let busy = ^timeout 10 podman exec $name claude-busy | complete
    let work = $busy.stdout | lines
    (if $busy.exit_code == 0 { [] } else if ($work | is-empty) { ["unknown: claude-busy failed"] } else { $work }) | append (if $own { [] } else { locks })
}

# The deploy locks that are held, as work
def locks []: nothing -> list<string> {
    let dir = $env.HOME | path join claude .services locks
    [gpu.lock deck-deploy.lock]
    | where {|l| ($dir | path join $l | path exists) and (^flock -n ($dir | path join $l) true | complete).exit_code != 0 }
    | each {|l| $"lock ($l) held" }
}

# The work of every container in `names`, each line with the container it is in, a session in the
# middle of a turn included; the deploy locks count as the manager's. An image from before
# `claude-busy turns` answers 2 and is asked the old way.
export def everyone [names: list<string>]: nothing -> list<string> {
    mut work = if claude-manager in $names { locks } else { [] }
    for name in $names {
        let up = ^podman inspect --format '{{.State.Running}}' $name | complete
        if ($up.stdout | str trim) != "true" or (^podman exec $name sh -c 'command -v claude-busy' | complete).exit_code != 0 { continue }
        let r = ^timeout 30 podman exec $name claude-busy turns | complete
        let r = if $r.exit_code == 2 { ^timeout 30 podman exec $name claude-busy | complete } else { $r }
        let lines = $r.stdout | lines
        let found = if $r.exit_code == 0 { [] } else if ($lines | is-empty) { ["unknown: claude-busy failed"] } else { $lines }
        $work = $work ++ ($found | each {|l| $"($name | str replace 'claude-' ''): ($l)" })
    }
    $work
}

# How long a restart that is not forced waits for a service's running job (the build queue's)
export const DRAIN_S = 600

# Let the services in a container reach a safe point (`claude-services drain`): for up to `limit` seconds,
# 0 only notes what the restart cuts, `off` lets them go on. Never fails: an image from before the verb, or a
# container that does not answer, is restarted as before.
export def drain [name: string, limit: any] {
    if (^podman inspect --format '{{.State.Running}}' $name | complete | get stdout | str trim) != "true" { return }
    let bound = (if $limit == off { 0 } else { $limit }) + 60
    let out = ^timeout $bound podman exec $name claude-services drain $limit | complete
    for l in ($out.stdout | lines) { print $"($name): ($l)" }
}

# The work of a container that is about to be recreated, [] once its services are drained too. The wait
# can take minutes, so it is asked again after it; work that began meanwhile lets the services go on.
export def settle [name: string]: nothing -> list<string> {
    let work = everyone [$name]
    if ($work | is-not-empty) { return $work }
    drain $name $DRAIN_S
    let work = everyone [$name]
    if ($work | is-not-empty) { drain $name off }
    $work
}

# Refuse (exit 1) naming the work and the forcing command, unless forced
export def guard [force: bool, name: string, cmd: string, --own] {
    let work = if $force { [] } else if $own { ongoing $name --own } else { ongoing $name }
    if ($work | is-not-empty) { print -e $"work ongoing: ($work | first 3 | str join '; '); to force: ($cmd) --force"; exit 1 }
}
