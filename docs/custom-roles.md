# Host-local roles

The repository ships neutral role words only (`roles/roles.toml`, `manager/ROLES.md`). Names,
personalities and roles one host needs but others do not live outside it, one JSON file per role in

    ${XDG_CONFIG_HOME:-~/.config}/neomoon/roles/<key>.json

The launcher mounts that directory read-only into every container at `/run/homun-roles`.

With the home-manager module, declare them in its option `roleSettings` instead: each key
becomes that file, its value the JSON. A key you do not declare keeps any hand-written file.

```nix
roleSettings = {   # in the module's options
  manager = { name = "Ada"; pronouns = "she/her"; emoji = "🧮"; colour = [ 240 200 90 ]; };
  mechanic = { name = "Wren"; pronouns = "he/him"; emoji = "🔧"; colour = [ 245 145 95 ];
               identity = builtins.readFile ./roles/mechanic.md; };
  reviewer = { name = "Reviewer"; job = "Reviews open branches."; container = true; };
};
```

A file whose `<key>` is a built-in role overrides the fields it sets; any other key is a new role.
Exactly one role is primary, the one `roles/roles.toml` marks `primary = true` (`bin/claude-roles
build` refuses none or two): a file that sets `primary` to anything else is refused, with an error
naming it, by `neom role`, `bin/claude-roles` and the container's merge (which drops the field).
The fields are those of `container/roles.json` (`name`, `status`, `emoji`, `colour`, `job`,
`trigger`, `model`, `may`, `never`, `reports`), plus:

- `subagents`: how the wisps of the role's subagents look (also allowed in the identities file, and
  for a built-in role): `name` (what they are called in the wisp cards and labels), `size`
  (`"small"`, the default, or `"normal"`) and `thread` (`false` drops the faint thread to the parent
  wisp). They always take their parent's hue, lighter.
- `identity`: text put first in the role's session prompt (container/start.sh), for every role,
  the manager included. It adds to the role's identity file or shipped default and replaces neither.
  Identity texts set the voice; the working rules are appended whatever they say.
- `container`: `true` runs the role in a container of its own, `homun-<key>`, through the same path
  as the mechanic's: it starts with every `neom container restart`, the host supervisor keeps it up,
  and `CLAUDE_ROLE=<key>` makes `container/is-role.sh <key>` true inside it. Its guide, start-up and
  settings may still come from `container/<key>/` (`CLAUDE.md`, `start.sh`) like a built-in role's.
- `seat`, `session`, `access`, `health`, `restart`: what that container is built from, the same
  fields the shipped manifests use (described at the top of `lib/roles.nu`). All optional: without
  them the container gets `~/claude`, its own Claude state and nothing of the other roles'. For
  example `"access": {"notify": true}` gives it desktop notifications. Check the result with
  `neom container plan <key>`.
- `session` and `wake` also say how the session is launched (`container/start.sh` reads them
  through `container/role-manifest.sh`): `session.model`, `session.first_prompt`,
  `session.workdir`, `session.name` (the plate, default the key), `session.mode`, and
  `wake.channel` / `wake.watch` for a role that brings its own channel plugin and watcher under
  `container/`. A `CHANNEL_SOURCE` that names no server of the `neomoon` plugin's `.mcp.json` (a
  custom key) is read by its generic `role` server: `neom-msg send <key> ...` arrives as
  `<channel source="role">`. Without them the role's first prompt tells it to wait for the user, and it works
  in a workspace of its own, `~/claude/<key>`.

A role key with no manifest (no shipped table, no field beyond its looks) is a safe worker: its
container runs no service supervisor and has no update rights (`access.services` and
`access.update` off), reaches nothing beyond `~/claude` and its own Claude state (every other
`access` field off), gets no wake channel or watcher (so no channel carrying the user's words),
starts in `~/claude/<key>`, and its first prompt says it is such a worker and to wait for the user.
Each right is given by setting its field in the role's file.

- `"seat": {"kind": "pane", "in": "manager"}` instead of a container: the role's session runs
  inside that role's container, started with `neom session attach <key>`.

A new role, for example:

```json
{
  "name": "Reviewer",
  "emoji": "🔹",
  "colour": [128, 128, 128],
  "job": "Reviews open branches before they merge.",
  "model": "Sonnet, low effort.",
  "identity": "You are the reviewer role.",
  "container": true
}
```

## Profile

The editor's stage region shows the profile of the role in focus: a card to look up who it is and what to go to it for. Every
role has one; without data it says what the first words of its `job` say. To fill it in, write
`~/claude/.services/identities/<key>.profile.json`, for a built-in role or your own:

```json
{
  "pronouns": "she/her",
  "title": "Reviewer",
  "looks_after": "Open branches, before they merge",
  "personality": ["Terse", "Fair"],
  "go_to": ["A second look at a change"],
  "stays_yours": "Merging"
}
```

- Every field is optional, and one line: up to three words for `personality`, up to two lines for `go_to`.
- A field that is not there comes from `profile` in the role's own manifest (a new role) or in `roles/roles.toml` (a built-in one).
- `identities/<key>.svg` is the symbol of its emblem: one `svg` element with a `viewBox`, dark, as it lies on a glow in the
  role's `colour`. Without one the emblem has the first letter of the name.
- The other agents, on the user's other hosts too, are told all of it but `personality` and `stays_yours` (`neom-msg who`,
  `docs/remote-run.md`): a line there is cut at 20 (`pronouns`), 40 (`title`), 120 (`looks_after`) and 80 characters (`go_to`).
- The editor watches the directory: a change shows at once, on paired devices too, with no restart.
- Its name and colour are the registry's, its host is `host` of `identities/agent.json`, and its model and what it does now
  come from its session.

## On 2.0

For the agent of a host with a role of its own that moves to 2.0 (`docs/upgrading.md`, "Moving to 2.0"). `neom move` takes
along every role that has a container with a session (`"container": true` or `"seat": {"kind": "container"}`), after the
built-in ones. Its Claude then runs in a sandbox on the host; the old container stays, without a session. What the
sandbox has is what the role's manifest says, and there is no permission prompt: what is not in it cannot be touched.

| In the sandbox                                                                         | Not in it                                                          |
| -------------------------------------------------------------------------------------- | ------------------------------------------------------------------ |
| its workspace, read-write: `session.workdir`, else `~/claude/<key>`                    | the rest of `~/claude`, `neom mount`s, your home                   |
| the folders of `session.folders`, at the path they have on the host                    | devices, sockets, Podman, systemd, the desktop                     |
| its own box of the bus; the user's words and messages of other roles arrive as before  | the boxes of other roles, so it can answer the user but not a role |
| the internet, git, Python, Nushell and the usual shell tools, a Nix store of its own   | the host's `/usr`, `/nix/store` and programs                       |
| the ports of the host services that `session.host_services` names, at `127.0.0.1`      | the rest of the host's `127.0.0.1`                                 |
| its `identity`, `session.first_prompt`, `session.model` (default `opus`), the playbook | what `access` and `wake` gave it, its `claudeSettings`, GitHub     |

A `session.workdir` that is all of `~/claude`, or in `_tools` or a dotted folder, is not given: the workspace is then
`~/claude/<key>`. The session starts in `/home/role`, so nothing loads a `CLAUDE.md`, skills or `.mcp.json` of the workspace; the role is told to
read the `CLAUDE.md` first. It ends when idle for ten minutes and the next message starts a new one, unless
`session.recycle` is `false`.

### Folders and tools

```nix
programs.neomoon.roleSettings.tester = {
  name = "Tester";
  container = true;
  identity = "You are the tester. You run the bench and write down what it measured.";
  session = {
    model = "sonnet";
    first_prompt = "Read plan.md in your workspace.";
    folders = [
      { path = "~/bench/data"; mode = "rw"; }
      { path = "~/bench/bin"; tools = true; }                          # read-only without a mode, and on its PATH
      { path = "~/claude/.services/bus/manager"; mode = "rw"; }        # it may write to the manager
    ];
  };
};
```

`session.host_services = [ "penpot" ];` lets it reach the port of that service, which the host declares under
`programs.neomoon.hostServices` (`docs/operating.md`, "Services on the host"). A name that is not declared there is refused.

Without home-manager the same goes as JSON into `~/.config/neomoon/roles/tester.json`. Each folder must exist and have no
link in its path. Name the smallest that does: never your home, `~/claude` or `~/claude/.services`. In its texts and scripts
use full paths, as `~` is `/home/role` there (`~/claude` works).

A folder with `tools` puts the programs directly in it on PATH. Scripts for `sh`, `bash`, Python or Nushell
(`#!/usr/bin/env ...`) and static binaries run. A program that Nix built, or a link into `/nix/store` as home-manager makes them,
does not: its libraries are not there. The role gets such a one with `nix shell` or `nix run`, from nixpkgs or from a flake in a
folder it can read.

A tool that needs more than files (a device, a socket, Podman, a service on `127.0.0.1`) does not work in there, and
nothing in the manifest changes that. Either let something on the host run it (a unit or a timer of your own) that takes
its orders from and leaves its results in a declared folder; what the role writes there is then input from a sandbox, so take
data from it and never a command. Or leave the role on 1.0.

### Moving it

1. `neom move check tester`: a `FAULT` stops the move; a `note` names what the role had and will not have. Declare what
   it needs, switch, check again.
2. `neom move tester`. `neom move` without a name moves every role that can; to leave one on 1.0, name the others one by one.
3. Test: `neom session attach tester`, and let it list its workspace, write a file there and run each of its tools.
4. A folder is missing: declare it, switch, `neom container restart tester`.
5. Back: `neom move back tester`. It has its container, all of `~/claude` and its old conversation again; what was said on 2.0
   is not in it, the files are.

On 1.0 stay for now: boxes (below), panes, and scripts for humans, which have nothing to do with a role and need no
change. A manifest's `health` that looks for a `claude` process fails after the move: take it out.

## A box: one program in an isolated container

`"seat": {"kind": "box"}` (optionally `"name"`, the container's name) makes the role a box: a
container that runs one program and nothing of Neomoon's. It gets none of the role base: no
`~/claude`, Claude state, claude-code volumes, bus or inbox, roles directory, host config, GPU,
display or notifications, and no session or `CLAUDE_ROLE`. The root file system is read-only
(`/tmp` is a tmpfs), all capabilities are dropped, and it is limited to 256 processes and 512 MB.
It starts with `neom container start <key>` or `neom container restart`, and the manifest's `health`
and the supervisor keep it up as for any role. The `box` table says what it gets (paths start
with `@root`, `@home` or `@state`):

- `mounts`: `[{src, at, mode}]`, the only host paths it sees (`mode` `ro` by default; the source
  of an `rw` mount is created). `/nix` is the shared volume, read-only.
- `secrets`: `[{name, at}]`, podman secrets (`podman secret create <name> <file>`) mounted at `at`.
- `env`: `{KEY: value}`.
- `release`, `program`, `args`, `log`: the entry `container/box/run` runs `<release>/bin/<program>`
  with `args`, `release` being a path inside the box to a link to a Nix build (mount the
  directory holding the link). Every 30 s it reads the link, and when its target changed it
  stops the program (TERM, 10 s) and starts the new one: a deploy is a new build behind the link.
  A crash restarts after 10 s; 5 crashes in 5 minutes end the entry with 1, and podman's
  on-failure policy and the supervisor take over. Starts and exits are logged to `log` (inside
  the box, default `/tmp/box.log`, rotated at 5 MB: point it into an `rw` mount to read it).
- `egress`: the hosts it may reach, such as `example.com` or `*.example.com` (any subdomain).
  Its network is the internal `neomoon-box-<key>`, created when missing, with no route out.
  A proxy container `<name>-egress` (the same image, `container/box/egress`: a CONNECT proxy
  in Python's standard library, /nix read-only, port 443 only, every other host a 403, one log
  line per decision, also appended to `egress.log` in the box's log directory when that is a
  `rw` mount) sits on that network and the default one, resolving outside names itself
  over UDP with the host's upstream nameservers (`EGRESS_DNS`: /etc/resolv.conf's, or
  systemd-resolved's upstream list behind a loopback stub): the container's resolver is aardvark of
  the internal network, which answers container names only, and podman's `--dns` only feeds it,
  and starts and stops with the box. The box gets `HTTP_PROXY` and `HTTPS_PROXY` pointing at
  it, and `NO_PROXY=127.0.0.1,localhost`. Without `egress` the box has no way out.
- `host_ports`: ports of the box that reach the same port on the host (`from host` relays,
  `lib/ports.nu`): the box gets those relays and no others.
- `chat`: the host path of a control socket of the program (it is in a `rw` mount of the box)
  that speaks JSON lines: a request `{"cmd":"chat","session":"<client>","text":"<text>"}` in, one
  answer `{"ok":true,"lines":["<reply>"]}` or `{"ok":false,"error":"<why>"}` out, a reply taking
  up to two minutes. With it the role has a chat in Neomoon: it is in the role switcher and the
  phone's To list, its tab shows the conversation, and its compose box sends to the socket
  (`session` is the sending screen, `neomoon-desktop` or `neomoon-phone`, so each keeps its own).
  The conversation is logged as JSON lines `{ts, who: user|bot|error, text}` in
  `~/claude/.services/<key>-chat/<client>.jsonl`; a failure is an `error` turn and the text goes
  back into the compose box. On the phone the gateway asks the socket (`session` is the device's name) and
  streams the log back, so the chat works there too. It reaches the editors through the registry (`/dev/shm/neomoon/roles.json`).

```json
{
  "name": "Fetcher",
  "seat": { "kind": "box", "name": "claude-fetcher" },
  "box": {
    "release": "/run/box/app/release",
    "program": "fetcher",
    "args": ["-config", "/run/box/ctx/config.toml"],
    "log": "/run/box/state/fetcher.log",
    "env": { "STATE_DIRECTORY": "/run/box/state" },
    "mounts": [
      { "src": "@root/.services/fetcher/app", "at": "/run/box/app" },
      { "src": "@root/.services/fetcher/ctx", "at": "/run/box/ctx" },
      {
        "src": "@root/.services/fetcher/state",
        "at": "/run/box/state",
        "mode": "rw"
      }
    ],
    "secrets": [{ "name": "fetcher-token", "at": "/run/secrets/token" }],
    "egress": ["example.com", "*.example.com"],
    "host_ports": [8081],
    "chat": "@root/.services/fetcher/state/ctl.sock"
  },
  "health": "test -S /run/box/state/ctl.sock"
}
```

`neom container plan fetcher` shows the box's plan and `neom container plan fetcher-egress` its
proxy's.

Commands, on the host:

```nu
neom role show            # every role; `local` says override or new
neom container start reviewer    # also stop, restart (any role with a container)
neom session attach reviewer     # its Claude, or --shell for a shell in its container
```

`bin/claude-roles list|show` merge the same files; `bin/claude-roles doc` stays on the shipped
manifests, so `manager/ROLES.md` never carries a local name.
