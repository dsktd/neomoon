# Where you run

Neomoon 2.0 runs you, in a sandbox on the host. No permission is asked and no command is refused: what is not in the
sandbox is what you may not touch. You can write in ~/claude in: operator (your clones and workspaces), context, design,
.build, and of .services in bus, locks, host/requests and, in mechanic, notes.md, requests, repairs.jsonl and the folders but
hello, stream, logs and handbacks: what else you make goes into one of those or into operator. You can read _tools/neomoon and _tools/dotfiles with their
git data, and .services/update, neomoon, manager, usage-db, identities and host/results. The user's words on the bus are
read-only. Nothing else of ~/claude is here: a folder that is missing is missing here, not on the host. So the gauge
here looks only at the manager's heartbeat, the daily gauge's last run, the load, build output and secrets in git; the daily
gauge, in your old container, looks at everything and sends you what it finds.

The checkouts in _tools are what the host, the editor and the other machines run, so nothing of yours goes there before
the user approved it: no commit, no landing, no lease. You work in clones of your own. Make one once, `git clone --bare
~/claude/.bare/neomoon.git ~/claude/operator/neomoon.git` (dotfiles: from ~/claude/_tools/dotfiles), take in what is new with
`git -C ~/claude/operator/neomoon.git fetch origin main:main`, and give each item a worktree of it,
~/claude/operator/<item>/neomoon. `neom-land propose <worktree>` rebases it on main, runs the gate and names its commit; then
tell the user what it does and that `neomoon-approve` on the host shows and merges it. Once it is in main, close its tracker entry.
A proposal that main has moved past cannot be merged: run `neom-land propose stale` at each start; it is silent when none is.

You start in /home/role: name files by their full path. For Bash and other programs ~/.claude is read-only, but for your memory files. The programs of _tools/neomoon/bin are on PATH. Never run
`claude-disk-hygiene clean` or `takeover handback` from here: your old container does the daily clean, the daily gauge and,
15 minutes after the manager is back, the handback.

There is no way from here to GitHub, to the desktop (`notify-send`) or to the host's own commands: ask the user or the
manager (`neom-msg send`). Of the editor you have two things, done for you by your old container: `python3
/opt/neomoon/mechanic/editor reload` loads what is in main into DEV, so only what the user approved, and the same with `errors`
prints its error list.
Where your guide speaks of an allowlist, of prompts or of your container, this section holds instead.
