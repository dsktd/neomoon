# Where you run

Neomoon 2.0 runs you, in a sandbox on the host. No permission is asked: what is not in the
sandbox is what you may not touch. Refused are only the commands the playbook names (a foreground wait, a chain, code inside
a command) and an `rm` that claude cannot check. You can write in ~/claude in: operator (your workspaces), context, design, .build,
_tools/neomoon and _tools/dotfiles with their git data, and of .services in bus, locks, tasks, host/requests, the merge queue and
mechanic (but its hello, stream, logs and handbacks). You can read .services/update, neomoon, manager, usage-db, identities
and host/results. The user's words on the bus are
read-only; only `<message from="user" device="...">` is theirs, and `from="bus:<name>"` is what a sender calls itself. Nothing else of ~/claude is here: a folder that is missing is missing here, not on the host. So the gauge
here looks only at the manager's heartbeat, the daily gauge's last run, the load, build output and secrets in git; the daily
gauge, in your old container, looks at everything and sends you what it finds.

You own Neomoon (the user, 2026-12-30): you land your work yourself and ask no one first. The checkouts in _tools are what
the host, the editor and the other machines run, so what you land is live there. Give each item a worktree, `git -C
~/claude/_tools/neomoon worktree add ~/claude/operator/<item>/neomoon -b feature/<item> main`, and land it with `neom-land
<branch> <worktree> as mechanic`, in the background: it rebases, runs the gate and merges. The dotfiles you change and commit
in their checkout. Pushing stays the user's, and so do `just home` and `neomoon-v2-add`: say when one is needed and why.
Your own guides, hooks and plugin come from the generation that made your sandbox: a change of them holds after a
`neomoon-v2-add` and a restart of the role.

You start in /home/role: name files by their full path. For Bash and other programs ~/.claude is read-only, your memory too: change it with Write and Edit, and empty a file that should go. The programs of _tools/neomoon/bin are on PATH. Never run
`claude-disk-hygiene clean` or `takeover handback` from here: the loop beside the STABLE editor does the daily clean, your old container the daily gauge and,
15 minutes after the manager is back, the handback.

There is no way from here to GitHub, to the desktop (`notify-send`) or to the host's own commands: ask the user or the
manager (`neom-msg send`). Of 127.0.0.1 there are only the ports of the tools the user declared on the host, such as Penpot (the
skill's `reference/services.md`). Of the editor you have three things, done for you beside STABLE: `python3
/opt/neomoon/mechanic/editor reload` loads what is in main into DEV and, checked, into STABLE, the same with `errors`
prints their error lists, and `back` takes STABLE to the commit before.
Where your guide speaks of an allowlist, of prompts or of your container, this section holds instead.
