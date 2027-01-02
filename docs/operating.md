# Operating Neomoon

Commands run on the host to run and inspect Neomoon: the doctor, roles, session mode,
configuration, transcript renderers, mounts and ports, `neom-report`. Custom roles are in
[`docs/custom-roles.md`](custom-roles.md), the host terminal in [`docs/host-term.md`](host-term.md), the host signer of permission
requests (`neom sign`) in [`docs/ask-sign.md`](ask-sign.md),
updates and the host service in [`docs/updates.md`](updates.md).

## Operating it

Run these on the host. `restart`, `stop` and `undo` name the work they cut (an agent's turn, its subagents and background
commands, a held deploy lock) and ask `Go on? [y/N]`; without a terminal they refuse, and there is no `--force`.
`mount del` and `port del` refuse while work is running unless `--force` is added. Do not add `--force`
without the user's say-so.

| Task                                                                      | Command                                     |
| ------------------------------------------------------------------------- | ------------------------------------------- |
| What runs, in which version, and what is wrong                            | `neom`                                      |
| Start again all that runs an older version than the newest                | `neom restart`                              |
| Start again what is named                                                 | `neom restart <name> ...`                   |
| Stop it until it is started; start it                                     | `neom stop <name>`, `neom start <name>`     |
| Back to the version before, until the next restart                        | `neom undo <name>`                          |
| Follow its log                                                            | `neom log <name>`                           |
| Start the containers of this host                                         | `neom start`                                |
| Follow an agent and write to it from this terminal                        | `neom talk [<name>]`                        |
| A shell in its container                                                  | `neom talk [<name>] --shell`                |
| Print one role's container plan as plain lines, to diff                   | `neom container plan [<role>]`              |
| Limit the role containers' CPU, now, no restart (or show it)              | `neom cpu [full\|half\|low\|<N>\|<CPUSET>]` |
| Check the health of every container, service and component                | `neom doctor [--all] [--json]`              |
| Print the launcher's commit and date, and whether it is the published one | `neom --version` (`-V`)                     |

A name is an agent's name or role key (`manager`), an editor slot (`stable`, `dev`; `editor` is all of them), a service
(`errwatch`), `phone` for the gateway, or `services` for the manager's container with the services in it. Case does not matter, and
the start of a name is enough when it is the only one.

`neom restart` waits until each thing answers and says what runs then: a container when its health check passes, a session when it
has stayed up for 10 seconds and 2.0 looks after it (nothing is said to it, as that would cost a turn), a service by its own check.
What does not answer goes back to the version before: a session or a service of 2.0 to the generation it ran, a container to its
previous image, and a service that was only now handed over to its container. Without a name it also hands the services of the
manager's container and the phone's gateway to 2.0, once the agent you talk to is there.

`neom undo` of something on 2.0 starts it from the newest good generation older than its own; `neom undo stable` loads the
code before the last load; of a container it is the previous image. The next `neom restart` takes the newest again. A
service that runs in a container has the version of that container.

## CPU limit

`neom cpu <mode>` (host only) limits the CPU of the role containers (manager, mechanic and the
other seated roles; never the editor's container, whose slowness is what the limit protects) in
the cgroup, at once and without a restart: `podman update` on each running container. A build
that starts at a bad time is answered with `neom cpu half` or `low`, and `neom cpu full` after it.

| Mode             | Effect                                                                                             |
| ---------------- | -------------------------------------------------------------------------------------------------- |
| `full`           | no quota, the boot cpuset (config key `cpuset`; all CPUs for a role that has none), default weight |
| `half`           | a quota of half the host's CPUs (rounded up)                                                       |
| `low`            | a quota of 2 CPUs and a low weight (`--cpu-shares=256`), so anything else wins a busy CPU          |
| `N`              | a quota of N CPUs (at most the host's)                                                             |
| `0-7`, `0,2,4-5` | pinned to those CPUs, no quota                                                                     |

`neom cpu` without a mode prints the mode and each running container's limit as podman reports it.
The mode is kept in `~/.config/claude/cpu` (absent: `full`), so a container created later starts
with it; the `cpuset` boot default stays what `full` means. While a game runs (below) the host service holds the
containers at `low` and returns to the chosen mode when the game is over: one check at each supervise tick (30
s) in `bin/neom-host`, which only runs `podman update` when the mode in force or the set of
running containers changed. The doctor row `host.cpu` shows the mode in force in one line.

A host that plays games says so in its module:

```nix
programs.neomoon.games = {
  enable = true;             # default: false, nothing is looked for
  allow = [ "MyGame.exe" ];  # programs the list misses, by file name
  deny = [ ];                # programs that are no game, whatever the list says
};
```

Once a minute (every second tick) the host service then compares the programs running on this host with the list of
games that comes with arRPC (`bin/neom-games.mjs`, `lib/games.nu`). Only arRPC's process scan is used: its server, which would open ports and
take Discord's socket, never runs, and nothing leaves the host. The answer is `game` in
`~/claude/.services/host/status.json` (`{running, name, ts}`; null where it is off), the one signal that the CPU limit and
the budget governor read. A look that fails counts as no game, and the row `host.cpu` warns.

Each role's container (not the editors') may take at most 60 % of the machine's memory, and 2 GB of
swap: a build that wants more is killed inside it, and the desktop goes on. The module's option
`memory` (key `memory` of `config.json`) sets another limit, such as `"12g"`, or `"none"`; it holds from the
container's next start.

## Version

`neom --version` (also `-V`) prints the launcher checkout's commit (12
characters) and date, then `matches the pin` when it is the commit the host follows
(`lib/pin.nu`), `pin is <rev>` when it is not, so a stale host copy shows, or `pin unknown` where
no pin file exists, as inside a container. It works on the host and in a container.

## Doctor

`neom doctor` runs one check per container, host fact, service and component and prints those that
warn or fail, grouped by area (Containers, Host, Services, Neomoon, Roles, Data), with the key facts
and one line of what to do, then a count line. `neom doctor --all` lists every check, `ok` and
`unknown` too. It exits 1 when a check fails; `neom doctor --json` prints every check as one object. The checks are `container/neom-doctor`, so the
same list is `neomoon-doctor` inside a container and Neomoon tool `doctor_get`. Neomoon's
view `neomoon-health-doctor` runs `neomoon-doctor json` and shows the checks that are not ok as the stage scene `doctor`.
A
section of the script that throws is one failing `doctor.<section>` row, never an empty answer. What only the host can see (the
containers' state, image and restarts, the service itself, the units, lingering, the disks) is written by the
host service to `~/claude/.services/host/status.json` at every supervise tick; without that file
those rows read `unknown`. Start troubleshooting here.

## The containers' Wayland socket

A container with a display (the editor's, and a role whose manifest says `wayland = true`) mounts
the directory `$XDG_RUNTIME_DIR/claude-wayland.d` at `/run/claude-wayland.d`, read-only (a client
connects through a read-only mount; nothing in a container can put a socket of its own there), and
draws on `wayland-0` in it. That socket is never the compositor's own: a client of the compositor's socket
may bind the virtual pointer and keyboard, screen copy, input method and the other privileged
protocols, so any program in the container could make input on the desktop (hold Allow on a host
prompt) and read the screen. Instead the user unit `neomoon-wayland` (written and started by the
launcher at each launch, `lib/wayland.nu`; the helper is `core/neomoon-wayland`, from the flake's
`deps` or the module's packages) asks the compositor to listen there as a security context
(`wp_security_context_v1`, sandbox engine `podman`, app id `neomoon`). The compositor then treats
every client that connects as sandboxed and hides those protocols from it; niri and sway do.

- The unit holds the context open for as long as it runs and restarts itself when the compositor
  went away, so a compositor that comes back under the same socket name needs no launch. A launch
  from another login rewrites the unit for that session's socket. The socket is replaced inside the
  mounted directory, so running containers see the new one without a recreate; `neom emacs` still
  recreates the editor's container when its mount is stale (the runtime directory was recreated).
- The compositor's socket is the shell's `WAYLAND_DISPLAY`; where that is unset or gone (a launch over
  SSH, a unit started before the login) it is the one in the user's systemd environment, else the newest
  `wayland-*` socket in `$XDG_RUNTIME_DIR`.
- It fails closed: a compositor without `wp_security_context_manager_v1` (the helper exits 3 and
  the unit stays down), a missing helper or a unit that does not come up leave **no** socket, and
  the launch logs why. The containers then have no display; the phone still
  works.
- `wayland_unfiltered: true` in the host config (the module's `waylandUnfiltered`) is the opt-out:
  the compositor's own socket is hard-linked there, as before. Only for a compositor without the
  protocol, and never together with a host prompt that confirms by pointer or key.
- The doctor row `neomoon.render` (host only) warns when the compositor (found by name in `/proc`) draws in software: swrast/llvmpipe/softpipe in its memory maps, or LLVM loaded and no `/dev/dri` fd. It names the GPU driver, the distro, whether the binary is from `/nix/store` and the fix, and offers `neom-report`; nothing is filed on its own.
- The doctor row `neomoon.wayland` lists the globals behind the socket from inside a container
  (`container/wayland-globals`, registry only): `ok` when none of the virtual pointer, virtual
  keyboard, screen copy, input method, security context and session lock managers nor the layer
  shell is there, `fail` when one is,
  `warn` under the opt-out or without a socket. By hand, in a container:
  `nix shell nixpkgs#wayland-utils -c wayland-info | grep -c virtual` prints 0.
- A client that connected before the socket was filtered keeps what it had: recreate the containers
  once after the change (`neom restart services editor`).

## Allowing a permission request from the desktop

A permission request of the manager's session can be allowed in a popup on the host instead of
at the terminal prompt ([`docs/ask-sign.md`](ask-sign.md) has the threat model and the details):

- Two user units on the host: `neomoon-ask` (askd, the verifier the permission hook asks) and
  `neomoon-sign` (the popup, `neom sign`, in the graphical session). Off by default:
  `programs.neomoon.allow = true` in the home-manager module installs them and sets the host
  config key `allow`; without the module, `neom host systemd add allow` (`del allow`, `show
allow`) and `"allow": true` in the host config.
- The manager's container gets askd's socket directory at `/run/neomoon` and askd's state at
  `/run/neomoon/ask`, both read-only. A container made before this needs one
  `neom restart services`.
- It fails closed. Without askd, the signer or the mounts nothing changes: the terminal prompt
  allows, Emacs and the phone can deny. The signer refuses (exit 4, the unit stays down) while a
  container could make input on the desktop, see the section above.
- The hook waits 60 s (`APPROVE_TIMEOUT`), and the ask and its popup live exactly as long.
- The doctor row `neomoon.allow` ("Allow verifier") checks it from inside the manager's
  container: `ok` when askd answers and its verdicts are read-only there, `fail` when the
  verdicts are writable (a read-write mount over them makes the hook refuse every allow, without
  a word anywhere else) or are not the launcher's read-only mount at its own path, `warn` when askd does not answer or the mounts are missing. Without
  the host config key `allow` it reads `off` (`unknown`) instead of warning.

## Roles

Built-in roles are neutral role words, one table each in `roles/roles.toml` (described in
`manager/ROLES.md`; `container/roles.json` is built from it with
`bin/claude-roles build`, never edited by hand): `manager`, `mechanic`, and the planned
`intake`. `neom role show` lists them. A manifest also says what the role's
container is built from (`seat`, `session`, `access`, `health`, `restart`; the fields are described
at the top of `lib/roles.nu`): the launcher and the host supervisor read every container from
there. The mechanic has its own container (`claude-mechanic`,
`neom start|stop|restart mechanic`, `neom talk mechanic`, `neom role enable|disable mechanic`).
The editor is not a role; its container has `neom start|stop|restart editor` and `neom talk editor`.
Every Neomacs slot after the first has a container of its own beside it, `claude-emacs-<id>` (dev:
`claude-emacs-b`, `neom container plan editor-dev`; an added slot: `claude-emacs-<name>`; the same mounts, Wayland
and notify, `NEOMOON_SLOT=<id>`, and only its `claude-neomacs-<id>` service): `neom
start|stop|restart editor` covers them all, and one is not created while its service or the first slot's has the
`disabled` marker (it follows the first's, set at its start). The roles a slot follows are
`programs.neomoon.screen.slots.<name>.roles` (the manager by default), from the slot's next start. The slots are
declared in one place (`docs/emacs-next.md`, "The slot table").
After changing a manifest or the plan code, compare `neom container plan <role>` before and
after: a changed plan recreates that container at the next restart.

One launcher starts every role's session: `container/start.sh`, which names no role. What
differs between roles is in the manifest and read inside the container from the registry
(`container/role-manifest.sh`): `session` (plate name, model, settings, identity, first prompt,
relay, rotation, recycle, boot record), `wake` (the channel plugin and the watcher script) and
two `access` fields, `services` (this container runs the service supervisor) and `update` (its
exit 75 asks for a recreate). A role without those fields starts as a safe worker: its key as
its name, its guide from `container/<key>/` if there is one, no services, no update rights, no
wake channel, no `access` beyond `~/claude` and its own state, its own workspace `~/claude/<key>`,
and a first prompt that says to wait. Exactly one role is primary: the one `roles/roles.toml`
marks `primary = true` (`bin/claude-roles build` and `roles load` check it, and the doctor row
`roles.primary` fails on none or two); a host-local file cannot change that. A role whose
`seat` is `{"kind": "pane", "in": "<role>"}` has no container: `neom talk <key>` starts
its session with the same launcher inside the container of the role it names (no built-in
role uses one now). Hooks that belong to the session Neomoon opens on ask
`container/is-role.sh primary`, never a role key. After editing a manifest run
`bin/claude-roles build`; the change applies at that role's next start.

### A role's Claude settings

Claude Code settings of your own for a role go in one file per role on the host:

    ${XDG_CONFIG_HOME:-~/.config}/neomoon/claude/<role>/settings.json

or in the home-manager module's option `claudeSettings.<role>`, which writes that file. It is
mounted read-only into that role's container alone (`/run/claude-settings.json`), and every
container start lays it over the settings the launcher ships for the role (`container/role-settings`),
so a new file needs one `neom restart <role>`:

- Permission lists (`allow`, `deny`, `ask`) add up: your file adds rules, it cannot drop a shipped
  deny. Any other field of your file wins.
- Permissions are rebuilt from the two files, so a rule added inside the container ("always
  allow") lasts until the next start. A role with no shipped settings, like the manager, keeps
  its permissions until your file has some.
- Everything else Claude Code writes itself (plugins, theme, the model picked inside) stays unless
  your file sets it. The settings before the last change are in `settings.json.prev`.

```nix
claudeSettings.mechanic.permissions.allow = [ "Bash(just *)" ];   # in the module's options
```

The live file is `~/.claude/settings.json` in the container, on the host
`~/.local/share/claude/<role>/claude/settings.json` (the manager's: `~/.local/share/claude/claude/`).

## A host without the manager's session

Where the mechanic does everything, the manager's Claude session can be off (home-manager; the host config key is
`manager`):

```nix
programs.neomoon.manager = false;
```

- `claude-manager` starts as always, with its services, mounts, ports and state, but runs no Claude
  (`container/services-container.sh`). Its health check then asks for the service supervisor.
- The mechanic always runs. It gets what is sent to the manager (alarms, notes from other hosts, a
  device's messages): every container has `NEOMOON_SPEAKER=mechanic`, which the bus door reads. The editor's slots show it
  in the manager's place, `neom talk` and `neom in` go to it, and its watch looks for no manager's heartbeat.
- The manager's sign-in stays in use: the service `haiku` needs it, in the container or in 2.0 ("A service in 2.0").
- The secrets inbox and the popup that allows permission requests (`allow`) belong to the manager's container:
  no session uses them while the manager's is off.
- The session's transcripts and state are not touched. Without the setting it goes on where it ended.

How to switch, there and back: `docs/upgrading.md`.

## Session mode (experimental)

A role's session runs as `terminal` (the default: Claude Code's own interface) or
`headless` (`claude -p` on stream-json behind `neomoond session broker`; Neomoon shows the
transcript with the turn in progress, `session-view` a read-only view of the stream). The mode is the
first line of `~/claude/.services/<key>/session-mode`, else `session.mode` of the role's
host-local file, else of its manifest.

```nu
neom role mode <key>             # the mode asked for and the one running
neom role mode <key> headless    # flip live: the same session resumes behind the broker
neom role mode <key> terminal    # and back: the same session in Claude Code's interface
```

A flip needs no recreate: the role's `start.sh` ends its claude and resumes the same session id
in the other mode within a few seconds (the turn in progress is interrupted). A container
started before its `start.sh` knew the modes needs one restart first (`neom restart <key>`,
for the manager `neom restart manager`); `neom role mode <key>` then prints
the running mode instead of `unknown`. If a headless session will not start, flip back to
`terminal`; if the container itself is down, set the file and start it:
`"terminal
" | save -f ~/claude/.services/<key>/session-mode`. The stream, the turn index, the
task list and the broker's log are in `~/claude/.services/<key>/stream/`. Details: the skill's `reference/bus.md`.

A headless session cannot answer a permission prompt (its broker denies every one but a question),
so it runs only what its permission mode allows without asking. Give the role a mode with
`session.permission_mode` in its host-local file (home-manager:
`programs.neomoon.roleSettings.<key>.session.permission_mode = "auto";`): `container/start.sh`
passes it as `--permission-mode` at every start, terminal and headless alike. A project settings
file's `defaultMode` does not do it: Claude Code does not let a project raise its own mode.

To reach a headless role: `session-view <key>`. RET sends a line as the
user's words, C-g interrupts the turn, C-d on an empty line leaves, and ESC c
switches the role back to `terminal` (the container restarts). A bare ^C is ignored. The
Neomoon's compose buffer sends to a headless role, the Manager included, through its stream
FIFO. The first prompt goes only to a new session, never on a resume.

## Neomoon's configuration

Neomoon's Elisp is `container/emacs-next/` ([`docs/emacs-next.md`](emacs-next.md)); its Emacs packages, fonts and
tools come from `container/emacs/flake.nix`, which the Neomacs slots build into their directory and the GNU
backup daemon installs into its profile, in one of two flavours chosen by the host config key `neomoon.config`,
the directory of the user's own Emacs configuration:

| `neomoon.config`                           | the GNU backup daemon is                                                         |
| ------------------------------------------ | -------------------------------------------------------------------------------- |
| unset, or a directory that is not Doom's   | plain: stock Emacs started with `container/emacs-next/init.el`                   |
| a Doom directory (`init.el` with `(doom!`) | a Doom build of that directory, its `local.el` slot starting the tree after Doom |

```json
{ "neomoon": { "config": "/home/me/.config/doom" } }
```

The Neomacs slots always run the plain packages with the tree's own init; neither flavour loads the
directory's `init.el` into the tree. Neomacs is the default: the shipped `claude-neomacs`
service runs unless the host sets `"neomoon": {"neomacs": false}` (home-manager `neomacs = false`; the host then runs GNU Emacs only): it builds Neomacs and Mesa into its directory on its first start (long; with
home-manager `neomacsPackage` (and `neomacsCache`, a binary cache that holds it) it fetches that
build by its store path instead, repoints to it whenever it changes, and builds only when the fetch fails), then
`neom editor use stable` points the entry points at it. A host's own `claude-neomacs` directory is left alone.

The directory is mounted read-only into `claude-emacs` and `claude-emacs-b` at the same path. After changing the
key: `neom restart editor`; the GNU service then builds the other flavour at its next start
(minutes for Doom; `claude-services logs emacs` inside shows it) and keeps the old build when that fails. A Doom
build whose `local.el` is not the checkout's is built again at its start; after changing the Doom directory
itself, remove `~/claude/.services/emacs/flavour` and start the service again.

## Code blocks in a transcript

Every closed fenced code block in a transcript message gets Copy, and a closed ` ```elisp ` block of the
manager's own reply Eval (pressed twice; it sends `[eval HASH => RESULT]`): the app `neomoon-fences-buttons`.
Elisp and JSON wider than the window are shown formatted (`neomoon-fences-format`), and a one-line `nu` or `sh`
block of the manager's reply gets Run on host (`neomoon-services-term`, see [`docs/host-term.md`](host-term.md)).
Details: [`docs/emacs-next.md`](emacs-next.md), Apps.

## Services on the host

A session can start and stop systemd user units of the host that the user declares, for tools whose containers run there:

```nix
programs.neomoon.hostServices.penpot = { unit = "penpot.target"; port = 9001; };
```

Each is a service of the Manager's container under that name (`claude-services start penpot`), disabled until started, and
its port answers at `127.0.0.1:<port>` in every role's container: one tool, shared by all of them. The unit itself (a quadlet, a target over several) is the user's own configuration. A model server comes back the same way, as a host service.
The service's run is `container/host-service`: it sends the host service a `unit` request that carries only the name;
`bin/neom-host` looks the unit up in the host config, so a session cannot choose what runs. `claude-services stop` stops
the unit, a recreate of the container does not, and a unit stopped on the host stops the service.

On 2.0 the manager and the mechanic reach those ports too, at the same address; a role of the host's own only those of the services it
names (`session.host_services = [ "penpot" ]`, `docs/custom-roles.md`), a service and the trial role none. The list is
read from the host config when the spec is made, so a new service holds from the role's next `neom restart`. Without
`claude-services` there, the manager and the mechanic start and stop one with `python3 -I /opt/neomoon/host-service ask <name> start|stop`.

A project's own service, in the Manager's container or on 2.0 (below), they can start, stop and restart the same way when the user lists it:
`programs.neomoon.roleServices = [ "my-project" ];`. It runs outside their sandbox, so a restart runs the code they last wrote for it.

## Your own services

A service of your own is a folder `~/claude/.services/<name>` with an executable `run`, which stays in the foreground. 2.0 runs it in a
sandbox of its own once your configuration says what it may use:

```nix
programs.neomoon.services.my-project = {
  folders = [
    { path = "~/claude/my-project"; mode = "rw"; }
    { path = "/srv/data"; }               # read-only
  ];
  internet = true;                        # off by default
  packages = [ pkgs.ffmpeg ];             # for its PATH, before Neomoon's own
  memory = "8G";                          # 4G by default
  page = true;                            # it serves HTTP on the socket `sock` in its folder: /my-project/ of the proxy
};
```

After the switch `neom restart my-project` hands it over from the Manager's container, or starts it again with a changed
entry, and the proxy of 2.0 with it when its page is new; from then on it follows each new version like Neomoon's own (["A service in 2.0"](#a-service-in-20), also for the way back). One that ends within
5 seconds goes back to the copy before, or to the container. Before you remove an entry: `neom stop my-project`.

It sees its own folder and those named, each at its own path, and nothing else of the host: no port of it, no display, no
sign-in. `HOME` is a folder that only it has, with `claude` in it. To send a note to a role it needs that role's box,
`~/claude/.services/bus/<role>`, with `mode = "rw"`; the user's words in it stay read-only, as do the hooks and settings of a git repository. A folder
that holds all of `.services` or of its `bus` is refused.

## Remote access

The remote Neomoon (a paired phone or laptop, [`docs/neomoon.md`](neomoon.md)) needs the
`neomoon-gateway` service in the editor's container, and a client on no shared network the
`neomoon-iroh` node in the Manager's ([`docs/iroh-tunnel.md`](iroh-tunnel.md)), or both in 2.0 ("A service in 2.0"). Both ship
`disabled`. Declare them in home-manager:

```nix
programs.neomoon.remote = {
  gateway.enable = true;
  iroh.enable = true;
};
```

which writes the host config key `remote` (`{"gateway": true, "iroh": true}`); run.nu passes it as
`NEOMOON_GATEWAY` to the first slot's editor container and `NEOMOON_IROH` to the container that runs the
services, whose starts remove the service's `disabled` marker and start it (`true`) or put the
marker back (`false`, for a hand-written host config). Without the key nothing changes: the marker
stays as `neom device add` (which enables the gateway) and `neom device del` of the last device (which
disables it) or the user left it, so a host that enabled them by hand keeps working. A changed key
applies when those containers are recreated (`neom restart`, whose plan includes the env).
Pairing, device keys and the iroh `allowed` lines stay the user's.

On the other machine (a laptop), `neom remote open '<pairing link>'` opens the client over iroh,
and `neom remote open` does from then on
([`container/emacs-next/remote/INSTALL.md`](../container/emacs-next/remote/INSTALL.md), "A laptop on
the iroh tunnel").

`remote.iroh.port = <port>` (host config key `remote.iroh_port`, unset by default) gives a phone or
laptop on the host's LAN a direct path to the node: that UDP port leads to it from every interface,
and the host service keeps the node told of the host's current addresses. Allow it in the host's
firewall. Details: [`docs/iroh-tunnel.md`](iroh-tunnel.md), "A direct path on the LAN".

A device sees the roles of the user's other hosts too where such a host has set
`programs.neomoon.hosts.<name>.devices = true` for the one it is paired with, beside `sessions` and, to write to
them, `words`. Off by default, and set on the host that is seen; read the risk first:
[`docs/remote-run.md`](remote-run.md), "The devices of another host". It applies at the switch.

### The phone APK of this host

```nix
programs.neomoon.remote.apk = {
  enable = true;
  appId = "net.dsktd.neomoon.laptop"; # default net.dsktd.neomoon
  appName = "Neomoon (laptop)";       # default Neomoon
  # keystoreFile = "/run/secrets/neomoon-apk.keystore";
};
```

builds the phone app as part of the home generation (x86_64 hosts only): the flake's package `apk`
(`nix/apk.nix`, which runs `container/android/build.sh` in the Nix sandbox) with this `appId` and
`appName`, unsigned. The switch ends when the app is built; its log is Nix's (`nix log`). The first
build fetches the Android SDK and NDK and builds Emacs and the iroh client, which takes long.

Home activation then signs it with the keystore and publishes the APK, its `.app-id` and its
`.version` (last) into `~/claude/.services/neomoon-gateway/apk/`, where the gateway serves it to
paired phones as a runtime update and as the stamped pairing APK, only when what comes out differs
from what is there. A failure fails the switch. The signing key never enters the store. Every
container can write under `~/claude`, so nothing opens a path there for writing itself:
`nix/apk-publish.py` opens each directory on the way without following symlinks (a symlink planted in
place of `apk/` or a parent is refused), writes a fresh temp file through that directory and renames
it over the name, which replaces a planted symlink instead of writing through it.

The version code is the number in `container/android/version-code`, which `bin/neom-land` raises (to
the landing's minute) when a landing changes what the APK is made of, so a launcher update that does
not touch the APK builds nothing and offers phones nothing. A changed `appName` alone keeps the code:
a phone takes it with the next one.

Two hosts that each serve a phone need two app ids, or the phone overwrites one app with the other
(or refuses it, signed by another key); the label tells them apart under their icons. The gateway's
APK manifest names the app id and a phone's updater refuses another app's APK. Both apps register
`neomoon://` links, so a pairing link that is not stamped into an APK asks which app opens it.
The keystore defaults to `~/.local/state/neomoon/apk/<appId>.keystore`, made with mode 600 by the
first switch; `keystoreFile` names one a secret manager holds (password `android`, alias
"Emacs keystore"). Back it up: Android installs an update only over an APK signed with the same key,
so a lost key means uninstalling the app and pairing again.

## Device forwards

`neom device forward add <device> <service>`, `del <device> <service>` and `show [<device>]` list or
unlist the services a paired iroh device may reach besides the gateway (`+service` words on its
line of `~/claude/.services/neomoon-iroh/allowed`; how it works and what it exposes:
`docs/iroh-tunnel.md`, "Service forwards"). What every paired device may reach, as the board, needs no
grant and is not in the list. They run `neomoon-iroh forward ...` in the manager's container, which has to run, also
while 2.0 has the node. Granting is the user's, not an agent's.

## Piping output to a role

```nu
journalctl -b | neom in                          # to the role you wrote to last
journalctl -b | neom in "why did wifi drop?" --to manager
nix build o+e>| neom in                          # stderr too (sh: 2>&1 |)
```

`neom in` streams stdin into `~/claude/.build/in/<time>-<random>.txt` (yours alone to read, outside the
snapshots, deleted by a later `neom in` once a week old), shows it on the terminal as it comes, and sends the role a message in your name with
the note, the command as you typed it, the path and the size. `--to` takes a role's own
name or its role, in any case, the start of either or with one letter off (`--to operator`, `--to mech`). The command comes from a Nushell hook the
home module installs (`pre_execution`; it keeps only lines with `neom in`), so from another shell it is
left out.

## Mounts and ports

```nu
neom mount add <path> [ro|rw] --role <name> [--for 7d] [--now]    # same path inside, read-only unless rw
neom mount del <path> [--role <name>] [--now]
neom mount show
neom port add <host>:<container>[/udp] [--from-host] [--lan]
neom port del <spec> [--from-host] [--force]
neom port show
```

`mount add` gives a role a folder of the host, or a file to read. The role is named by its key or its name; without
`--for` (`30m`, `12h`, `7d`, `2w`) it has the folder until `mount del`. A sandbox that runs cannot get a path, so the
role's session is started again, in the same conversation: by the host service once the role is idle, or at once with
`--now`, which names the work that it cuts and asks. Neomoon then tells the role what it has. The end of `--for` and
`mount del` take effect the same way, and until then `mount show` says that the session still has the folder.

- What no role is given, nor a folder that holds it: the home folder, Neomoon's and the roles' state and configuration,
  `~/claude/.services`, `~/.claude`, `~/.ssh`, `~/.gnupg`, `/nix`, `/proc`, `/sys`, `/dev` and `/run`
  (`core/neomoon/src/grant.rs`).
- A path is the real one: a link is followed when you give it, and never later. A folder that is gone or has become a
  link is left out at the role's next start, which `mount show` says.
- In a folder with `rw` the settings and hooks of each git repository stay read-only, as your own git obeys them. That
  covers the repositories that are there when the session starts.
- A single file is read-only: programs replace a file instead of writing into it, which a mount of one refuses.

For good, in the configuration: `session.folders` of the role (below), then `just home` and `neom restart <role>`. Text
goes with `open --raw <path> | neom in "<note>" --to <role>`.

`port add` opens a port of the manager's container, for the services in it, and tells no role. A role on 2.0 gets a port
only from the host's configuration: `hostServices` ("Services on the host").

A manager whose session is still in its container gets a mount there at once (`--role manager`), and each new container
mounts it again until its time is over. Ports are forgotten at a recreate. Mounts and ports the host config declares (the module's options `mounts` and `ports`, keys of `config.json`) are permanent and never saved with the others: `show` marks them `(nix)`, `del` and `add` refuse them. Relays are per container, each in a transient unit `claude-port-<container>-<out|in>-<proto>-<host>-<container port>`: a relay `--from-host` runs for every live container (the manager's and a role's with live mounts; the other roles get only the ports of `hostServices`), one from the container holds a host port and runs for the manager's container only. A container's start (`reset`, `apply`) never touches another container's relays, and a relay that cannot start is logged while the others still open. The host service starts a dead relay or a lost mount again; the doctor has a row `ports.<spec>` or `mounts.<path>` for each. Port 8080
(the in-container proxy) is opened again at every start. While 2.0 runs the proxy or the iroh node, its sandbox has their ports and no relay does. Semantics and when `--lan` is
acceptable: the skill.

### A container engine for a role

A role has no container engine of its own and the sandbox is not widened for one. The recipe is a
host-run rootless engine whose socket the role mounts: a home-manager user unit runs `podman system
service` (or rootless `docker:dind`) with its socket in a directory of its own, for example
`$XDG_RUNTIME_DIR/engine/podman.sock`; the host config declares that directory in `programs.neomoon.mounts`
with mode `rw`, and the lab's ports in `programs.neomoon.ports` with `from = "host"`, so a role reaches
the containers it starts on the host's loopback. The role then points `DOCKER_HOST` or
`CONTAINER_HOST` at `unix://<dir>/podman.sock`. Neomoon does not supervise the engine: its unit is
the host's. The doctor has one row `engine.<socket>` for each `docker.sock` or `podman.sock` in a
live mount, `ok` when `GET /_ping` over the socket answers `OK` within 3 s and `fail` when it does
not (the unit is down or the socket is stale: `systemctl --user status` of the unit on the host).

## The daily clean

The host's user timer `neomoon-clean` runs `claude-disk-hygiene clean --apply` once a day, at low CPU and IO priority;
a machine that was off catches up. It removes cargo build dirs under `~/claude/.build/cargo` that are orphaned or idle
for 48 hours, and finished worktrees (below). What it did is in `journalctl --user -u neomoon-clean`, and in numbers, a line per run, in
`~/claude/.services/host/clean.jsonl`; `claude-disk-hygiene clean` prints the plan and removes nothing. Switch it off with `programs.neomoon.cleanup.enable = false`.

A worktree of a repository in `~/claude/.bare` is finished when every commit of its branch is on main by patch,
it has nothing uncommitted or untracked, no ignored file but build output (`target`, `node_modules` and the like, which
goes with it), no process has anything in it open, nothing in it changed for 2 days and it is not locked. `git worktree remove` takes it, without `--force`, then the workspace above it
when empty; the branch stays. Any other is listed with the reason, as are all under `_tools`, `.build`, `.services`, `context` and
`design`. Projects are never removed: `audit` lists those in which nothing changed for 60 days.

Scratch goes by age, by a `systemd.user.tmpfiles` rule under the same option: what is in `~/claude/.build/in` after
14 days.

## Snapshots

```nu
just snaps                                # ids, newest first; (legacy) = whole-~/claude ones
just snap [label]
just snap-prune [keep] [keep-pre]         # keep 48 hourly and 10 pre-recreate by default
just snap-prune-legacy 0                  # also delete every legacy whole-~/claude snapshot
just snap-delete <id>
just snap-restore <id> [dest]             # copies to ~/claude-restore/<id>, never in place
```

Read-only bcachefs snapshots of `~/claude/.bare` and `~/claude/.services`, the justfile's `snap*`
recipes, run in the launcher checkout (details and the sudoers rule they need:
`docs/development.md`). Legacy snapshots predate `.build` being its own subvolume and keep deleted
build output on disk. bcachefs frees the space in the background, so `df` catches up a little
later.

## Neomoon 2.0

### Moving a host

```nu
neom move check        # every check, all faults at once; changes nothing
neom move              # or one role: `neom move mechanic`
neom move back         # or one role
```

`neom move` moves the operator (`mechanic`) and the assistant (`manager`, where the host has its session) from their 1.0
containers to 2.0, then the host's own roles that have a session container (`docs/custom-roles.md`, "On 2.0"). In order: all checks; 2.0 is built from the launcher `neom` itself runs from and added as a
generation; each role is signed in, while its old session still works; then for one role after the other the old
session ends, the new one starts with the old conversation and memory, and the move waits for its heartbeat, the init
line of its stream and its first answer. A role that does not answer goes back by itself, and the reason is printed.
At the end the editor's containers restart, which gives them the folders for your words. Running it again goes on where
it stopped. It refuses a role that is busy (`--force` moves it all the same). Nothing in the host's configuration changes.

The host notes that a role runs on 2.0 in `~/.local/state/neomoon-v2/moved/<role>`; `session.v2 = true` in the config
does the same and `neom move back` cannot take that back. `back` returns the role to its container and its 1.0
conversation as it was at the move: what was said on 2.0 is not in it.

A moved role runs in a sandbox. Folders of `~/claude` and `neom mount`s it no longer sees are listed by the checks; add
one with `programs.neomoon.roleSettings.<role>.session.folders` (below). Panes and boxes stay on 1.0.

### The starter

`programs.neomoon.v2Trial.enable`, on wherever `programs.neomoon.enable` is, adds the user units
`neomoon-v2-trial.socket` and `.service`: the _starter_ (`neomoon-starter`), which runs the newest good _generation_ and
takes a bad one back, and idles while there is none. A generation has the program and what its sessions are made of: in
`share/neomoon` the scripts that make their sandboxes, with the tools as the flake pins them, and all of `container/` (guides,
plugin, hooks). A change of any of these is a new generation. Starter and generation come with the host's configuration: a home-manager switch
builds both and adds the generation as the newest, before it changes any unit. Going back to an older configuration adds its version again. It tells the mechanic's session (`--tell mechanic`) when a generation is refused and, once for each, when
one has proved good by running well for ten minutes. A failure also goes to `starter-failure` in the state directory and
a desktop notification, as that session may be down with it. To try one without a switch:

```nu
neomoon-v2-add ~/claude/_tools/neomoon            # the checkout as it is (what git tracks)
neomoon-v2-add ~/claude/_tools/neomoon <commit>   # or one commit of it
systemctl --user status neomoon-v2-trial          # which one runs, and why one was refused
```

The command builds the checkout's package (niced, when it is its turn: "The queue"
below; the nice level does not reach builds of a Nix daemon) and
puts it under the next number into `~/.local/state/neomoon-v2/generations/`, with a garbage
collector's root in `roots/`; what the newest one already is gets no new number. A checkout under `~/claude` can be
written by sessions, and what you add from it runs on the host, outside any sandbox. It keeps the newest five, the
newest that proved good, any that runs and any that a session or service mounts, until that is stopped or has a newer
spec. `verdicts.json` there says which are bad and why. Switching the option off
ends its units and removes the commands; `~/.local/state/neomoon-v2` stays, with its garbage
collector's roots, until you delete it.

The Claude Code of a generation is nixpkgs' `claude-code`, from the `flake.lock` that built it: your own where your flake
has neomoon's `nixpkgs` follow yours, Neomoon's where you add a checkout. A new version comes with a newer nixpkgs there,
and it does not update itself. The containers of 1.0 still install their own.

The socket is `~/.local/state/neomoon-v2/state/neomoon.sock`, and a line `{"ask":"health"}` to it is
answered with the generation that runs, its checks and the sessions it keeps running. Sessions are
units of their own, which a restart or a stop of the starter leaves running. Check of the whole on a
real systemd (needs KVM): `nix build .#checks.x86_64-linux.v2-trial`.

A session is started once by hand, with the program of the running generation (`<n>`) and its role's
spec. From then on it is wanted: the generation starts it again when it ends and after a boot, at once
the first time and with pauses of 5 s to 5 min when it does not last ten minutes. `stop` ends that.
The third such failure in a row is told once, to the starter's `--tell` session, to `starter-failure` in
the state directory and as a desktop notification.

```nu
~/.local/state/neomoon-v2/generations/<n>/bin/neomoon start ~/.local/state/neomoon-v2/state <session> <role.json>
~/.local/state/neomoon-v2/generations/<n>/bin/neomoon stop ~/.local/state/neomoon-v2/state <session>
```

A spec names what runs in the sandbox: `claude` (with its `model`), or `program`, a service's command as a list
(`["/path/inside", "argument"]`), never both. A program gets the same walls, limits and refusals and is started,
kept running and reported like a session, with its output in the unit's journal (dropped with `--plain`). Nothing
can be said to it and it has no sign-in, so a spec with `program` takes none of `model`, `prompt`, `settings`,
`plugins`, `bus` and `rest`; `tools.cat` is still asked for. A program that ends within ten minutes counts as
failed, whatever its exit status. `health` has its `failed` count and reason under `wanted`.

A spec with `program` may also name `devices`, a list of `/dev/dri`, nodes directly in it and `/dev/udmabuf`, each of which
the host must have (no link); they are bound over the sandbox's own `/dev`, and nothing else of the host's `/dev` is.

`optional` is a list of host paths from `ro` and `rw`: a mount of one that is gone at a start, or has become a link, is left out
of the sandbox. Any other such path is an error, and the session does not start.

Of the host's loopback a sandbox reaches nothing but the TCP ports in the spec's `host_ports`, a list of plain numbers (no
range, no word such as `all`), each at the same number on its own loopback. One that is also in `ports` is refused. A port
that nothing listens on yet opens a connection that closes at once, and answers as soon as something does. pasta keeps the address
that was asked for: `::1` and the rest of `127.0.0.0/8` lead to the host's own at that number, where another program may listen.

A spec with `program` may also name `lan_ports`, `{"tcp": [8443], "udp": [47614]}`: each answers on every IPv4 interface of the
host (0.0.0.0) and leads to the same number inside. What the program sends from such a UDP port leaves the host from that
number too, as long as no other program of the host holds it. A start is refused, and nothing is stopped for it, unless the host's
configuration names each port: an entry of `programs.neomoon.ports` with `scope = "lan"` (its `host` and `proto` count), or for UDP
`programs.neomoon.remote.iroh.port`. That is read at each start from `~/.config/claude/config.json`, which has to be a link into
`/nix/store`, where no sandbox writes. A run that is alive keeps its ports until it ends. The host's firewall must allow them too.
A generation from before this key refuses such a spec.

A spec with `program` may say `"network": false`: the program then has a loopback of its own and nothing else, with `--plain` too.
Unix sockets that have a path go on working where their folder is a mount; abstract ones do not. With `ports`, `host_ports`
or `lan_ports` that name any it is refused. A generation from before this key refuses such a spec. When the starter goes back to one, what
runs runs on, but a service that ends then, or after a boot, is not started again until `service.py <service>` of the running
generation makes its spec anew, or `service.py <service> stop` gives it back. The other way round, a spec without the key keeps its network under
a newer generation, until it is made anew.

What claude's tools start runs in a _cage_ inside the sandbox: namespaces of its own with the same uid, so files keep their owner and
jobs in the background live on. From there nothing can be written into claude's input, its transcript, `~/.claude` (the memory
too: only claude's own Write and Edit change it) or its sockets, nor read from its memory and open files. Of `~/.claude` only the
folders are there, not the files beside them: so not claude's sign-in, whatever name it has while claude renews it, and a
`claude` that a tool starts is not signed in. A folder that claude makes later is there for the next command. It holds for Bash, Monitor,
hooks given as one command line and MCP servers. Hooks with `args` and language servers are started by claude itself, outside
the cage: a role's plugins and settings must have neither. claude's own Write, Edit and NotebookEdit run outside it too: deny rules in
the settings that `trial.py` writes (`DENIED`) keep them from the transcripts, claude's state, plugins, skills and agents, and
one for Read and Grep (`UNREAD`) from its sign-in. claude loads the memory by itself, past them: links there to
its own files, or into `/proc`, are removed at each start. A tool can still end claude. `~/.bashrc`, `~/.bash_profile` and `~/.claude/settings.json` (`settings.local.json`) are
empty and read-only, as claude reads them outside the cage: a role's settings are the spec's. `.claude.json` is in
`~/.claude`; an older home's is copied there at the first start.

The programs that claude runs itself must not be writable either, so the spec has them read-only, `tools.bwrap` among them; a spec
without it is refused with `make the spec anew`: restart the role.

Three keys of a spec say what the role is told, each may be absent: `prompt`, files of the host whose
text is added to claude's system prompt; `settings`, a settings file, and `plugins`, plugin folders,
both by their path inside the sandbox, so under one of the spec's mounts. A prompt file in a folder the
role can write is refused, as a link put in its place would show it any file of the host. The files are
read at each start; a conversation that is resumed keeps the prompt it began with until it is compacted.

A fourth, `bus`, gives a wanted session what 1.0 has for its role:
`{"words": <folder>, "inbox": <file>, "stream": <folder>, "heartbeat": <file>}`.
`inbox` is the role's `inbox.jsonl`, from its end at the first start on; its lines come as `from="bus:<name>"`,
as anything in a container can write there. `words` holds the user's words (`user/<device>/<time>`, marks in
`user-state/`), which come as `from="user" device="<device>"`: it must be a folder outside `~/claude` that only the editor is given.
For a role with `"session": {"v2": true}` in its manifest (`docs/custom-roles.md`) the launcher makes
`~/.local/state/neomoon-v2/words/<role>`, mounts it over the role's folders on the bus in the editor's containers
alone (from their next recreate on), and `neom in --to <role>` writes there; name that folder in the spec.
`stream` is the role's folder of that name: what the session does is copied into its `stream.jsonl`, which
`neomoond session follow <role>` serves to the screens. The pipe `in` there takes three requests of the
screens (end the turn, commands to the background, stop an agent) and nothing else. `heartbeat` is the role's
file of that name, touched every two minutes unless the session cannot be kept running. No broker of 1.0 may
run for that role then.

The operator needs no container then. This line on a host where 2.0 runs it and it is signed in there:

```nix
programs.neomoon.roleSettings.mechanic.seat.kind = "none";  # beside session.v2 or a finished `neom move`
```

From the switch on its container is not made, supervised, rolled or missed; `podman rm -f claude-mechanic` ends one that still
runs. `neom restart mechanic` restarts the session alone, and `roles` keeps the `mechanic`. What only the container did
ends: the daily gauge, the nightly ERT sweep, the takeover of the manager's duties and the alarms for its stale heartbeat, its failed
boot and a stale lease. The rest is done elsewhere: the loop beside each editor promotes,
serves the operator's requests and cleans, and the budget governor names the next job. A session of 2.0 that failed to start three
times in a row, the operator's too, is told of on the desktop and in `~/.local/state/neomoon-v2/state/starter-failure`, and is tried
again; for the operator's own nobody else is told, and you repair it from the host (`journalctl --user -u 'neomoon-mechanic-*'`).
Back: take the line out, switch, `neom start claude-mechanic`.

Without that line a role with `session.v2` and a container of its own keeps the container: its watchers and the other background
programs run there as before, and it starts no Claude session. This needs the container's next start. Its
health check must not ask for a `claude` process. Once 2.0 has signed the role in, the other containers that read
its Claude state (transcripts, usage) get the one in its 2.0 home, from their next recreate on. The manager's own container
keeps the old one and gets the new one beside it (`/mnt/manager-claude`), for the usage database and the stall alarm.

No hook writes task records for the agents of a 2.0 session. The budget governor and the stall alarm take them from the
session's stream (`container/session_agents.py`).

With `"rest": true` a wanted session that was idle for ten minutes is ended, and the next message starts it with
a new conversation, so its role must keep its state in files. One with a job in the background, an unconfirmed
message or less than 40k tokens of context is left running.

A session is told once when its context reaches 300k tokens. When the last line of a reply is
`<!-- compact: what to keep -->`, it is compacted after the turn and then told to go on with its work.

A wanted session whose turn ended because the API could not be reached is sent on once a connection comes up
again; one that the API did not serve (a 5xx) after 1, 5 and 15 minutes. After three times without a turn that
works it is left alone. A usage limit or a refused login is the user's to settle, and nothing is sent then.

A role of 2.0 on a tab of the editor, to talk to for some days (`stop` as the last word ends it for good):

```nix
programs.neomoon.roleSettings.trial = { name = "Trial"; status = "active"; session.v2 = true; };
programs.neomoon.screen.slots.dev.roles = [ "manager" "mechanic" "trial" ];
```

```nu
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/trial.py   # of the running generation: makes it, signs it in once, (re)starts it
```

`neom restart <role>` restarts the 2.0 session of a role that is
signed in there; a turn it is in is cut, and the conversation goes on. The new spec is made first, by the newest good
generation: if that refuses it, or is one from before generations had the scripts (the message names the `neomoon-v2-add`
that helps), the session runs on with its old spec and the command fails; one that does not stay up goes back to the generation it ran. An update of the images, the phone's recreate
and `neom start` leave that session alone.

After an update that needs no command: once a new generation has proved good (ten minutes), the host service restarts each role's
session that runs an older one, after the services ("A service in 2.0") and one at a time, when it is idle: no turn (a question
to you that is open in one counts), no agent, background command, monitor or workflow, no message on its way to claude, and nothing
written by claude for 5 minutes. One that works or rests is looked at again every minute. Each is tried once for a generation; one that
fails goes back to the generation it ran, and the agent you talk to is told (`role-old`). Left alone are the manager
(`neom restart manager`) and a role that you stopped, or put back by `neom undo` while it waited. A change of the
configuration alone makes no generation, so it still needs `neom restart <role>`.

Nothing said to a role during the restart is lost: what claude has not taken up goes to the new run. A message that it took up
in the seconds while the new spec is made begins a turn that is cut; the role is told so, with the jobs that ended, and has the message in its
conversation. Not seen are a process that a command left behind on its own (`nohup`, `setsid`) and a timer inside claude
(`CronCreate`, `ScheduleWakeup`): a role's schedules belong to `neomoond sched`.

`neom talk <role>` for such a role prints what its session does and says each line you type to it as your
words (C-d leaves). It runs on the host alone.
2.0 has no session modes and no sign-in from the editor yet, and `session-view` takes no words for such a role:
`neom role mode`, the sign-in view and `session-view` say so.

Its tab comes with the next start of the editor's and the manager's containers. It can write in `~/claude/trial`
alone, and reads the launcher's checkout.

`trial.py` also makes the operator's sandbox (`neom move` calls it), with the folders named in the script (`mechanic()`): the rest of
`~/claude` is not in its sandbox. It owns Neomoon: the checkouts in `_tools` and their git data are writable there, and it
lands its work with `neom-land` from worktrees under `~/claude/operator` without asking. What it lands runs on the host, in
the editor and on your other hosts, so its sandbox does not protect the host from the operator itself.

It cannot reach the editor, nor can any other role of 2.0: the folder with the editor's sockets is empty in their sandboxes.
The loop beside each editor does three things there for it (`container/mechanic/editor`): `reload` loads main's code into the
slots, checked where they run good code, `errors` hands over each slot's error list, `back` takes the stable one to the commit
before. Nothing else can be asked.

2.0 reads no `managed-settings.json`. Of its hooks a role with work has the one that refuses foreground waits and chains
(`container/poll-guard`), and its `env`, the limits at which a conversation is compacted, from the settings file that
`trial.py` writes (`settings()`).

For the assistant it makes a sandbox too, with the folders in `MANAGER_WRITES` and `MANAGER_READS` of the script.
Neomoon and the dotfiles are read-only there: the operator reads `~/claude/assistant`, takes finished work from it and lands it.
It can file requests to the host (`neom-report`, a restart) and write scripts in `~/claude/.bin` for `neom cmd`. The git data of every other clone in `.bare` is writable but for its `config` and `hooks`, and it does not rest.
What one host adds for its role is declared there, and holds from the next start of its 2.0 session (`neom restart manager`):

```nix
programs.neomoon.roleSettings.manager.session.folders = [ { path = "~/claude/my-project"; mode = "rw"; } ];  # `ro` without a mode
```

`config` and `hooks` of a repository in such a folder, or one level below it, stay read-only too.

Its name and pronouns are filled into its voice when the spec is made.

The operator's guide, the playbook, the hooks and the plugin are those of the generation that made its spec, so what is merged
holds after a switch, once the role has followed to the new generation by itself; its voice in `.services/identities` is read at each start of its session.

### The board

```nix
programs.neomoon.board.enable = true;   # `port`, 6421 by default
```

The board is a page with a card for each piece of work, in the columns Ideas, Needs you, Ready, Running and Done:
`http://127.0.0.1:6421` in a browser on the host. It is Backlog.md (the flake's package `board`, built from source with
`nix/board.patch`) over the files in `~/claude/context/backlog`, which is made when it is missing. It is off by default.
Until the switch below, `tracker.org` is the list and the board is a try-out. This fills it with a copy of the tracker, from a
role that can write the folder:

```sh
neom-board-fill    # again for a fresh copy: what was changed on the board since is lost
```

The page's name then says that it is a copy. A board with cards of its own is refused.

The switch makes the cards the items, for `tracker`, the editor and every service:

```sh
neom-board-fill --switch --needs-you 17,18    # those of the waiting items that wait for you
```

Every container and session has to run a build that knows the board by then: the switch says so when its own `tracker` does
not. It fills the board a last time, compares what `tracker` says of every item before and after, and changes nothing
when that differs. Then `tracker.org` is a link to `tracker-history.org`, the old list, which is read only, as is `archive.org`. By
the link each program knows where the items are; a `tracker` from before refuses it, so nothing is written to the old list.
Cut off, run it again. The way back is `mv tracker-history.org tracker.org` and `chmod u+w tracker.org archive.org` in
`~/claude/context`: what was changed since the switch is then on the cards alone, and a new switch is refused until
`backlog` is put elsewhere.

`tracker` names the columns and labels by its states: `TODO` is Ideas, `NEXT` the label `next` in Ideas or Ready (in the
order of the column), `WAIT` Needs you, or Ideas with the label `wait`, `DOING` Running, `DONE` Done, and `DROP` Done with the label
`dropped`. The label `now` is go-now. A card in Ready without `next` is `TODO` with the tag `ready`: nothing starts it. The
brief, agent and model are references (`agent:researcher`). The owner is the assignee: a role's key for `tracker`, and on the card
the name that `backlog/roles.json` has for it, a copy of `~/claude/.services/identities/roles.json`, which not every sandbox
sees. `tracker` reads the key there too. Without that copy it goes by the file itself, and where it sees neither it writes the key. A card without an assignee counts as the manager's.

Several projects are one board when `backlog/config.yml` names their folders beside it, `projects: ["./neomoon", "./wow"]`
(`backlog workspace add`). Each has its cards in `<project>/backlog`, with a `task_prefix` of its own, and `backlog` itself holds none. A
card of the prefix `task` is its number everywhere, `12`; another is its whole id, `WOW-99`, for `tracker`, in `Task: WOW-99` of a
commit and in a brief. `tracker add repo X` puts the card into the project of that name, or the one with `repo:X` among the
`labels` of its `config.yml`, else into the first. A card without a label `repo:` has its project as `repo`. By hand a change names
the project: `backlog --project wow task edit 99`. After a change of `projects` restart the page: `systemctl --user restart neomoon-board`.

A card you give to an agent, your answer on one and a new card without an owner wake the agent it concerns within a minute, by the
`budget-governor` (its `README.md`). An agent's own changes do not: on 2.0 the command `backlog` writes the role that ran it into the card, unless `--author` names another.

systemd holds the port and the socket for paired devices (`neomoon-board.socket`), and the first visit starts
`neomoon-board.service` (`nix/board.nix`). The service sees that folder, those of the projects and the Nix store and nothing else of the host, has no network but a loopback of its own, and gets
nothing of your session's environment. A link in the place of one of the folders is refused, and a project that is not beside the board's folder. The program runs no other program: the
commands that a card or the board's settings can name are taken out, and it has no `PATH`. It uses no git.

Every paired device has it, with nothing to grant: close the phone's app and open it again, and its Settings have the
button Board (`docs/iroh-tunnel.md`, "The board"). Each of them can change the cards, a read-only device too.

The page has no sign-in. Another machine cannot reach it, but for your paired devices, and a page of another site
can neither frame it nor ask it anything (`frame-ancestors 'none'`, and a check of `Host` and `Origin`). But every program on the host, of any user, can read
and change the cards there, as can each role that reaches the port. A card with a picture from another site has your browser
fetch it.

Every role has the command `backlog` (`backlog task list --json`, `backlog task edit 12 -s Running`; `--help` has them all),
and the page shows its change at once. On 2.0 it works on the same files wherever it is called, for a role that can write
`~/claude/context`; in a container of 1.0 use `tracker`, or put `BACKLOG_CWD=~/claude/context` before it. Of two that write
the same card at the same moment one is refused with "is being modified by another process" and exit code 1, with nothing
written: try again, as `tracker` does by itself for 15 s. Roles reach the page itself as the host service `board`
("Services on the host").
Roles get both with the first generation that has them.

`journalctl --user -u neomoon-board` says why it does not start. `enable = false` and a switch takes the page away; the
cards stay. Check of the whole on a real systemd (wants KVM): `nix build .#checks.x86_64-linux.board`.

### The pages

```nix
programs.neomoon.pages.enable = true;   # `port`, 6422 by default
```

The designs and documents of `~/claude/design` as a site: `http://pages.localhost:6422` in a browser on the host, and the
button Pages in the Settings of every paired device, as with the board. Nothing is public. It is Caddy with the files of
`container/pages` (`nix/pages.nix`): a Markdown file is drawn as a page (`?raw=1` is its text), an HTML file and a picture are shown as
they are, a folder with no `index.html` is a list, the newest first. The first page has the twelve newest documents (Markdown, Org and
HTML, down to two folders deep) above the folders, with a dot on those that this browser has not opened since they changed. Names
that begin with a dot are not served.

The service reads that folder and the Nix store, writes nothing and has no network. A page may run its own scripts, but loads
nothing from and sends nothing to another site: put what it needs beside it. Every paired device can read all of the
folder: a secret does not belong there.

### The editor's packages

With `v2Trial.enable` and `neomacs` both on, a switch also builds what 2.0's editor will run with and links it at
`~/.config/neomoon/editor`; an editor slot that 2.0 runs is started from it ("An editor slot in 2.0"). In it are `neomacs` (`neomacsPackage`, else the built-in pin, which
compiles), `packages` (the Emacs packages, grammars, fonts and tools of `container/emacs/flake.nix`, by its own lock),
`mesa` and `vulkan-loader` (of the host's nixpkgs) and `fonts.conf`. The home generation keeps it from the garbage
collector, and going back a generation goes back with it.

### The queue

`neomoon-pueue.service`, on with the starter, runs a [Pueue](https://github.com/Nukesor/pueue) daemon that holds the places
of builds and of agents. `neomoon-pueue` on the host is `pueue` with its configuration (`neomoon-pueue status`),
and your own Pueue is not touched. Group `builds` has one place, set at each start (more until then: `neomoon-pueue parallel --group builds 3`); `agents` is made with one place and paused, as
its agents are only counted yet. Of the builds that wait, those you start on the host come before the roles'. After a restart, a crash or a boot the waiting tasks are still there and a group is paused only if it
was before; what ran is ended and not run again. Who reaches the socket runs any command as you: it lies with the state and the log
of tasks in `~/.local/state/neomoon-v2/state/pueue` (0700, no network port), and a 2.0 sandbox with a mount that overlaps that `state`
folder does not start. The containers of 1.0 see it only if you mount a folder that holds it (`neom mount add`): do not.

Every build runs as `neom-turn -- <command>` (`container/shims/neom-turn`), on the host, in a container and in a 2.0 sandbox: the
image's, `neomoon-v2-add`, the build of each landing and what the roles build. It waits for its place in `builds`, says for whose
builds and when its turn has come, and then is the command itself, below `container/cmd/neomoon-track`: output and exit code are the command's, and the board shows
the build and what it waits for where the role can write to `~/claude/.services/tasks`. Inside another turn it runs at once.

```nu
neomoon-pueue status --group builds           # who builds and who waits: <role or host>-<number>
neomoon-pueue pause --wait --group builds     # what builds goes on, nothing new starts
neomoon-pueue start --group builds
```

A task there is a place, never the build: killing one stops no build, and a place that is lost is asked for again within 5 minutes.
To stop a build, stop its command. Builds with a place share the lock `~/claude/.services/locks/build.lock`; one that goes by the
lock alone has it for itself. When the queue is down or has 50 builds in it, or the host has not answered for 5 minutes, it says so and
goes by the lock alone, also during a pause; on a host without 2.0 it always goes by the lock. From a container or a sandbox the place is asked
for by a request of kind `build` to the host service, which carries a ticket's name and no command. A role can keep the place, or the
lock, for as long as it likes: the queue orders those who ask, it does not stop one who does not.

Each agent at work in a 2.0 session, also a nested one or one in the foreground, has one running task in `agents`, named
`<session>-<kind>-<number>`. It is counted, not held back: the task starts although the group is paused and full, only waits
(`neomoon place run`), and ends when the agent does; killing it stops no agent. The running generation knows the agents from the
sessions' journals and gives one without a task a new one, at each change and every 30 s while any is at work, so the
tasks are back after a crash or a restart of either side. When the queue does not answer, `journalctl --user -u neomoon-v2-trial` has
one line, and one when it is back. Of more than 100 agents the oldest have a task. An agent that waits only for its own command
is over until it is woken. Agents of 1.0 sessions and those of a Workflow are not in it. To compare with what the budget governor counts:

```nu
neomoon-pueue status --group agents
python3 ~/claude/_tools/neomoon/container/session_agents.py    # role and description of each
```

### A service in 2.0

A service of the manager's container moves by `neom restart <service>` on the host, and back by another command. `errwatch`, `usage-db`,
`budget-governor` and `scheduler` can, once the manager's session has (on a host without one, the mechanic's); `docs`,
`schedules`, `graphs`, `agentstats`, `metrics`, `host-commits` and `take-in` can at any time; `haiku` once the manager's session has, or on a host without one.
`neomoon-gateway`, which the first editor slot's container has, can at any time too. `proxy` comes after the pages that it gives out.

```nu
neom restart errwatch   # hand it to 2.0, or restart it there
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py errwatch stop   # give it back to the container
```

While the agent you talk to is still on 1.0, `neom restart <service>` restarts it in the container; `service.py <service>` without
`stop` moves one all the same. One that was given back is handed to 2.0 again by the next `neom restart`.

`<n>` is the running generation. It needs no restart of the container. The new copy starts first and says whether
it can work (`run check`); only then the container's copy is stopped. If it cannot, or the old copy does not stop,
the container keeps the service and the command fails. At a restart in 2.0 the old copy ends first; when the new one cannot
work the old one is started again, and only when that fails too the container has the service.

After an update no service is to be restarted by hand: once a new generation has proved good (ten minutes), the host service
starts each service that 2.0 runs again on it, one every half minute, those of the phone and the links too. Each is tried once for a
generation: one that fails goes on as the copy before, and the agent you talk to is told (`service-old`), also when it had to go
back to the container, from where only `neom restart <service>` hands it to 2.0 again. Left alone are the
editor slots and a service that was given back, stopped, or put back by `neom undo` since; the roles' sessions follow when they are idle (`neom restart <role>`, above). Which
generation a service runs is read from the paths in its spec (`~/.local/state/neomoon-v2/services/<name>/role.json`); what was
done is in `~/.config/claude/services-renewed.json`. The mechanic restarts any of them, but no editor slot, by `claude-mechanic-request link restart <service>`.

Which side has it is said by the file `only` in the service's folder: `2.0`, or none for the container, whose
`claude-services` goes by the same file, at its next start too. 2.0's copy starts nothing while the file says otherwise or
the container's copy runs, and holds a lock (`turn`) while it works, by which `claude-services start` is refused even when `only` is lost. When
`only` says `2.0` and nothing runs there, the service stands still: 2.0 tries again with its pauses and tells of the third failure,
and for `errwatch` the mechanic's gauge finds that no scan worked.

None of them but `take-in`, `haiku`, `neomoon-gateway`, `neomoon-iroh` and `proxy` has a network there. `host-commits` still reaches the other hosts, through the socket of
`neomoon-run`.

Its sandbox (`errwatch()` in the script) has the logs of the services one by one, never their folders, which hold keys. A
service that is new since then is watched after another call of the command. One that was retired since then keeps
errwatch from starting again until that call. It writes the manager's and the mechanic's box, not the user's words in them. Its own output goes to its `log` as before, with the lines
`claude-services: starting` and `claude-services: exit <n>`, so the error watch and the doctor read a service of 2.0 as any
other. A sandbox that is killed whole or never starts writes no such line; that is told of by 2.0.

`usage-db` reads (`usage_db()`) the transcripts and `usage.jsonl` of the manager and the mechanic, never the sign-in beside them, and
the mechanic's `repairs.jsonl`; it writes its own folder, where the scheduler and the governor read
`forecast.json`.

```nu
neom restart usage-db   # hand it to 2.0
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py usage-db stop   # and back
```

The Claude state of the manager's container (`~/.claude`
there) is not imported any more, but for the transcripts its hook brings at the end of a turn (`container/usage-hook.sh`): not its plan samples, nor
`claude agents`, nor the runs of its subagents. What was imported stays, and on the way back the import goes on where it was.

```nu
neom restart agentstats   # hand it to 2.0
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py agentstats stop   # and back
```

`agentstats` (`agentstats()`) reads main of the launcher's clone (without the clone's config and hooks), `errwatch`,
`tasks/records`, `~/claude/context`, the merge queue and `usage-db`; it writes its folder, where `graphs` reads
`agents.sqlite`. It has no work tree (`~/claude/.services/worktree/tree`), so there its commits have no `node` or
`stream`. The checkout must be a worktree of a clone in `~/claude/.bare`.

```nu
neom restart metrics   # hand it to 2.0
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py metrics stop   # and back
```

`metrics` (`metrics()`) reads the folder `host`, where the host service writes what systemd counts of each unit (`status.json`) and the
daily clean its runs (`clean.jsonl`), and records both every 5 minutes; the names and labels are in the header of its `collect.py`. It
writes its own folder, which is that of the metrics store: nothing on the host writes the store. `errwatch` and `take-in` write
the store too, but not what the container starts from that folder. The container must have been restarted once with `metrics` in it, or the command is refused.

`budget-governor` and `scheduler` wake the manager, the governor also the operator (`queue-next`) and each role by its cards (`board`). Both go on from the state in their folder, so a handover only delays a wake:
of a schedule due meanwhile the fire comes a few seconds later, once. A copy that is killed between the line on the bus
and its state, at the end of that pass, sends that one again.

```nu
neom restart scheduler   # hand it to 2.0
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py scheduler stop        # and back
neom restart budget-governor   # hand it to 2.0
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py budget-governor stop  # and back
```

The governor (`budget_governor()`) reads the forecast, `host/status.json`, the task records and streams, `~/claude/context` and the briefs;
it also reads the old watch's stamp `mechanic/watch-queue`; it writes its folder, `usage-db` (its table in `usage.sqlite`) and the
boxes of the manager, the operator and the other roles of 2.0, without the user's words in them. The scheduler (`scheduler()`) reads the schedule
table, the forecast, the manager's heartbeat, the budgets and the checkout; it writes its folder, without the channel token in it, the event log and the
manager's box. It takes up a changed table within 5 s, whoever changed it. Its page is the service
`schedules`, which fires nothing on time.

```nu
neom restart schedules   # hand it to 2.0
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py schedules stop   # and back
```

`schedules` (`schedules()`) reads the schedule table, the forecast and the heartbeat; it writes its folder, the requests in
`sched/fire` and the scheduler's folder (not the channel token), where `schedule.org` is replaced. In 2.0 it serves its page on
the socket `sock` in its folder, to which the manager's proxy routes `/schedules/`. The manager's container must have been
restarted once with that in it, or the command is refused.

```nu
neom restart graphs   # hand it to 2.0
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py graphs stop   # and back
```

`graphs` (`graphs()`) is Grafana: the program and its two plugins come with the generation, so nothing is installed when it
starts, and its dashboards and data sources are the generation's too. It reads `usage-db`, `agentstats` and the host's
status; it writes its folder, and the metrics store and `keyboard`, whose databases SQLite may have to write beside. The
history stays in those databases. It serves `/graphs/` on the socket `sock` in its folder, to which the manager's proxy
routes. As for `schedules`, the manager's container must have been restarted once with that in it.

```nu
neom restart docs   # hand it to 2.0
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py docs stop   # and back
```

`docs` (`docs()`) reads what its documents are made from: the task records, the reviews, the open permission requests (not
the answers), the pending questions, `~/claude/context`, the `look`, `warnings` and `emacs` folders, the role names and the
host's role files. It writes its folder, where its sockets stay, so the gateway in the editor's container connects as
before. Its `neomoond` is the running generation's. The role colours are merged at each start. The document `doctor` is
empty there, so the phone shows no checks: the doctor would report on the sandbox.

```nu
neom restart host-commits   # hand it to 2.0
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py host-commits stop   # and back
```

`host-commits` is the link alone: `take-in`, which takes in what it fetched, moves by itself, before it or after, and until the container has
been restarted once with `take-in` in it the command is refused. A note is sent once: while one is on its way the service holds its file `busy`, for which the
command waits (45 s at most), and one that was not begun stays in its box for the next copy. A note that another host sends
in the seconds without a copy is refused there, and its sender is told.

Its sandbox (`host_commits()`) reads the clone, `identities`, the bus and the sessions' `stream` folders, and writes its folder and the
boxes of the roles that have an inbox, not the user's words in them. It is wider than a role's in two things: the socket of `neomoon-run`,
through which it reads the other hosts (`on`), follows their sessions and sends notes under any role's name, and `shim.sock` of every session
here, which would also take words, approvals and a stop: that only reading is passed on is the program's doing, not the
sandbox's. A role that is new since then has no session or notes over the link until another call of the command,
which `claude-mechanic-request link restart host-commits` gives too.

```nu
neom restart take-in   # hand it to 2.0
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py take-in stop   # and back
```

`take-in` (`take_in()`) writes the checkout, its clone, the merge queue, the metrics, `~/claude/operator/joins`, the mechanic's folder, where the lease
is, and its box of the bus, not the user's words in it; it has no stream and no socket. `neom-land` and what it runs are the generation's: a change of them reaches it
with a new generation. Its git sees the clone without the clone's config, hooks and attributes, so nothing
that they name runs. The checkout has to be a worktree of a clone in `~/claude/.bare`. A join that is under way is waited for 45 s,
then cut off, and the next copy makes it again.

The gate runs code of the other host before that is on main, so it has walls of its own in there (`core/neomoon/sandbox/gate.py`).
That code writes the join's worktree, the sandbox's Nix store, a home that only the gate has and `/tmp`. It reads the checkout, the
clone and the other joins, nothing of `.services`, and it has the network. The store lies beside the spec, in
`~/.local/state/neomoon-v2/services/take-in/store`, and grows; with the service given back it can be deleted.

```nu
neom restart haiku   # hand it to 2.0
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py haiku stop   # and back
```

`haiku` (`haiku()`) has its own folder, a home, the claude binary (read-only) and the network, nothing else of `~/claude`; its
`env` file is not read, as any role can write there. It takes over the Claude sign-in of the manager's container; the sign-ins of MCP servers in the same file stay there. claude renews a sign-in with a key that works
once, so two copies would end each other: once the container's copy has ended, the command writes the sign-in into the sandbox's home
(mode 600) and takes it out of the container's file, and `stop` does the reverse after the sandbox has ended. Both wait up to 45 s for a call under way.
A sandbox that is killed keeps the sign-in in its home, `~/.local/state/neomoon-v2/services/haiku/home`: do not delete that before `stop`. A command that was cut off is
given again; where both sides have a sign-in then, the later one is kept.

The command ends with one short call of the model, as only that shows whether the sign-in still holds. Without an answer the service and
the sign-in go back to the container (at a restart, once the copy before does not answer either). When the sign-in ends later, repairs stop and the service's `log` says so: `stop`, sign the manager in (S in Neomoon's
menu), then the command again. While 2.0 has the sign-in, a sign-in for the manager's container is refused with that hint. Before `neom move back manager`
give `haiku stop`, or the 1.0 session finds no sign-in.

```nu
neom restart phone   # hand it to 2.0, or restart it there
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py neomoon-gateway stop   # and back
```

`neomoon-gateway` (`gateway()`) is the door of the user's phone. Its sockets, `sock` for the proxy and `tunnel` for
`neomoon-iroh`, stay in its folder, as do the devices' keys (`devices/`), open pairings (`pair/`) and the phone app that `just home`
publishes (`apk/`): nothing is copied, neither of the two is restarted and no phone pairs again. A switch does not hand it over; after
that one command it follows each new generation like the others. Given back while `disabled` is in its folder (the last device was
removed), it stays off until the next pairing. Both ways the phone loses its connection
for some seconds and connects again by itself. 2.0 has it once it answers on `sock`; if it does not within 60 s, the copy
before gets it back, at a handover the container. It needs the editor's packages (`~/.config/neomoon/editor`), for the fonts and libraries that a phone gets.

It has the network, for the notifications it pushes, and no port. It writes its folder, the user's words to every role, the
boxes of the bus, `uploads`, `~/claude/.tmp/shared`, denials, the answers to widgets, and the host's requests that only the user
may make. It reads what a phone is shown: the sessions' `stream` folders, the documents, the task records, the terminal's
mirror, and for pictures the folders that roles write in (`pictures()`). It has neither the transcripts, `edge`, a Claude
sign-in, the tunnel's key nor of `proxy` more than `root.crt`. A picture that lies in `_tools`, in a folder whose name begins with a dot or in
one that no role has is not shown.

It is wider than a role's sandbox: it speaks as the user, and it reaches `shim.sock` of every session and the editor's calls
(`bus/editor/rpc`). Of its `env`, which any role can write, only `NEOMOON_DEVICE_LINK_HOST`, `NEOMOON_UPLOAD_MAX_MB` and
`NEOMOON_DOWNLOAD_MAX_MB` count, at the time of the command. Give the command again when a role is new, or the phone cannot reach
it, and after a switch that brings other packages without a new generation. `neom device add|del`, `neom move` and
`claude-mechanic-request link restart neomoon-gateway` give it by themselves.

```nu
neom restart neomoon-iroh   # hand it to 2.0, or restart it there
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py neomoon-iroh stop   # and back
```

`neomoon-iroh` (`iroh()`) is the tunnel by which a phone or the user's other computer reaches the gateway ([`docs/iroh-tunnel.md`](iroh-tunnel.md)). Its
key, `ticket` and `allowed` stay in its folder, so nothing pairs again and the other end needs no change. Both ways a device
loses its connection for some seconds, up to half a minute, and connects again by itself. 2.0 has it once the node is up and, at a handover, has
reached a relay; if not within 60 s, or while the host is offline, it goes back to the container. A restart of one that 2.0 has asks for no relay.

It has the network and writes its folder and the gateway's open pairings (`pair/`), which it uses up. It reads the gateway's folder, for the
socket `tunnel`, without the devices' keys (`devices/`) and its `env`, and `proxy/fwd`, where the services' sockets are; nothing else of
`~/claude`. Of its own `env` only `NEOMOON_IROH_ADDRS` counts. With `remote.iroh.port` its sandbox holds that UDP port: the
handover ends the relay into the container, and the host service starts that again within a minute of the way back. A changed port
takes effect with the next `neom restart neomoon-iroh`. The links between the user's hosts (`on`, notes, commits, packages) do not use it: they
go through `neomoon-run`, which has a node of its own.

```nu
neom restart proxy   # hand it to 2.0, or restart it there
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py proxy stop   # and back
```

`proxy` (`proxy()`) is Caddy, from the generation, on the host's ports: the phone app's download while a pairing code is live, and the
pages behind the login. Without a password (`claude-services proxy-password` in the Manager's container) everything but that download
is 403. Its authority stays in `proxy/data`, so a paired phone trusts it as before. Its configuration is made by the command, outside
`~/claude`; it has no admin port, and Caddy's sandbox sees its own folder and those of the services below, of the gateway's not the
devices' keys nor the open pairings.

Its sandbox holds the ports that `programs.neomoon.ports` leads to 8080 and 8443 of the container, and without an entry for 8080
that one on the host's loopback. The handover ends the relays into the container, and the host service starts them again within a minute of the way
back. A port opened with `neom port add` alone is not taken along: declare it. 2.0 has the proxy once it answers on each port, else it goes back.

It reaches sockets, never a port in the container. So it gives out the gateway, `graphs`, `schedules` and your own services with `page = true`, each
while it serves on `sock` in its folder:

- One that 2.0 has, or moves there later, needs no restart of the proxy. Given back to the container, where it listens on a port, its page
  answers 502 until it is in 2.0 again. A service of your own that serves on `sock` in the container too is reached there as well.
- Any other service with a `PORT`, and the paths of `claude-services route add`, have no page while 2.0 has the proxy. The handover names those
  that a browser loses, and is refused while a paired device has one of them (`neom device forward`).
- Each page also has its socket in `proxy/fwd` for the tunnel, so `neom device forward add|del` needs no restart. The tunnel's node decides who may open it.

After a change of the login in the container (`proxy-password`, `proxy-open`, `proxy-rotate-session`) or of `proxy/hosts` or the declared ports, give `neom restart proxy`.

To move another service of Neomoon's: a function in `service.py` that names its folders, and a `run` that takes the word `check`.
One of your own needs neither ("Your own services").

### An editor slot in 2.0

The same command hands an editor slot to 2.0, by the name of its service: `claude-neomacs-b` is dev, `claude-neomacs` stable. Move dev
first and work in it for some days. Nothing else hands one over, no switch and no start.

```nu
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py claude-neomacs-b        # hand dev to 2.0, or restart it there
python3 -I ~/.local/state/neomoon-v2/generations/<n>/share/neomoon/core/neomoon/sandbox/service.py claude-neomacs-b stop   # give it back to its container
```

The open frames of that slot close, both ways; `neom emacs dev` opens one again. State, socket, errors and settings stay in the slot's
folder. The daemon has the slot only once it answers on its socket. When it ends before that or has not answered after 90 s, the
sandbox before, or at a handover the container, gets the slot back by itself, and the command prints why with the end of the slot's `log`.

It runs from `~/.config/neomoon/editor` as that was at the command and builds nothing: after a switch that brings other
packages, give the command again. Without that folder it is refused. The Elisp is that of the slot as before, live from the checkout or the
promoted one, and `live reload` works as before.

While 2.0 has a slot (`only` in its folder says `2.0`), the supervisor, the rolls and the doctor leave its container alone and
`neom restart dev` restarts the sandbox. The container that ran it stays up without a daemon until it is stopped or the
machine restarts. The first slot's container always stays, for the gateway. If the slot is given back while its container is down, the host
service starts that.

The sandbox (`editor()` in the script) is wider than a role's. It has all of `~/claude` to write, but for the `run` files that its services had when the
sandbox was made; the words you say to the roles, the secrets you type, the display, the filtered session bus, the GPU's
nodes and the host's whole Nix store, read-only. It has no limit on memory. It has not the Claude state of the roles, and not the Nix
daemon: `nix develop`, `nix build` and language servers that are not in the packages do not work in it.

Give the command again when a role was declared for 2.0 or the host's configuration changed: the sandbox holds the folders
and settings that there were. `neom move` does it by itself. After a role was declared so, a slot that is given back also needs
`neom restart editor-dev`: its old container has not got the folder for the words to that role.

## `neom-report`

```nu
neom-report [file] <title> [with logs]
neom-report show [<n>]
neom-report reply <n> <text>
neom-report check
```

Reports are issues in the private repository named by `report.repo` in the host config, over
`gh`; the token is `${XDG_CONFIG_HOME:-~/.config}/neomoon/report-token` (mode 600) and stays on
the host. `file` takes the body from stdin; `with logs` appends redacted 50-line
tails of the start, update and supervisor logs. The issue numbers filed from a host are kept in
`~/.local/share/neomoon/reports.json`; `show` lists them with their state and closing comment,
`reply` comments, and `check` (also run by start and every 2 minutes by the host
service) prints and raises a scheduler alarm for each report that closed
or got a reply. `bin/neom-report` (run by path; it needs no host command) writes a
`report` request to the host service, which files it (20 filings or replies an hour). Without a
repository or token it fails and says what is missing: tell the user, do not work around it.
Never put secrets or private content in a report. Never put personal names, role names or identities, usernames or host-identifying details in a report or its comments: use role words (the manager, the mechanic, a custom role) and generic placeholders. The maintainer side is
`bin/claude-report-inbox` (list, show, reply, fixed, publish-close, close; an issue closes only once its fix is published) (the mechanic's side).
