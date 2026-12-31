#!/bin/sh
# role-manifest.sh: sourced with $role set (and $here, the directory of the registry, else
# /opt/neomoon). Reads how the role's session is launched from its manifest: the registry roles.json
# (built from roles/roles.toml; ROLES_FILE names another) with the role's host-local file
# (/run/homun-roles/<role>.json, lib/roles.nu) laid over it, a record merging and anything else
# replacing. One jq call sets, as m_<name>:
#   seat        container | pane
#   name model settings workdir identity mode prompt   of `session` (name defaults to the key)
#   seed_settings  the file under container/ that `session.seed` copies to the role's Claude settings, if it does
#   relay rotate recycle boot                          of `session`, true or false (recycle: true)
#   permission_mode  of `session`: Claude Code's --permission-mode for every start, terminal or headless
#   shim_input  of `session`: true lets clients of the shim socket say, interrupt, approve and deny (false)
#   v2          of `session`: true when 2.0 runs the session on the host (false)
#   services update                                    of `access`, true or false
#   chan_plugin chan_state chan_prompt       of `wake.channel`
#   chan_env    its env, one KEY=value a line
#   watch       the script watchers of `wake.watch`, one "needs|log|cmd" a line
#   local_identity   the `identity` text of the host-local file
# @root and @home at the start of a path are filled in. A role without a manifest gets the
# defaults: a container seat, its key as its name, everything else empty or false (the safe
# worker: no services, no update, no channel; start.sh puts it in ~/claude/<key> with a wait prompt).
m_reg=${ROLES_FILE:-${here:-/opt/neomoon}/roles.json}
m_loc=${NEOMOON_ROLES_DIR:-/run/homun-roles}/$role.json
m_jq='
def at: sub("^@root"; $home + "/claude") | sub("^@home"; $home);
((.[0][$r] // {}) * (.[1] // {})) as $m
| ($m.session // {}) as $s | ($m.access // {}) as $a | ($m.wake // {}) as $w | ($w.channel // {}) as $c
| {
    seat: ($m.seat.kind? // "container"),
    name: ($s.name // $r), model: ($s.model // ""), settings: ($s.settings // ""),
    seed_settings: (if $s.seed.dst? == "@state/claude/settings.json" then $s.seed.src // "" | ltrimstr("container/") else "" end),
    workdir: ($s.workdir // "" | at), identity: ($s.identity // ""), mode: ($s.mode // ""),
    prompt: ($s.first_prompt // ""),
    relay: ($s.relay // false), rotate: ($s.rotate // false), recycle: ($s.recycle != false),
    boot: ($s.boot_record // false), shim_input: ($s.shim_input // false), v2: ($s.v2 // false),
    permission_mode: ($s.permission_mode // ""),
    services: ($a.services // false), update: ($a.update // false),
    chan_plugin: ($c.plugin // ""), chan_state: ($c.state // "" | at),
    chan_prompt: ($c.first_prompt // ""),
    chan_env: ([$c.env // {} | to_entries[] | "\(.key)=\(.value | tostring | at)"] | join("\n")),
    watch: ([$w.watch // [] | .[] | select(.kind == "script") | [.needs // "", (.log // "" | at), .cmd] | join("|")] | join("\n")),
    local_identity: (.[1].identity? // "")
  }
| to_entries[] | "m_\(.key)=\(.value | tostring | @sh)"'
if [ -r "$m_loc" ] && m_out=$(jq -rs --arg r "$role" --arg home "$HOME" "$m_jq" "$m_reg" "$m_loc" 2>/dev/null); then
	:
elif m_out=$(jq -rs --arg r "$role" --arg home "$HOME" "$m_jq" "$m_reg" 2>/dev/null); then
	[ ! -e "$m_loc" ] || echo "role-manifest: $m_loc cannot be read; the $role starts without it" >&2
else
	echo "role-manifest: $m_reg cannot be read; the $role starts with the defaults" >&2
	m_out=
fi
m_seat=container m_name=$role m_model='' m_settings='' m_seed_settings='' m_workdir='' m_identity='' m_mode='' m_prompt=''
m_relay=false m_rotate=false m_recycle=true m_boot=false m_shim_input=false m_v2=false m_permission_mode= m_services=false m_update=false
m_chan_plugin='' m_chan_state='' m_chan_prompt='' m_chan_env='' m_watch='' m_local_identity=''
eval "$m_out"
# moved to 2.0 by `neom move` on the host
case " ${NEOMOON_ON_V2:-} " in *" $role "*) m_v2=true ;; esac
unset m_jq m_out
