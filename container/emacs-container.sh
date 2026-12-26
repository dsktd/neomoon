#!/usr/bin/env sh
# The command of the editor slots' containers (lib/slots.nu; CLAUDE_ROLE=editor in all): the first
# slot's starts the emacs service (container/services/emacs, which runs only there), the claude-neomacs
# one and the gateway under its runit; another's (NEOMOON_SLOT=<id>) only claude-neomacs-<id>. It stays up as
# PID 1, showing its log.
export PATH=/nix/var/nix/profiles/emacs/bin:$PATH
slot=${NEOMOON_SLOT:-a}
neo=$HOME/claude/.services/claude-neomacs
if [ "$slot" = a ]; then log=$HOME/claude/.services/emacs/log; else log=$neo-$slot/log; fi
mkdir -p "$(dirname "$log")" && touch "$log"
# The first slot's container: everything the editor runs besides the other slots' daemons
start_a() {
	# GNU Emacs is the backup: off while its `disabled` marker is there (`neom editor use gnu` removes it)
	[ -e "$HOME/claude/.services/emacs/disabled" ] || { claude-services start emacs || echo 'emacs-container: the emacs service did not start' >&2; } &
	# The Neomacs daemon runs here too (its `only` file), beside GNU Emacs: only this
	# container may write approve/answers/, so only here can its approvals be delivered. The shipped
	# copy follows host config neomoon.neomacs (NEOMOON_NEOMACS; the older names are those of a container
	# created before the rename); a host's own copy is left alone.
	# Default on: only an explicit 0 or false (host config neomoon.neomacs = false) turns it off; an
	# empty value (a container from an older launcher) counts as on.
	use_neomacs=${NEOMOON_NEOMACS:-${NEOMOON_COCKPIT_NEOMACS:-}}
	case $use_neomacs in 0 | false) use_neomacs= ;; *) use_neomacs=1 ;; esac
	# A first start may come before the manager's container installed the shipped services
	[ -n "$use_neomacs" ] && [ ! -d "$neo" ] && claude-services install-bundled
	if [ -e "$neo/.from-wrapper" ]; then
		if [ -n "$use_neomacs" ]; then rm -f "$neo/disabled"; else : >"$neo/disabled"; fi
	fi
	# Slot b (claude-neomacs-b, the development slot while a is active) follows slot a; its own
	# container (claude-emacs-b) starts it
	if [ -e "$neo-b/.from-wrapper" ]; then
		if [ -e "$neo/disabled" ]; then : >"$neo-b/disabled"; else rm -f "$neo-b/disabled"; fi
	fi
	# So does an added slot, from here too: with the marker the host creates no container for it
	for d in "$neo"-*; do
		[ "$d" != "$neo-b" ] && [ -f "$d/only" ] || continue
		if [ -e "$neo/disabled" ]; then : >"$d/disabled"; else rm -f "$d/disabled"; fi
	done
	[ -e "$HOME/claude/.services/claude-neomacs/disabled" ] || claude-services start claude-neomacs >/dev/null 2>&1 &
	# The remote Neomoon's gateway, once a device was added (its `disabled` marker gone), or
	# declared: host config remote.gateway (NEOMOON_GATEWAY, run.nu) 1 enables it, 0 disables it;
	# unset leaves the marker as `neom device add|del` or the user left it
	gw=$HOME/claude/.services/neomoon-gateway
	case ${NEOMOON_GATEWAY:-} in
	1)
		# not installed yet: the directory alone may be state (pair/, the host unit's apk/), and the
		# first install would copy the shipped marker back over the rm below
		[ -e "$gw/run" ] || claude-services install-bundled
		rm -f "$gw/disabled"
		;;
	0) [ ! -d "$gw" ] || : >"$gw/disabled" ;;
	esac
	[ -e "$gw/disabled" ] || claude-services start neomoon-gateway >/dev/null 2>&1 &
	# The phone notifier runs only here (its `only` file), where approvals can be answered
	[ -e "$HOME/claude/.services/ntfy/disabled" ] || claude-services start ntfy >/dev/null 2>&1 &
}
# Another slot's container: only its own daemon, once the first slot's container has built the links
# (its run does, in the first's directory, once). An added slot's service is slot b's generic `run`,
# copied into its directory at each start; like b it follows the first's `disabled` marker
start_other() {
	dir=$neo-$slot
	(
		if [ "$slot" != b ]; then
			until [ -e "$neo-b/run" ]; do sleep 5; done
			mkdir -p "$dir" && cp -f "$neo-b/run" "$neo-b/only" "$dir/" || exit
			if [ -e "$neo/disabled" ]; then : >"$dir/disabled"; else rm -f "$dir/disabled"; fi
		fi
		[ -e "$dir/disabled" ] && exit
		until [ -e "$neo/bin" ]; do sleep 5; done
		claude-services start "claude-neomacs-$slot"
	) >/dev/null 2>&1 &
}
if [ "$slot" = a ]; then start_a; else start_other; fi
# PID 1 gets no default signal actions, so a bare `tail` would ignore podman's SIGTERM and wait
# out its 10 s before SIGKILL. Trap it instead (`wait` returns early on a trapped signal), see bye.
tail -n 20 -F "$log" &
tpid=$!
bye() {
	trap '' TERM INT HUP
	# the start-up jobs above (one may still wait for slot a's links) must not hold the exit up
	kill $(jobs -p) 2>/dev/null
	# every running service is stopped at once, in parallel: TERM to its group (Emacs's
	# kill-emacs-hook runs), KILL after a 1 s grace; PID 1 leaves after 2.5 s at most
	pids=
	for s in $(claude-services list 2>/dev/null | awk '$3 == "running" { print $1 }'); do
		CLAUDE_SERVICES_STOP_WAIT=1 claude-services stop "$s" >/dev/null 2>&1 &
		pids="$pids $!"
	done
	n=0
	while [ $n -lt 25 ]; do
		alive=
		for p in $pids; do kill -0 "$p" 2>/dev/null && alive=1; done
		[ -z "$alive" ] && break
		sleep 0.1
		n=$((n + 1))
	done
	exit 0
}
trap bye TERM INT HUP
while kill -0 "$tpid" 2>/dev/null; do wait "$tpid"; done
