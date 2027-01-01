# Updates and the host service

How new launcher code reaches a host, how containers are rolled onto it, the host service that
does it. Upgrade steps for a host's configuration are in
[`docs/upgrading.md`](upgrading.md).

## Updates

New launcher code arrives with a home-manager switch, and only that way: the host's module writes
the commit its flake lock pins to `~/.config/neomoon/pin` (`{"rev", "url"}`) and restarts the host
service, so the switch never waits for a build. The service (`bin/neom-host`, see "The host
service" below) checks the clone out at that commit, starts itself again from the new code and
runs `bin/claude-update sync` in the background, which stages the image for that commit
(`claude:staged`: first `podman pull ghcr.io/dsktd/neomoon:<full rev>`, the image CI
(`.github/workflows/publish.yml`, `just ci-image`/`ci-nix`) published from main and signed keyless with cosign, staged only after
`cosign verify` by digest names that workflow on main as the signer, else a local build (a failed
check also raises an `update-unverified` alarm); `NEOMOON_IMAGE_REGISTRY=""` always builds (a set one is the only registry tried); progress in `~/claude/.services/update/stage-state` and `stage.log`, shown on
Neomoon's status line) and then recreates the containers from it. A
role that works meanwhile (a turn, an agent, a shell command that has run for a minute: `claude-busy turns` in
its container) keeps its container and the others go ahead; the host service recreates it by itself once it
has been quiet for 5 minutes (`~/claude/.services/update/held.json`, shown on the Services page). The manager
is never taken by that timer while its session answers (a heartbeat under 10 minutes old), as no probe sees all it
started: it gets an `update-ready` alarm and recreates itself with `request-update.sh`. A running stable editor (a slot with promoted code) is not
recreated by a switch at all: it is noted in `update/waiting.json`, its strip says "Update waits for your restart", and
it takes the image with `neom restart editor-stable` or at the next boot. `neom host sync --force` recreates all at once, over that work. A roll that stops is tried once more by
itself after 30 s, leaving alone the roles that are up on the new image. A build that failed, or a
roll that failed twice, is not tried again by itself for the same commit
(`~/.config/claude/sync-failed`): `neom host sync` retries by hand, in the foreground, and goes on
where a roll stopped.

**`neom release [--dry-run]`** (maintainer, the manager's container; `dev/neom-release` through the flake
app `release`, its tools pinned by Nix) does the whole chain: publish Neomoon (main's new commits on top
of what is published, to origin and tangled, under the lease; never squashed, never forced),
`just update neomoon` and a plain push of the dotfiles' nixnixnix to their origin,
`claude-report-inbox <inbox> publish-close`, one summary line with where the CI runs are. It does not wait for
them; hosts that follow take only a passed run. A release that was killed is run
again: each step that is already done (origin has main's tree, the pin is the published commit, the dotfiles' origin
has their tree) is skipped. `--dry-run` prints the steps, marks the ones it would skip, and
pushes nothing. Before any push a guard fetches Neomoon's main and the dotfiles' nixnixnix from their origins and refuses
(naming the differing paths) unless the local branch has the remote's commit, or one
with its tree (in the dotfiles `just sync` takes the remote's work in). Neomoon's commits after that one go out,
copied onto the remote's when the ids differ, so an older private history stays private. `neom-release guard`
and `dry-run` print the verdicts. The same guard refuses when what goes out (the tree of Neomoon main and dotfiles nixnixnix, and every new commit) holds a path the checkout's `.gitignore` lists, the rule of the dotfiles `.githooks/pre-commit`.

**From the store** (`programs.neomoon.fromStore = true;`, the way forward): `neom` and `neomoon`
are `programs.neomoon.package` (the flake's `packages.default`) on PATH, and
`neomoon-host.service` runs `<store>/bin/neom host run`: no clone, no `ExecStartPre`, no pin file, no
auto-follow, no `~/.local/bin/neom` link. The package's wrapper exports `NEOMOON_REV` (the flake's
`self.rev`, else `nar-` and the first 12 characters of its `narHash` for a tree with no commit);
`lib/rev.nu` (`rev`) returns it, or `git rev-parse HEAD` of a checkout, and is the one source of the
launcher's revision for the image record, staleness, `neom --version`, `neom host show` and the
status line. A switch is the update and a home-manager generation the rollback: the switch restarts the
service, which at its start runs `claude-update sync` in the background (it does nothing when the
image record already has this rev; else it pulls CI's image for a published rev or builds from the
read-only store source) and rolls the containers as before, health gate included. The dev loop is the
dotfiles input: the Neomoon input as `git+file:///<home>/claude/.bare/<this repository>.git?ref=main` (locked to a commit,
so a real rev), then `nix flake update <input>` and a switch.

**Auto-follow** (clone mode; on once `autoFollow.dotfiles` is set) saves the switch for a Neomoon-only
update. The module (`nix/auto-follow.nix`, part of `homeManagerModules.default`) declares
`programs.neomoon.autoFollow.{enable,interval,dotfiles,branch}` and generates the marker
`~/.config/neomoon/autofollow` and the user timer `neom-follow.timer` (a minute after the session
starts, then every `interval`, 1h). Each run (`bin/neom-follow`, tools pinned by Nix) reads the
published main; when the dotfiles branch's head pins exactly that commit in `flake.lock` and a CI
run of that head has succeeded, it writes `~/.local/state/neomoon/follow.json` (`{rev, url, base}`).
`lib/pin.nu` then reads that commit as the pin, only while the marker exists and the switch's pin
is still `base`, and `neomoon-host` applies it through the usual path (held under local work, not
under a running update, a `pin-follow` alarm when the commit cannot be fetched). A newer switch
overrides it. Off switch: `programs.neomoon.autoFollow.enable = false;` and a switch (the marker
goes, the pin is the switch's again).

`neom host pin [<rev>|off]` runs local code on the host without a publish: it writes
`~/.local/state/neomoon/pin-local.json` (`{rev, url}`, a commit of `~/claude/_tools/neomoon`, default
its main), which `lib/pin.nu` reads ahead of auto-follow and the switch's pin. The host service
fetches that commit from the checkout itself, so neither running nor updating needs GitHub, which
is only where Neomoon is shared. `neom host sync` applies it now; `off` goes back to the switch's
pin. A commit that is on no published image is built on the host.

A host installed with `just install` has no switch. There, in the checkout:

```nu
just update             # git pull --ff-only, then the same bin/claude-update sync, in the foreground
```

What is left on the command line acts on the images as they are:

```nu
neom                  # what runs, and what runs an older version
neom restart <role>   # recreate one role's container on the current image, gated
neom undo <role>      # recreate one role's container on its previous image, gated
neom restart          # the same for every container with an older image or plan, and 2.0's sessions and services
```

There is one session engine, `neomoond session`; no manifest key selects an older one. A session fault is rolled back with the image pin (`neom undo <role>`).

A recreate is a roll (`lib/roll.nu`): the manager first, then the editor's containers, one a slot (dev's
`claude-emacs-b` and stable's `claude-emacs`, keys `editor-b` and `editor-a`, an added slot's `editor-<name>`; the old key `editor` still names the first slot for `claude-update retry|rollback`; its image record starts again under `editor-a`), idle ones first: those
`editor use` does not name come first. An editor's container stays as it is, on its old image unless a restart
just before had put it on the new one (`images.json` records which, and the log line says so), when its plan is the
same and the launcher it runs still serves it (`serves`): in a checkout that is the slot `editor use` names; from the
Nix store, where every switch has another launcher directory, it is that slot or a promoted one (stable), when no
file it uses differs (`container/`, `core/`, `bin/`, the Containerfile, `seccomp.json`). A promoted slot takes
`container/emacs-next` live from `neomoon-promote`, so a difference there does not recreate it; a live slot (dev) is
recreated for it. A kept container's launcher directory has a GC root, `~/.local/state/neomoon/roots/<container>`.
Then the other roles one at a time, the
mechanic last. From the Nix store a switch also leaves the manager's and any other role's container as it is, at
work or not, when its plan is the same and nothing it uses differs (`stays`): `container/emacs-next`, another role's
directory, a plugin's version and, with a `~/claude/_tools/neomoon` checkout, `bin/` do not count for it, the skill
does. A recreate someone asks for (`request-update.sh`, the Recreate button) always recreates the roles.
Each must pass a health gate (its container runs and passes its own health check three polls in a row within `update.gate_seconds`, 180 by default) before the next is touched. A
role that fails twice stops the roll: the roles after it keep running on the old image, its last log
lines and plan are written to `~/claude/.services/update/failed-<role>.log`, and the mechanic is
woken to repair it. The mechanic can ask the host to retry that role or to put it back on its
previous image (a `role` request to the host service, `bin/claude-role-on-request`: fixed
commands, role names checked, rate-limited, logged in `~/claude/.services/mechanic/role-request.log`); the host
acts only on published code: a clean checkout at its pin, or the Nix package's store path, which has no pin. When the
mechanic itself fails, or its session is not up (no heartbeat for 10 minutes, or in 1.0 its container is off), the role goes back to its previous image automatically,
once. `bin/claude-supervise` hands a role it gave up on to the same path. Nothing loops: when the
attempts are used up the manager is told (`update-failed`), or the user by a desktop notification
when the manager is down. Each role's current and previous image are in
`~/.config/claude/images.json` (the previous image is tagged `claude:previous-<role>` so pruning
keeps it).

The gate is the container's podman health check only. The host service (`neom host systemd add`, or the host's home-manager module)
must be running for any of the automatic repair to happen.

A restart of several roles (`neom restart`, the roll) is staggered: preflight and the
snapshot once, the mechanic and any other agent checked, then the manager alone until it passes the
health gate (`roll gate`), then the rest. Without another agent among them, the containers go in one wave. A
manager that fails the gate leaves the others running. `neom restart` gates every container it
recreates, the editors' too, records the image it runs and puts one that fails on its previous image, else escalates as the roll does (the
mechanic). Programs use `neom internal recreate`, which only escalates; its `--no-gate` is for a caller that checks by itself: the roll and
`bin/claude-supervise`.

## The host service

`neomoon-host.service` is the one long-running host process next to the containers
(`neom host run`, `bin/neom-host`). In one loop it:

- answers the containers' requests: one JSON file each in `~/claude/.services/host/requests/`,
  `{"id", "kind", "from", "ts", "args"}`, kinds `restart`, `role`, `recreate`, `report`,
  `sync`, `service`, `side`, `unit` (start or stop a unit declared in `hostServices`, or start, stop or restart a service of the manager's container or of 2.0 listed in `roleServices`), `link` (the mechanic restarts `neomoon-iroh`, `neomoon-gateway`, `host-commits`, `take-in` or another service that 2.0 runs, no editor slot) and `build` (a place in the queue of builds, `docs/operating.md`, "The queue"). Each kind is answered by its fixed script with the checks and limits it
  always had, one request at a time; the answer is `~/claude/.services/host/results/<id>.json`
  (`state`, `ok`, `text`). `recreate`, `service` (restart one service of the manager's
  container) and `side` (recreate one side role's container, never the manager's) are the user's own and are only taken from
  `requests/cockpit/`, which only Neomoon's container can write;
- starts a role container that is missing, stopped or unhealthy (`bin/claude-supervise`, every
  30 s; at the service's start before the image is synced, the editor first), writes the status snapshot for `neom doctor` (`host/status.json`) and checks the filed
  reports (every 120 s). Of the snapshot, each of `containers` has `started` (epoch seconds) and `memory` (bytes, its
  cgroup's), and `v2` is what 2.0 runs (null without it): `sessions`, one per role, service or editor slot (`name`,
  `unit`, `state`, `started`, `memory`, and `health` as 2.0's program answers `{"ask":"health"}`: `alive`, `rests`,
  `failed`, `reason`), and that answer's `ok`, `generation` and `checks`. A program that does not answer in 3 s leaves
  `health` and `ok` null and says why in `error`;
- holds the role containers at the CPU limit (`neom cpu`, `lib/cpu.nu`, at the supervise tick): the chosen
  mode, or `low` while a game runs, which it looks for itself where `programs.neomoon.games` is on (`lib/games.nu`);
- turns on lingering for its user at its start (`lib/linger.nu`), without which systemd ends the containers at the
  last logout; when the system refuses, its log and `neom doctor` say the command to run;
- starts the services that 2.0 runs again on a new generation that has proved good, and the roles' sessions once each is idle,
  but not the manager's (`docs/operating.md`, "A service in 2.0");
- sweeps the task list at the supervise tick, so a `neom cmd` cut off with its terminal ends as lost;
- follows the pin: `~/.config/neomoon/pin` names the commit and the clone URL. The checkout is moved
  only while it has no uncommitted change to a tracked file and no commit that was never
  published (`lib/pin.nu`), and never while an update builds from it. A host without the file
  has no pin: its checkout is never moved and nothing is built by itself.

```nu
neom host show           # the unit, the pin against the checkout, the last 10 requests, failures
neom host sync [--force]   # follow the pin and build and roll now; --force moves over local commits
neom host systemd add    # install and start the unit (also del, show)
journalctl --user -u neomoon-host
```

A recreate ends everything in the container; the sessions
resume afterwards. Services with a `drain` (the build queue) are asked first to start nothing new and
to finish what runs, for up to 10 minutes; with `--force` a job that is cut runs again afterwards. Scripts under `container/` are mounted at `/opt/neomoon` (the pinned checkout's), so most changes there need no image build. A session inside
asks for a recreate on the current image with `sh /opt/neomoon/request-update.sh`, and a remote client's `M-x neomoon-remote-recreate` does the same; neither brings new code (see the skill's `reference/operations.md`).
