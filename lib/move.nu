# `neom move` (docs/operating.md): a host from 1.0 to 2.0, role by role, and back. Nothing is stopped before every
# check has passed, 2.0 is built from this launcher and the role is signed in there. Each step can be done again, so a
# run that was cut off goes on where it stopped. Specs are trial.py's, in the newest generation.

use busy.nu
use homuncfg.nu
use hostcfg.nu
use linger.nu
use roles.nu
use slots.nu

const ROOT = path self | path dirname | path dirname
const TRIAL = [core neomoon sandbox trial.py]
# the built-in roles trial.py can make a sandbox for, in the order they move; the host's own follow
const MOVABLE = [mechanic manager]
const HELLO = "You were just moved to Neomoon 2.0. Answer with one short line."
const NIX = [--extra-experimental-features "nix-command flakes"]

def v2 []: nothing -> path { $env.HOME | path join .local state neomoon-v2 }
def claude-dir []: nothing -> path { $env.HOME | path join claude }

# The host's mark of a role: null, moving, switched (the screens are not restarted yet) or done
def mark [role: string]: nothing -> any {
    let file = roles v2-mark $role
    if ($file | path exists) { open --raw $file | str trim } else { null }
}

def set-mark [role: string, value: string] {
    let file = roles v2-mark $role
    mkdir ($file | path dirname)
    $value | save -f $file
}

def declared [role: string]: nothing -> bool { (roles load | get -o $role | get -o session.v2) == true }

def signed-in [role: string]: nothing -> bool { v2 | path join $role home .claude .credentials.json | path exists }

# 2.0 runs it and it can: there is nothing to do for it
def moved [role: string]: nothing -> bool { ((declared $role) or (mark $role) in [switched done]) and (signed-in $role) }

# null once the host config has switched the container off
def container [role: string]: nothing -> any { roles seated | where role == $role | get -o 0.name }

# The roles of this host that 2.0 can run, and those with a session that it cannot
def mine []: nothing -> list<string> {
    let shipped = roles shipped | columns
    $MOVABLE | where {|r| if $r == manager { roles has-manager } else { roles enabled $r } }
    | append (roles seated | where {|r| $r.kind == container and $r.role not-in $shipped and $r.manifest.status? != planned } | get role)
}

def stay []: nothing -> list<string> {
    let mine = mine
    roles load | transpose role m
    | where {|r| $r.role not-in [...$MOVABLE ...$mine] and $r.m.status? != planned and $r.m.seat?.kind? != none and $r.m.seat?.kind? != box and $r.m.session?.v2? != true and (roles enabled $r.role) }
    | get role
}

def chosen [role: any]: nothing -> list<string> {
    if $role == null { return (mine) }
    if $role not-in (mine) {
        let why = if $role in (stay) { "2.0 cannot run it yet, so it stays on 1.0" } else { $"this host's roles that can move: (mine | str join ', ')" }
        error make {msg: $"($role): ($why)"}
    }
    [$role]
}

def --wrapped neom [...args: string] { ^$nu.current-exe ($ROOT | path join run.nu) ...$args }

# The folders of the generations, the newest last
def generations []: nothing -> list<path> {
    glob (v2 | path join generations "*") | where {|f| ($f | path basename) =~ '^[0-9]+$' } | sort-by {|f| $f | path basename | into int }
}

# The folder of the newest generation that the starter has not marked bad, which is the one it runs. Verdicts that
# cannot be read count as none, as they do for the starter
def newest []: nothing -> path {
    let bad = try { open (v2 | path join generations verdicts.json) | get -o bad | default {} | columns } catch { [] }
    let good = generations | where {|f| ($f | path basename) not-in $bad }
    if ($good | is-empty) { error make {msg: $"2.0 has no good generation: `neomoon-v2-add ($ROOT)`"} }
    $good | last
}

# 2.0's program
def --wrapped neomoon [...args: string] { ^(newest | path join bin neomoon) ...$args }

# The newest generation's trial.py, which makes the role's session of what is in that generation
export def trial [role: string, verb: string] { sandbox trial.py $role $verb }

# A service that 2.0 runs starts again there, with a new sandbox of what this host has now
export def service [name: string] { sandbox service.py $name start }

def sandbox [file: string, name: string, verb: string] {
    let gen = newest
    let script = $gen | path join share neomoon ...($TRIAL | drop) $file
    if not ($script | path exists) {
        error make {msg: $"generation ($gen | path basename) of 2.0 has only the program and cannot make a sandbox: `neomoon-v2-add ($ROOT)`, then again"}
    }
    ^python3 -I $script $name $verb
}

def --wrapped ok [...cmd: string]: nothing -> bool { try { (run-external ($cmd | first) ...($cmd | skip 1) | complete).exit_code == 0 } catch { false } }

# Everything that would stop the move, and what the user should know before it; nothing is changed
def examine [pending: list<string>]: nothing -> record {
    mut faults = []
    mut notes = []
    for tool in [nix python3 podman systemctl systemd-run unshare] {
        if (which $tool | is-empty) { $faults ++= [$"($tool) is not on PATH: install it"] }
    }
    if ($faults | is-not-empty) { return {faults: $faults, notes: $notes} }
    if not (ok systemctl --user cat neomoon-v2-trial.socket) or not (ok systemctl --user is-active neomoon-v2-trial.socket neomoon-v2-trial.service) {
        $faults ++= ["2.0's units neomoon-v2-trial are not running: switch your configuration (`just home`) with a Neomoon that has them"]
    }
    if not (ok unshare --user --map-current-user "true") {
        $faults ++= ["this user cannot make namespaces, which the sandbox needs: see docs/upgrading.md, \"Moving to 2.0\""]
    }
    if not (ok test -c /dev/net/tun) { $faults ++= ["no /dev/net/tun, which the sandbox's network needs: `sudo modprobe tun`"] }
    let versions = $env.HOME | path join .local share claude versions
    if not (($versions | path exists) and (ls $versions | is-not-empty)) and not (ok podman volume inspect claude-code) {
        $faults ++= ["no claude binary: neither ~/.local/share/claude/versions nor the containers' volume claude-code"]
    }
    let services = roles primary-name
    if not (ok podman exec $services neomoond session follow --help) {
        $faults ++= [$"the container ($services) is not running, or its image is too old: `neom host show`, then `neom container start manager`"]
    }
    for role in $pending {
        if (container $role) == null { $faults ++= [$"($role): its container is off \(`seat.kind` in the host config), so there is nothing to move: take that out, or sign it in with trial.py"]; continue }
        # by this launcher's copy, of which the generation is then built
        let r = ^python3 -I ($ROOT | path join ...$TRIAL) $role check | complete
        let said = $"($r.stdout)($r.stderr)" | lines | where {|l| $l != "" } | group-by {|l| if ($l starts-with "note: ") { "notes" } else { "faults" } }
        $notes ++= ($said.notes? | default [] | each {|l| $"($role): ($l | str replace 'note: ' '')" })
        if $r.exit_code != 0 { $faults ++= ($said.faults? | default ["its check failed"] | each {|l| $"($role): ($l)" }) }
        let work = busy ongoing (container $role) --own=($role != manager)
        if ($work | is-not-empty) { $notes ++= [$"($role) is busy \(($work | str join ', ')\): it is moved only once that ends, or with --force"] }
    }
    for role in (stay) { $notes ++= [$"($role) stays on 1.0: 2.0 cannot run it yet. It goes on as before"] }
    let root = claude-dir
    let trees = ls $root | where type == dir | get name
        | where {|d| ($d | path join .git | path exists) and ($d | path basename) not-in [assistant operator context design ...$pending] }
    if ($trees | is-not-empty) {
        $notes ++= [$"not in the sandbox of a moved role: ($trees | str join ', '). Move a worktree below ($root)/assistant \(`git worktree move`\), or add it as below"]
    }
    let declared_ = $pending | each {|r| roles load | get -o $r | get -o session.folders | default [] | get path } | flatten | each {|p| $p | path expand --no-symlink }
    let outside = hostcfg value mounts [] | append (homuncfg read mount [])
        | where {|m| let p = $m.path | path expand --no-symlink; not ($p | str starts-with $"($root)/") and $p not-in $declared_ }
    for m in $outside {
        $notes ++= [$"($m.path) is mounted today and will not be in the sandbox. To keep it: programs.neomoon.roleSettings.<role>.session.folders = [ { path = \"($m.path)\"; mode = \"($m.mode? | default ro)\"; } ];"]
    }
    if not (linger on) { $notes ++= ["lingering is off: the sessions stop at your last logout (`sudo loginctl enable-linger $USER`)"] }
    {faults: $faults, notes: $notes}
}

def report [found: record] {
    for n in $found.notes { print $"note: ($n)" }
    for f in $found.faults { print $"FAULT: ($f)" }
    if ($found.faults | is-not-empty) {
        error make {msg: $"($found.faults | length) fault\(s\) above; nothing was changed"}
    }
}

# `neom move check`
export def check [role: any] {
    let pending = chosen $role | where {|r| not (moved $r) }
    if ($pending | is-empty) { print "Nothing to move: 2.0 runs every role here that it can."; return }
    report (examine $pending)
    print $"Ready to move: ($pending | str join ', ')"
}

# The journals of the role's session in 2.0's store
def journals [role: string]: nothing -> list<path> {
    let dir = v2 | path join state sessions $role
    if ($dir | path exists) { ls $dir | get name | where {|f| $f ends-with .journal } } else { [] }
}

# When a wait of `seconds` is over; NEOMOON_MOVE_WAIT, in seconds, takes the place of each
def deadline [seconds: int]: nothing -> datetime { (date now) + (($env.NEOMOON_MOVE_WAIT? | default $seconds | into int) * 1sec) }

# What the new runs say: the conversation of the one that began, and the error of its turn
def answer [new: list<path>]: nothing -> record {
    for journal in ($new | sort-by {|f| $f | path parse | get stem | into int } | reverse) {
        let events = open --raw $journal | lines | each {|l| try { $l | from json } catch { null } } | compact
        let init = $events | where {|e| $e.type? == system and $e.subtype? == init }
        if ($init | is-empty) { continue }
        let result = $events | where {|e| $e.type? == result and $e.parent_tool_use_id? == null } | get -o 0
        return {id: $init.0.session_id?, result: $result}
    }
    {id: null, result: null}
}

# Wait until the new session answers: claude began (the init line of its stream), 2.0 looks after it (the
# heartbeat) and its first turn did not fail. A turn that takes longer than the wait counts as an answer
def await-answer [role: string, before: list<path>] {
    let beat = claude-dir | path join .services $role heartbeat
    let until = deadline 180
    loop {
        let said = answer (journals $role | where {|f| $f not-in $before })
        let beats = $beat | path exists
        let late = (date now) > $until
        if $said.id != null and $said.result != null and $said.result.is_error? == true {
            error make {msg: $"claude answered with an error: ($said.result.result? | default $said.result.subtype?)"}
        }
        if $said.id != null and $beats and ($said.result != null or $late) { return $said.id }
        if $late {
            let missing = if $said.id == null { "claude did not start (no init line)" } else { "no heartbeat: 2.0's program does not look after it" }
            error make {msg: $"($missing); see `systemctl --user status neomoon-v2-trial` and `journalctl --user -u 'neomoon-($role)-*'`"}
        }
        sleep 500ms
    }
}

# The socket the screens follow; the container that runs the services may still be starting them
def follow-start [role: string] {
    let until = deadline 60
    while not (ok podman exec (roles primary-name) claude-services start $"($role)-follow") {
        if (date now) > $until { error make {msg: $"($role)-follow did not start in (roles primary-name): `neom doctor`"} }
        sleep 1sec
    }
}

# End the old session of a role and start its 2.0 one. A failure on the way puts the old one back
def switch [role: string, force: bool] {
    if not $force {
        let work = busy ongoing (container $role) --own=($role != manager)
        if ($work | is-not-empty) {
            error make {msg: $"($role) is busy \(($work | str join ', ')\), so it was not touched: run `neom move` again once that ends, or with --force"}
        }
    }
    print $"($role): the old session ends"
    set-mark $role moving
    # a refused or failed restart may have left the old session running: it is then given back without force
    try {
        neom container restart $role --no-gate ...(if $force { [--force] } else { [] })
    } catch {|err| back-out $role $err.msg false }
    try {
        let carried = trial $role carry | complete
        if $carried.exit_code != 0 { error make {msg: $"its conversation could not be brought: ($carried.stderr | str trim)"} }
        let conversation = $carried.stdout | lines | where {|l| $l != "" } | get -o 0 | default ""
        rm -f (claude-dir | path join .services $role heartbeat)
        let before = journals $role
        print $"($role): starting on 2.0"
        neomoon say (v2 | path join state) $role $HELLO --from neomoon --role $role
        trial $role start
        follow-start $role
        let id = await-answer $role $before
        if $conversation != "" {
            print $"($role): (if $id == $conversation { 'it goes on with its conversation' } else { 'its old conversation could not be loaded, so it began a new one' })"
        }
    } catch {|err| back-out $role $err.msg true }
    set-mark $role switched
    print $"($role): runs on 2.0"
}

def back-out [role: string, why: string, force: bool] {
    print $"($role): ($why)"
    print $"($role): going back to 1.0"
    undo $role $force
    error make {msg: $"($role) stays on 1.0: ($why)"}
}

# Give a role back to its 1.0 container. `force` for one whose old session is known to have ended: what runs in its
# container then is no conversation
def undo [role: string, force: bool] {
    # with a bad generation too, where there is no other: a session left running would work beside the old one
    try {
        let gen = try { newest } catch { generations | last }
        ^($gen | path join bin neomoon) stop (v2 | path join state) $role
    } catch { print $"($role): no 2.0 session to stop" }
    # it holds the socket that the old session shows itself on, and would start again with its container
    let follow = claude-dir | path join .services $"($role)-follow" run
    if ($follow | path exists) {
        try { ^podman exec (roles primary-name) claude-services stop $"($role)-follow" } catch { print $"($role)-follow was not running" }
        rm -f $follow
    }
    rm -f (roles v2-mark $role)
    neom container restart $role --no-gate ...(if $force { [--force] } else { [] })
}

# The editor's containers get, or lose, the folders for the words to the moved roles. The services' container gets
# their Claude state when it has no 1.0 session that this would cut, and was not just restarted itself
def screens [changed: list<string>] {
    print "screens: the editor closes and comes back; a phone drops out for a moment"
    neom container restart editor
    # one that 2.0 has already gets them with a new sandbox. Its idle container has not got them: a slot given back gets a new one
    for s in (slots load | where {|s| slots on-v2 $s }) {
        if (slots role-key $s) != editor { ^podman rm --force --ignore $s.container | complete | ignore }
    }
    # the phone's gateway too writes those words
    for name in (slots load | get service | append neomoon-gateway | where {|n| slots on-v2 {service: $n} }) {
        try { service $name } catch {
            print $"($name) has no new sandbox \(why: above): what you say there to a moved role is lost until `service.py ($name)` works"
        }
    }
    if "manager" not-in $changed and (not (roles has-manager) or "manager" in (roles on-v2)) {
        neom container restart manager --no-gate
    }
}

# `neom move`
export def main [role: any, force: bool] {
    let roles_ = chosen $role
    let pending = $roles_ | where {|r| not (moved $r) }
    if ($pending | is-not-empty) {
        report (examine $pending)
        print "1/3 2.0 is built from this launcher (minutes the first time)"
        ^nix ...$NIX run $"(if ($ROOT | str starts-with /nix/store/) { 'path:' } else { '' })($ROOT)#neomoon-v2-add" -- $ROOT
        print "2/3 sign in; the old sessions still work"
        for r in $pending {
            trial $r login
            if not (signed-in $r) { error make {msg: $"($r) is not signed in; nothing was switched. Run `neom move` again"} }
        }
        print "3/3 the sessions move"
    }
    mut failed = null
    for r in $pending {
        $failed = try { switch $r $force; null } catch {|err| $err.msg }
        if $failed != null { break }
    }
    let switched = mine | where {|r| (mark $r) == switched }
    if ($switched | is-not-empty) {
        screens $switched
        for r in $switched { set-mark $r done }
    }
    if $failed != null { error make {msg: $failed} }
    if ($pending | is-empty) and ($switched | is-empty) {
        print "Nothing to move: 2.0 runs every role here that it can."
    } else {
        print $"Done. Say something on the tab of: ($roles_ | str join ', '). Back: `neom move back`"
    }
    for r in (stay) { print $"($r) stays on 1.0: 2.0 cannot run it yet" }
}

# `neom move back`
export def back [role: any] {
    let asked = if $role == null { roles v2-marked } else { [$role] }
    let fixed = $asked | where {|r| (declared $r) or ((mark $r) != null and (container $r) == null) }
    for r in $fixed { print $"($r): the host config declares `session.v2` or switched its container off: take that out and switch, then `neom container restart ($r)`" }
    let back_ = $asked | where {|r| $r not-in $fixed and (mark $r) != null }
    if ($back_ | is-empty) { print "Nothing to move back."; return }
    for r in $back_ {
        print $"($r): back to 1.0"
        undo $r true
    }
    screens $back_
    print "Done. What was said to the role on 2.0 is not in its 1.0 conversation."
}
