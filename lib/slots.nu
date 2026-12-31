# The editor's slots, the one Nushell reader of screen.json (nix/screen.nix): a slot is {name, id,
# service, bus, container, code, roles} (and aliases). A switch writes ~/.config/neomoon/screen.json,
# which run.nu mounts read-only into the containers at /run/neomoon-screen.json; a host without the
# module runs on the shipped container/screen.json. The first slot is the default.

use hostcfg.nu

const SHIPPED = path self | path expand | path dirname | path dirname | path join container screen.json
export const MOUNT = "/run/neomoon-screen.json"

def services []: nothing -> path { $env.HOME | path join claude .services }

# The file a switch writes on the host
export def switched []: nothing -> path {
    $env.XDG_CONFIG_HOME? | default ($env.HOME | path join .config) | path join neomoon screen.json
}

# NEOMOON_SCREEN_JSON, else in a container the host's mounted one, else the switch's, else the shipped one
export def file []: nothing -> path {
    let host = if (hostcfg in-container) { $MOUNT } else { switched }
    [$env.NEOMOON_SCREEN_JSON? $host $SHIPPED] | compact --empty | where {|f| $f | path exists } | first
}

# The words that name a slot: its name, and the older ones
export def words [slot: record]: nothing -> list<string> {
    [$slot.name $slot.id $slot.bus ...($slot.aliases? | default [])] | uniq
}

export def load []: nothing -> list<record> { open (file) | get slots }

# The slot `word` names, or null
export def by-word [word: any]: nothing -> any {
    load | where {|s| $word in (words $s) } | get -o 0
}

export def names []: nothing -> list<string> { load | get name }

# The slot whose service directory is named `service`, or null
export def by-service [service: string]: nothing -> any {
    load | where service == $service | get -o 0
}

# The slot `editor/use` names, the first one for gnu or nothing
export def used []: nothing -> record {
    let word = try { open --raw (services | path join editor use) | str trim } catch { "" }
    by-word $word | default (load | first)
}

# The slot's role key on the host: `editor` for the first, `editor-<id>` for another
export def role-key [slot: record]: nothing -> string {
    if $slot.name == (load | first | get name) { "editor" } else { $"editor-($slot.id)" }
}

# Whether 2.0 runs the slot's daemon in a sandbox on the host (core/neomoon/sandbox/service.py)
export def on-v2 [slot: record]: nothing -> bool {
    (try { open --raw (services | path join $slot.service only) | str trim } catch { "" }) == "2.0"
}

# Whether the slot's container is kept up: the first always (the gateway runs there); another unless 2.0 runs
# the slot or its service, or the first's (which it follows, container/emacs-container.sh), carries a `disabled` marker
export def enabled [slot: record]: nothing -> bool {
    let first = load | first
    $slot.name == $first.name or not ((on-v2 $slot) or ([$slot.service $first.service] | any {|s| services | path join $s disabled | path exists }))
}

# {role, name} of each slot's container that is kept up
export def containers []: nothing -> list<record> {
    load | where {|s| enabled $s } | each {|s| {role: (role-key $s), name: $s.container} }
}
