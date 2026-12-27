# The editor's slots, the one Nushell reader. A slot is {name, id, service, bus, container, code}
# (and aliases): the shipped ones are container/editor-slots.json, more come from the host config
# key neomoon.slots, a list of {name, code} (code: live, the default, or promoted). Service, bus and
# container are derived from the name. On the host the table is the shipped one plus the host
# config, never a file under ~/claude, which every container can write and the host makes
# containers from. In a container it is the shipped one plus the names and codes of the published
# ~/claude/.services/editor/slots.json (`publish`). The first slot is the default.

use hostcfg.nu
use store.nu

const SHIPPED = path self | path expand | path dirname | path dirname | path join container editor-slots.json
const RESERVED = [gnu all live editor emacs none active good log servers use]

def services []: nothing -> path { $env.HOME | path join claude .services }

# The words that name a slot: its name, and the older ones
export def words [slot: record]: nothing -> list<string> {
    [$slot.name $slot.id $slot.bus ...($slot.aliases? | default [])] | uniq
}

# Why `entry` cannot join `slots`, or null
def refusal [entry: any, slots: list<record>]: nothing -> any {
    let name = try { $entry.name } catch { null }
    let code = try { $entry.code? | default live } catch { live }
    if ($name | describe) != string or $name !~ '^[a-z]([a-z0-9-]{0,22}[a-z0-9])?$' {
        $"'($name)' is not a slot name: 1 to 24 of a-z, 0-9 and -, a letter first, no - last"
    } else if $name in $RESERVED or ($slots | any {|s| $name in (words $s) }) {
        $"the slot name '($name)' is taken"
    } else if $code not-in [live promoted] {
        $"slot ($name): code is live or promoted, not '($code)'"
    }
}

# The table: the shipped slots, then the added ones
export def load []: nothing -> list<record> {
    let inside = hostcfg in-container
    let added = if $inside {
        store json load (services | path join editor slots.json) []
    } else {
        hostcfg load | get -o neomoon | default {} | get -o slots | default []
    }
    mut slots = open $SHIPPED
    for e in (try { $added | each {|x| $x } } catch { [] }) {
        let why = refusal $e $slots
        if $why != null {
            if $inside { continue }
            error make {msg: $"host config neomoon.slots: ($why)"}
        }
        let n = $e.name
        $slots = $slots | append {name: $n, id: $n, service: $"claude-neomacs-($n)", bus: $n, container: $"claude-emacs-($n)", code: ($e.code? | default live)}
    }
    $slots
}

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

# Whether the slot's container is kept up: the first always; another unless its service, or the
# first's (which it follows, container/emacs-container.sh), carries a `disabled` marker
export def enabled [slot: record]: nothing -> bool {
    let first = load | first
    $slot.name == $first.name or not ([$slot.service $first.service] | any {|s| services | path join $s disabled | path exists })
}

# {role, name} of each slot's container that is kept up
export def containers []: nothing -> list<record> {
    load | where {|s| enabled $s } | each {|s| {role: (role-key $s), name: $s.container} }
}

# Write the table where the containers' readers look for added slots
export def publish []: nothing -> nothing {
    load | store json (services | path join editor slots.json)
}
