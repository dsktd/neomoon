# Session shim (`shim.sock`)

The socket that serves a session's state to Neomoon and, through the gateway, to paired devices.

The session daemon's `session broker` also serves the session's state document on
`~/claude/.services/<role>/stream/shim.sock` (JSON lines, mode 0600; snapshot, then deltas with
`<epoch>-<seq>` cursors). Debug it with the daemon's `session tap <role|socket> [verify [<secs>]]`: it
prints the snapshot and deltas, and `verify` checks that a replica built from them equals a fresh
snapshot (the exit code says which). The broker and shim are hardened: journal, id, request and
answer files are read bounded and never through symlinks, writes are atomic, a long line is
skipped, a line to claude is capped and stripped of escapes, open permission prompts are capped
and a repeated request id acts once. The broker (`neomoond session broker`) is the one session engine. Agents: read session state through the shim, not by parsing the stream files.

The document keeps the last 4000 characters of a tool's result. `{"op":"get","what":"result","id":"<tool_use id>"}`
answers its whole text from the journal (`{"type":"result","id","ok","text"}`, its last 2M characters with
`"capped":true` past that, or `"error":"not in the journal"`) and needs no `hello`: one line each way.
`{"op":"get","what":"turn","id"}` (an old turn's blocks, which the editor and the phone ask for
on a one-off connection) needs none either. After the journal lost its oldest file the turn keeps its id and its blocks their
indices; `"error":"no such turn"` says that the lost file held it, and the editor stops asking.

`{"op":"snapshot"}` asks for a new snapshot at any time; a client that found a gap resyncs with it. `hello` and
`snapshot` may carry `"window": n` (1 to 20): the snapshot then has the blocks of only the last n turns, without it
those of all 20.

## Kinds and clients

What a socket can send is one list in the daemon (`session/caps.rs` of its source, printed as
`protocol` by its `schema session`, version `schema`): the kinds `snapshot`, `delta.set`,
`delta.append`, `delta.add`, `delta.remove`, `ack` (essential), `turn` and `result` (optional), `error` and
`notice` (base, always sent). A client's `hello` may carry `"kinds": [...]`, the kinds it has a
handler for, and `"schema": n`; the owner then drops every line of a kind that is not listed and,
for an essential one, sends once per kind and hello
`{"type":"notice","kind","schema","text":"unsupported: please update"}`. A dropped delta is a gap
in `seq`, so the client resyncs from a snapshot. A delta line carries the `epoch` its `seq` counts
in (a restart starts `seq` again, so the number alone does not tell): the daemon's own replica
(`session tap`) and the Emacs client (`neomoon-shim`, so the phone transport too) apply it only to a
document of that epoch and resync otherwise. A hello without `kinds` (an older client) gets
everything, as before. The Emacs client makes its list from its own dispatch tables
(`neomoon-shim-handlers`, `neomoon-state-ops`), so it cannot claim a kind it has no handler for, and shows a
notice or an error on the link. The contract is recorded in `tests/contract/shim-kinds.json` (the
daemon's list), `shim-client-hello.json` (what the client says) and `shim-old-client.json` (a
client from before, which must keep working), and tested on each side.

## The Lean model

The filter, the cursor, the ring, the restart, the replica's blocks and a client's ops, and the repair lease, have Lean 4 models with proved promises and trace vectors the daemon replays: [`docs/spec.md`](spec.md). Change the daemon's `src/session/` and the model changes with it.

## Input

A user block made by a `say` while a turn runs carries `"queued": true` until claude replays the message (or the turn ends): the message waits in claude's queue and clients draw it at the end of the chat, not in the timeline. While a compaction runs the session carries `"compacting": <start>` (from claude's `system/status` lines). A text, user, peer, thinking or tool block carries `started`, when its first line came (epoch seconds; absent when that line had no time): a message that was queued keeps the time it was said.

A message from another agent (another role, or another host's: `host:<name>`) is a block of type `peer` with `from` and `text`, made when claude replays it, one for each message. It is never the user's, whatever `from` or the text claims: no `rewind` takes it and no queued user block is matched against it. Its `text_fallback` names the sender. Service alarms and the session's own role make none. A client that does not know the type leaves it out.

While claude cannot use the API the session carries `trouble`, absent when there is none: `kind` (`dns` the
name does not resolve, `route` no connection comes up, `api` the API is reached and does not serve, 5xx or
529, `limit` 429, `auth` 401 or 403, `other`), `status` (the HTTP status, absent when there was no answer),
`since` (the first failure), `attempt` and `max` (claude's own retries), `next` (when it tries again, while it
does), `ended` (when the turn gave up, absent while claude retries) and `sends` (how often the broker has sent
the session on again by itself). It is folded from claude's `api_retry` lines and a result with
`terminal_reason` `api_error`, of the main thread only. The next answer that starts, a turn that ends any
other way and a restart remove it; a message of the user's alone does not, so a turn that fails again keeps
`since` and `sends`.

A missing HTTP answer has no cause in claude's stream, so the broker looks: on such a retry it resolves the
API's host (the proxy's or `ANTHROPIC_BASE_URL`'s when set) and connects to it, one probe at a time, and
journals the answer as `{"type":"shim_trouble","kind"}`. `api` without a `status` means that both worked. When a
turn ended on `dns` or `route` it probes every 10 s and, at the first success, sends claude "The connection to
the API is back. Go on with what my last message asked." as a user message (device `neomoon`); on `api` it sends
that 1, 5 and 15 minutes after the turn's end. It does so at most 3 times in one trouble, never for `limit`,
`auth` or `other`, and not once a turn runs, the trouble is gone or the broker stops.

`heard` (`{"op":"heard","id","device"}`) is the one op that works with input off: it only records a user block for a message in the user's bus box (`<bus>/<role>/user/<device>/<id>`, which the daemon reads itself: the caller sends no text, so the socket cannot forge one; a missing file, a bad id or device, empty or over-long text is refused) the queue hook handed claude as `additionalContext` (claude writes that to its session file, never to the stream) and sends nothing to claude. The hook calls it with the bus file name as the id, so a retry makes one block.

`read` (`{"op":"read","id","block"}`) works with input off too: the user has read the replies up to that text block. The session carries the mark as `read`, the same for every client. It only moves forward: a block at or before the mark is answered `ok` and changes nothing, one the document does not hold `unknown block`, a block that is no reply of the main thread `not a reply`. The daemon keeps it in `stream/read`, so it survives a restart and the journal's rotation. The gateway relays the op, and so does the link between hosts.

Input over the socket (`say`, `interrupt`, `background`, `stop <agent>`, `rewind <block>`, `approve`, `deny`, each with an `id` that acts once; an
unanswered permission expires after 300 s) is off: it answers `input disabled`, because every
container that mounts `~/claude` can reach the socket file (design/session-shim, decision 5). One role
turns it on with `"session": {"shim_input": true}` in its manifest or host-local file (it applies at
the role's next start; only the session daemon's broker honours it). The daemon's
`session op <role|socket> say <text> | heard <id> <device> | read <block> | interrupt | background | stop <agent> | rewind <block> | approve <id> | deny <id> [<msg>]` sends one op
and prints the ack. `rewind` takes the id of a user block (`{"op":"rewind","id","block":"u12"}`) and goes back
to just before that message: the owner knows the block's entry in the session file (claude names it
when it replays the message; the document does not carry it; a message the user sent by channel,
source `cal` or `user` (as a plugin's channel `plugin:<name>:cal|user`), has no shim say, so it becomes a user block from that event), writes `{"uuid"}` to
`~/claude/.services/<role>/rewind`, and the role's `start.sh` pins a copy of the session cut there
(`container/session-fork`) and restarts claude on it. The old session file is kept, files the session
changed stay changed, and the blocks after the cut stay in the document as history, under a note. It
answers `unknown block`, `not a user message`, or `no session entry for that message yet` (not replayed
yet, or said before the owner's last 1024 messages). The gateway does not relay it. The test role is a host-local role (see `docs/development.md`, "Session shim test role"); the
manager does not get input until the boundary is built.

## Client actions and ops

What the Emacs client sends an owner when the user acts (tracker 513). The model is `dev/spec/Shim/Ops.lean` (promises 9 to 12 of `docs/spec.md`): every
action on state someone else owns is an op with an id, pending until the owner acks it, settled or
refused, kept across a restart and replayed once on a new connection; the owner acts on an id once.
`neomoon-op-send` (`neomoon-link.el`) is that path, records in `ui/ops`; the table is where each
action stands against it (12-13).

| Action (code)                                                                     | Owner, how sent                                                                          | Id            | Ack                                                         | While pending                                                                                                                                                                                                                        | On refusal                                                                   | Restart, reconnect                                                                      |
| --------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------- | ------------- | ----------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------- | --------------------------------------------------------------------------------------- |
| say from compose (`neomoon-talk-compose-send`)                                    | session: shim `say`; local `input disabled` goes to the bus box; remote: gateway compose | `o<boot>-<n>` | daemon `ACKS`, gateway `done`                               | transcript row with its pending mark, header "N waiting"; once the bus box has it, the queued mark until the session holds its text, "✗ not sent: expired" after 330 s (the reader sends none past 300) unless the reader claimed it | row "✗ not sent" with Retry and Discard                                      | kept, sent again with its id; a lost link leaves it pending                             |
| widget click, a set's send (`neomoon-transcript--click`, `neomoon-widget-answer`) | session: a say `[clicked ID on UUID]`, `[set ...]`                                       | the say's     | as say                                                      | the button, dim and inert: "… label"                                                                                                                                                                                                 | the button as it was, "✗ reason" after it (a press again replaces it)        | as say                                                                                  |
| stage click or set (`neomoon-stage-event`)                                        | manager: a say `[stage ...]`                                                             | the say's     | as say                                                      | the node's button dim and inert; a row in the transcript                                                                                                                                                                             | the button as it was, "✗ reason"; a set's value is kept only on accept       | as say                                                                                  |
| message an agent (`neomoon-board--detail-act`), living edit, decide on a device   | session or manager: a say; a device's decide writes `ui/decided` when the op settles     | the say's     | as say                                                      | the transcript row, dim; a decide's button dim                                                                                                                                                                                       | the row; a decide's button as it was with the reason; `ui/decided` untouched | as say; `ui/decided` is written on the accept after a restart too                       |
| interrupt, background (`neomoon-talk-compose-interrupt`, `-background`)           | session: shim op; local `input disabled` goes to the stream FIFO (`stream/in`)           | `o<boot>-<n>` | daemon                                                      | transcript row                                                                                                                                                                                                                       | row "✗ not sent" with Retry                                                  | refused on a lost link or a restart (`neomoon-op-unreplayed`, below)                    |
| deny a permission (`neomoon-inbox-approve-deny`)                                  | session: shim `deny`                                                                     | `o<boot>-<n>` | daemon (`answered`, `unknown permission`)                   | card "… answering"                                                                                                                                                                                                                   | card "✗ not answered" and Deny again                                         | as say: kept, sent again with its id                                                    |
| stop an agent or a background command (`neomoon-board--stop`)                                       | session: shim `stop`                                                                     | `o<boot>-<n>` | daemon                                                      | transcript row, dim; the detail's Stop dim and inert                                                                                                                                                                                 | transcript row; the Stop as it was with the reason                           | as interrupt                                                                            |
| rewind (`neomoon-talk-rewind`)                                                    | session: shim `rewind`; on accept the words go back to compose                           | `o<boot>-<n>` | daemon                                                      | transcript row, "Rewind asked"                                                                                                                                                                                                       | transcript row                                                               | as interrupt; the words are in the record, so an accept after a restart gives them back |
| answer a question (`neomoon-inbox-answer`)                                        | the questions box: CLI `claude-question answer`, local only                              | none          | exit code                                                   | nothing (busy key in memory)                                                                                                                                                                                                         | a warning; a second answer is refused as "already answered"                  | lost                                                                                    |
| review decide, read, done (`neomoon-inbox-decide`, `-review-status`)              | the review inbox: CLI `neom-review`, local only                                          | none          | exit code                                                   | nothing                                                                                                                                                                                                                              | a warning                                                                    | lost (the CLI sets a value, so a repeat is harmless)                                    |
| queue moves and states (`neomoon-board--queue-tracker`)                           | the tracker: its CLI, local only                                                         | none          | exit code                                                   | nothing                                                                                                                                                                                                                              | a warning                                                                    | lost; a move repeated moves twice                                                       |
| `neomoon-remote-recreate` on a device                                             | the host: gateway action `recreate`, as an op of the first role's link                   | `o<boot>-<n>` | gateway `done` or its `error` (it answers by id, in memory) | the op record (ui/ops), place "host recreate"                                                                                                                                                                                        | the record keeps "✗ reason" (the gateway's message)                          | refused (`neomoon-op-unreplayed`), as a recreate restarts the gateway and its dedupe    |

Allowing a permission is the host popup's or the terminal's (no op). Not user
actions: hello, snapshot, `get turn`, `get result` (reads), telemetry and the push endpoint (the
device's own gateway actions, fire and forget, deduped by id). Not ops: the documents the editor
is the one writer of, `ui/folds`, `ui/focus`, `ui/shape`, `ui/regions`, `ui/tab`, `ui/widgets` (a
value before it is sent), `ui/draft`, `ui/decided`, `ui/peeks`, `ui/catchup`,
`ui/history`, `ui/settings`, `ui/apps` and the desktop's own `ui/stage` and `ui/topics` (it writes
the stage that the gateway relays). Nor the read mark (`neomoon-shim-read`): it is no op record and
has no Retry. It shows at once in this editor, and the newest one of each role is kept in `ui/reads`
(over a restart too) and sent as `read` whenever the role's connection opens, until the owner answers
`ok`, `unknown block` or `not a reply`.

The lifecycle follows the model (step P1 of tracker 513): a pending op stays pending across a lost
link, a retry (`neomoon-shim-retry`, the remote link's wake nudge), an absent document
(`neomoon-shim-absent`) and an editor restart; the three link cases share one helper
(`neomoon-shim--drop`), which ends the wait of what was in flight, and every pending op is sent
again with its id each time the link is live (`neomoon-op--watch`). The owner dedupes by id. One
exception, the list `neomoon-op-unreplayed` (interrupt, background, stop, rewind, recreate): until the image
runs the daemon of #518 the client refuses such an op itself after a link loss or a restart ("link lost before the owner
answered", a Retry where it was shown). The daemon now keeps the acks of the ops it answered in
`acks.jsonl` beside the journal (the last 4096, read back when the broker starts) and takes
`"replay": true` on an op line: an unseen replayed interrupt, background, stop or rewind is answered
`ok:false, error:"not taken: sent again after the link was lost"` and not acted on, a seen id gets
its stored ack, and say, deny and approve are judged as before. Emptying `neomoon-op-unreplayed` and
sending the flag on every replayed op is the follow-up client step, once the image is rebuilt.
Recreate stays on the list for good: the gateway dedupes device actions by id in memory only, and a recreate restarts it, so a lost ack must not recreate twice.
`tests/el-next/neomoon-link-ops-test.el` replays the model's traces through these functions.

Where an op is shown (step P2 of tracker 513): a place of the UI that made an op names itself
(`place` in the record, outside the wire fields) and asks `neomoon-op-at` for it, the one question
every view puts: pending (dim, inert), failed (as it was, with `error`) or nil (settled). A new op at
a place replaces the old record there. `neomoon-widget-op-button` draws that for the widget, stage,
board and inbox buttons; the transcript's op rows are dim from the token face `pending`. What an
accept must write (a stage set's widget value, a decide's `ui/decided`, a rewind's words) is a field
of the record, applied by a function on `neomoon-op-settled-functions`, so it survives a restart.

The local say fallback (input off) keeps its bus file named by the time, as the readers take digit
names only, and writes it once per op id: a marker `<bus>/<role>/user-ids/<op id>`, which no
reader looks at, keeps a resent say out of the box. The marker holds the file's `<device>/<name>`, so
Discard of a queued say deletes the file while no reader has claimed it (`user-state/<device>/sending`
or `claimed`); once one has, the echo area says it is already delivered. The `claimed` markers are a
file source the editor watches: a claimed say is settled, its row gone, and is never shown as expired
(while the reader is still `sending` it, a late Discard leaves a plain row without buttons until then).
The text of a say is cleaned when it is made (escape sequences and control characters but newline
and tab go, as `clean` of the daemon's `broker.rs` does), so what is sent is what the session holds. A
device without the bus files (a phone) settles a say by the session's block alone.

## Following a session of another host

With `sessions` set for a host on both ends (`programs.neomoon.hosts.<name>`, off by default) an editor here
follows the sessions there. It opens the socket of its own host's unit, `~/claude/.services/remote-run/sock`,
and says one line first:

    {"host": "laptop", "session": "mechanic"}

`{"ok": true}` answers, and from then on the connection is that role's session socket: `hello`, snapshot,
deltas. `{"refused": WHY}` answers instead when the host is off or does not allow it. `"session": ""` answers one
line, `{"you": NAME, "roles": [{"key", "name", "colour"}, ...]}`: what that host calls this one, and the roles there
with a session in the order of its registry. Between hosts with `messages` too it also has `"messages": true` and for each
role `reads` and `profile`, for the list of the agents (`docs/remote-run.md`, "Who is there").

The unit `neomoon-run` carries the bytes over iroh as an own protocol (docs/iroh-toolbox.md); the service
`host-commits` on the other host opens the session (`follow` in `link.py`). It passes on `hello`, `snapshot`, `get` and
`read` (the read mark) and refuses every other op, so a session cannot be acted on this way. A quiet connection is kept open by iroh; a host
that goes off is noticed within about 15 seconds.

Any container of a host can read the other host's transcripts through it, with what the sessions printed.

In the editor such a role is named `<host>:<role>` (`laptop:mechanic`), in its tab, document (`session/laptop:mechanic`)
and transcript alike. The app `neomoon-hosts` asks each host for its roles at the start, keeps the answer in `ui/hosts` (a
file, so a host that is off keeps its tabs, dimmed) and follows them. The names come from the unit (`{"host": ""}`), with
the id of each host as `ids`: a host that got another name there is the same one, and its roles' drafts, waiting messages
and the focus move to it (`neomoon-hosts-rename`; the gateway does so with the roles it keeps for a phone). The tabs stand in one order on every host: by the
host's name, then as in that host's registry (`neomoon-role-order`).

### Writing to a role of another host

What the user writes has their authority, and every container of a host reaches the socket above, so words never go
through it. The unit has a second one, `~/.local/state/neomoon/words/sock`: outside `~/claude`, mounted only into the
editor's containers (`/run/neomoon-words`, `words-host` in `run.nu`). Being able to reach it is the proof, as with the
user's box on the bus. With `words` set for the host on both ends:

- the editor sends `{"host", "words": {"to", "id", "text"}}` there (`neomoon-shim--words`);
- the unit of the other host knows the sender by its key and hands `{"from", "to", "id", "text"}` to an editor that
  waits on its own second socket (`neomoon-hosts-listen`);
- that editor writes it to `bus/<role>/user/<host>/`, as it does what the user writes there, once per id. The role
  sees the host's name as the device.

A message has at most 16000 bytes. When the other host is off it stays pending and goes once the link is back; when no
editor runs there it fails with that reason. The unit names the hosts with `words` set here when the
editor asks for its hosts; for a role of any other the compose box says that it is only read. An interrupt, a permission
and every other op stay on the role's own host. Whoever sits at the other host's editor can give the roles here orders:
set `words` only between machines that are equally yours.

### From a paired device

Where the other host has set `devices`, the gateway does both for a device: it relays `session/<host>:<role>` as it does a
role's of its own host, and sends a `compose` for such a role to the second socket. The requests have a form of their own,
`{"host", "session": {"of", "device"}}` and `{"host", "words": {"device", "say": {"to", "id", "text"}}}`, and
`"devices": false` in a refusal says that the host shows devices nothing. `GET /roles` and the mux frame `roles` carry
`hosts` beside `roles`, the client's document `ui/hosts`; an older client reads `roles` alone. Who checks what, and
the risk: `docs/remote-run.md`, "The devices of another host".

## Past sessions

A role's broker also serves the `sessions` document, read only and in the same socket form, on
`~/claude/.services/<role>/stream/sessions.sock`:
`{"sessions": {<id>: {"id", "started", "ended", "bytes", "title", "current"}}}`. A session is an id the
role's `start.log` names (every pin, rotation and rewind writes one) whose file exists in the role's
own Claude Code state, and the one pinned now; `started` and `ended` are epoch seconds (the first
entry, the file's last change), `title` the first words the user said in it (120 characters at most).
It is read again every ten seconds. Only the owner reads session files: a client gets this list, not
their text, and the gateway does not relay it.

## Other documents and the relay

The `tasks` and `inbox` documents (task records; unfinished reviews and open permission requests)
are served in the same socket form, read only, by the session daemon's `session docs` verb (service `docs`, sockets
`~/claude/.services/docs/<name>.sock`; the desktop follows `tasks`, `inbox`, `resolved`, `role-colours`, `queue`, `tracker`, `questions` and `look` there, docs/emacs-next.md). The gateway relays them to a paired device (thirteen document names, `docRe` in `container/neomoon-gateway/relay.go`): `GET /state/<doc>?since=<epoch>-<seq>[&wait=<s>][&kinds=a,b&schema=<n>][&window=<n>]` (`window`, 1 to 20,
is the number of turns whose blocks a first snapshot carries, so a remote client draws at once on a slow link and then
asks for the plain snapshot; without it the snapshot holds all 20, as for an older client;
a long poll answering the owner's own lines, the next cursor in `X-Neomoon-Cursor`, 204 when nothing
came; `kinds` and `schema` are the client's hello, passed to the owner as they are) and `POST /op` (`{role, op, id, ...}`; every op needs a device that is not read-only: `say`, `approve`,
`deny`, `interrupt`, `background`, `stop` and `read`). The device key is checked on every request,
the gateway names the device itself, and a role with input off answers `input disabled` as above.
`GET /result?role=<role>&id=<tool_use id>` (read access is enough) is the owner's one answer to `get result`, as it is; `GET /turn?role=<role>&id=<tN>` the same for `get turn` (an older turn's blocks, which the snapshot holds only for the last 20).
`GET /picture?role=<role>&id=<tN>.<sha256>` is a picture that a reply of that turn shows, found by the hash of its target: the device sends no path (`picture.go`: under the root, 8 MB at most, not for a role of another host).
Recorded in `tests/contract/relay*.json`. The `look` document is the desktop's look for a remote client: the
app `neomoon-devices-look` writes themes (with the source of one that is not built in), nm- and base face specs, the font and
the user's settings (not the host-specific or secret ones) to `~/claude/.services/look/look.json`, `session docs`
serves it, and a remote client applies it at start and on change, the settings through their `:set` as the settings page
does (so `neomoon-preset-evil` turns evil on or off there too); the client has no font, theme or evil of its own, so with
no document yet it has Emacs's defaults under Neomoon's base faces.
The `resolved` document (`{sigs: {<sig>: {at}}}`, from `.services/warnings/resolved.json`, written by the API entry `errors resolve`) names the warnings that are handled: the app `neomoon-health-warnings` tags each _Warnings_ entry with its `neomoon-heal` signature and removes the tagged entries that resolve, on the desktop and on a remote client; untagged text is never touched.
The `doctor` document (`{info, checks: {<id>: <check>}}`) is the output of `neomoon-doctor json`; `widget-repairs`
(`{<message>/<hash>: {text, error, at}}`, from `.services/emacs/widget-repairs.json`) has the widget blocks that the desktop's transcript had repaired.
The host terminal's mirror is relayed as `GET /state/host/term/<name>` ([`docs/host-term.md`](host-term.md)).
The stage is relayed read only as the document `stage`
(`{scenes: {id: scene}, topics: {topic: value}}`, snapshots, served by the gateway from
`.services/emacs/next/stage.json`, which the desktop's `neomoon-stage` keeps equal to its scenes and published topics).
A client that sends `caps=mux` can instead open one channel for all of it:
`GET /mux?caps=mux` (a stream of NDJSON frames: first `hello` with the channel's id, then every subscribed document with
its epoch and seq, op acks, `lost` when a document's owner closed, the roles that run, the bundle version, `upgrade`,
`check`, which asks the client to report its state, and a `ping` every 15 s) and `POST /mux/up?s=<id>` (subscribe with a cursor, ops, telemetry); the
remote client's `neomoon-remote-link` uses it by default (`neomoon-remote-link-mux`) and falls back to the routes above when the
gateway has none (`design/session-shim` section 6).
