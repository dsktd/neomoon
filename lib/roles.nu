# Roles. Shipped ones are a table each in roles/roles.toml in the checkout: the fields of the
# registry container/roles.json (built from them by bin/claude-roles build, for the readers inside
# the containers) plus `order` (their place in lists) and what the launcher builds a role's
# container from:
#   seat     {kind: container|box|pane|none, in, name, state}: where the role lives. A container's
#            `name` (default homun-<key>) and `state`, the directory of its Claude state under the
#            state root (default <key>; "" is the root itself). A `pane` is a session started in
#            the container of the role `in` names (container/start.sh with CLAUDE_ROLE=<key>).
#            A `box` seat is a container that runs one program and nothing of Neomoon's (see `box`).
#            `none` in a host's file switches off the container of a role whose session 2.0 runs.
#   session  how the session is launched (container/start.sh, through container/role-manifest.sh):
#            workdir (default @root), seed ({src, dst}: a file of the checkout copied to `dst`
#            once, when nothing is there yet; a role's Claude settings, `@state/claude/settings.json`,
#            are also brought up to date at every start, container/role-settings), mode (`terminal`, the default, or `headless`;
#            `neom role mode <key>` flips it live over this value), name (the session's plate,
#            default the key), model, settings (a settings file under container/, its @HOME@
#            filled in), identity (`agent`: the agent identity's text; else the role's own),
#            first_prompt (what a start says first; default: wait for the user), relay (run under
#            the compact relay), rotate (honour the session-rotate marker), recycle (false: an ended
#            idle session is not started fresh), boot_record (record each start and its timing
#            under .services/<key>), permission_mode (Claude Code's --permission-mode at every start,
#            terminal or headless: acceptEdits, auto, manual, dontAsk or plan; unset leaves its
#            default; a headless session denies every prompt, so it runs only what that mode allows
#            without one), shim_input (true: clients of the role's shim socket may say, interrupt,
#            approve and deny; false by default, so the socket only shows state), v2 (true: 2.0 runs the
#            session on the host, and the user's words to it lie where no container but the editor's
#            sees them, docs/operating.md), folders ([{path, mode, tools}], ro by default, `tools` puts it on PATH: what
#            2.0's sandbox of the role has beside its own folders; read by core/neomoon/sandbox/trial.py, only from the host-local file),
#            host_services (names of `host_services` in the host config: the ports that 2.0's sandbox of a role
#            that only this host has may reach; read likewise).
#   access   what the container reaches beyond ~/claude and its own state, all off by default:
#            gh (its own gh state), notify (the desktop notification socket), wayland (the host's
#            Wayland socket), cpuset (pinned to the host config's cpuset), secrets (ro|rw: the
#            user's secret inbox), volumes ([{name, at}] named volumes), read_state_of (other
#            roles' Claude state, read-only with the credentials hidden: a key mounts it at
#            /mnt/<key>-claude, {role, at: "@host"} at its host path), live_mounts (target of
#            `neom mount` and `neom port`), update (its exit 75 asks for a recreate; it takes
#            the request from inside and is told of a failed update), services (its container
#            runs the service supervisor).
#   wake     how the session is woken: channel ({plugin: a channel plugin of container/channels,
#            state: the directory of its token, env: {KEY: value}
#            exported for it, first_prompt: the first prompt once it is installed}) and watch
#            ([{kind: "script", cmd: a script under container/, log, needs: "channel"}], started
#            with the session and ended with it).
#   box      what a `box` seat is built from; it gets none of the base (no ~/claude, Claude state, bus
#            or host config): mounts ([{src, at, mode}], ro by default), secrets ([{name, at}], podman
#            secrets), env ({KEY: value}), release (a link, inside the box, to a Nix build) with program
#            (run as <release>/bin/<program>) and args, log (where the entry logs, default /tmp/box.log),
#            egress (host patterns the box may reach through its proxy container <name>-egress; none: no
#            way out) and host_ports (ports of the box that reach the host's, the only `from host` relays
#            it gets) and chat (the host path of a JSON-lines control socket that answers `chat`: the
#            role then has a chat route in the gateway, container/neomoon-gateway/boxchat.go).
#            Its network is the internal `neomoon-box-<key>`. container/box/run follows the
#            release link and restarts the program.
#   profile  what the editor's profile of the role says (docs/custom-roles.md, "Profile")
#   health   the shell command of the container's health check, none by default.
#   restart  "none" for no restart policy; by default podman restarts it on failure.
#   primary  true on exactly one shipped role, the one PRIMARY names (`claude-roles build` checks
#            it); a host-local file cannot set it otherwise (`load` refuses it).
# Paths in them start with @root (~/claude), @home or @state (the role's own state directory).
# Host-local roles: one <key>.json per role in ${XDG_CONFIG_HOME:-~/.config}/neomoon/roles/, never in
# the repo. A file whose key is a shipped role overrides that role's fields (name,
# pronouns, emoji, colour, identity, model, ...); any other key is a new role with the same fields.
# `"container": true` gives a new role its own container (short for `seat: {kind: container}`),
# started like the mechanic's (`neom container start <key>`) and with every `container restart`. The
# files are mounted read-only at /run/homun-roles, one at a time with links resolved (home-manager
# links them into the host store, which a container has not).

use hostcfg.nu

export const MOUNT = "/run/homun-roles"

const SHIPPED = path self | path dirname | path dirname | path join roles roles.toml

# The shipped roles: {key: <its manifest>}, in the manifests' `order`
export def shipped []: nothing -> record {
    let all = open $SHIPPED
    $all | columns | each {|k| {key: $k, order: ($all | get $k | get order? | default 1000)} } | sort-by order key
    | reduce -f {} {|r, acc| $acc | insert $r.key ($all | get $r.key) }
}

# Every role: the shipped manifests with the host's files laid over them, field by field (a record
# merges, a list or any other value replaces)
# Only roles/roles.toml names the primary (`primary = true`, exactly one): a host file that sets
# `primary` otherwise is refused with an error naming it.
export def load []: nothing -> record {
    let base = shipped
    let loc = local
    for k in ($loc | columns) {
        let f = $loc | get $k
        if ($f | describe | str starts-with record) and ("primary" in ($f | columns)) {
            let want = $base | get -o $k | get -o primary | default false
            if $f.primary != $want {
                let file = dir | path join $"($k).json"
                error make {msg: $"($file): refused: only roles/roles.toml names the primary role \(exactly one, now ($base | transpose k v | where {|r| $r.v.primary? == true } | get k | str join ', ')\); remove `primary` from this file"}
            }
        }
    }
    let primaries = $base | transpose k v | where {|r| $r.v.primary? == true } | get k
    if ($primaries | length) != 1 {
        error make {msg: $"roles/roles.toml must name exactly one primary role, found ($primaries | length): ($primaries | str join ', ')"}
    }
    $base | merge deep --strategy overwrite $loc
}

export def dir []: nothing -> path {
    ($env.XDG_CONFIG_HOME? | default ($env.HOME | path join .config)) | path join neomoon roles
}

# The user's own Claude settings for a role, laid over the shipped ones (container/role-settings)
export def claude-settings [key: string]: nothing -> path { dir | path dirname | path join claude $key settings.json }

# The local roles: {key: <its file's record>}
export def local []: nothing -> record {
    if not (dir | path exists) { return {} }
    ls (dir) | where name =~ '\.json$'
    | reduce -f {} {|f, acc|
        $acc | upsert ($f.name | path parse | get stem) (open --raw $f.name | from json)
    }
}

# The role the session and Neomoon open on. Its container is the one a bare `neom` attaches
# to, it is always enabled, and it is what CLAUDE_ROLE means inside a container that is not told.
export const PRIMARY = "manager"

# Whether the manager's container has its Claude session: the host config's `manager`, true without it.
# With `false` it runs only the services (container/services-container.sh; docs/operating.md, "A host
# without the manager's session")
export def has-manager []: nothing -> bool { (hostcfg value manager true) != false }

# The role a message or a terminal goes to when none is named: the manager, without its session the mechanic
export def speaker []: nothing -> string { if (has-manager) { $PRIMARY } else { "mechanic" } }

# The roles with a container of their own (kind container or box), in the manifests' order:
# [{role, kind, name, state (under the state root), manifest}]. `--off` adds those whose container the host config
# switched off (`seat.kind = "none"` over a manifest that names one): their session, on 2.0, still has its Claude state
export def seated [--off]: nothing -> list<record> {
    load | transpose role manifest | each {|r|
        let seat = $r.manifest.seat? | default {}
        let kind = $seat.kind? | default (if ($r.manifest.container? | default false) { "container" } else { "none" })
        {role: $r.role, kind: $kind, name: ($seat.name? | default $"homun-($r.role)"), state: ($seat.state? | default $r.role), manifest: $r.manifest}
    } | where {|r| $r.kind in [container box] or ($off and $r.kind == none and $r.manifest.seat?.name? != null) }
}

# Where `neom move` keeps that 2.0 runs a role here: a file per role, `moving`, `switched` or `done`, outside
# ~/claude, so that no container and no role can write it
def v2-moved []: nothing -> path { $env.HOME | path join .local state neomoon-v2 moved }

export def v2-mark [key: string]: nothing -> path { v2-moved | path join $key }

export def v2-marked []: nothing -> list<string> {
    if (v2-moved | path exists) { ls (v2-moved) | get name | path basename } else { [] }
}

# The roles whose session 2.0 runs on the host (the host config's `session.v2`, or moved by `neom move`), with or
# without a container of their own
export def on-v2 []: nothing -> list<string> {
    load | transpose role manifest | where {|r| $r.manifest.session?.v2? == true } | get role | append (v2-marked) | uniq
}

# The primary role's container: the one the port relays serve
export def primary-name []: nothing -> string {
    seated | where role == $PRIMARY | get -o 0.name | default claude-manager
}

# Left by `neom role enable <role>` (host-only config, never mounted)
export def marker [key: string]: nothing -> path { $env.HOME | path join .config claude $key }

# Does this host run the role? The primary always, and the one the user talks to; a host-local role by
# its file; a shipped one by its marker or the `roles` list of the host config
export def enabled [key: string]: nothing -> bool {
    $key in [$PRIMARY (speaker)] or $key not-in (shipped | columns) or (marker $key | path exists) or ($key in (hostcfg value roles []))
}
