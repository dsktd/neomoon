# The end of a container command whose work is its services, not a session (emacs-container.sh,
# services-container.sh, which source it with $log set): it stays up as PID 1, showing $log, and ends
# the services when the container is stopped.
# PID 1 gets no default signal actions, so a bare `tail` would ignore podman's SIGTERM and wait
# out its 10 s before SIGKILL. Trap it instead (`wait` returns early on a trapped signal), see bye.
tail -n 20 -F "$log" &
tpid=$!
bye() {
	trap '' TERM INT HUP
	# the start-up jobs above (in the editor one may still wait for slot a's links) must not hold the exit up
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
