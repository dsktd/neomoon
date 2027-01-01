# Nix packages between the user's hosts

What one host has built with Nix, the others fetch from it instead of building it again. Nothing is
uploaded anywhere: a host is asked while it is on, and what it does not have is built as before.

## What happens

- Nix on this host has one more binary cache for each other host, at a port of `127.0.0.1` (from 5180
  on, by name), written as `http://<host>.localhost:5180` so that Nix says which host it copies from. It is
  asked before `cache.nixos.org`, also when the two hosts are not on the same network.
- Behind the port is the unit `neomoon-run` (`docs/remote-run.md`), which passes the HTTP through a
  stream of its own iroh protocol to the same unit on the other host.
- There harmonia answers from the Nix store (the user unit `neomoon-store`, started by the first
  request, on a socket that only the user can open). It signs what it sends.
- A host that is off is given up after 5 seconds and not asked again for a minute. Until then `neomoon-run`
  answers as a cache that has nothing, so Nix says nothing and goes on.
- Where `neomoon-run` does not run (a fresh install before its first `just home`), nothing listens at the port:
  Nix tries once, warns and goes on.

Only the same package is found: both hosts at the same commits and the same `flake.lock`. A miss, of any
cache, is remembered by Nix for a minute (`narinfo-cache-negative-ttl`) instead of its usual hour, so that a host
that comes back, or has built the package since, is found again.

## The ready mark

Packages alone do not say when the other host has something worth fetching. For that a host can leave a mark: the
commits it runs, and that it has built this host's packages for them.

- **Written** by the user's own script, as Neomoon knows neither the user's configuration nor which host
  builds for which. It puts three files into `~/.local/state/neomoon/ready/`, a directory of the host's that no container
  gets: `dotfiles.bundle` and `neomoon.bundle`, the commits as git bundles, and `mark.json`, written last. The
  mark says what it likes; `neomoon-run` reads only `files.<name>.size` in it.
- **Fetched** by a command: `neomoon-run ready <host> <dir>` writes the three files into `<dir>`. It changes nothing else, and
  says why when it cannot: no mark, half a mark, `packages` not set, a host that is off. The caller checks what came and decides.

The request `ready` of `neomoon-run/1` carries it, for hosts with `packages` set on both ends: whoever may hand this host
packages to install may also say which. The unit runs no git for it and sends those files as they are. The command asks the
unit on `$XDG_RUNTIME_DIR/neomoon-run/sock`, not on the socket in `~/claude/.services/remote-run/`, where a container could
put one of its own and so hand this host code. On that one the request is refused.

## Between the host and its containers

The containers have a store of their own (the volume `claude-nix`). So that they do not build again what the
host has, every role's container sees the host's `/nix/store` and its database at `/host-store`, read-only, and Nix
there copies from it (`container/host-store.conf`): the host's Neomacs, for one, is copied and not compiled. Nothing runs
on the host for this. A path the host has not is fetched or built as before; the host does not take from the containers.

The database is a copy, `~/.local/state/neomoon/host-db`, made before every start of a container: Nix reads a
read-only store's database without its write-ahead log, which holds the host's latest builds. So what the host has
built since the last start of any container is not found there yet.

A container can so read all of the host's store, the values that a configuration writes into it too. A box
(`docs/custom-roles.md`) does not get it.

## The containers' programs

The programs a role's container needs are one package, the flake's `runtime`: the tools of
`container/tools`, python3, caddy, digest, tracker, neomoond, the scheduler channel, the gateway,
mmdr, mermaid-text and neomoon-iroh. It is built once, on the host, and the containers copy it from the host's store:

- The `neom` package (`nix run`, `fromStore`) depends on it, so a switch builds it. A checkout builds it
  before a start when the link `~/.cache/neomoon/runtime` (its GC root) is missing or of another commit;
  an uncommitted change does not count. `neom container plan` only reads it.
- The plan names it, `NEOMOON_RUNTIME=/nix/store/...`, so another runtime is a changed plan.
- At a container's start `container/runtime.sh` copies it and makes it the profile
  `/nix/var/nix/profiles/runtime`, which is on PATH before the default profile. The profile is shared by the
  containers, as the volume is: the one started last says which runtime it is.
- Without it (no host store, a failed build or copy) a container uses the image's programs and installs
  what is missing, as before.

The gateway and iroh services take its binary only when it was built from the source they run (a hash
of the sources in the package, `share/neomoon/`); else they build it themselves.

## Who may take part

A host is known by its id, as for everything `neomoon-run` carries. The same key signs the packages: the
id in base64 is the public key that Nix trusts here, so there is no second key to exchange. Its secret half
is in no container (`~/.local/state/neomoon/run/`).

- **What comes from the other host runs here**, installed like any package. Whoever controls that host can
  so run programs on this one. Set `packages` only between hosts you trust alike.
- **The other host can read the whole Nix store here**, once it knows a path's name. Values that a
  configuration writes into the store (a `local.nix`) are in it.
- The port has no password: every program on this host, and a container with the host's network, can read
  the other host's store through it.

## Setting it up

On both hosts, with the ids of `docs/remote-run.md`:

```nix
programs.neomoon.hosts.desktop = {
  id = "<the desktop's id>";
  packages = true;
};
```

Then a switch on both. Nix takes the setting from the user's `nix.conf`, so the user has to be one of
Nix's `trusted-users`.

A build as root (`nixos-rebuild`, `nixos-install`) does not read that file. On NixOS the flake's second
module sets the same for the whole machine; give it the same set of hosts, since the ports go by the names in it:

```nix
imports = [ inputs.neomoon.nixosModules.default ];
programs.neomoon.hosts.desktop = {
  id = "<the desktop's id>";
  packages = true;
};
```

The link itself stays the user's unit `neomoon-run`: root's builds find the other host only while that runs, so
not from an installer stick.

To try it: `curl http://desktop.localhost:5180/nix-cache-info` shows the other host's store, and
`journalctl --user -u neomoon-run` who fetched how much.
