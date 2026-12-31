# The editor tree (`container/emacs-next/`)

The old name of the project may not appear in this tree or in `tests/el-next/` in any case (the
user, 12-12): `bin/neom-gate` (fast and full) fails on it. The editor reaches the launcher through
`$NEOMOON_LAUNCHER` (default `/opt/neomoon-launcher`, mounted by the run script), the roles through
`$ROLES_FILE`, the session daemon as `neomoond`, the CLI's eval form as `(neomoon-rpc)`, and the gateway
with the `X-Neomoon-Key` and `X-Neomoon-Pair` headers (the gateway still reads the old ones for devices paired before).

## Layout: what lives where

The editor has the prefix `neomoon-` (`nm-` for the device boot). Both Neomacs slots and the GNU
backup daemon run it (`container/emacs/` keeps only the flake, `fonts.conf`, the fonts and the Doom
glue). The core files are held to the caps of `caps.json` by `bin/neomoon-next-check`.

| File (under `container/emacs-next/`)                                                                         | What it holds                                                                                                                |
| ------------------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------- |
| `init.el`                                                                                                    | the daemon's init, loaded by each Neomacs slot's run                                                                         |
| `neomoon.el`                                                                                                 | the package entry: apps, commands, settings                                                                                  |
| `neomoon-core.el`                                                                                            | the replica, sources, paths, timers (`neomoon-defer`, `neomoon-idle`), the API registry                                      |
| `neomoon-link.el`                                                                                            | transports, the session shim's client, ops                                                                                   |
| `neomoon-view.el`                                                                                            | palette, faces, Markdown text, the render core, `neomoon-defview`                                                            |
| `neomoon-frame.el`                                                                                           | the room, regions and shapes, the strip, GPU effects, confirm gestures                                                       |
| `neomoon-live.el`                                                                                            | the API door, live reload, `neomoon-heal`, the profiler, the inspector                                                       |
| `neomoon-elc.el`                                                                                             | the tree byte-compiled into a directory beside the slot (see "The compiled copy")                                            |
| `neomoon-trial.el`                                                                                           | a worktree's version of a view beside today's, for a developer (see "A trial")                                               |
| `apps/neomoon-board.el`                                                                                      | the work tree: sessions, agents, tasks, the queue                                                                            |
| `apps/neomoon-transcript.el`, `-transcript-tokens.el`, `-widget.el`, `-fences.el`, `-difft.el`, `-commit.el` | reading a session: rows, folds, search, the look tokens, Live widgets, fence renderers, the diff tokens and the commit fence |
| `apps/neomoon-timeline.el`                                                                                   | the messages of all agents in one flow by time                                                                               |
| `apps/neomoon-timeline-foot.el`                                                                              | the line at the foot while the timeline shows: a toggle per agent, the notice, the usage                                     |
| `apps/neomoon-card.el`                                                                                       | the profile of the role in focus, the stage region's default ([`custom-roles.md`](custom-roles.md), "Profile")               |
| `apps/neomoon-context.el`                                                                                    | how full a session's context is, and of what: the header's meter, the view, the dim above a compaction                       |
| `apps/neomoon-edge.el`                                                                                       | tabs, messages and prompts on one edge: the top, the bottom, or off                                                          |
| `apps/neomoon-talk.el`                                                                                       | the compose box, rewind, drafts                                                                                              |
| `apps/neomoon-embed.el`                                                                                      | the compose box as the last entry of the transcript, the card of the timeline                                                |
| `apps/neomoon-command.el`                                                                                    | a shell command, and the code in it, laid out and coloured by its tree-sitter parse (the phone: by the mode alone)           |
| `apps/neomoon-inbox.el`                                                                                      | permission cards, reviews, questions                                                                                         |
| `apps/neomoon-presence.el`                                                                                   | wisps: bodies, moods, moments, motion                                                                                        |
| `apps/neomoon-health.el`                                                                                     | doctor, patch check, warnings                                                                                                |
| `apps/neomoon-services.el`                                                                                   | update, sign-in, tools and terminal views of the host's services                                                             |
| `apps/neomoon-devices.el`                                                                                    | pairing, the device's status entries, the look mirrored to a device                                                          |
| `apps/neomoon-stage.el`                                                                                      | scenes agents show                                                                                                           |
| `apps/neomoon-preset.el`                                                                                     | the default workspace: evil, the SPC leader, role tabs, plan, notes, history                                                 |
| `apps/neomoon-edit.el`                                                                                       | code editing: completion, search, code buffers ([`editing.md`](editing.md))                                                  |
| `remote/`                                                                                                    | the remote client (`neomoon-remote.el`, `nm-boot.el`), `bundle.order`, `INSTALL.md`                                          |
| `phone/neomoon-phone.el`                                                                                     | touch, notification links, the push endpoint                                                                                 |

The sections below describe each part in detail.

## The frame and the views

The roles a slot follows are declared (`programs.neomoon.screen.slots.<name>.roles`, the manager
by default, e.g. a test role on the session daemon's broker); a change takes effect when the editor restarts. The phone runs the same code through
its own client (see below). It lays the frame out as the wide, tall, slim (a landscape frame under 110 columns: transcript first, the board, stage and inbox as tabs) or narrow shape the frame's size calls for, with room around the text (`neomoon-frame-room`: line spacing, margins, fringes, the frame's border) and a header line per view in its role's colour, (regions work, main,
foot, stage; every shape ends in the foot, the compose box; `neomoon-region-pick` pins a view to a region), shows the board in the work region (sessions,
agents, task records and the tracker queue from the board package (`apps/neomoon-board.el`), whose sources read the tracker file
and the usage forecast with one file watch each; the task records come through the link from `session docs`) and, in the main region (the preset's default, `neomoon-preset--main-buffer`), what the focus names (core: `neomoon-focus`, `neomoon-focus-role` and `neomoon-focus-set` over the document `ui/focus`, {role, id?, pinned?}):
a session's transcript, read only, one buffer in three sections drawn (the one look on every screen): a dense log, each entry with its time, a dot on a timeline gutter and its speaker in the margin (no bubbles; a run of one speaker's messages names the speaker on the first only and shows a time only when it differs from the last one shown, a blank line sits between messages, and a list item or quote wraps to below its own text), the chat on top (older messages further up), then Live, then its commands (newest first), a small gap between them. The timeline runs unbroken through all three; in Live each running piece of work has its mark on it (a ring in its kind's colour, a full dot when it waits on the user, grey while it is queued or quiet), its elapsed time left of it, and the plates of the tasks start right of it. The compose box (a header bar with Send, Interrupt, Clear and the status; the draft; the hint) is in the foot region, the window at the frame's bottom that every shape has (under the main window, between the sides of a wide shape), sized to the box's rows up to 12 or 40 % of the frame, and it follows the focused role; it is never a child frame, which a Wayland compositor maps as a window of its own. Live is the transcript's own section (progress: a turn under way and the todos not done; the role's running work (agents, commands, builds and heavy jobs), each item the five fields of its task record (`neomoon-board-live-item`): purpose (the user's own words, the `said` field of the tracker item the record or its agent names, else that agent record's `said`, the item's title, the record's title), step (the record's `step`, else its progress's current, else its note), progress with its estimate (`eta_s`), what it waits on (`wait`) and what comes next (`next`); a field without data is left out, and an agent without a todo list has no meter. A running build, heavy job or command an agent owns is that agent's wait line ("⏸ build: compiling exr 16/43", "⏸ cmd: Compiling syn v2 12/345"), not an item of its own (the heavy service sets the owner of a `cmd` task from the process's agent, and `neomoon-track` fills its progress and note every 3 seconds, so a long Bash call of a subagent moves live); an item waiting on the user comes first, its purpose in the warning colour and its wait chip "you"; a running record not updated for `neomoon-board-stale-after` seconds (20, two of the heavy service's idle ticks) shows its step in shadow. An item never wraps and is cut at the window's edge, drawn from the parts of `apps/neomoon-widget.el` (a chip with the kind, a meter with its estimate only where the record carries real steps, a state mark, the wait chip; each an SVG where the frame can draw one, else text properties; `neomoon-widget-renderer` is auto, svg or text): on a phone at most three lines (the kind in its colour, the purpose and the elapsed time; "└ step" with the meter; "⏸ wait · then: next"), wide two (the chip, purpose, meter, elapsed time and "└ step"; the agent's title in shadow where it differs from the purpose, then the wait and next under the meter); the mark on the timeline is ◆ for an agent, ◆◆ for one with agents under it, $ for a command; with more than one item a first line counts them ("◆ 2 agents · $ 1 cmd", and their steps together as a meter); the widgets apps put there through `neomoon-transcript-middle-functions`, such as a waiting permission's card: the whole command, its description and Deny, a command over 12 lines folds to five by `za`; there is no Allow button, the broker refuses an Allow from the editor, so the card says where it is given; C-c d denies the oldest, also from the box), a divider ("commands") and the commands below it (tool rows with a dot that says how the call went, notes; older further down). Each section has its own tint across the window, from the palette. All the look (colours, tints, columns, glyphs) is the tokens of `apps/neomoon-transcript-tokens.el`; every kind of element is registered with its section, renderer and the Penpot board (`neomoon-transcript-register`); `bin/neomoon-next-check` refuses a literal colour or face attribute in the transcript's and the inbox's code. The middle is the anchor: a window resting on it stays there however much
arrives above or below. gg below the
chat's end (the gap above Live: from the commands or from inside Live) goes to that gap, and with Live empty, from the commands, to the one gap there; anywhere else,
the commands' divider included, it goes to the start of the chat. With the message you write in the chat (`neomoon-embed`), its text is the stop instead, the closest line you can edit: G from above goes to its first line, gg from below to its last. Without it, above the commands' divider (where the window rests) G goes to it, the chat's end; on or below the stop G goes
to the very end of the buffer (so G G always reaches the last command) (without evil, `g g` and G). Each section draws its `neomoon-transcript-viewport` nodes nearest the middle and
a row for the older ones at its far end. The reader meets no hard top edge: a window that starts within two screens of the buffer's top draws more of them (a viewport more, RET on the row does it at once), and when all held blocks are drawn it asks for the earlier turn, one deferred job through `neomoon-defer`, never inside redisplay (`window-scroll-functions`).
A touchpad's steps that arrive while one is drawn are one step (`neomoon-scroll--merge`, after the command, in every buffer), so the text keeps up with the fingers.
Older turns than the replica holds (the owner's snapshot keeps the newest 20; `:base` of the document's meta is the
index of its first block) are one row at the top, "earlier turns", a button and RET (also asked by the prefetch above): it asks the owner for the
newest turn not held (`get turn` through the transport: on the shim socket locally, the gateway's `GET /turn` remotely), one turn each time, because the replica
takes a reply only when its block indices end exactly at `:base` (`neomoon-state-hold-below` in `neomoon-link.el`: a replica live at the
epoch it asked at; a reply after another epoch, a gap or a wait is dropped) and one turn is the smallest piece that
rule checks. The blocks go below the others, `:base` goes down, the viewport grows by them and each window keeps
its start on the node it was on. An owner without blocks for the turn (a daemon older than this, or no journal)
gets no reply or an empty one: the row then says "turn tN is not available" instead of waiting. TAB on a command row (or `za`) opens it, the command laid out by `shfmt` and coloured, and so is the code in it (after `-c` or in a here-document: Python by `ruff`, Nushell with a line for each statement, Elisp and others) in its own language; code that is all of a command (`bash -c`, `nu -c`, `python3 -c`, `python3 <<EOF`) is shown without its program, a `timeout` around the whole command as its limit (beside the elapsed time while it runs) and one inside it as `≤60s`; a `cd DIR &&` that starts a line as its folder (`~/dir ▸`), over the real text; the script of a `sed -i` is a diff below its line, its changed tokens marked by difftastic (`neomoon-sed-diff`; it is what the script says, the file is not read, and a script with groups or labels stays as written) (`neomoon-command-text`, done only for an open row); elsewhere TAB, and S-TAB everywhere, go round the buttons on screen (RET presses). Every row is folded by default (an icon in amber for what it does, by its first program (`neomoon-command-kind`: git, searching, reading, editing, files, deleting, tests, Nix, Rust, the web, waiting, containers, builds), else the logo of its language (Bash or Python; `>` for Nushell; `$` without the icon font, as on the phone) for a Bash call with its description, or the command line, and the elapsed time from the call to its result; its dot on the timeline, there and while it runs, says how it stands (`neomoon-transcript--tools-dot`: a ring is running, a grey one still being written or interrupted, a full dot done in green, failed in red, waiting for a permission in yellow); the body is in the buffer under an invisible property, so a toggle is no redraw but for the command itself, remembered per row in `ui/folds`; an open row ends in "⋯ N more lines · RET for all" when the output is longer than its 20 lines, and says so when the session daemon cut the output to its last 4000 characters). RET on a command row opens the whole output in `*nm:output ID*`, a read-only buffer in a right side window (the main window in the narrow shape): the command line, the output with line numbers, `/` search, n and N repeat it, `]e` and `[e` go to the next and previous line that looks like an error, q returns to the row, and the footer shows the line of the whole output. A cut output is shown cut at once and asked of the session daemon whole (`neomoon-shim-result`: on the local transport `get result` on the role's shim socket, remotely the gateway's `GET /result`); when the whole text comes it takes the cut text's place, point staying on its line, and the footer drops its note that the start is missing (a daemon older than the op leaves the cut text and the note as they were), C-TAB folds or opens them all, `^` goes to the divider, n and p step by command row and M-n and M-p by node; TAB also folds a ` ```more ` block of a
reply; ]] and [[ step by node; an image of a
reply, `![caption](FILE)` with FILE a picture under the root, is drawn inline (a device fetches it from the gateway, `GET /picture`, and keeps the newest 100),
as text lines that each show a slice of it (`neomoon-transcript--image-rows`), so that point and the window move through it as through text,
`M-x neomoon-transcript-inline-image-open` opens it; `neomoon-md-emphasis`, off by default, adds the emphasis hierarchy;
a ` ```mermaid ` block is drawn by the app `neomoon-fences-mermaid`, below), or the detail of an agent, task or queued entry
(RET or n and p on a board row focus it, P pins the focus). A task's row ends with its progress and its note
(`12/345 syn · <last output line>` for a tracked command, `container/cmd/neomoon-track`), and its detail has the
time it took and its exit code once it ended. An ended task keeps its row for 10 minutes (`neomoon-board-linger`),
with `exit N` in place of the progress; the board draws on a change, so the row goes with the first one after
that. Input is ops with ids (`neomoon-op`): the compose box
(`M-x neomoon-talk`; C-c C-c sends), `M-x neomoon-inbox-approvals` shows a card per permission with Deny (an allow is given outside the editor: the card says where), and widget links and `widgetry` blocks in a reply answer as `say` ops. A message is a
record in `ui/ops`, written to the slot's `~/claude/.services/editor/<slot>/ui/ops.eld` before it is sent and drawn as pending
until the owner's user block arrives; a refusal such as `input disabled` (the default, see [`docs/session-shim.md`](session-shim.md))
shows on the row with Retry and Edit, and a say with no ack is sent again with its id, which acts once. Stop
on an agent is the shim's `stop` op. `c` on the board asks which column to hide or show (`neomoon-board-hidden-columns`, kept).

You write in the last entry of the chat, so all of a talk with an agent is one buffer. A phone writes in the foot
instead (`neomoon-embed-on` nil, set as `neomoon-remote` loads). The chat ends in a fixed order: the busy row, your message behind the turn (one: `neomoon-talk-say` adds what you send to the one that waits) with
Edit, which takes it back into the box, then the message you write, on a tint of its own (`:tint :compose` of the tokens); the commands that run are right below, on a plate like Live's (`neomoon-transcript--running-nodes`), and the most space they took (at most 21 rows, one cut command) stays, blank, until the turn ends with nothing running, so that nothing below them jumps up when one folds (`neomoon-transcript--draw-space`; in the timeline until no agent that shows is in a turn). The compose buffer `*nm:compose ROLE*`
is the one truth in both. While point is in the entry the transcript is writable and has the compose keys, its head and end are read-only text, and a
draw keeps point and the undo (`neomoon-view-draw-function`). An app adds such an entry with `neomoon-transcript-input-functions`, takes over "go to
the box" with `neomoon-talk-goto-functions` and keeps a region out of every shape with `neomoon-region-away`, unless a function of
`neomoon-region-buffer-functions` has a buffer for it; a buffer that sets `neomoon-region-size` has that size there instead of the shape's.

`M-x neomoon-timeline` (`C-c n m`) opens the messages and the work of all agents of this host in one flow, right of the chat: drawn by the
transcript's functions, a message of yours with whom it is for (`NAME ● You`: who got it is left of the line, who speaks right of it, next to the text). What one agent said to another (a `peer` block,
[`docs/session-shim.md`](session-shim.md)) is a message like the others, `RECEIVER ‹ SENDER`, drawn once from the receiver's session while either of the two is on. The
speaker is the stored sender, whatever the text claims; it is never unread, and no widget in it acts. In the chat of one agent it is `‹ SENDER`; the `‹` is on the line instead of the dot, in the receiver's colour,
and what that agent sent is there as well (`neomoon-transcript--sent`, from the receiver's session; a chat is drawn again for another session only when that
brings such a message). A note from another host's agent has the host's name as its sender; one sent to another host is only the command that sent it. Unread replies are as in a chat: the bar on each and one marker row above the first
of all, which is always drawn. The mark is each agent's own (`session.read`), so what is read here is read in its chat too: point reads the first unread reply of the agent
whose message it is on, and one that ends under your eyes is read. `g u` goes to the next, and after the last switches on the next agent that is off and has some;
`g U` marks those above point, of the agents that show. A widget in a reply works and answers its agent. One line under the messages has each busy agent that shows, its time, a
chip when it waits for you or cannot reach the API, and `Stop NAME` (held, or RET twice, as in the chat); it is blank when nobody works, and where they
do not fit the last are `+N`, never one that waits for you. What you sent to a busy agent waits below it. Then come the permission cards of all agents, those that
are off too, oldest first, each with its agent's name; `C-c d` takes the oldest and asks before it denies ("Deny Bee's Bash: ..."). Card and key
answer the agent of the card's node, as permission ids repeat between sessions. A function of `neomoon-transcript-middle-functions` gives its
widgets for several agents by the property `neomoon-transcript-several` of its name; Live has it too: one count for all, what waits for you first,
then the tasks of the agents that show in the order they began. What an agent runs is above the cards, right below the messages, and the commands
are below the rule, newest first, as many over all agents as in one chat, each row with its agent's name; what runs is never among the
"earlier nodes". TAB, RET, `za`, C-TAB, `^`, n and p work on them as in a chat, and a fold is by `ROLE/ID`, apart from that of the agent's own chat.
Not in it is what an agent said only before a command, restarts and compactions. A message or a command is placed by its `started` ([`docs/session-shim.md`](session-shim.md)), then its agent, then its place in the session, never by
when it came, so one that lands late goes above what started after it. A session daemon from before that field gives its turn's
start. `r` (normal state) opens the card to write on under the message at point, and closes it; `SPC SPC` goes to the end, where `r` answers
the last message; `C-c C-c` sends and closes. With an empty draft it is for who wrote that message (of two agents the sender), or got it when it is yours; with text
it stays for who it names. The draft (`timeline/main` in `ui/draft`, with its receiver) is the timeline's, not that of the agent's chat, and closing keeps it. When the
message is not that agent's latest, a line before your words says which one is meant (`[about NAME, TIME: "first words"]`), small in your message. To an
agent that is off here or not reachable nothing is sent: the card says so and keeps the text. What no session has yet is at the end, with Retry and Edit.
No line above the card moves, and it stays where it is when the agent it is under goes off. Without a card on screen the line of point is held so
(`neomoon-embed--hold`), unless the window rests at the end. A view has a card by the property `neomoon-embed-card` of its name and `neomoon-embed-card-nodes`.
While a frame shows the timeline, one line is at its foot (`neomoon-timeline-foot`, in the foot region; `q` in it closes it until the timeline is opened again):
a toggle for each agent in the order of the tabs, with its colour, name, state (`!` waits for you, `…` works) and unread count, dimmed when it is off; then the notice
(what presses on the machine, else the last message) and what is left of the plan, both as the tab bar has them. A click, or RET on it, switches the agent on or off;
`t` in the timeline asks for one. Where the toggles do not fit, agents that are off and have nothing to say are `+N`, then names are cut to two letters, then others that
do not wait for you are in `+N` too, those that are off first. On a phone the foot is the compose box, and there is no such line. The list is `on` in the document
`ui/timeline/ID` (ID `main`; no list: all, a new agent too), kept over a reload, until the editor restarts. Where an agent's earlier turns are not
held a row says so, and its button asks for one. The window rests on the rule above the commands (`G`); as many messages are drawn as in a chat, more
as you scroll up. A node is `ROLE/ID`, as block ids repeat between sessions.

## Apps

`neomoon-fx` owns all GPU drawing: marks (the stream caret, status
LEDs, pulses, spinners) and shader layers on the GPU clock, so an idle frame has no shader and no timer; a view's marks are its app's (`neomoon-fx-bind`: the transcript's, in `apps/neomoon-transcript.el`); the
`neomoon-presence` file (`apps/`, listed in `neomoon-apps`; five apps, each switched off alone, under the ids `neomoon-presence-wisp`, `-persona`, `-moments`, `-edit` and `-behavior`) draws each session and running subagent as a wisp (right-click
talks). It roams from the middle of the frame and does not fly to the rows of a transcript; one that asks comes to where the user looks. A wisp has a form per mood (a ring asking, flat failed) and wobbles once when its mood changes. An agent has one body, on its own host; a note to a role of another host takes it there for some seconds (`neomoon-presence--travel`), and so do a long turn that is done, the same file changed on both and, rested, a turn that starts there (`neomoon-presence--visit-scan`, off with whimsy). A session's wisp has its role's colour and a wide soft halo; a subagent's is a small bright point with hardly any, lighter, tied to its parent (the agent that started it, else the session) by a faint thread (`neomoon-presence-wisp-family`, `tether`). Its light reaches further out in as many soft ways as its model says (Haiku 2, Sonnet 4, Opus 6, Fable 8, none for one not known), slowly swaying and breathing, and as far as its effort says (low to xhigh, at max a long drifting corona; medium when not known); for a wisp that asks or failed they are faded almost out, both from the session document (`model` and `effort` of the session and of each agent; a subagent without a reply yet shows the model of its resume record, else of its Agent call; the broker reads the effort from Claude Code's session files, which its stream does not say). Dots mean a message (`neomoon-presence-mail`): they run along the thread from sender to receiver, a passing thread where none joins the two, and the receiver flickers as the first arrives. Each dot is a token, guessed from the length, with a pause after each paragraph or, with only one, sentence (`neomoon-presence--mail-sizes`, 600 dots and 12 parts at most); a new subagent gathers out of those of its brief and at its end disperses into a mote for each 1000 tokens it used (`neomoon-presence-swarm`; `tokens` of the agent in the session document, from its task events); the shader works out which dot is at a place from the time, so none is kept. Within a session they are read from its document (a new live subagent is a brief, a subagent turning done is its report, and a SendMessage call whose `to` names a subagent by task id, id or name, or `main`), between roles from the inboxes of the bus, each a source of core's (`mail/ROLE`, ids, roles and the number of dots and their pauses kept, never the text), only where there are host files; one deferred job, `neomoon-presence-mail`, times arrival and end. `neomoon-presence-edit` flashes the lines a revert from disk changed (until the next command), flies the wisp of whoever wrote the file (the newest Edit, Write, MultiEdit or NotebookEdit call on it in the session documents) to the spot for 20 s and leaves a dim "•" mark there when it goes, one per wisp and buffer (only the flash and the marks with reduced motion); it turns on `global-auto-revert-mode`. `neomoon-presence-moments` draws one short one-shot mark for a send, a subagent done, a landing, a green gate and a new error signature (none with `neomoon-reduced-motion`, the one switch for motion, on by default with `$NEOMOON_REDUCED_MOTION`: it also stops every one-shot mark and puts the wisps away). `neomoon-presence-persona` gives a resting wisp a recipe (data: a motion 0 to 2 and a place; `M-x neomoon-presence-behave`), and,
at most `neomoon-presence-persona-per-hour` times, on a session change, lets Haiku pick one through the `wisp-chat` service (a host-local service, not shipped in `container/services`)
(`neomoon-presence-persona-enabled`). A wisp also has a temperament: four traits (energy, curiosity, sociability, steadiness) that start from its role, drift with what it does, return to the start over days and are kept in `claude-neomacs[-b]/temperament.json`. A new tool call flickers its wisp, a failed result makes it shiver (a steady one only at its second error within 90 s), a landing lifts the resting ones, two minutes of rest settle a wisp a little dimmer, and the bob of an asking wisp grows with the wait; once in six to twelve minutes a session event may send a wisp that has rested five minutes to look towards the pointer or to sit by another wisp for 25 s (with `neomoon-presence-whimsy`, never a wisp the user put or one with a recipe). All of it is off with reduced motion; the persona stays the optional layer on top. The other apps there: `neomoon-preset-notes` (one of the five apps of `apps/neomoon-preset.el`, with `neomoon-preset` (evil, the SPC leader and its menus, winner mode), `-history`, `-role-tabs` and `-plan`: `screen.apps.disabled` takes its id, `neomoon-keys-evil` is an alias, and the notes need host files, so a remote client does not start them; `M-x neomoon-preset-notes-capture`: a window at the bottom, C-c C-c files the
note at the top of `context/notes.org`, C-c C-k cancels), `neomoon-health-doctor` and `neomoon-health-warnings` (two apps of `apps/neomoon-health.el`: `screen.apps.disabled` takes their ids, and the old variable names are aliases; the same file holds the allowlist check every live guard patch passes before `neomoon-heal` loads it), `neomoon-services-signin` (one of the four apps of `apps/neomoon-services.el`, with `-update`, `-toolbox` and `-term`: `screen.apps.disabled` takes its id, and the settings `nm-term-mirror` and `nm-term-lines` are aliases; `M-x neomoon-services-signin`: asks the signin
service to renew the manager's sign-in; o opens the page, c types the code without showing it, p pastes it, k cancels), `neomoon-board-heavy` (one of the five apps of `apps/neomoon-board.el`, with `neomoon-board`, `-queue`, `-next` and `-local-model`: `screen.apps.disabled` takes its id, the settings `nm-board-*`, `nm-queue-*` and `nm-local-model` are aliases, an app asking for host files or the owner's CLI is not started on a remote client by its own form, and the board's work region and sources are put at start, not by core; x on a running heavy job's board row
asks, then writes its stop request), `neomoon-fences-diff` (one of the four apps of `apps/neomoon-fences.el`, with `-buttons`, `-format` and `-mermaid`: `screen.apps.disabled` takes its id, and the `nm-mermaid-*` settings are aliases; the wrappers of a fence go on at start and at reload, only for an app that is not disabled; the fold of an Edit, MultiEdit or Write row is a diff with
context from the file; RET on a diff line visits it; once the fold is open, `apps/neomoon-difft.el` runs difftastic in the background (`difft --display json`, two at a time, 10 s, at most 200 kB a side) on the file with the edit undone, else on the two fragments, and gives the changed tokens `neomoon-difft-added` / `-removed` (they inherit `diff-refine-*`) over the line's face, in place; a language it does not know, a parse error, a Write, or more than 8 edits keep the line diff), `neomoon-commit` (`apps/neomoon-commit.el`: a ` ```commit ` fence of `<absolute repo path> <rev>[..<rev>]` draws the subject and a row per file with +N −M, a click or RET on a row opens that file's diff, drawn and marked as above, and a Magit button (also under an opened Edit's diff) opens the change in magit; at most 50 files, 200 kB a file, 600 lines; the body is data: a strict rev pattern, the repository and its git directory under the root by true name, only plumbing with no external diff, textconv, monitor, hook, signature check, fetch or shell), `neomoon-transcript-search` (one of the four apps of `apps/neomoon-transcript.el`, with `neomoon-transcript`, `-modal` and `-catchup`: `screen.apps.disabled` takes its id; the key bindings of the modal and the search go on at start and at reload; s in a transcript searches the session's
blocks in the replica and goes to the hit; S, or `M-x neomoon-transcript-search-sessions`, asks the role's owner for its `sessions`
document, the list of its past sessions, finds one by its first words, date or id and copies the id; the words inside
a past session are not searched, since only the owner holds session files, and a remote client has no list), `neomoon-transcript-modal` (in a transcript ESC drops the region, folds the open row or goes to its node's
start; RET presses the button or opens the row; `/` searches up through the chat and `?` down, `n` repeats it the same way and `N` the other; `v` and `V` select,
`y` copies; under evil only ESC, RET, `/` and `?` are bound; M-j and M-k step between your own messages), `neomoon-preset-role-tabs` (a tab-bar tab per role with a session, the focused one marked, and besides them only the slot's name at the right end, and left of it the most pressing thing about the machine, nothing while it is fine: low memory, low disk, or 40 % of the processors in use (until under 25 %) with the role whose job runs, a click shows it; " !" waits on the user, " …" a turn under way, then the unread count (one per finished reply, the last text block of a turn; what was read is one mark per session, `session.read`, which its session daemon keeps and every editor, phone and host moves with the op `read`, only forward), a role needing the user in `neomoon-preset-role-tab-attention`; the roles of the other hosts that show their sessions here have tabs too, in one order on every host and dim while their host is off (`neomoon-hosts`, docs/session-shim.md); a click focuses the role, a middle click or `M-x neomoon-preset-role-tab-detach` gives it a frame of its own, and the tab of a role another frame has raises that frame and wears ⧉; gt / gT and mouse-8 / mouse-9 step the roles through `neomoon-preset-step-function`, which is `neomoon-region-next` (gt only) without the app, `o` still steps region tabs; no tab bar on the phone, where the strip shows the role and steps it on a tap, SPC r picks one; focus is one document, so a detached frame follows it too), `neomoon-talk-living` (one of the three apps of `apps/neomoon-talk.el`, with `-compose`, the box, and `-rewind`: `screen.apps.disabled` takes its id, and the settings `nm-compose-emoji` and `nm-compose-history-size` are aliases; the box is placed in the foot region at start, not by core, and folds to its bar and one line while another window is selected, opening to the shape's foot size when selected (`neomoon-talk-compose-tuck`, default on); SPC e on one of your messages opens its words in a buffer; C-c C-c sends the word changes as one message, C-c C-k drops them), `neomoon-preset-plan` (SPC t p, or showing an Org buffer with a `#+PLAN:` line: that document takes the main region and the transcript the stage region until it is toggled off), `neomoon-talk-rewind` (R on one of your messages in a transcript, or `M-x neomoon-talk-rewind`,
asks and then sends the shim's `rewind` op with that block's id: the owner restarts the session on a copy cut just
before the message, the words go back into an empty compose box, else onto the kill ring; a refusal such as
`input disabled` shows on the op's row; see [`docs/session-shim.md`](session-shim.md), "Input"), `neomoon-board-queue` (on a queued row of the board M-k/M-j or M-up/M-down move
it, S marks it go-now, x drops it after a confirm and B opens its brief, `briefs/ID.md`, made from the entry when
new, each through the `tracker` CLI; `M-x neomoon-board-next` lists the NEXT entries of every owner (the owner in its role colour) as the view `next`, with the same keys, RET visits the entry; the board's TRAINS
come from the manager's `~/claude/.services/manager/trains.json` (the document `trains`: trains, `plan` by tracker id, hand-kept `gates`) with
the documents `tracker` (every entry of `context/tracker.org`) and `tasks`: a train's items are the tracker entries whose
milestone is the train (id or name, not DROP), the tasks with a `train` and no `item`, and its gates, in plan order, each
in the state `bin/neom-trains show tasks` derives (landed > working > lost > failed > queued; `neomoon-board--train-items`
is the same rule, held equal by a test); the rail shows state, must meter and the open train's items; without the file
the board falls back to the task records' `train`; a session waiting on a permission says "wait input"; `M-x neomoon-board-queue-done` shows DONE TODAY, the view `queue-done`, where r or
Reopen puts an entry back to TODO), `neomoon-health-doctor` (`M-x neomoon-health-doctor` runs `neomoon-doctor json` with the daemon's
probe and shows the checks that are not ok as the stage scene `doctor`; API entries `doctor probe` and `doctor
get`), `neomoon-inbox-questions` (one of the two apps of `apps/neomoon-inbox.el`: `screen.apps.disabled` takes its id, `nm-questions-chain` is an alias, and it needs the owner's CLI, so a remote client does not start it; `M-x neomoon-inbox-questions` answers the pending questions in the minibuffer, one after another),
`neomoon-presence-wisps` (C-c n W, SPC t W: the wisps panel, the view `wisps` pinned to the stage region in the manner of a Magit buffer; sections Motion, Light, Text, Edits and All that TAB folds, one line a switch with its letter and its state as a button; the letter flips its switch, RET or a click the one at point, `+` and `-` move the number at point by its step, `g` refreshes, `q` hides the region and the key again closes the panel and gives the region back what it showed; the switches are settings of the group `neomoon-presence`, applied at once and kept: `neomoon-presence-roam` and `-edge-excursion` (a wisp at home wanders the frame, and past an edge now and then), `-wisp-doze` (60: seconds after the last change with every wisp at rest that the wisp layer stays in the shader; then it leaves, the frame is no longer redrawn at full rate, and the next change fades the wisps back in where they settled; one deferred job while drawn, none dozing; nil keeps them drawn), `-flight-speed` (1.0), `-lantern`, `-lantern-strength` (0.55) and `-lens` (what a wisp does to the text near it), `-zap` (off by default: from where it roams a wisp zaps the row its agent turns to, `neomoon-presence--zap-block`, when that is on screen: the family thread for half a second; it shares the uniform of the message, code 31), `-tokens` (a flicker as the session writes, at most one in 0.12 s, its time in the uniform of the reactions), `-embers` (each token a mote that leaves the wisp: `neomoon-presence--embers`, a ring of 64 start times and codes in 32 uniforms of its own, the flight in the shader; only where `neomacs-surface-uniform-slots` says there is room, `neomoon-presence--ember-room-p`), `-ink` (the newest words of a reply fade in out of the wisp's light: an `ink` mark at the end of the open reply, placed again by one named job 0.25 s after a change to the running session, so at most four times a second and never at rest), `-mail` (the dots of a message, in the `z` and `w` of each slot's fishing-line uniform: the other end's slot, the direction, whether a family thread is there, and the start on the shader's clock; the tokens and the weights of the parts in its `x` and `y`, or plain dots while the wisp has a fishing line there; the look of the dots, `-mail-dot-size`, `-mail-clump`, `-mail-clump-tokens` and `-mail-spread`, is the uniform `wd`), `-nibble-spill` (at an edit, motes stream from the changed lines into the wisp when text went and out of it when text came: the mark kinds `nibble` and `spill`, 1 s; the three kinds are the presence file's own, added to the marks layer with `neomoon-fx-defkind`, core's hook point for an app's one-shot mark kind), `-fishing-line` (a wisp held at its edit hangs off the place on a fine thread, one vec4 uniform a wisp slot, shared with the message) and `-make-way` (a wisp within 80 px of point backs off while the user types and returns 2 s after; two command hooks that do nothing with no wisp out); the lens, the lantern, the speed and the excursion reach the wisp layer in one uniform, `wk`, so a switch needs no new shader; the app `neomoon-play` (`apps/neomoon-play.el`, setting `neomoon-play`) adds a trip of its own kind: a wisp that has rested five minutes slides through the white space of the main window, around the text; Lisp measures the window's text once, blocks the cells of a grid under it, searches a way from gap to gap and checks the drawn curve against the text, all in slices of 4 ms with the editor's own work between them, and gives up when the text moves; then the shader moves the wisp along at most 16 points, with one deferred job for its end; a change or scroll of that text, a grab or work for the agent ends it; `neomoon-play-now` plays one now; it joins the wisps at `neomoon-presence-game` (its shader code and five uniforms, absent without the app) and `neomoon-presence-trip-functions`; the layers use all of the renderer's 40 vec4 uniforms with it, six wisp slots for every session and subagent together),
`neomoon-presence-behavior` (SPC t v, the behaviour menu: wisps, the behaviour agent and its rate, calm everyone, Vibe, a `neomoon-fx` layer that dims every region but main and foot, whimsy, `neomoon-presence-whimsy`, whether resting wisps play recipes, and reduced motion; each switch is a setting, kept across a restart; the variables keep their old `nm-` names as aliases, so a kept setting and a host's init still work),
`neomoon-board-local-model` (a board row for the local model from `local-model/status.json`, none when the status is older than 60 s, and the setting `neomoon-board-local-model`, whose off writes `.services/local-model/off`), `neomoon-services-toolbox` (rows of the tools menu, SPC T, a transient built from the tools and dev rows of the key table: g opens the newest daily digest, M the Mechanic's newest report, e lists the services),
`neomoon-services-update` (`M-x neomoon-services-update`: the build, a staged image, the last roll and each role's image, read only; it has
no Recreate button), `neomoon-fences-buttons` (Copy under every code block, Eval, pressed twice, under the elisp of a
reply: it tells the session `[eval HASH => RESULT]`) `neomoon-fences-mermaid` (a ` ```mermaid ` fence is rendered in the background by `mmdr` to an SVG in `.neomoon/cache/diagrams/` and shown as an inline image; until then, and when the renderer fails, it stays code) and `neomoon-fences-format` (elisp and JSON wider than the window
are shown formatted; Copy keeps the text as written). An app that acts on a board row binds its key to
`neomoon-board-row-key` and takes it at the point `neomoon-board-row-functions`. `neomoon-inbox` (`apps/neomoon-inbox.el`, with the cards of `neomoon-inbox-approvals`; its region and pill are put at start) is the one list of what waits on the user (asked
permissions, the questions of `ask/pending`, and the unfinished reviews of the served `inbox`) with its "N for you" pill;
a review decision runs `bin/neom-review decide` (through `neomoon-proc`) and then tells the manager
`[decided ENTRY/DECISION=OPTION]` as a `say` op. `neomoon-stage` (`apps/neomoon-stage.el`; its scenes come back at start, not by core) keeps the scenes agents show (`ui/stage`, a file, six
open tabs at most), validates and patches them by id, resolves `{bind}` values from published topics, draws pictures
as their label and value and sends a widget press to the manager as `[stage SCENE/NODE KIND VALUE]`; its nine
entries (show, patch, publish, focus, get, snapshot, close, reset, list) are registered in `neomoon-api`.
`M-x neomoon-state-inspect` shows its replica of the shim documents.

## The compiled copy

The tree runs byte-compiled, and no `.elc` is ever written beside the sources (the tests and the batch tools load
the tree with `-L` and would take a stale one for the source). `neomoon-elc.el` keeps the compiled copy in
`$NEOMOON_SLOT_DIR/tree-elc/<key>/` (`~/claude/.services/claude-neomacs[-b]/tree-elc/`; under Emacs's own directory
for a daemon that is no slot): every file of the tree and its apps as `.elc`, each beside a link to its source, so a
definition's file still leads to the source. The key is a hash of the Emacs build, the packages' path and the name,
size and modification time of every file, so one changed file is a new copy of all (a macro of one file changes the
code of another). `init.el` puts the copy for the current sources first on `load-path` when it exists. When it does
not, and after every live reload, the sources run at once as before, and a batch Emacs (the daemon's own binary and
`load-path`, under `nice`) compiles the whole tree in the background into `<key>.tmp`, renamed when complete, so a
directory that exists is whole. When it ends, the daemon loads the `.elc` of each file that ran from source (all
loaded files after a start without a copy, the reloaded ones after a reload), redraws and runs
`neomoon-reload-functions`, as a reload does. A file that does not compile means no copy: the sources stay in use and a
warning (`neomoon-elc`) says so with the compiler's last lines. The two newest copies are kept. To see what runs:
`(byte-code-function-p (symbol-function 'neomoon-view-render))`; to start over, delete `tree-elc/`.

## A trial: two versions side by side

`M-x neomoon-trial` (developer's tool, the user's alone: no API entry) loads the files of a view from a worktree with
`read-symbol-shorthands`, so that all they define is named `trial-...`, and opens it right of the main window on the same
session; `neomoon-trial-reload` and `neomoon-trial-remove` do what they say, and the stable slot refuses.
What the files register by a string or under core's names (API entries, the Markdown functions, the source
`widget-repairs`, app forms, shader kinds, evil's after-load forms) goes into copies of those tables, bound while they load, and the Markdown functions
are bound again while the trial draws. What other apps add to today's transcript (`neomoon-transcript-middle-functions` and
its kin, `neomoon-transcript-kinds`) is given to the trial. Removing it is one walk over the hooks, advice, jobs and symbols
with the prefix. Its limits are in the skill (`reference/emacs.md`, "Two versions side by side").

## The gate

The first of the six core files, `neomoon-core.el`, holds the replica, the file sources, the paths, the timers, the bounded
commands, `neomoon-report` (where a failure goes to be noticed) and the registry of the API's typed calls; the door that serves it
is `neomoon-live.el`. The second, `neomoon-link.el`, holds the transports, the session shim's client (`neomoon-shim-*`) and the ops
(`neomoon-op-*`). The third, `neomoon-view.el`, holds the palette and the faces, Markdown as display strings, the render
core (`neomoon-defview`), the widgets and the countdown: what goes into a buffer. The fourth, `neomoon-frame.el`, holds what needs a window or the GPU: the
room around text and the `neomoon-desk` theme, the regions and shapes with the strip (`neomoon-region-*`), the effects
(`neomoon-fx-*`) and the hold and drag gestures that confirm a widget (`neomoon-confirm-*`). The fifth, `neomoon-live.el`, holds the API door (`neomoon-rpc`, `neomoon-api-serve`), the live reload
(`neomoon-reload`, `neomoon-redraw`), the heal (`neomoon-heal-*`), the profiler and the inspector. The sixth, `neomoon.el`, is the package file: its Commentary has the Terminology, and it holds `neomoon-app`
and the points (`neomoon-start-hook` and `neomoon-stop-hook` at the ends of `neomoon-start` and `neomoon-stop`; `neomoon-setup-hook`, which runs at start and after every reload, for what is safe to repeat: an app puts one function there, not on both the start and the reload hook), the command table (`neomoon-keys-*`), the settings page (`neomoon-settings`; every slot keeps its own UI files, drafts, pending ops, stage and choices, in `~/claude/.services/editor/<slot>/ui/`, begun once from the formerly shared `emacs/next/`) and `neomoon-start` and `neomoon-stop`;
the settings group is `neomoon`, and a choice kept under an `nm-` name moves to its `neomoon-` variable once.
Its gate is `bin/neomoon-next-check`
(also run by `bin/neom-gate`): a line cap per module and 15,000 in all (`container/emacs-next/caps.json`, which holds the cap of each core module and the total), a ratchet on the count of distinct `nm-` names in the tree and its tests (`container/emacs-next/nm-names.json`: it only falls, new names are `neomoon-`), no timer
outside `neomoon-core.el`, no `insert-file-contents` outside it (and the device's boot, `remote/nm-boot.el`), no `write-region` or `with-temp-file` outside it either (files are written through `neomoon-file-write`: a temporary file, a rename, optional modes, the parent directory made; an append to a log may keep `write-region` and says so with `writes: append`), no app required by
core, zero byte-compile warnings, and the ERT files of `tests/el-next/`.

## Documents

Every document has one writer and, on each client, one replica path.
Those `session docs` serves and the desktop reads (`:docs t` in `neomoon-source-docs`) are followed on the
desktop through the link as on a remote client, from `~/claude/.services/docs/<name>.sock`, with its seq,
gap check and one snapshot to resync; with the service down `ui/shim/<name>` says `down`, the strip, the
board (tasks) and the inbox show it, and the link retries after 1, 2, 4 ... 30 s.

| Document                                                              | Writer                                                     | `session docs`                   | Desktop                   | Remote client |
| --------------------------------------------------------------------- | ---------------------------------------------------------- | -------------------------------- | ------------------------- | ------------- |
| `session/<role>`                                                      | the role's session daemon                                  | no (its own `shim.sock`)         | link                      | link, gateway |
| `tasks`                                                               | the task store (`neomoond task`)                           | yes                              | link                      | link, gateway |
| `inbox`                                                               | `bin/neom-review` (reviews.jsonl), askd (approve/requests) | yes                              | link                      | link, gateway |
| `resolved`                                                            | the desktop's `errors resolve`                             | yes                              | link                      | link, gateway |
| `role-colours`                                                        | the role registry (`ROLES_FILE`)                           | yes                              | link                      | link, gateway |
| `queue`                                                               | the tracker file                                           | yes                              | link                      | link, gateway |
| `doctor`                                                              | `neomoon-doctor json`                                      | yes, every 30 s, no editor probe | runs the doctor on demand | link, gateway |
| `look`                                                                | the desktop (`neomoon-devices-look`)                       | yes                              | writes it                 | link, gateway |
| `widget-repairs`                                                      | the desktop (`neomoon-transcript`)                         | yes                              | writes it                 | link, gateway |
| `stage`                                                               | the editor (`neomoon-stage`)                               | no                               | its own                   | link, gateway |
| `roles`                                                               | the role registry, `identities/agent.json`                 | no (the gateway)                 | file                      | link, gateway |
| `profiles`                                                            | the registry, `identities/<role>.profile.json`, `.svg`     | no (in `look`, by the desktop)   | file                      | in `look`     |
| `tracker`                                                             | the tracker file                                           | yes                              | link, else file           | link, gateway |
| `questions`                                                           | `claude-question` (ask/pending)                            | yes                              | link, else file           | link, gateway |
| `usage`, `trains`, `queue-done`, `local-model`, `update`, `host/term` | their services                                             | no                               | file                      | link, gateway |
| `ui/*`                                                                | the editor itself                                          | no                               | its own                   | its own       |

`doctor` stays a run of the desktop because the run is fresh and carries the editor's own probe, `look` because the desktop writes it.

## The remote client

The
remote client (`emacs-next/remote/`, `neomoon-remote`) is this same
editor, not a second one: the desktop and a remote client call the
same `neomoon-start`, which takes a transport (`neomoon-link.el`: OPEN and SEND, and what it gives, the capabilities
`files`, `cli` and `relay`): `local` is the shim's sockets (files and CLIs), `remote` is `neomoon-remote-link` (the
gateway's channel, or its `GET /state` long polls and `POST /op`; it relays, and has no files and no CLI, so
nothing runs an owner's CLI or serves the bus). `neomoon-remote` only sets the device's root and apps and calls
`(neomoon-start 'remote)`. The documents are one table, `neomoon-source-docs` (what, from whom, relayed or not; the gate
holds its relayed names equal to the gateway's `docRe`); an app that needs `files` or `cli` says so in
`neomoon-apps-needs` and, where the transport lacks it, is not started and Settings names it as "not available
remotely: needs host files (...)". A `neomoon-app` form only records its app when its file loads; `neomoon-apps-load`, after the transport is known, wires the apps of the files in `neomoon-apps-index` and `neomoon-apps` (a file loaded later, at a reload, wires its wanted apps at once). The desktop's editor is not in its path and a laptop runs it as well as a phone. The narrow
shape (a phone, a slim desktop frame) shows the regions as tabs of one window over the compose box (a narrow frame, the phone, has the tabs at its bottom, under the compose box, within thumb reach: `neomoon-region-tabs-bottom`, default `(narrow)`; the desktop's tab bar stays on top): Talk
(the main region: transcript or detail, with Back and Stop buttons) and Settings in the narrow shape (no Work or
Inbox: agent switching on a phone gets its own design; until then, without the tab bar, the strip names the role in
focus and a tap on it steps to the next, gt / gT step the roles and SPC r picks one); the slim shape has Talk, Work
(the board with the trains), Stage and Inbox (`neomoon-inbox`; on a device a review decision is only the `say` op
`[decided ENTRY/DECISION=OPTION]`, which the manager records); `C-c n o` goes to the next tab.
The strip (beside the tabs, else in the mode line) names every link that is not live with Retry now (the narrow shape: after the role's button, one word for the role in focus, a tap says why), "N for
you" and, with the `neomoon-transcript-catchup` app (a reader of the unread replies, on where `neomoon-transcript-catchup` is: by default on Android), "N new"; on a touch screen a swipe steps the catch-up (left the next
reply, right the previous, past the last it is done). The narrow shape shows neither pill (it has no Inbox tab); on
Android its strip shows instead "▲ N unread" with a ✓ beside it while replies are unread (the first goes to the first
unread one, ✓ marks them all read), else a tappable ▼ while the transcript's window is away from its middle, which goes back
to it (`phone-bottom` in `phone/neomoon-phone.el`). After the app has downloaded the desktop's fonts the strip has a
"Restart for fonts" button (`phone-fonts`): Emacs on Android reads `~/fonts` only at its start. The read marker is one, the desktop's: every remote's app `remote-read`
(in `remote/neomoon-remote.el`, a laptop's as well as the phone's) tells the desktop its marker through the gateway's `api` action `unread mark`, which answers with the desktop's, and moves
its own forward to that (never back), when its marker moves and when a transcript is shown, a frame gets the focus or a link is live again.
A remote with no marker yet shows nothing unread and takes the desktop's; a marker whose reply is not held yet waits for it.
A reply also counts as read when it arrives under the user's eyes: its transcript, or that role's compose box, in the selected
window of a frame not without the focus (`frame-focus-state`, which Android reports too, so a phone in the background reads
nothing), and its end on screen. It is judged after the draw of the flush that completes it, never while it streams; a reply
not watched then stays unread until point reaches it.
The desktop's markers are also the relayed document `read` (session docs serves `emacs/next/read.eld` as `{role: id}`), so a move on the desktop
or another remote reaches every remote at once, adopted forward only and not told back. A gateway or daemon without it answers 404: the link
notes that document absent, quietly, and asks again every `neomoon-shim-absent-every`; the tell path still works.
A marker only ever moves forward, on every path. The desktop's two editor slots keep one file, `emacs/next/read.eld`, and each
follows the other's writes forward, so neither starts from nor writes back an older marker.
The remote client is one file, `remote/neomoon-remote.el` (the link, the client and the apps `remote-telemetry`, new error
signatures to the gateway as telemetry, `remote-update` and `remote-read`, the shared read marker); `phone/neomoon-phone.el` is loaded by every remote device and changes nothing by loading: its apps are only recorded at load; the remote's app list wires them on Android only. There it adds `phone-look` (what the phone sets in the shared code, at the setup hook: OLED ground, narrow cols, no tab bar, the compose bar's Send, Stop and Clear, button height), `phone-touch`
(the compose sheet and the keyboard), `phone-intent` (a notification tap opens its target) and `phone-push`. Beside it
`phone/neomoon-voice.el` (the app `voice`, Android only too) has the Talk button and reads the replies to spoken messages aloud; the
microphone and the voice are the APK's `NeomoonVoice.java`, and the two exchange numbered JSON files in `~/neomoon-voice/` (the list
is at the head of the Java file). Speech is recognized in the app by `NeomoonEar.java`, sherpa-onnx (pinned in
`flake.nix`, `devShells.android`) with a streaming English model that is no part of the APK: the settings page's
`neomoon-voice-head` offers it, the APK fetches it from sherpa-onnx's releases, checks its digest and keeps it in
`~/neomoon-ear/`. Without the model Android's recognizers are used. `phone-crash` sends the newest crash of the app from Android's crash log
(`logcat -b crash`, where an app sees only its own) at the next start as a telemetry `error`, `neomoon-phone crash: ...`; a crash in
the speech engine also deletes its model, since the app loads it at every start. `neomoon-talk-sent-functions` tells it that a message went out. `phone-push` sends the
UnifiedPush endpoint the APK writes to `nm-remote/push-endpoint` as the `/act` kind `push` (args `endpoint`, an
https URL; empty unregisters), and while there is none it logs why (`nm-remote/push-state`, from the APK) as a telemetry warning, `neomoon-phone no push endpoint: ...`; the gateway keeps it as `devices/<name>/push-endpoint` and POSTs
`{title, message, target}` there for each bus message to the user and each new pending approval (its tool
only, plus `deny`, its request id, for a device that is not read-only: the APK's notification then has a Deny
button that runs `libneomoon-iroh.so act deny <id>` with Emacs closed and shows the outcome, see
`docs/iroh-tunnel.md`), never with a key or request content; a failed POST is logged and the event goes on. The same endpoint gets a silent status push,
`{kind: "status", roles: [{name, busy}], waiting}`, when a role's busy state (`~/claude/.services/busy/<role>.json`) or the
count waiting on the user (pending approvals plus bus words to the user since the user last wrote) changes: at most one a
minute, a rise of the count at once. The APK shows it, not as a notification, in its home-screen widget (one line, the time
of the last push, a tap opens `neomoon://open?region=main`). `neomoon-stop` ends following.
A device boots it with `remote/nm-boot.el`, loaded by a small block in its `init.el`: the gateway
serves the files as one version (`GET /client/bundle/manifest`: `neomoon-bundle 1 <version>` and a
`<sha256> <name> <length>` line per file in load order; `GET /client/bundle[?files=]` the files; `GET
/client/boot.el` the boot; `GET /client/boot` the block, configured on the tunnel door), the load order is
`remote/bundle.order` (written by `bin/neomoon-next-bundle` with `neomoon-reload-order`; the gate fails on a stale
one and the gateway then serves nothing), and the device keeps each version whole under
`~/.emacs.d/nm-remote/versions/`. A start and an update load the whole set in manifest order; an update
(`neomoon-remote-update`: once at start, and the Update button at the top of Settings) fetches only the files whose
hash differs. The command `neomoon-remote-recreate` (SPC-leader tools `R`, asks to confirm) is the gateway's action Recreate, taken from any device that is not read-only; it comes with the remote app, so a desktop has no such command. The settings page has a Speed test button: `neomoon-remote-speedtest` asks for a link label (lan, iroh-lan, iroh-5g, vpn-5g or free text) and a size (50 MB), then times five pings, a download and an upload through the gateway's `/speed` over the link the client uses now (`neomoon-remote-link-url`), shows Mbps and latency in `*neomoon speedtest*` and files the result at `/speed/log`, one line of `speed.jsonl` in the gateway's directory. Service forwards (tracker 642): once the link is up `nm-boot` asks the gateway `GET /client/forwards` and restarts the iroh client with `<port>=<service>` after the gateway port (18444 and up, in list order) when the list changed; an older gateway (404) or a host that refuses `neomoon/1` leaves the client as it was, with one quiet log line. The settings page then has a Forwards group (name, port, Open) and `neomoon-remote-forward-open` (`W`) opens one in the browser; the links and keys are the client's `forwards.json`. A load that fails loads the last good version whole again and says so on the settings page and
as a telemetry `error`. A running client also updates itself live (`neomoon-remote-update-live`, on for a laptop, off on Android):
it holds `GET /client/bundle/version?wait=25&have=V` (the version, then `upgrade` when an upgrade command waits for the
device), and on news fetches the bundle and `nm-boot-live` loads only the changed files in `bundle.order`, redraws and reports
`live update a→b: N files` as telemetry; an error is reported and the running code stays. A version that drops a file of the
running one (a rename does) is not loaded live: the client reports it and restarts Emacs, and the boot then loads the
served version whole (`neomoon-remote-update-restart-function`). It works with a device key over HTTPS and over the iroh tunnel, where the gateway asks no key (the APK pairs over iroh when the QR code carries the `neomoon-iroh` ticket, runs its own iroh client and keeps a local key only that client checks: `docs/iroh-tunnel.md`). The API entries `remote status`, `remote frame` and `remote check` (in `apps/neomoon-devices.el`) read a paired device's last status snapshot from the gateway, with its screen (frame and display in pixels and characters, character cell, DPI, and a fold posture read from the display's shape), and ask it for a fresh one; a new device pairs with `M-x neomoon-devices-pair` on the desktop (app `neomoon-devices-pair` of `apps/neomoon-devices.el`, with `neomoon-devices-look`: `screen.apps.disabled` takes its id, and the `nm-pair-*` and `nm-look-max-source` settings are aliases). `apps/neomoon-devices.el` also has the app `neomoon-devices-forwards` (`V`, `neomoon-devices-forwards`): which services each device in the iroh service's `allowed` file may reach (its `+name` words); granting one stays the host's (`neom device forward add|del`). Pairing is by a stamped APK: the one text is `emacs-next/remote/INSTALL.md`. The expressions and
the details: `emacs-next/remote/INSTALL.md`.

## Healing, the API and keys

`neomoon-heal` counts every error, `:error` warning, slow
flush, late op, block that does not draw and shim resync by signature, and a new signature is one record in
`emacs/errors.jsonl`, one `error.new` event, a hook and, for a stale definition, a reload; a guard patch
(`patch apply id path target`, only a `defun` or `advice-add` of the target) is undone with `patch undo`.
A stall clock (one `neomoon-defer` job of 1 s that re-arms itself) measures how late each tick is: a tick 0.5 s late is a
stall, written to `errors.jsonl`; one of 2 s, or 3 in a minute, from the slot the user last sent from only (`editor/use` before any send), sends the mechanic a
`stall:` request (slowest flush, log path), at most once in 10 minutes. A late tick after a sleep of the host
(`CLOCK_BOOTTIME` has moved away from `CLOCK_MONOTONIC`) is the sleep, not a stall.
`neomoon-profile` is the CPU profiler as an API pair: `profile start target cpu seconds N` samples every 10 ms for N seconds
(at most 300), `profile report` returns the call tree and the functions by their own time. While it runs, the stall
record and the `stall:` request name the stack that was on the CPU most since the last tick (`top:`); without it they
say `top: none`. A transcript's nodes cost its viewport, not the session: only each section's `neomoon-transcript-viewport` blocks
nearest the middle get data, so a flush does not grow with the transcript beyond one cheap pass over its blocks.
`neomoon-reload` (`live reload`, `M-x neomoon-live-reload`) loads the changed files in dependency order and redraws every
view; the app `neomoon-health-devlog` keeps the last 20 reloads in the document `ui/devlog`, and on a slot with live code `C-c n L` (`neomoon-health-devlog-toggle`, off at start, for the session) shows them in the `devlog` view, a side window at the bottom. `neomoon-api` is the registry (each entry defined in the module it acts on; `api list` and `api schema` show
it) and answers the rpc form and the bus requests of its slot, so the emacs MCP tools reach every slot. `neomoon-keys`
is the one command table (leader `C-c n`, the `?` menu, the tools menu; the SPC leader and its menus are the preset's), `neomoon-preset-zoom` (`C-+` or `C-=`, `C--`, `C-0`, Ctrl and the wheel) makes all text of the editor larger or smaller by tenths, keeps the size over a restart and leaves the phone's alone (`C-x C-=` still scales one buffer, whose columns and images then stay behind), `neomoon-apps` declares an app with
`(neomoon-app NAME ...)` and lists the shipped ones in `neomoon-apps-index`, `neomoon-settings` draws the `defcustom` group
`neomoon`. One of them, `neomoon-scroll-margin` (15), is the lines kept above and below point when a key moves it, in every buffer, transcripts too (fewer in a small window: `maximum-scroll-margin`). `scroll-margin` itself stays 0, because redisplay would enforce it after a wheel or touch scroll as well and pull the window back; the margin is applied once after a command (`neomoon-scroll-margin-keep`), never after a mouse, wheel, touch or scroll command. Text drawn after that (a reply that streams in) keeps the margin too, by one redisplay with `scroll-margin` on (`neomoon-scroll--follow`), until the window is scrolled by hand. Evil (with evil-collection, undo-redo, C-u scrolling) is turned on at start when it is installed (`neomoon-preset-evil`, default on, in the preset; setting it turns evil on or off at once, and a remote client follows the desktop's choice through the document `look`). In evil's normal, motion and visual states `SPC` opens the leader menu (transients: `SPC` the buffer's own action: in a transcript the reply (its middle at the window's foot, its role's compose box in insert state), elsewhere a file of the project; `b` buffers, `w` windows,
`f` files, `t` toggles, `n` the command table, `T` tools, `W` the work region, `z` focus, `o` next tab) and `gt`
shows the next tab. The regions are Emacs side windows around the main window (Talk); the work and stage regions start hidden
(`neomoon-region-start-hidden`, also after a change of shape) until summoned (`SPC W`); the stage shows the profile of the role in focus, `C-c n i` the inspector in its place until pressed again; every view opens through
`display-buffer`, one rule of `display-buffer-alist` sends it to its region. The windows are vim's: `C-w o` and
`C-x 1` clear the splits of the main area, then hide and show the side windows (`window-toggle-side-windows`),
`C-w =` gives each side its shape size back, any close of a side window (`C-w c`, `C-x 0`, `SPC w d`, `q`) hides
its region until it is summoned (the buffer stays; `SPC w e` is the picker), `SPC w v`, `s` and `d` split and close
plain windows. Views open in evil's
normal state, `gr` draws one again. `C-c n w` goes to the work region. Every MCP tool takes an optional `neomacs_slot` (a slot's name; `slot` stays the window tool's own), `neomoond rpc call --target dev` does too, and
the editor puts `editor.start` on the event log at start, so a reader knows the live patches are gone.

## Stable and dev: the slot ratchet

### The slot table

The editor's slots are one ordered table, `screen.json`. The shipped one is `container/screen.json`:

| name     | service (`~/claude/.services/`) | bus name  | container        | code   | older words           |
| -------- | ------------------------------- | --------- | ---------------- | ------ | --------------------- |
| `stable` | `claude-neomacs`                | `neomacs` | `claude-emacs`   | `good` | `a`, `neomacs`, `neo` |
| `dev`    | `claude-neomacs-b`              | `b`       | `claude-emacs-b` | `live` | `b`                   |

The first slot is the default of `editor/use`; its container also runs GNU Emacs, the gateway and the notifier,
and owns the builds the others share. The host declares its slots, what each runs and follows, in the module
(nix/screen.nix):

```nix
programs.neomoon.screen.slots = {
  stable.roles = [ "manager" "mechanic" ];
  scratch = { };   # code = "live", roles = [ "manager" ]
};
```

`code` is `live` or `good` (stable is `good`, the others `live`). An added name is 1 to 24 of `a-z`, `0-9` and
`-`, a letter first and no shipped word; the module refuses any other. Service (`claude-neomacs-<name>`), bus name
(`<name>`) and container (`claude-emacs-<name>`) follow from the name. `neom container restart` then creates the
container, which copies slot b's `run` into the new service directory at each start. `neom editor use <slot>`,
`neom emacs <slot>`, `neom container <verb> editor-<slot>`, `neomoond rpc call --target <slot>` and a tool's
`neomacs_slot` take any name.

A switch renders the whole file to `~/.config/neomoon/screen.json`, which every container mounts read-only at
`/run/neomoon-screen.json`; a host without the module runs on the shipped one. One reader per language:
`lib/slots.nu`, `container/editor_slots.py`, `core/neomoond/src/slots.rs`, `neomoon-screen` in core.

### Settings

`screen.json` also declares the editor's settings. Only look-and-feel ones change at run time (`screen.overridable`,
the settings page and the panels of an app); `screen.settings` gives their defaults, `screen.apps.disabled` the
apps no slot loads. A row whose value differs from the default says "overridden here (Nix default: X)", with Reset
and Copy Nix. Every other value is a constant of the code.

`editor/use` holds a slot's name (or `gnu`). The agents' development slot (`editor/dev`) is the first slot with
live code that is not active, else the first other one. A `live reload` goes to every started slot with live
code, also the one in use; a promote goes to the slots with good code.

### Live and good code

A slot reads its tree at every start, so a restart of a slot with live code takes whatever main has, broken or
not. The ratchet gives the user a slot that only ever starts on a known-good commit while the others keep taking
main:

- **live**: reads `container/emacs-next` of `~/claude/_tools/neomoon`, the checkout that landings move, so a landing is
  one `live reload` away and needs no image. A host without that checkout has the image's copy.
- **good code** (`code = "good"`: stable): `claude-neomacs/run` points it at `~/claude/.services/editor/good`, a
  detached git worktree of the launcher's repository, instead. Without that checkout it says so on stderr and runs
  the live tree.
- **nm-good**: the ref `refs/heads/nm-good`, the last promoted commit. It only moves forward.

`bin/neomoon-promote [<rev>] [--soak <min> | --no-soak <reason>] [--dry-run]` (default local main, soak 10) moves nm-good to `<rev>`
only when all of these pass, and otherwise names the failing check and changes nothing:

1. `soak`: a slot with live code (`editor/dev`'s when it is one) took main when it had the commit on this host (main's
   reflog, not the commit's date), by a start or a whole `live reload`, at least `--soak` minutes ago, and `emacs/errors.jsonl` holds no `stall` or `unhandled` record of
   that slot since then. An `unhandled` one whose signature was logged before that too is not the commit's and does not count.
2. `next-check`: `bin/neomoon-next-check` on a clean checkout of `<rev>` (size caps, timers, readers, compile,
   every `tests/el-next` test, among them `neomoon-remote-test.el`).
3. `remote-say`: the gateway's `go test -run ^TestRemoteSay`.

`--replace <reason>` lets a candidate that is not a descendant replace the good commit (a cherry-pick line
superseded by main); the checks still run and the reason is logged. `--no-soak <reason>` skips check 1 for a hotfix the dev slot cannot have run yet; the reason goes into the log.

On success it updates the ref (compare and swap, forward only), makes or advances the good checkout and appends a
line to `~/claude/.services/editor/good.log`. Then each running slot with promoted code takes it live: its entry `good apply` loads the
files the checkout changed, and the reload hook runs `neomoon-setup` again (the theme, the frame room, the GC
threshold: what the start sets). A promote that removes or renames a file of the tree cannot be taken live (the old
definitions stay); it says that slot needs a restart, which is the host's (`neom container restart editor-stable`; plain `editor` restarts every slot). Order of
work: land, `live reload` for the soak, `bin/neomoon-promote`. The last step is automatic: the
mechanic's watch runs `bin/neomoon-promote --auto` every 5 minutes, which promotes the commit main was at when the dev
slot last took it, once it has soaked and changes `container/emacs-next`; a failed check or a needed
restart wakes the mechanic once (`promote: ...`), and a failure is tried again when the dev slot takes code again. Test: `tests/py/test_promote.py`.
