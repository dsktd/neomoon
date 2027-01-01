# The launcher's commits between the user's hosts

Each host has its own launcher checkout and a mechanic that lands on it. With this, what lands on one
host is on the main of the others a few minutes later. GitHub stays the public copy: nothing here
reads or writes it.

## What travels

A host offers the others, where it has them:

- `main` of its launcher checkout, which they take in (below);
- the branch checked out in its dotfiles, `~/claude/_tools/dotfiles`. Nothing here takes it in: it waits in `hosts.git` as
  `refs/dotfiles/<host>` for the user's own command that switches a computer, which merges it from there.

A host without such a checkout, or with an older Neomoon, offers `main` alone.

## What happens

Two services of the manager's container do it on every host:

- `host-commits`, the link, has the socket of the host's unit. It serves what this host offers to the others, and every
  2 minutes it fetches theirs into a bare repository of its own, `~/claude/.services/host-commits/hosts.git` (`refs/heads/<host>`),
  which it makes anew at each start. Of the two checkouts it only reads objects and those commits: git never runs in
  them, so nothing that its config or hooks name is run. 2.0 can run it (`docs/operating.md`, "A service in 2.0").
- `take-in` has no part in the link. After each fetch it brings what is new into `refs/remotes/hosts/<host>` of the
  checkout and takes it in with `bin/neom-land take <host>`, through the lease and the gate of any landing. The gate runs
  code of the other host, which is why this is a service of its own. 2.0 can run it too, and gives the gate a sandbox of its own.

What comes of it:

- the other host is only ahead: main goes forward to its commit;
- both have landed something: one commit `join <a> and <b>` with both mains as parents. It names no
  host and has the later commit's time, so two hosts that join at the same moment make the very same
  commit. The plugin version becomes one more than the higher of the two;
- a host that is off or asleep is asked again at the next round. Nothing is lost by waiting.

What the two mains had in common is the newest commit over there whose tree main has had too, else
their common ancestor. A publish on GitHub is a squash, so a host that followed one shares no history
with the others: the first join finds the published tree and needs no preparation.

When a join brings editor code (`container/emacs-next/`), the mechanic gets one wake that names those
commits, and loads them live. Any other join wakes nobody. Compiled programs and host code reach a host at its next switch, as with its own commits.

## A conflict

The host that landed last resolves it: both can tell from the two commits, so nobody has to agree and
it is not done twice. Main stays as it was on both.

- On that host the mechanic is woken (`join: conflict with <host>: ...`, with the files). The half-done join is in
  `~/claude/operator/joins/<host>/neomoon` on the branch `join/<host>`: it resolves, commits and lands the branch
  as any other. Landings meanwhile go on as usual.
- The other host says `<host> landed last and resolves it` in `state.json`, and goes forward to the result.

A join that merges but fails the gate goes the same way. If the resolving host stays off, the other
one's mechanic may do it on the user's word: `git merge hosts/<host>` in a worktree of its own, on a branch
`join/<host>`, landed with `neom-land`.

`~/claude/.services/take-in/state.json` has the last answer for each host, its `log` every change,
and `git log main..hosts/<host>` what has not come in. `state.json` of `host-commits` says when a host was last
fetched, and why a fetch failed.

## Who may take part

The user's unit `neomoon-run` (`docs/remote-run.md`) carries it, encrypted end to end over iroh, each
host known by its public key. Its key and its config are in no container, so a role can neither let a
host in nor pose as one. The unit only passes bytes on: git runs in the containers at both ends, never
on the host, because containers write the repository and its config. A host is shown those two branches and no
other. It can only read here; nothing is pushed.

What a host with `commits` lands is taken in here after the gate and then runs here, without anyone
reading it first. The dotfiles' commits reach the user's computer when they update it. So set it only between hosts
whose roles you trust alike.

## Setting it up

On both hosts, with the ids of `docs/remote-run.md`:

```nix
programs.neomoon.hosts.desktop = {
  id = "<the desktop's id>";
  commits = true;
};
```

Then a switch. It needs a launcher checkout (`~/claude/_tools/neomoon`); a host installed from the Nix
package has no commits to share. Without the flag on both hosts nothing travels.
