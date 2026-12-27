#!/usr/bin/env sh
# The command of the manager's container on a host that runs it without its Claude session (host config
# `manager = false`, run.nu): the services, which entrypoint.sh starts before this, and nothing else. The
# session's transcripts and state stay; it goes on when the setting is removed.
manager=$HOME/claude/.services/manager
# What a live session keeps up to date would read as one that runs, or that is at work
rm -f "$manager/heartbeat" "$manager/boot" "$manager/busy" "$manager/busy.txt" "$manager/session-running" \
	"$manager/stream/shim.sock" "$manager/../bus/manager/reader-ok" "$manager/../busy/status" "$manager/../busy/manager.json"
# The tasks that ended with the last container (start.sh asks this at a session's start)
python3 "$(dirname "$0")/neomoon-task" lost-alarm >/dev/null 2>&1 &
log=$manager/start-all.log
mkdir -p "$manager" && touch "$log"
. "$(dirname "$0")/hold-services.sh"
