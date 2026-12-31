#!/usr/bin/env sh
# Ask the host to recreate this container on its current image, from inside it: mark start.sh
# (PID 1) with SIGUSR1, then stop everything else in the container, including the Claude it is
# running, so it exits 75 and the host runs `claude-update recreate`: claude-attach when a terminal
# is attached, else the supervisor (a headless session).
# Background jobs are woken again on reattach. This script usually runs from inside that Claude
# and so does not outlive the second kill, which spares PID 1 and this process only.
#
# It writes no request file: the signal and the exit code are the request. It brings no new code
# and builds nothing: the launcher is updated by a home-manager switch on the host, whose host
# service (neom-host) builds the image and rolls the containers itself. Only an image such a switch
# built while work was running here (an `update-ready` alarm) is taken by this recreate.
#
# Work in progress (claude-busy: running background agents, commands)
# stops it unless called with --force, which skips that check.
#
# The mechanic's session must be up (below), unless --force.
#
# Until entrypoint.sh has handed over to start.sh (installing Claude Code on a
# first start) there is no trap to mark: refuse rather than kill the installer.
force=
for a; do
	case "$a" in
		--force|-f|force) force=--force ;;
		full) echo "request-update.sh no longer updates: a home-manager switch on the host does; without arguments it recreates this container" >&2; exit 2 ;;
		*) echo "usage: request-update.sh [force|-f|--force]" >&2; exit 2 ;;
	esac
done
set -- $(tr '\0' ' ' < /proc/1/cmdline)
case "${2:-}" in
	*start.sh) ;;
	*) echo "The container is still starting (PID 1 is $*); try again shortly" >&2; exit 1 ;;
esac
# Debounce: a container that began under 60 s ago is still starting (its Claude has not opened
# the conversation yet, and killing it only restarts the whole start); force skips this.
if [ "$force" != --force ]; then
	up=$(( $(date +%s) - $(stat -c %Y /proc/1 2>/dev/null || date +%s) ))
	if [ "$up" -lt 60 ]; then
		echo "This container started ${up}s ago and is still starting; not recreating again (wait ~$((60 - up))s, or run again with --force)" >&2
		exit 1
	fi
fi
idle_or_exit() {
	[ "$force" != --force ] && command -v claude-busy >/dev/null || return 0
	# exit 1 with no output is a crashed probe (a traceback), not work in progress
	if work=$(claude-busy) || [ -z "$work" ]; then return 0; fi
	claude-services drain off
	printf '%s\n' "$work" "Work is in progress; run again with --force to recreate anyway" >&2
	exit 1
}
idle_or_exit
# The repair crew must be there before this container goes down: the heartbeat of the mechanic's session, in its
# container or on 2.0. Skipped where no mechanic has ever run.
beat=$HOME/claude/.services/mechanic/heartbeat
if [ "$force" != --force ] && [ -e "$beat" ] && [ $(($(date +%s) - $(stat -c %Y "$beat"))) -gt 600 ]; then
	echo "The heartbeat of the mechanic's session is over 10 minutes old: not recreating. Run again with --force to recreate anyway" >&2
	exit 1
fi
# The build queue's running job ends first (up to 10 minutes; --force: it is only noted, to run again after the
# restart). An agent may have started meanwhile, so work is asked for again
if [ "$force" = --force ]; then claude-services drain 0; else claude-services drain 600; idle_or_exit; fi
kill -USR1 1 && kill -TERM -1
