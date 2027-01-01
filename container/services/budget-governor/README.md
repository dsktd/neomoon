# budget-governor

Wakes the manager when it may start another agent and has one to start, and tells an idle operator of 2.0 its next
job. It starts nothing itself. No port.

Every minute (`BUDGET_INTERVAL`) `governor.py`:

1. reads usage-db's `forecast.json` (`forecast.py` is the one place that judges the week) for `slots`, how many agents may
   run at once, and for the projection and the real reset of the 7-day limit;
2. takes off the agents at work, of all roles: from `tasks/records`, and for a session that 2.0 runs from its stream
   (`container/session_agents.py`). An agent that only waits on a command of its own spends nothing and is not counted;
3. holds (0 free) while `host/status.json` says a game runs or less than 100 GB of disk are free;
4. writes `state.json` (the stage feed reads it) and a row of the table `governor` (Grafana's page Budget);
5. sends the alarm `budget` when more slots are free than the manager was told of and `tracker next` has an entry:

       +2 slots (the week ends at 77% as is); next: #7 Fix it
       {the `tracker next` entry as JSON, brief included}

   It is sent again every 15 minutes (`ASK_AGAIN`) while slots stay free and work is queued; an agent that starts
   gives the manager that time anew to fill the rest.

The operator gets the alarm `queue-next` (`queue-next: <id> (<prio>), <n> queued; ...`) with its top NEXT entry
(`:OWNER: mechanic`, which `tracker next` leaves out) when a slot is free, its session of 2.0 beats and its stream has
been quiet for 5 minutes and one `BUDGET_INTERVAL`, and no agent works on an entry it has DOING (`#<id>` or `task: <id>`).
An entry is named once and again after 4 hours (`named` in `state.json`). While the old container's watch names jobs
(its stamp `mechanic/watch-queue` is under an hour old) the governor does not. A session of 1.0 has no stream, so there
the watch alone names them.

An entry the user marked go-now (S on the board, `tracker go ID`) alarms within `BUDGET_GO_INTERVAL` (20 s), slots
or not, once (`go.json`). One `usage-limit` alarm says when the plan has a 5-hour window again.

Every `BUDGET_GO_INTERVAL` it also compares the cards of the board with those of its last look (`card_check`, `cards.json`) and
sends a role the alarm `board`, one for all changes, slots or not:

    card 350: answered; card WOW-99: new, to triage; read each with backlog task <number> --plain

- `given to you`: the card's owner is this role now;
- `answered`: a question of this role on it has an answer. When no role asked it, the card's owner is told;
- `new, to triage`: a new card has no owner. It goes to the operator for `neomoon` and `dotfiles`, else to the manager.

What a role did itself it is not told. Who did it is what `tracker list` says (`created_by`, `owner_by`, `by`): Backlog.md writes down
the role whose session ran the command (`nix/board.patch`), and no name is the user. The line has ids and no text of a card,
as any program on the host can write one. The first look only takes the cards as seen; later ones also tell what changed while the
service was down. A card that moved to another project (`WOW-99`) is known by its number. For a role that is off (its heartbeat is 10 minutes old) the news waits in `cards.json`, once per card, and what no
longer holds is dropped. A role gets at most one such line in 40 s and 20 in an hour, and a card is in at most 10 of them in a day;
the rest waits. Without the board there are none, as `tracker.org` does not say who changed an item.

An old usage sample stays good while no tokens were counted after it, as nothing was used. The governor is quiet, and
`state.json` says why (`quiet`), when there is no forecast or one over 10 minutes old (usage-db is down), when the transcripts count tokens more than 30 minutes
after the newest sample, or when the week ended. Use of the same account that leaves no transcript here (another host,
claude.ai) is not seen until the next sample.

`python3 governor.py once` runs one pass.
