# Neomoon's Emacs: slots, apps, MCP tools, the Stage, the eval log

## Neomoon's Emacs

A 2.0 role cannot reach the editor: the MCP emacs tools, `neomoond rpc call`, sockets and the Stage
below are for 1.0 containers. The git tools work in both.

UI rules for any Emacs view: `docs/emacs-ui.md` in the launcher repository; the editor itself:
`docs/emacs-next.md`.

Neomoon is an Emacs daemon: Neomacs by default, unless the host config key `neomoon.neomacs` is false (service `claude-neomacs`, socket
`~/claude/.services/claude-neomacs/socket`), with GNU Emacs (service `emacs`, socket
`~/claude/.services/emacs/socket`) otherwise, and as the backup. Both run the same Elisp, the launcher's
`container/emacs-next/`, in the `claude-emacs` container; every other Neomacs slot (dev, `claude-neomacs-b`) runs in
its own, `claude-emacs-b` for dev (same mounts, `NEOMOON_SLOT=<id>`, no GNU Emacs, gateway or phone notifier;
`neom container start|stop|restart editor` covers them all). Their `only`
file is `editor` in both containers; their sockets work from every container through the shared
`~/claude`. From the manager you cannot start or restart either; on the host:
`podman exec claude-emacs claude-services restart <name>`. A slot whose `only` says `2.0` runs in a sandbox on the host
instead (`docs/operating.md`, "An editor slot in 2.0"): same folder and socket, no container, no Nix daemon and no
`claude-services`; the user restarts it with `service.py <service>`. `neom editor use <slot>|gnu` on the
host persists the choice, `container/editor-socket` resolves it for every entry point (host frames,
`neomoond rpc call`, the MCP emacs tools). Calls never fall back to the other daemon: a chosen daemon that
does not answer fails them (`~/claude/.services/editor/log`, a failed doctor row, which also names the
daemon that answered the last call). The GNU service does not start while
`~/claude/.services/emacs/disabled` exists; `neom editor use gnu` removes it and starts the backup,
`neom editor use stable` (or `dev`) puts it back. In the GNU daemon the tree answers the bus as `gnu`.

The phone's tree: the gateway serves each paired device its Elisp bundle from the promoted checkout (stable, the default) or
the live checkout `~/claude/_tools/neomoon/container/emacs-next` (dev; `NEOMOON_ELISP_DEV` changes it). The Stable and Dev buttons on the
phone's settings page choose and load it (no APK change); the choice is `~/claude/.services/neomoon-gateway/tree.json`, a JSON
object of device to `"dev"` read at every request. Way back when a dev tree breaks the toggle: `echo '{}' > ~/claude/.services/neomoon-gateway/tree.json`
(or edit the device out of it); the phone loads stable at its next check.

Slots: Neomacs runs as named slots, one table (`docs/emacs-next.md`, "The slot table"): `stable`
(`claude-neomacs`, bus name `neomacs`; older word `a`; good code) and `dev` (`claude-neomacs-b`, bus name `b`;
older word `b`; live code) as shipped, plus any the module's `screen.slots` adds (`claude-neomacs-<name>`). Each
has its own state, errors, settings, bus cursors and socket under its service directory; the binary and packages are
shared. `neom editor use <slot>|gnu` names the active one (`editor/use` holds its name); `neom emacs` opens a frame
on it, `neom emacs <slot>` on the slot named (every frame shows its slot's name in the strip; bold on the slot you
use) (with a Neomacs slot active, first through the host's own `neomacsclient` on that slot's socket; if that client
or socket is missing or fails, through the editor container). The roles a slot follows are declared
in Nix (`programs.neomoon.screen.slots.<name>.roles`, the manager by default; from its next start). The
active slot is the user's. Routing: `neomoond rpc call` and the MCP emacs tools go to the development slot (the first slot
with live code that is not active, else the first other) for an agent (a session another session started,
`CLAUDE_CODE_CHILD_SESSION`), to the active one for the manager, Neomoon's frames and scripts;
`NEOMOON_EMACS_TARGET=live|dev`, `neomoond rpc call --target live|dev|<name>` or a tool's
`neomacs_slot` (a name; `a` and `b` still work) overrides. `live reload` goes to every started slot with live code,
also the one the user is in (each slot's `health` file keeps the outcome); a slot with good code takes main by itself within
5 minutes, once a check in a batch editor passed, and goes back when the load has an error. The user switches slots with `neom editor use <slot>` on the host. The development slot has no
emacsclient fallback: down is `noserver: dev slot not running`. Develop and shoot in the development slot; never
restart the active one. Which is which is mechanical: `container/editor-socket` (behind `neom editor use`) keeps two
symlinks, `editor/active` and `editor/dev`, at the slots' service directories, swapped atomically on every look at
`editor/use`. Live calls resolve through `active`, dev calls through `dev`, and the rpc router refuses a dev call, or
one to another slot by name (`refused: dev call blocked ...`, nothing sent, never routed to live), unless it and
`active` name different Neomacs directories and sockets and its daemon's bus registry reports a slot other than the
active one. Never work around a refusal or reach the active slot by `--target live` or a raw `emacsclient` to test.

`claude-neomacs` runs by default (slot b follows it); host config `neomoon.neomacs: false` (the old key
`cockpit.neomacs` is still read) turns it off, and that host runs GNU Emacs only.
A message from an Emacs carries a `client` attribute (neomoon-desktop or neomoon-phone).
All of its Elisp is in the launcher's `container/emacs-next/`: six core files (`neomoon-core.el`, `-link`,
`-view`, `-frame`, `-live`, `neomoon.el`), `apps/` (the board, transcript, compose, inbox, stage, presence and
the rest, each an app declared with `neomoon-app`, switched off by `screen.apps.disabled`), and the device
client in `remote/` and `phone/`. Core never requires an app; it offers points. `bin/neomoon-next-check` holds
the size caps, the timer, reader and writer rules and the tests (`tests/el-next/`). An edit reaches the running
daemon only through `live reload` (or `bin/neomoon-promote`, for the stable slot); never load single files into the active
slot. The daemon runs the tree byte-compiled from a copy beside its slot (`tree-elc/<key>/`, built in the
background by `neomoon-elc.el` at start and after each reload; never an `.elc` beside the sources): a reloaded
file runs from source for the seconds its copy takes, and a tree that does not compile is a `neomoon-elc` warning
and runs from source (`docs/emacs-next.md`, "The compiled copy").

`M-x neomoon-timeline` is the user's view of all agents' messages in one flow by time; a click on an agent's name in the line at the foot, or `t`, leaves it out,
`r` opens and closes a card to answer the message at point, `SPC SPC` goes to the end and `C-c C-c` sends to who the card names. It opens at the first unread reply, and while it shows, the usage and the notices are in the line at the foot, not in the tab bar. What the user reads there is read in the agent's chat too; `g u` goes to the next unread reply, of an agent that is off as well. One line
under the messages says who is busy, with a Stop for each; the permission requests of all agents are below it, those of agents that are off too (the foot has `!` at who waits); `C-c d` denies the oldest once the user agreed. What runs, Live and the commands
of the agents that show are there as in a chat, each with its agent's name. What you send another role with `neom-msg send` is there too, as `ROLE ‹ NAME` with your name, and in both
chats: the user reads it. Service alarms and what a role sends itself are not. A message
that begins with `[about NAME, TIME: "..."]` came from there: the user means that older message.

Builds and tests: `compile_start` runs one as a job in the editor daemon, `compile_result` gives its exit status and the tail of its output.

### Two versions side by side (a trial)

`M-x neomoon-trial` opens the chat as a worktree has it beside today's, in the same Emacs and on the same session. It is
the user's command: there is no API entry or tool for it, and an agent can only offer it. It asks for a worktree of
`~/claude/operator` (or a directory). `M-x neomoon-trial-reload` loads the files again after a change, `M-x neomoon-trial-remove`
takes everything out. Not on the stable slot.

- `neomoon-trial.el` reads the files with `read-symbol-shorthands`: each name they define gets `trial-` in front, in the
  editor only; the worktree is not written. The buffer is `*nm:trial-transcript ROLE*`.
- The draft is one: what you type or send in either box is in both, and is sent once. Folds, the read mark and widget
  answers are shared too. Messages sent and buttons pressed in the trial are real.
- Not tried by it: effects of the GPU, the pill of unread replies, `SPC SPC` (goes to today's box), `R` (rewind), `C-c d`
  (deny), the context meter and the dim above a compaction. Live rows and permission cards are drawn by today's code.
- The files run on today's core: a worktree that also changes another file needs that file live first.
- The technique by itself, for other Elisp in a test Emacs: end a copy of each file with a `Local Variables:` block that has
  `read-symbol-shorthands: (("my-app" . "trial-my-app"))`, a pair for every prefix the files define (one left out overwrites
  the original), and `load` the copies. Only symbols are renamed, not names in strings; hooks and advice run for both.
- Another view is a row of `neomoon-trial-apps`: its files, every prefix they define, how it opens. A short prefix
  (`live`) would rename other symbols too. Name nothing from a string (`intern`): that means today's function.

### Code editing

The app `neomoon-edit` (on by default; `C-c n E` or the setting `neomoon-edit`, at once, no restart) gives the user code
editing: vertico and consult in the minibuffer (SPC / searches the project, SPC s, SPC ,), corfu completion, line
numbers, folding and change marks in buffers that visit code, and language servers (gd, gD, K, SPC c) in projects the user trusted with
the Start button in the file's top line or SPC c l (their saves are then formatted by that server). Never press it, answer that question or run `direnv allow` for them. Git from Emacs runs no hook and no fsmonitor in an
untrusted project, and is off where its config names other commands (SPC c T trusts: the user's answer, never yours). SPC g is magit. It leaves the views alone. For you: a file you change on disk shows at
once in a buffer without edits; in one with the user's edits it does not, and their save asks first. All keys: `docs/editing.md`.

### Git as MCP tools

The `git` server of the `neomoon` plugin (`mcp__plugin_neomoon_git__*`) runs the treebundel steps
with fixed argv, no shell, so a commit or landing shows in the transcript as one card (hash,
subject, diffstat). Prefer it over git in Bash:

- To show the user a change in a reply, write a ` ```commit ` fence (`<absolute repo path> <rev>` or
  `<rev>..<rev>`) rather than a command or a pasted diff: `ui.md`, "In a reply".
- `git_status(path)`, `git_log(path, n, range)`, `git_diff(path, staged, files)`: read-only,
  allowed without a prompt.
- `git_worktree(op, repo, workspace, branch, base)`: `add` fetches the bare clone and adds
  `~/claude/<workspace>/<repo>` on `branch` (default `feature/<workspace>`) from `base` (default
  `origin/main`, else `main`); `remove` removes it and the workspace when empty.
- `git_commit(path, message, files | all)`: stages exactly those files (or everything) and
  commits; returns `{hash, subject, stat}`.
- `neom_land(branch, worktree, wait, holder, tree)`: `bin/neom-land ... as <holder>` (default
  `manager`; `tree` is `[run, node]`); returns the landed main commit or the gate failure text.

Every tool refuses a path under `~/claude/.bare`, a value starting with `-`, and a commit message
with an attribution line (`Co-Authored-By`, `Generated with`).

### Calling it: the emacs MCP tools

The daemon has one checked door, a registry of entries `<object> <verb> [key value]...`
(`container/emacs-next/neomoon-core.el`, each entry defined in the module it acts on). The MCP server goes through `neomoond rpc call`, which calls the
primary's socket while no Emacs serves the bus and notes that in `bus/editor/rpc/fallback.jsonl`.
Reach it in this order:

1. **The `emacs` MCP tools** of the `neomoon` plugin (`mcp__plugin_neomoon_emacs__<object>_<verb>`):
   one tool per registry entry with typed arguments, generated from the registry at session
   start. A tool list that lacks a new entry is refreshed by a new session.
2. **`neomoond rpc call <object> <verb> [key value]...`**, the same entries from a shell;
   `neomoond rpc call api list` lists them.
3. **Raw `emacsclient --eval`**, only for developing Neomoon itself; it asks the user.

**Rule: prefer the MCP tools, never raw `emacsclient`.** Every raw eval is a permission prompt for
the user. Reading text or properties, refreshing a view, reading a display variable, running ERT and
byte-compiling all have tools (below); when one is missing, add an entry rather than eval.

Neither 1 nor 2 evaluates anything you pass, and both are in the eval log as `rpc`. The entries
(`api list` is the source; `api schema` the arguments; a tool name is the entry with `_`):

Compose box: the user writes to a session in the last entry of its chat; on a phone in a box at the foot.

Scrolling: the setting `neomoon-scroll-margin` (15, 0 off) keeps lines around point when a key moves it. Never set `scroll-margin`: with it the wheel cannot scroll away from point.

- Read: `daemon get` (`view`: ping, probe, statistics, timers, processes, messages, ...), `buffer get|props`, `window get`, `board get`, `compose get`, `face get`, `variable get`, `settings get`, `library check`, `doctor get`, `errors list`, `remote status|frame|check`, `term read`.
- Draw and open: `buffer open` (`file` beside the transcript, at `line`), `view refresh`, `transcript refresh`, `ui click`.
- Change: `variable set` and `mode set` (only `nm-` and `neomoon-` names), `settings set`, `term propose`, `errors resolve|triage`, `patch apply|undo|list|alert|approve`.
- Develop: `ert run`, `compile check|start|result` (poll `result`), `load file` (a name under the tree), `live reload|result`, `good apply`, `profile start|report`.
- Stage: `stage show|patch|focus|get|publish|snapshot|close|list|reset` (see "Explaining with the Stage"); `stage snapshot` is a PNG of what the user sees.

A call that needs the user fails with `approval` and is not run: ask the user to do it themselves in Neomoon (there is no remote approval until a verifier outside the containers lands). Answers are capped at 4000 characters; the JSON ones drop rows to fit and say how many in `cut`.
To add an entry, add one `neomoon-api-define` in the module it acts on and land it: after the live reload it is a
tool, a CLI verb and a help line.

Emacs itself comes in two flavours for the GNU backup: plain (stock Emacs started with the tree's `init.el`) or a
Doom build of the user's own Doom directory, when the host config names it in `neomoon.config` (home-manager:
`programs.neomoon.config`), whose `local.el` slot starts the tree. The Neomacs slots run the
plain packages. The user's configuration is theirs: do not edit it, and put nothing personal into
`container/emacs-next/`. Changing the key or rebuilding is the user's (`neom container restart editor`).

### Explaining with the Stage

Show a scene when words alone are slow: a mechanism, a flow, a plan with states, numbers that move. A short answer needs none. Draw with `stage_show`, change it with `stage_patch`, say where to look with `stage_focus`; then write one line in the reply that points at it.

Nodes (`type`; each may have a string `id`, unique in the scene; every one has a text render, so the terminal and phone read it too):

- `col`, `row` (`children`), `text`/`md` (`text`), `table` (`rows`), `stepper` (`steps`), `meter` (`value`, `min`, `max`).
- `widget` (`kind` button, toggle, check, selector, chips or meter, `label`): pressed by the user, it reaches the manager as `[stage SCENE/NODE KIND VALUE]`.
- Pictures `bar`, `ring`, `spark`, `pulse`, `gauge`, `arc`, `area`, `trail`, `heat`, `slots`, `bars` (`label`, `value`), drawn as their label and value.
- A value may be a literal or `{"bind":"topic.path"}`, read from the published topics: `stage_publish {topic, value}` sets one; bound nodes redraw when it changes.

Patch ops are `{path, set|insert|remove|animate}`, paths by id (`/ID`, `/ID/FIELD`, `/ID/LIST/ITEM`, `/ID/LIST/ITEM/FIELD`, an item `-` appends), all or none, at most 64 ops and 20 patches/s, a scene at most 256 kB and 2000 nodes. Only the owner patches or closes. Refusals are `{error, field, limit?}`: fix the field named.

Lifetimes (`lifetime`): `turn` (default), `ephemeral`, `pinned`, `system`. At most 6 scenes are open, the least recently used first to go. Check your work with `stage_snapshot`. The gateway relays the scenes read only to a paired device.

## Emacs eval log

Every raw `emacsclient --eval` and every `rpc` call is logged; the log, its fields and rotation are in `docs/state.md`. Prefer the emacs MCP tools or `neomoond rpc call` over raw evals.

## Stable and dev slots

The two slots, how main reaches the stable one (`bin/neomoon-promote`), what is held and the way back (`neom editor back` on the host): `docs/emacs-next.md`, "Stable and dev".
