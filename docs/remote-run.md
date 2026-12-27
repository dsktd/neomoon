# Reading on another host (`on`)

A session runs a reading command on another of the user's hosts:

    on desktop journalctl --user -u neomoon-host -n 50
    on desktop systemctl --failed

The output and the exit code are the command's, and the transcript shows an ordinary command row
that starts with the host's name. Nothing on the other host can be changed this way: what is not
on its list is refused (exit 125, with the reason). To have something done there, ask that host's
roles, or the user.

## What may run

The list is in the code (`core/neomoon-run/src/read.rs`), by program, subcommand and option:
`journalctl`, `systemctl` (status, is-active, is-failed, is-enabled and the lists), `ps` with named
columns, `podman ps`, `ip` (addr, link, route, neigh), `df`, `free`, `lsblk`, `uname`, `uptime`,
`nixos-version`. Left out on purpose:

- file contents: `~/claude` is written by containers, so a link there could point at any file;
- `git`: it runs programs that a repository's own config names;
- `ps` columns with arguments, `systemctl show` and `cat`: they show the environment and command
  lines, where secrets are. `systemctl status` and the journal can still hold what a program wrote.

A command has no shell, no input and an almost empty environment, runs as the user in `/`, ends
after 30 seconds and is cut after 1 MB. Four run at once.

## How it is put together

`neomoon-run` (`core/neomoon-run/`, a user unit on each host, outside every container) has both ends.
A container's `on` asks the unit of its own host through the socket
`~/claude/.services/remote-run/sock`; the unit asks the other host's unit over iroh, end to end
encrypted, each host known by its public key. The other unit looks the key up in its own config,
checks the command and runs it. Its journal has every request: who, what, and how it ended
(`journalctl --user -u neomoon-run`).

- The key (`~/.local/state/neomoon/run/secret`) and the config (`~/.config/neomoon/hosts.json`) are in no
  container: a role can neither take the key nor let a host in.
- The socket reaches the other hosts of the config only, never its own: a container learns nothing
  new about the host it runs on.
- Any container of a host may ask. What it reads goes into that session, so into its model.
- The same unit carries the launcher's commits between hosts that have `commits` set (`docs/host-commits.md`).
- It has nothing to do with the phone's tunnel (`docs/iroh-tunnel.md`): no device, no gateway.

## Setting it up

On every host, off until it is named (home-manager):

```nix
programs.neomoon.hosts.desktop = {
  id = "<the desktop's id>";
  read = true;      # the desktop may read here; leave it out to only ask it
};
```

1. On each host: `nix run ~/claude/_tools/neomoon#neomoon-run -- id` prints its id, making its key the
   first time (the build takes some minutes). An id is public; it is left in
   `~/claude/.services/remote-run/id` too, where that host's roles can read it.
2. Name the other host's id in each host's config, with `read = true` where it may read, and switch.
3. Try `on desktop uptime` from a session.

Removing the entry and switching ends it. `on` alone names the hosts.
