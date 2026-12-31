# Upgrading

Steps a host takes when an update changes how it is configured. Newest first.

## The runner is gone

The role `runner`, its container `claude-runner` and `claude-runner-request` no longer exist. If this host had it
switched on, remove the container with `podman rm -f claude-runner`, and take `"runner"` out of
`programs.neomoon.roles` and any `roleSettings.runner`. What it wrote stays in `~/claude/.services/runner`; hand jobs
still in its `inbox/` to another session or delete them.

## Moving to 2.0

`neom move` comes with the Neomoon that has it, so a host is first brought to that, from any version. On the host:

1. Update the launcher as this host does it: with the home-manager module `nix flake update neomoon` in your
   configuration's flake; a launcher built from a local checkout needs only the new commits there.
2. Switch (`just home`, or `home-manager switch`). This installs `neom`, the starter's units
   (`docs/operating.md`, "Neomoon 2.0") and builds them, some minutes the first time. An option a switch no longer
   knows or warns about is in an entry below.
3. `neom host show` until the images are built and the containers recreated; then `neom doctor`.
4. `neom move check`, do what it lists, then `neom move`.

A version from before the names `neomoon` (files and units named `homun` or `claude-wrapper`) takes the same steps: the
switch keeps the old option names with a warning, and the renames below are not a condition of the move. It was not
tried on such a host.

A role of the host's own moves too, and sees less than before: read `docs/custom-roles.md`, "On 2.0", before step 4.

Not on NixOS: the sandbox needs user namespaces. Where the distribution restricts them
(`kernel.apparmor_restrict_unprivileged_userns`, Ubuntu 23.10 on), `neom move check` says so; allow them for this
host before moving.

## A role on 2.0 gets its guides and tools from the generation

Only for a host with a role on 2.0. The scripts, guides, plugin and tools of its session come from the newest generation, no
longer from the launcher, and one that was added before has none: after the switch and without step 1,
`neom container restart <role>` fails for such a role once its container is recreated, and its session runs on. On the host:

1. `neomoon-v2-add <launcher>`: its checkout, best before the switch, as the command that is there does it too. Without a
   checkout after the switch, with the folder that the failed restart names.
2. Switch.
3. `neom container restart <role>` for each role on 2.0, and `service.py` (`docs/operating.md`, "A service in 2.0") for each
   service there.
4. The links in `~/.local/state/neomoon-v2/<role>/roots` (`services/<name>/roots` for a service) keep the old tools from the
   garbage collector. Delete that folder only where step 3 went through: a session with its old spec cannot start without
   them. Never delete `generations/roots`.

Back to an older Neomoon: after the switch restart these roles before you add a generation. The older `neomoon-v2-add` does
not know what a session mounts, and after five more it removes the generation that the spec needs.

## Root's builds fetch from the other hosts too

Only for NixOS hosts with `programs.neomoon.hosts.<name>.packages`, and only if `nixos-rebuild` should use it: import
`inputs.neomoon.nixosModules.default` in the system's configuration and give it the same `programs.neomoon.hosts`
(`docs/host-packages.md`). Without it nothing changes.

## The LAN binary cache is gone

The `cache` service (harmonia behind the proxy at `/cache/`, its own signing key `neomoon-lan-1`) is removed.
Hosts get packages from each other through `programs.neomoon.hosts.<name>.packages` (`docs/host-packages.md`).

1. If a Nix config of yours names it (a substituter ending in `:8080/cache`, a `neomoon-lan-1` public key, a
   `netrc` entry for it), remove those lines and switch.
2. In the manager's container: `claude-services stop cache`, then delete `~/claude/.services/cache`, which
   holds the old secret key.

## The manager's session can be off

Nothing to do for a host that keeps it: its containers are planned as before. To let the mechanic run a host alone
(`docs/operating.md`, "A host without the manager's session"):

1. Let what the manager does come to an end, then set `programs.neomoon.manager = false;` and switch.
2. `neom container restart`: every container gets the new setting. It refuses while the manager works. The
   editors restart too, so open frames close.
3. `neom doctor`.

Back: remove the line, switch, `neom container restart`. The manager's session goes on where it ended.

## The home, status and issues pages are gone

Nothing to do. `http://127.0.0.1:8080/` is the index of the services; Neomoon's board and Grafana (`/graphs/`) show what
the pages did. The `status` service still writes `status.json`.

## The build wrapper is gone

A project flake that sources `container/buildlog/cargo-wrap.sh` in its devShell must drop that line.

## The manager's guide is loaded at its start, no longer from `~/claude/CLAUDE.md`

`~/claude/CLAUDE.md` was the manager's guide, and every other role read it too. The guide is now
`container/manager/CLAUDE.md`, put into the manager's prompt at each start, and the shipped `~/claude/CLAUDE.md` is a
few lines. An existing copy is never overwritten: once the manager runs the new image, replace yours with
`manager/CLAUDE.md` and keep only lines of your own.

## The editor's slots are a named table

Nothing has to be configured. Service directories, bus names, containers and state stay as they are.
What changes (`docs/emacs-next.md`, "The slot table"):

- The `stable` slot (`claude-neomacs`) now has promoted code by default. Once a good checkout exists
  (`bin/neomoon-promote`) it starts on it and takes no live reloads; until then it runs the live tree as before.
- A file `stable` made by hand in `claude-neomacs-b` still overrides it to promoted code. With it no slot takes
  live code and `live reload` is refused: remove the file.
- The image and the host's launcher must both be new (`neom container restart`): `editor/use` now holds `stable`
  or `dev`, which an older launcher or an older good checkout reads as stable.

## The iroh node's direct LAN path is one option

Only for a host that set it up by hand (`NEOMOON_IROH_PORT` and `NEOMOON_IROH_ADDRS` in
`~/claude/.services/neomoon-iroh/env`, and `neom port add <port>/udp --lan`); others change nothing.
Set the same port in home-manager and switch:

```nix
programs.neomoon.remote.iroh.port = 47614;
```

Then delete both lines from the service's `env` (a port there still wins, and a hand-written
address stays offered after the host's address changes) and recreate the Manager's container
(`neom container restart`). The `neom port add` is no longer needed. The host's firewall must allow
the UDP port as before (`docs/iroh-tunnel.md`, "A direct path on the LAN").

## Identity files only set the voice

A host's own identity file (`~/claude/.services/identities/<role>.md`, or the manager's
`identity_file`) replaces the shipped default, which also held working rules: they were lost with
it. The rules now live in files that every start appends (`container/<role>/CLAUDE.md` and
`container/playbook.md`), and the shipped defaults hold only the voice.

**Nothing is lost** if you have your own identity file and do nothing; rules in it that now
appear twice may be deleted. The shipped style words (short replies and the like) are part of the
default voice, so put them in your file if you want them.

The `identity` text of a host-local role file (option `roleSettings`) now reaches the manager
too; it was ignored there before. Check that text if you set one for the manager.

## A role's permissions follow the launcher

The mechanic's `~/.claude/settings.json` was copied once and never refreshed.
Now each container start rebuilds its permissions from the shipped file and, when there is one,
yours. If you edited the live file on the host by hand, put those rules in
`~/.config/neomoon/claude/<role>/settings.json` or the module's `claudeSettings.<role>` before the
update (docs/operating.md, "A role's Claude settings"); what was there is kept once as
`settings.json.prev`. The manager's stay as they are until you write such a file for it.

## Neomacs is the default editor

A host that never set `neomoon.neomacs` now gets Neomacs: at the next editor start (after
`neom container restart` or a switch that recreates `claude-emacs`) the shipped `claude-neomacs`
service is enabled and builds Neomacs and Mesa in its directory on its first start (long). GNU
Emacs stays the backup, and `neom editor use gnu` keeps it active. To stay on GNU Emacs only, opt
out before the restart:

```nix
programs.neomoon.neomacs = false;
```

(host config `"neomoon": {"neomacs": false}`). Only an explicit false turns it off; a container
made by an older launcher has no value and counts as on.

## Permission requests can be allowed in a popup on the host

Off by default, and nothing to do while it stays off: the manager's container gets two empty
read-only mounts at its next restart, and the doctor row "Allow verifier" reads `off`.

To turn it on: two user units, `neomoon-ask` (askd, the verifier) and `neomoon-sign` (the
popup), reached through those mounts (`docs/ask-sign.md`, "Running it"). Do the Wayland step
below first: the popup refuses to run while a container holds the compositor's own socket. Set
the option in your home-manager config:

```nix
programs.neomoon.allow = true;
```

Then on the host:

```nu
home-manager switch                  # builds neomoon-sign with neomoon-askd, installs and starts both units
neom container restart               # the manager's container gets /run/neomoon and /run/neomoon/ask
systemctl --user status neomoon-ask neomoon-sign   # both active (running)
neom doctor --all                      # the row "Allow verifier" must read: askd answers, its verdicts are read-only here
```

Use your own switch command in place of `home-manager switch` (a NixOS host that carries
home-manager: `nixos-rebuild switch`). Without the module, put `"allow": true` in the host
config and run `neom host systemd add allow` in place of the switch (it builds the two programs
into the flake's `deps` once, a few minutes).
`neom container restart` ends the manager's session (it resumes), so run it when no work is
running; the plan of that container changed, so any later recreate does the same.

If `neomoon-sign` is `failed` with exit status 4, a container could still make input on the
desktop: the unit's log says which check failed (`journalctl --user -u neomoon-sign`); fix it
(the Wayland step), then `systemctl --user restart neomoon-sign`.

To turn it off again: remove the option (or `neom host systemd del allow` and the config key).
The mounts stay and are empty, the doctor row reads `off`, and requests are allowed at the
terminal prompt only, as before.

## The containers' Wayland socket is a filtered one

The containers no longer get the compositor's own Wayland socket but one the compositor listens on
as a security context (`docs/operating.md`, "The containers' Wayland socket"). On the host, after
the update:

```nu
neom emacs                           # writes and starts the user unit neomoon-wayland, swaps the socket
neom container restart --with-editor   # drops the connections made on the old socket
neom doctor --all                      # the row "Wayland socket" must read: filtered
```

The helper `neomoon-wayland` comes with the home-manager module after a `home-manager switch`;
without the module the first launch builds it into the flake's `deps` (once, a few minutes).
A compositor without `wp_security_context_v1` gets no socket: the launch says so, and
`waylandUnfiltered = true` (the host config key `wayland_unfiltered`) brings the old behaviour
back, with what that costs.

## Home-manager options and user units renamed to `neomoon`

The module's options are now `programs.neomoon.*` (the same names below it: `enable`, `dir`,
`roles`, `roleSettings`, `ports`, `mounts`, `config`, `neomacs`, `autoFollow.*` and the rest; the
flake still exports `homeManagerModules.default`). The user units it installs are
`neomoon-host.service` and `neom-follow.service`/`.timer`; `neom host systemd add [session]` installs
`neomoon-host.service` and `neomoon.service`. Each new unit has `Conflicts=` on its old name, so the
two never run together.

**If you do nothing**, everything keeps working: every old option name is an alias of the new one,
and each one you set prints a warning at every switch ("The option `programs.homun.<x>` ... has been
renamed to `programs.neomoon.<x>`"). The switch replaces the module's old units by the new ones. A
unit installed by hand with `neom host systemd add [session]` keeps running under its old name
until you run that command again.

The two Emacs options are now `programs.neomoon.config` and `programs.neomoon.neomacs`. The doubled
`programs.neomoon.neomoon.*`, `programs.homun.neomoon.*` and `programs.homun.cockpit.*` paths are
aliases of them, each warning once. Rename `cockpit.config` to `config` and `cockpit.neomacs` to
`neomacs` in your own host files (for example `hosts/*.nix`). The host `config.json` is unchanged.

**To migrate**, in your home-manager config rename the attribute and switch:

```nix
programs.neomoon = {   # was: programs.homun
  enable = true;
  # every option as before, unchanged
};
```

The warnings stop. On a host where the units were installed by hand, run `neom host systemd add`
(and `neom host systemd add session` if you used it) to install the new unit, then
`systemctl --user disable --now homun-host.service` (and `homun.service`) and delete the old file
from `~/.config/systemd/user`. Commands that named the old units now name the new ones: `journalctl --user -u neomoon-host`,
`systemctl --user restart neomoon-host`.

## Image published as `ghcr.io/dsktd/neomoon`

CI pushes the image as `ghcr.io/dsktd/neomoon:<rev>` only, and the host pulls only that name.

**Nothing to do.** A host that sets `NEOMOON_IMAGE_REGISTRY` keeps pulling exactly that registry,
so point it at `ghcr.io/dsktd/neomoon`.

## State directories renamed to `neomoon`

The host's state moves from `homun` to `neomoon`: `~/.config/neomoon` (pin, `homun.toml`, roles,
report token), `~/.local/share/neomoon` (the module's default launcher clone, `live/`,
`reports.json`), `~/.local/state/neomoon` (`follow.json`, `host/`), `~/.cache/neomoon` (the `deps` link) and `~/claude/.services/neomoon` (merge queue,
live request). The XDG variables are honoured as before. The home-manager module now writes the pin,
the auto-follow marker and `roleSettings` under `~/.config/neomoon`, and the default
`programs.neomoon.dir` is `~/.local/share/neomoon`.

The launcher no longer moves the old directories: a host not yet moved renames each by hand (or
starts afresh).

The legacy files `~/.config/claude/mounts.nuon`, `ports.nuon`, `gpu` and `kvm` are no longer
imported into `homun.toml`. The old `neom cockpit` and `neom service add|del|show` are gone, and a unit installed under its old `homun`
name is no longer removed by `neom host systemd add` (see above).

## Permanent mounts and ports in home-manager (option `mounts`)

Mounts can now be declared in the host's home-manager config, like ports already could. Declared
mounts and ports come back at every start with no expiry; `neom mount show` and `neom port show`
mark them `(nix)`, and `neom mount del` and `neom port del` refuse them. `neom mount add` and
`neom port add` stay for temporary access. A declared port is no longer copied into the saved state.

**If you do nothing**, everything keeps working: mounts and ports added with `neom mount add` and
`neom port add` are kept as before.

**To migrate**, list what you have with `neom mount show` and `neom port show`, then move the ones
you want for good into the module's options:

```nix
mounts = [   # in the module's options
  { path = "/srv/data"; }                 # ro by default
  { path = "/srv/scratch"; mode = "rw"; }
];
ports = [
  { host = 8080; container = 8080; scope = "lan"; }
  { host = 5432; container = 5432; from = "host"; }
];
gpu = true;   # /dev/dri, and kvm = true for /dev/kvm
```

Before switching, drop the imperative copies (`neom mount del <path>`, `neom port del <spec>`):
after the switch `del` refuses a declared path or relay. A saved copy left behind is harmless (the
declared entry wins) but stays saved. The new mounts apply
at the next start of the manager's container (`neom container restart`).

## Role identities in home-manager (option `roleSettings`)

Role names, pronouns, emoji, colours and identity text can now be declared in the host's
home-manager config, in the module's option `roleSettings`. Each key is written as that role's
host-local file ([custom-roles.md](custom-roles.md)), so the containers read it unchanged.

**If you do nothing**, everything keeps working: hand-written role files and the identity files
under `~/claude/.services/identities/` are still read.

**To migrate**, move each role file's fields into the option and delete the file before switching
(home-manager will not overwrite a file it does not own; or switch with `-b backup`):

```nix
roleSettings = {   # in the module's options
  manager = { name = "Ada"; pronouns = "she/her"; emoji = "🧮"; colour = [ 240 200 90 ]; };
  mechanic = { name = "Wren"; pronouns = "he/him"; emoji = "🔧"; };
  # a custom role: the same fields as its old JSON file
  reviewer = { name = "Reviewer"; job = "Reviews open branches."; container = true; };
};
```

An `identity` text is put before the role's identity file, so set it only for a role that has
none. Then switch and run `neom container restart`, so each session starts with its new identity.

## The edge domain is a host config key (option `edgeDomain`)

The edge service (`file.share.*`, `page.share.*`, `test.*`) no longer has a built-in domain. It
needs `edge.domain` in the host config, written by the module's option `edgeDomain` (default
null). With it unset the edge is off: `claude-services send|publish|share ... on test` and
`edge ...` refuse, and the manager's guide does not mention it. A host that used the edge must set
it before the switch, or sends and shares stop working:

```nix
programs.neomoon.edgeDomain = "example.net";   # file.share.example.net, page.share.example.net, test.example.net
```

Then switch and run `neom container restart`, so the containers get `NEOMOON_EDGE_DOMAIN`. A
`~/claude/.services/edge/names` file still overrides single names.

Stopgap or alternative: while the containers have no `NEOMOON_EDGE_DOMAIN` (before the switch and
restart), the edge commands, the send gateway and the manager's guide read the first line of
`~/claude/.services/edge/domain` instead. It is a per-host file outside the repository, the same
path in every container; the environment variable wins when both are set, and with neither the
edge is off. The send gateway reads it at start, so restart the `send` service after creating it.

## Host help is gone

The live help channel (`neom help pair|open|wait|reply|resolve|list`, the gateway's `/help` route, the
`help` flag of an `allowed` line, `M-x neomoon-devices-pair-host`, the `help` alarm and the help cards of the
inbox) was dropped: hosts reach the maintainers through the report inbox (`neom-report`), as before. Launch
`neom` once on each host after the update. A host that was paired for help needs nothing else: an `allowed`
line that still names the `help` flag no longer parses and is logged and ignored, so delete it, and
`~/.local/share/neomoon/help/` holds an unused key that may go. Old thread files under
`~/claude/.services/help/` may be deleted.

## Environment variables read only as `NEOMOON_*`

Every environment variable with the old `HOMUN` prefix is gone: Neomoon reads and sets the `NEOMOON_*` name only
(`NEOMOON_IMAGE_REGISTRY`, `NEOMOON_DIR`, `NEOMOON_UPDATING` and the rest). A host or script that
still sets an old name must rename it to the `NEOMOON` prefix; nothing reads the old one.

## Editor slots and settings are in Nix (option `screen`)

`programs.neomoon.slots` and `programs.neomoon.editorNext` are gone, and so are `neom editor roles`, the files
`roles` and `stable` in a slot's service directory and the published `.services/editor/slots.json`.

**Before the switch**, change the options:

```nix
programs.neomoon.screen.slots = {
  stable.roles = [ "manager" "mechanic" ];   # was editorNext.stable
  dev.roles = [ "manager" "mechanic" ];      # was editorNext.dev
  scratch = { };                             # was slots = [ { name = "scratch"; } ]
};
```

Then switch and run `neom container restart`. A `roles` file written by hand is not read any more: declare those
roles, or the slot follows the manager alone. Only look-and-feel settings can be changed in the editor; give their
defaults in `screen.settings` and switch apps off with `screen.apps.disabled`. Other values a slot had saved are
ignored, and each project you had trusted asks once more.
