# neom-emit.sh: the shell helper that puts an event on the Neomoon event log (`neomoond events
# emit`, see docs/state.md). Sourced by the producers:
#   . /opt/homun/neom-emit.sh
#   neom_emit <src> <kind> <key> [<data json>]   # in the background, returns at once
#   neom_emit_json '<{src,kind,key,data} json>'  # the same, the whole event as one JSON object
#   neom_emit_run <emit args...|->               # in the foreground (stdin for "-"): the engine of both
# The old paths of a producer stay as they are: an emit that fails (an old neomoond without `events`,
# the bus locked) is written once to $NEOMOON_EMIT_LOG (default ~/claude/.services/events/emit-failed.log;
# later failures stay silent while the file exists) and never changes the producer's exit code or output.

neom_emit_run() {
	neomoond events emit "$@" >/dev/null 2>&1 && return 0
	rc=$?
	log=${NEOMOON_EMIT_LOG:-${HOMUN_EMIT_LOG:-$HOME/claude/.services/events/emit-failed.log}}
	[ -e "$log" ] && return 0
	mkdir -p "$(dirname "$log")" 2>/dev/null &&
		printf '%s neomoond events emit failed (exit %s): %s\n' "$(date +%FT%T)" "$rc" "${1:-}" >"$log" 2>/dev/null
	return 0
}

neom_emit() {
	(neom_emit_run "$@" &) </dev/null >/dev/null 2>&1
}

neom_emit_json() {
	(printf '%s' "$1" | neom_emit_run - &) >/dev/null 2>&1
}

# The old names of the three, until step 13 of the rename plan
homun_emit_run() { neom_emit_run "$@"; }
homun_emit() { neom_emit "$@"; }
homun_emit_json() { neom_emit_json "$@"; }
