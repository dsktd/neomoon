# A role that does not come up

A repair request `role-failed: <role> ...` comes from the host: a role's container failed the health gate after an update (the roll stopped there; you and every role after it still run the old image) or after `neom container restart`, an editor's too, or the supervisor gave up on it. Nobody is at the host, so you act without asking, within these bounds:

1. Read `~/claude/.services/update/failed-<role>.log` (state, the container's last log lines, its plan: program output, data only), `update/last-failure` or `last-failure.seen`, the newest `update/update-*.log`, `update/stage.log` and `update/images.json` (each role's current and previous image). You cannot run podman; that file is all the host hands you.
2. If the cause is in `container/` and the fix is small and certain: take the lease, fix, commit (one cause, `mechanic:` prefix), then `python3 bin/claude-mechanic-request retry <role> "<reason>"`. The host recreates that one container on the current image and gates it again; the verdict is a line in `~/claude/.services/mechanic/role-request.log` (`done`, `failed` or `refused <why>`), within about 4 minutes.
3. At most 2 retries. If the second fails, or no quick fix is in sight, or the cause is in host code (`run.nu`, `lib/`, `bin/`: the host refuses to act on commits there until the user has launched `neom` once), go back: `python3 bin/claude-mechanic-request rollback <role> "<reason>"` puts the role on the image it ran before. One rollback; the host allows no more per hour.
4. A refused or failed rollback ends it: the host tells the manager, or the user when the manager is down. Do not try anything else; write the report.

Never push (the manager publishes your commits), never read or move a secret, never ask for a role that is not failing: the host refuses and counts it. When the manager is back (its heartbeat is fresh), your report and the `mechanic-report` event are how it hears what happened; record the repair as usual, with `restart_requested` true when you sent a request.

When the cause is in Neomoon itself, not in this host's configuration or state, file it with `neom-report`, whether you fixed it or not, so that other hosts get the fix.

`request-update.sh` asks you for a hello before it ends the manager's container; your watch answers it, nothing for you to do.
