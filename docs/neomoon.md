# What Neomoon is

Neomoon runs long-lived Claude Code sessions in rootless Podman containers and puts them in front
of the user. A session has a _role_; the `manager` role is the one that is always on, in the
container `claude-manager`.

- **Neomoon is the primary interface.** It is an Emacs daemon in a container of its own,
  `claude-emacs`, started with the manager's container. It shows the sessions' transcripts, a
  compose box, a board of running agents and background tasks, questions, and permission
  prompts it can deny (Allow is the host signer's popup, `neom sign`, [`docs/ask-sign.md`](ask-sign.md);
  any container process can write `approve/answers/`, so nothing honours an allow from the editor).
  All of its Elisp is in `container/emacs-next/` (core files, `apps/`, the device client in
  `remote/` and `phone/`), and it builds from this repository alone; its description, apps,
  documents and gate are [`docs/emacs-next.md`](emacs-next.md). Core offers hook points instead of
  requiring an app, starts with an app absent, and a user turns one off with `programs.neomoon.screen.apps.disabled`
  (Settings). `bin/neomoon-next-check` holds the size caps (one per core module and a total).
  A busy session is a mark, not a sentence: `…` in the run colour on the role's tab (the phone: its
  strip piece) and in the gutter of each message of the user's that waits for it, until it is taken.
  A chat ends with the busy row, your message that waits (what you send meanwhile is added to it) with `Edit`, which takes
  it back, and the message you are writing. The busy row says what the session does: a chip (`tool`, `agent`, `thinking`, `you`,
  `compacting`, `busy`), the call, its elapsed time and, when the call passed a timeout, the limit and
  a bar. A compaction has a bar with `~40%`, here and on the board: a guess from the time that others took. It is always one line, blank when the session is idle. Right below your message are
  the calls that are written or run, on a plate (one being written shows as far as it came, with its colours only when the setting neomoon-transcript-colour-written is on, with a `…`; it is laid out once it is whole): commands whole, formatted and coloured (over 20 lines TAB shows the rest); each goes folded
  into the history below, under Live when agents or background jobs run, once it is done.
  The line above your message has `Hold to interrupt`, the one way to interrupt, for the
  whole turn, and while a message is queued (it is sent then) even if the session looks idle here; not while claude
  only waits for the network or the API. Only what the session document holds is shown; a build's progress is not
  joined to its call (no tool-call id in the record). The time ticks once a second by one
  `neomoon-defer` job that draws this row alone, while a window shows it.
  Before a container restart the strip says so, whoever asked for it: once the update is built (with the step), in a
  moment, now (which containers, and whether this one is among them), or once the roles that work are quiet. It is
  filled when the restart is seconds away; a click opens the view Update. `neom container restart` names what it
  is about to recreate in `~/claude/.services/update/restarting.json`.
  `M-x neomoon-timeline` shows what you and all agents of this host said in one flow by time, what they ask and what they run; `r` answers a message, and the line at the foot switches each agent on and off and has the notices and the usage in place of the tab bar. It opens at the first unread reply.
  When claude cannot use the API the row says so before anything but a permission: a chip (`offline`, `API down`,
  `limit`, `signed out`, `API error`), what fails and which retry runs ("no DNS, retry 4 of 10"), and the time
  since the first failure. Once the turn gave up, the row stays in the idle session, with what happens next ("sends
  again when it is back") and the button `Retry`, which says the same message at once (not when signed out, nor
  while a message is on its way); it shows no time there, so an idle session does not tick. The session goes on by
  itself, at most 3 times ([`docs/session-shim.md`](session-shim.md), `trouble`); what to do is in
  [`docs/troubleshooting.md`](troubleshooting.md).
  Every Emacs view follows `docs/emacs-ui.md` (ten rules, each with a check). Read
  `container/emacs-next/MISSION.md` before changing it.
  The Neomoon daemon is GNU Emacs, or Neomacs, the default, unless the host config key `neomoon.neomacs` is false (the same tree; `neom editor use gnu|<slot>`),
  both in the editor container (`only` file `editor`). Neomacs runs as named slots, `stable` and `dev` as shipped
  and any more a host adds (`docs/emacs-next.md`, "The slot table"): `neom editor use [<slot>|gnu]` names the
  active one, the user's; agents reach a development slot by default, which sends nothing the user relies on. A
  `live reload` goes to every slot with live code (dev), also while the user is in it (see the skill's
  `reference/emacs.md`). The roles a slot follows are `programs.neomoon.screen.slots.<name>.roles` (the manager by default).
  The user opens it with `neom emacs` (a frame on the host's Wayland display).
  Another Emacs (the Neomoon APK on Android, or a laptop's Emacs) runs the same tree as a remote
  client through the `neomoon-gateway` service: it fetches the tree as one versioned bundle
  (`GET /client/bundle`), follows the documents the desktop reads through the gateway (`GET /state`,
  `GET /mux`) and sends ops (`POST /op`, `POST /act`). It pairs by installing an APK stamped with a one-time link (`M-x neomoon-devices-pair`; the steps are in `container/emacs-next/remote/INSTALL.md`);
  `neom device add|del|show` manages device keys by hand. The proxy
  asks no login on `/neomoon-gateway/` (nor on the old `/cockpit-gateway/`): the gateway checks a key or
  code on every request.
  Sign in is a role's Claude login, the first (the view opens by itself) and each renewal, through a small service in that role's container
  (`claude auth login` under a pty; the doctor row `signin.expiry` warns a day before it ends); details
  in the skill's `reference/services.md`.
  The phone's settings page has Stable and Dev buttons (the skill's `reference/emacs.md`).
  A client on no shared network comes in over iroh instead (`docs/iroh-tunnel.md`): the
  `neomoon-iroh` service (shipped disabled) accepts only the node ids listed in
  `~/claude/.services/neomoon-iroh/allowed` (`<node id> <device> [rights]`), and an accepted
  connection is that device on the gateway's `tunnel` socket, with no pairing and no key; it
  reaches the gateway only, never the proxy.
  A paired device reports its own errors, warnings, startup log and hitches (slow commands, redisplay, timers, the stream filter; batched entries of type `hitch`) to the gateway
  (`devices/<name>/log.jsonl`); the Neomoon tools `remote status|frame|check` read and steer it (the skill's `reference/bus.md`, "Remote management").
- **The review inbox** keeps one entry per finished result for the user to read, instead of the
  transcript alone: `bin/neom-review add --kind K --title T --summary S [--link P]... [--image P]...
[--decision 'id|question|opt1,opt2|recommended']...`, `list [--status unread]`, `set ID read|done`,
  `decide ID DECISION OPTION` (`bin/neom-review`, the one place with dashed flags). The store is JSON
  lines in `~/claude/.services/reviews/reviews.jsonl` (`REVIEWS_FILE` overrides it); `add` also pushes one
  note to the user. `apps/neomoon-inbox.el` of `container/emacs-next` draws it with the permission cards and
  the questions (`M-x neomoon-inbox-open`, and on the phone the same list). A decision button records
  the choice and sends the manager `[decided ENTRY/DECISION=OPTION]`.
- **The terminal view is `neom session attach`**: it starts the
  containers and attaches this terminal to the manager's Claude Code over podman
  (`bin/claude-attach`); detach with C-p C-q, the containers keep running. It is the way in when the
  Neomoon is broken.
- **A bare `neom`** prints a compact status (containers, editor, live/pin, doctor counts, update
  state) and, on a terminal, a numbered menu read with one key: 1 open Emacs, 2 attach the
  terminal, 3 doctor, 4 restart the editor, 5 help. Off a terminal it prints the status only and
  starts nothing.
- **`neom` is the launcher**, a Nushell script (`run.nu`), and
  `neom device` manages the remote Neomoon's device keys. Its commands are
  `neom <object> <verb> [<operand>] [--flag]`. `neom --help` lists
  the objects, `neom <object> --help` the verbs; Nushell generates them from the commands in
  `run.nu`. Prefer the help output over any list in a document.

The containers see `~/claude` (same path as on the host) and nothing else of the host unless the
user mounts it.
