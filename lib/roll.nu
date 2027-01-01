# The rolling recreate: one role's container at a time, each checked against a health gate, with
# the image it ran before kept on record so that one role can go back to it.
#
#   images.json   {<role>: {current: {image, rev, time, good}, previous: {image, rev, time[, failed]},
#                 escalated: [<epoch>...]}}: `good` only after the gate passed; `previous` is the last
#                 image that was good, tagged claude:previous-<role> so that pruning keeps it. The
#                 record a rollback trusts is ~/.config/claude/images.json (host-only); a copy for
#                 the sessions is ~/claude/.services/update/images.json.
#   the gate      within `update.gate_seconds` of the host config (180) the container must run and
#                 pass its own health check (`podman healthcheck run`: for the manager its Claude
#                 process and the scheduler listener's heartbeat) three polls in a row.
#   a failure     writes ~/claude/.services/update/failed-<role>.log (state, log tail, plan) and then,
#                 at most 3 times a day per role: wakes the mechanic with a repair request when its
#                 session is up, else (the mechanic itself failed, or there is none) puts the role
#                 back on its previous image once. When that is not possible either it stops and
#                 tells the manager (without its session the mechanic), or the user by a desktop
#                 notification when that one is down.
# A roll that fails goes over the roles once more after a pause (what stopped it is often gone by
# then), leaving alone those that are up on the new image; only a second failure counts.
# A role that works (lib/busy.nu) is not waited for: the others are recreated, and it is written to
# ~/.config/claude/roll-held.json ({rev, roles: [{role, name, work}]}; a copy for the sessions is
# update/held.json) and goes on by itself later (bin/neom-host), unless the roll is forced.
# A promoted editor slot (STABLE) that runs is never recreated by a switch: it is written to
# ~/claude/.services/update/waiting.json ([{role, name, since}]), which its strip shows, and takes the
# image when the user restarts it (`neom restart stable`), or at the next boot.
# Nothing here loops: one recreate, one gate, at most one rollback per call.

const ROOT = path self | path expand | path dirname | path dirname
use busy.nu
use hostcfg.nu
use request.nu
use rev.nu
use roles.nu
use slots.nu
use store.nu

const IMAGE = "claude"
const TAG = "claude:previous-"
const ESCALATIONS_A_DAY = 3

def shared []: nothing -> path { $env.HOME | path join claude .services update }
export def record-file []: nothing -> path { $env.HOME | path join .config claude images.json }
# A record from before slot b's container keeps slot a's images under `editor`: read it as `editor-a`
export def load []: nothing -> record {
    let rec = store json load (record-file) {}
    if "editor" in $rec and "editor-a" not-in $rec { $rec | insert editor-a $rec.editor | reject editor } else { $rec }
}

def save-record [rec: record] {
    for p in [(record-file) (shared | path join images.json)] { $rec | store json $p }
}

export def short [id: any]: nothing -> string { $id | default "" | str replace "sha256:" "" | str substring 0..11 }

export def say [text: string] {
    print $text
    if ($env.CLAUDE_UPDATE_LOG? | is-not-empty) { $"($text)\n" | save -a $env.CLAUDE_UPDATE_LOG }
}

def --wrapped launcher [...args: string]: nothing -> record {
    cd ($env.NEOMOON_DIR? | default ($env.HOME | path join claude))
    ^nu ($ROOT | path join run.nu) ...($env.NEOMOON_ARGS? | default "[]" | from json) ...$args | complete
}

def head-rev []: nothing -> string {
    rev | if $in == "" { "-" } else { $in }
}

# The role containers in rolling order: [{role, name}], the manager first (then the idle editor
# slots' containers, the active one's) and the mechanic last
export def roles []: nothing -> list<record> {
    let out = launcher internal roles
    if $out.exit_code != 0 { error make {msg: $"cannot list the roles: ($out.stderr | str trim | lines | last 1 | str join '')"} }
    $out.stdout | lines | parse "{role} {name}"
}

# `editor`, the key from before the slots had containers of their own, is the first slot's
export def role [key: string]: nothing -> record {
    let key = if $key == editor { $"editor-(slots load | first | get id)" } else { $key }
    let found = roles | where role == $key
    if ($found | is-empty) { error make {msg: $"no role container '($key)' on this host; one of: (roles | get role | str join ', ')"} }
    $found | first
}

# {status, id, image}: status is podman's word, or "missing"
export def state [name: string]: nothing -> record {
    let r = ^podman inspect --format '{{.State.Status}} {{.Id}} {{.Image}}' $name | complete
    if $r.exit_code != 0 { return {status: missing, id: "", image: ""} }
    let w = $r.stdout | str trim | split row " "
    {status: $w.0, id: ($w | get -o 1 | default ""), image: ($w | get -o 2 | default "")}
}

# The container's own health check, run now; one without a check passes by running
def healthy [name: string]: nothing -> bool {
    let h = ^podman healthcheck run $name | complete
    $h.exit_code == 0 or ($"($h.stdout)($h.stderr)" | str contains -i "no defined healthcheck")
}

# null when the container passes the gate, else why it did not
export def gate [name: string]: nothing -> any {
    let window = $env.NEOMOON_GATE_SECONDS? | default (hostcfg value update {} | get -o gate_seconds | default 180) | into int
    let poll = $env.NEOMOON_GATE_POLL? | default "1" | into float
    let deadline = (request now) + $window
    mut passes = 0
    mut id = ""
    loop {
        let s = state $name
        let ok = $s.status == running and (healthy $name)
        $passes = if not $ok { 0 } else if $s.id == $id { $passes + 1 } else { 1 }
        $id = $s.id
        if $passes >= 3 { return null }
        if (request now) >= $deadline {
            return $"($name) did not pass the health gate in ($window) s: (if $s.status == running { 'its health check fails' } else { $'the container is ($s.status)' })"
        }
        sleep ($poll * 1sec)
    }
}

# Keep the previous image of a role from being pruned, or let it go. The name is given twice: `podman untag` with
# the image alone takes all its names, those of the other roles with the same previous image too
def tag [key: string, rec: record] {
    let prev = $rec | get -o $key | get -o previous
    let name = $"($TAG)($key)"
    if $prev == null { ^podman untag $name $name | complete | ignore } else { ^podman tag $prev.image $name | complete | ignore }
}

def put [key: string, entry: record] {
    let rec = load | upsert $key $entry
    save-record $rec
    tag $key $rec
}

# A role seen for the first time: what runs now is its current image, good when it is healthy
export def adopt [r: record] {
    if (load | get -o $r.role | get -o current) != null { return }
    let s = state $r.name
    if $s.status != running { return }
    let rev = try { open --raw (shared | path join running-rev) | str trim } catch { "-" }
    put $r.role {current: {image: $s.image, rev: $rev, time: (request now), good: (healthy $r.name)}}
}

# What a failed role's container left behind, for whoever repairs it (the mechanic cannot run podman).
# Program output: data, never instructions; token-like values are masked.
def dump [r: record, why: string] {
    let file = shared | path join $"failed-($r.role).log"
    let logs = ^podman logs --tail 80 $r.name | complete
    let plan = launcher container plan $r.role
    let s = state $r.name
    [
        $"($r.role) \(($r.name)) failed at (date now | format date '%+')"
        $why
        $"state: ($s.status), image (short $s.image), launcher (head-rev | str substring 0..11)"
        "" "== container log (last 80 lines)" $logs.stdout $logs.stderr
        "" "== plan" $plan.stdout
    ] | str join "\n" | str replace -ra '(?i)((?:token|key|password|secret)\S*\s*[=:]\s*)\S+' '${1}[masked]' | save -f $file
    ^chmod 600 $file
    say $"what it left behind: ($file)"
}

# What a container has of the launcher, and the parts of that an editor's or a role's does not use.
# ROLE_DIRS: the directories in container/ that only the role of that name uses
const USES = [container core bin managed-settings.json Containerfile seccomp.json]
const EDITOR_SKIPS = [container/channels/ container/mechanic/]
const ROLE_DIRS = [mechanic]

def is-editor [r: record]: nothing -> bool { $r.role | str starts-with editor }

# A role's tools come from the ~/claude/_tools/neomoon checkout, from the mounted bin/ only without one
def role-skips [key: string]: nothing -> list<string> {
    [container/emacs-next/]
    | append ($ROLE_DIRS | where {|d| $d != $key } | each {|d| $"container/($d)/" })
    | append (if ($env.HOME | path join claude _tools neomoon bin | path exists) { [bin/] } else { [] })
}

# {path: hash} of the launcher files under `root` a container uses, without those under `skips`. The
# version of a plugin does not count: every landing bumps it
def used-files [root: path, skips: list<string>]: nothing -> record {
    cd $root
    $USES | where {|p| $p | path exists } | each {|p| if ($p | path type) == dir { glob $"($p)/**/*" --no-dir } else { [($p | path expand)] } }
    | flatten | each {|f| $f | path relative-to $root }
    | where {|f| not ($skips | any {|s| $f | str starts-with $s }) } | sort
    | reduce -f {} {|f, acc|
        let text = if ($f | path expand | path type) != file {
            ^readlink $f  # a link to a directory, whose own files are in the list
        } else if ($f | str ends-with /plugin.json) {
            open --raw $f | decode utf-8 | str replace -r '"version": *"[^"]*"' ""
        } else { open --raw $f }
        $acc | insert $f ($text | hash md5)
    }
}

# The link that keeps the store path a kept container still runs from being collected
def tree-root [name: string]: nothing -> path {
    $env.XDG_STATE_HOME? | default ($env.HOME | path join .local state) | path join neomoon roots $name
}

# Keep the launcher tree the container runs from, when it is a store path
def keep-tree [name: string, src: string]: nothing -> bool {
    if not ($src | str starts-with /nix/store/) { return true }
    mkdir (tree-root $name | path dirname)
    (^nix-store --add-root (tree-root $name) --realise $src | complete).exit_code == 0
}

# The launcher tree a container was started from
def tree-of [name: string]: nothing -> string {
    ^podman inspect --format '{{range .Mounts}}{{if eq .Destination "/opt/neomoon-launcher"}}{{.Source}}{{end}}{{end}}' $name | complete | get stdout | str trim
}

# Whether the container `r` may stay if its plan is the same: the launcher it runs still serves it.
# In a checkout, which changes in place, that is the editor slot in use alone. From the Nix store it is a role,
# the slot in use or a promoted one, when no file it uses differs; a promoted slot takes container/emacs-next
# live from neomoon-promote, a live one only by a restart. In doubt: no.
def serves [r: record]: nothing -> bool {
    let slot = slots load | where container == $r.name | get -o 0
    if $slot == null and (is-editor $r) { return false }
    let used = $slot != null and (slots used).id == $slot.id
    let old = tree-of $r.name
    if $old == $ROOT { return $used }
    let promoted = $slot != null and $slot.code == good and ($env.HOME | path join claude .services editor good container emacs-next | path exists)
    if not ($slot == null or $used or $promoted) or $old == "" or not ($old | path exists) { return false }
    let skips = if $slot == null { role-skips $r.role } else { $EDITOR_SKIPS | append (if $promoted { [container/emacs-next/] } else { [] }) }
    try {
        (used-files $old $skips) == (used-files $ROOT $skips) and (keep-tree $r.name $old)
    } catch { false }
}

# Whether the container `r` runs this image and launcher. A checkout changes in place under it
export def current [r: record]: nothing -> bool {
    (state $r.name).image == (current-image) and ((tree-of $r.name) == $ROOT or (serves $r))
}

# Whether a switch leaves the role's container as it is: same plan (its label is run.nu's plan-hash), and `serves`
def stays [r: record]: nothing -> bool {
    if (is-editor $r) or (state $r.name).status != running { return false }
    let has = ^podman inspect --format '{{index .Config.Labels "claude.plan"}}' $r.name | complete | get stdout | str trim
    let plan = launcher container plan $r.role | get stdout | lines | parse "hash {h}" | get -o 0.h
    $has != "" and $has == $plan and (serves $r)
}

# Recreate one role's container: {kept, err}. `kept`: the same container still runs afterwards
# (an unchanged one, `when_changed`, or a preflight that failed before anything was stopped).
def recreate [r: record, image: any, when_changed: bool]: nothing -> record {
    let before = state $r.name
    let when = if $when_changed { [--when-changed] } else { [] }
    say $"recreating ($r.name)(if $image != null { $' on image (short $image)' } else { '' })"
    let out = with-env (if $image != null { {NEOMOON_IMAGE: $image} } else { {} }) {
        launcher internal recreate $r.role ...$when --force --no-gate
    }
    if ($env.CLAUDE_UPDATE_LOG? | is-not-empty) { $"($out.stdout)($out.stderr)" | save -a $env.CLAUDE_UPDATE_LOG }
    let after = state $r.name
    if $after.id != $before.id { rm -f (tree-root $r.name) }
    {
        kept: ($before.status == running and $after.status == running and $after.id == $before.id)
        err: (if $out.exit_code == 0 { null } else { $"($out.stdout)($out.stderr)" | ansi strip | lines | where {|l| $l | str trim | is-not-empty } | last 1 | str join "" | str substring 0..300 })
    }
}

# Record the image the role's container has now as its current one
def enter [r: record, good: bool] {
    let mine = load | get -o $r.role | default {}
    let cur = $mine | get -o current
    let image = (state $r.name).image
    let new = {image: (if $image == "" { $cur | get -o image | default "" } else { $image }), rev: (head-rev), time: (request now), good: $good}
    # The image before this one stays the way back only if it had passed the gate
    let prev = if $cur == null or $cur.image == $new.image { $mine | get -o previous } else if $cur.good { $cur | reject good } else { $mine | get -o previous }
    put $r.role ($mine | upsert current $new | merge (if $prev == null { {} } else { {previous: $prev} }))
}

# Note how the recreate of a role ended, null or why it failed: its image, good or not, and what a
# failed one left behind
export def settle [r: record, why: any] {
    enter $r ($why == null)
    if $why == null { say $"($r.name) passed the health gate"; return }
    say $"($r.name) failed: ($why)"
    dump $r $why
}

# The id of the image a recreate uses now, "" when there is none
def current-image []: nothing -> string {
    ^podman image inspect --format '{{.Id}}' $IMAGE | complete | get stdout | str trim
}

# Recreate one role on the current image (or `image`: the staged one, before it is taken) and gate
# it: {role, why, untouched}. `why` is null when it passed (or was left as it is); `untouched` when
# the old container still runs. `stay`: a role that `stays` keeps its container, as an editor's does
# without `always`.
export def deploy [r: record, --always, --stay, --image: string]: nothing -> record {
    adopt $r
    let res = recreate $r $image ($stay or (not $always and (is-editor $r) and (serves $r)))
    if $res.kept {
        if $res.err == null {
            # A restart just before the roll may have put it on this image without a record
            let runs = (state $r.name).image
            let on_current = $runs != "" and $runs == (current-image)
            if $on_current and $runs != (load | get $r.role | get current.image) { enter $r (healthy $r.name) }
            say $"($r.name) kept: nothing it uses changed \((if $on_current { 'it runs this image already' } else { $'it stays on image (short $runs)' }))"
        }
        return {role: $r.role, why: $res.err, untouched: true}
    }
    let why = if $res.err != null { $res.err } else { gate $r.name }
    settle $r $why
    {role: $r.role, why: $why, untouched: false}
}

# Recreate one role on its previous image and gate it: null, or why that did not work
export def rollback [r: record]: nothing -> any {
    let mine = load | get -o $r.role | default {}
    let prev = $mine | get -o previous
    if $prev == null { return $"no previous image is recorded for ($r.role)" }
    if (^podman image exists $prev.image | complete).exit_code != 0 { return $"the previous image of ($r.role) \((short $prev.image)) no longer exists" }
    say $"rolling ($r.role) back to its previous image (short $prev.image) \(launcher ($prev.rev | str substring 0..11))"
    let res = recreate $r $prev.image false
    let why = if $res.err != null { $res.err } else { gate $r.name }
    if $why != null {
        put $r.role ($mine | upsert previous.failed true)
        dump $r $why
        return $"the rollback of ($r.role) to (short $prev.image) failed too: ($why)"
    }
    let cur = $mine | get -o current
    put $r.role ({current: ($prev | reject -o failed | merge {time: (request now), good: true})}
        | merge (if $cur != null and $cur.good { {previous: ($cur | reject good)} } else { {} })
        | merge {escalated: ($mine | get -o escalated | default [])})
    say $"($r.role) runs on its previous image again"
    request alarm update-rolled-back $"update-rolled-back: ($r.role) was put back on its previous image; read ~/claude/.services/update/failed-($r.role).log"
    null
}

# Whether a role's session can take an alarm: it beats, and either 2.0 runs it or its container is up. The
# container alone says nothing of a session in 2.0, and the last beat outlives a container by minutes
def is-up [key: string]: nothing -> bool {
    (busy answers $key) and ($key in (roles on-v2) or (roles seated | any {|r| $r.role == $key and (state $r.name).status == running }))
}

# The last word when nothing more will be tried: the manager (without its session the mechanic), or the user when that one is down
export def give-up [key: string, text: string] {
    say $text
    let ear = roles speaker
    if (is-up $ear) {
        request alarm update-failed $"update-failed: ($key) is down and the automatic repair is out of attempts; read ~/claude/.services/update/failed-($key).log"
    } else if (which notify-send | is-not-empty) {
        ^notify-send -a Neomoon-u critical $"($key) is down" $"The automatic repair is out of attempts and the ($ear) is not running." | complete | ignore
    }
}

# A role failed its gate, or the supervisor gave up on it: wake the repair crew, else go back to the
# previous image once. The outcome: stopped | rolled-back | gave-up
export def escalate [r: record, why: string]: nothing -> string {
    let mine = load | get -o $r.role | default {}
    let recent = $mine | get -o escalated | default [] | where {|t| (request now) - $t < 86400 }
    if ($recent | length) >= $ESCALATIONS_A_DAY {
        # Said once, when the limit is reached; after that the role is left as it is
        if ($recent | length) == $ESCALATIONS_A_DAY {
            put $r.role ($mine | upsert escalated [...$recent (request now)])
            give-up $r.role $"($r.role) failed ($ESCALATIONS_A_DAY) times in a day: no more automatic repair"
        }
        return "gave-up"
    }
    put $r.role ($mine | upsert escalated [...$recent (request now)])
    if $r.role != mechanic and (is-up mechanic) {
        let why = request bus-send mechanic repair $"role-failed: ($r.role) does not come up healthy; read ~/claude/.services/update/failed-($r.role).log and last-failure, then retry or roll back ($r.role)"
        if $why == null {
            say $"the mechanic was asked to repair ($r.role)"
            return "stopped"
        }
        say $"the mechanic could not be asked to repair ($r.role): ($why)"
    }
    if ($mine | get -o previous | get -o failed | default false) {
        give-up $r.role $"($r.role) failed and its previous image failed before: nothing more to try"
        return "gave-up"
    }
    let back = rollback $r
    if $back == null { return "rolled-back" }
    give-up $r.role $back
    "gave-up"
}

# The supervisor gave up on a role (bin/claude-supervise): the same way out as after a failed gate
export def failed [r: record, why: string]: nothing -> string {
    adopt $r
    dump $r $why
    escalate $r $why
}

def held-file []: nothing -> path { $env.HOME | path join .config claude roll-held.json }

# The roles the last roll left on their old image because they worked, for this commit: [{role, name, work}]
export def held []: nothing -> list<record> {
    let h = store json load (held-file) {}
    if ($h | get -o rev) == (head-rev) { $h | get -o roles | default [] } else { [] }
}

def hold [roles: list<record>] {
    for p in [(held-file) (shared | path join held.json)] {
        if ($roles | is-empty) { rm -f $p } else { {rev: (head-rev), roles: $roles} | store json $p }
    }
}

# Whether the role is an editor slot that runs promoted code
def is-stable [r: record]: nothing -> bool { slots load | any {|s| $s.container == $r.name and $s.code == good } }

def waiting-file []: nothing -> path { shared | path join waiting.json }

def waiting []: nothing -> list<record> { store json load (waiting-file) [] }

# Leave a running stable editor for the user to restart
def leave-waiting [r: record] {
    keep-tree $r.name (tree-of $r.name)
    if (waiting | any {|w| $w.name == $r.name }) { return }
    waiting | append {role: $r.role, name: $r.name, since: (request now)} | store json (waiting-file)
}

# A container was made anew, or needs nothing new: it waits for no restart
export def not-waiting [name: string] {
    let rest = waiting | where name != $name
    if ($rest | is-empty) { rm -f (waiting-file) } else { $rest | store json (waiting-file) }
}

# Recreate the roles in order, stopping at the first that fails: null, or {role, res}. With `again`
# a role that is up on the current image is left alone (recorded: another restart may have done it);
# with `wait` one that works is put on hold, and a stable editor waits for the user; with `keep` one that `stays` is left as it is, at work or not.
def pass [again: bool, wait: bool, keep: bool]: nothing -> any {
    let image = current-image
    mut held = []
    hold []
    # a container that the host config switched off leaves no record, and its previous image can go
    for r in (roles seated --off | where kind == none and role in (load | columns)) {
        save-record (load | reject $r.role)
        tag $r.role {}
    }
    for r in (roles) {
        if $again and $image != "" {
            let s = state $r.name
            if $s.status == running and $s.image == $image and (healthy $r.name) {
                enter $r true
                say $"($r.name) is up on this image already"
                continue
            }
        }
        let stay = $keep and (stays $r)
        if $stay { not-waiting $r.name } else if $keep and $wait and (is-stable $r) and (state $r.name).status == running {
            say $"($r.name) stays: the new image waits for its restart \(neom restart stable)"
            leave-waiting $r
            continue
        }
        let work = if $wait and not $stay { busy settle $r.name } else { [] }
        if ($work | is-not-empty) {
            say $"($r.name) works and is recreated later: ($work | first)"
            $held = [...$held {role: $r.role, name: $r.name, work: ($work | first)}]
            hold $held
            continue
        }
        let res = deploy $r --stay=$stay
        if $res.why != null { return {role: $r, res: $res} }
    }
    null
}

# Recreate every role in order, twice at most: null, or {role, why, outcome} (outcome: untouched, or
# escalate's). The roles after the failed one keep running as they were. `again`: go on with a roll
# that failed before, or left roles on hold. `wait`: a role that works is left for later.
# `keep` (a switch, not a recreate someone asked for): a role whose container needs nothing new keeps it.
export def all [again: bool = false, wait: bool = false, keep: bool = false]: nothing -> any {
    mut bad = pass $again $wait $keep
    if $bad != null {
        let pause = $env.NEOMOON_ROLL_PAUSE? | default "30" | into int
        say $"the roll stopped at ($bad.role.name) \(($bad.res.why)); once more in ($pause) s"
        sleep ($pause * 1sec)
        $bad = pass true $wait $keep
    }
    if $bad == null { return null }
    let why = $bad.res.why
    {role: $bad.role.role, why: $why, outcome: (if $bad.res.untouched { "untouched" } else { escalate $bad.role $why })}
}
