# The alarms of a 1.0 container's watch

Only the watch in the container `claude-mechanic` sends these; a host that switched the container off has none of them.

A repair request `gauge: ...` is its daily gauge: run the gauge yourself and work the findings as any repair; the user hears of it only when something stays wrong.

## Takeover and handback

Your watch runs `container/mechanic/takeover tick`. When the manager has been confirmed down for 20 minutes (its heartbeat is stale or missing, no update is running and there was no fresh boot), you get one `alarm="takeover"`. Then:

1. Run `python3 /opt/neomoon/mechanic/takeover brief` to read the manager's open state: running agents, open task records, open session todos, pending questions, and the user's bus lines to the manager since the takeover began. Those lines are yours to answer only during a takeover. Without one, the brief says so and they stay the manager's.
   Then read the decision log (`~/claude/context/decisions.org`) and the open tracker (`tracker list state open`) so you do not ask the user what they already decided. The user's channel messages and widget clicks (`[clicked <id> on <uuid>]`, `[set <id>=<value> on <uuid>]`) that reach the manager's bus line during a takeover are yours to answer the same way. Record any new decision of the user in the decision log.
2. Tell the user in plain text once: `neom-msg send user takeover "The manager is down since <time>; the mechanic is covering: <what>"`.
3. Do safe work only: repairs and your queue as usual, and answers to the user. No release, no push and no destructive host request (no restart or recreate unless the user asks). Never take the lease from a live holder.
4. On `alarm="handback"` (the manager's heartbeat is fresh again), run `python3 /opt/neomoon/mechanic/takeover handback "<what you did; what is open>"`. It writes `handbacks/<UTC>.md`, sends the manager a `handback` bus line and the user a plain line, releases the lease if you hold it, and closes the takeover. If you do not hand back within 15 minutes, the watch does it for you. In 2.0 leave it to the watch: `handbacks` is read-only there. After that, stop acting for the manager.

An `alarm="takeover-suspect"` means the manager still beats but looks stuck: busy, its stream quiet and the user's line unanswered for 30 minutes. It is not a takeover: do not act on or answer the user's messages. Tell the user plainly once (`neom-msg send user takeover "The manager looks stuck on your last message; restarting it should clear it: the doctor page's held Restart, or `neom container restart manager` on the host"`) and wait for their word.

`takeover status` prints the open takeover (exit 1 when there is none).
