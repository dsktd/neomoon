# What Neomoon shows: frame, board, transcript, inbox, fences

Neomoon's editor is `container/emacs-next/` of the launcher; `docs/emacs-next.md` is the full description, this page what a session needs to know of it.

## The frame

The frame is laid out in regions (work, main, stage, and on a phone a foot) in the shape its size calls for:
wide, tall, slim (a landscape frame under 110 columns: the transcript first, the board, stage and inbox as tabs)
or narrow (a phone: one window at a time under a tab line, the compose box below). The stage shows, unless something
else is put there, the profile of the role in focus, from `~/claude/.services/identities/<role>.profile.json`
(`docs/custom-roles.md`, "Profile"). Each view has a header line in
its role's colour; the strip names the slot (STABLE or DEV; left of it what is left of the plan's usage and the time to its reset, `◔ 26 · 12h`, in the colour of the governor's mode (green burn, blue normal, yellow frugal or when it runs out before, red hold), a click says both limits; and, only when it presses, the machine: memory low, disk low, or who is building) and, on a phone, the role in focus. Keys: evil with
the SPC leader and its menus (the preset app; SPC h help, SPC T tools, SPC r picks a role), `C-c n` the command
table, `?` a view's menu. Roles are tab-bar tabs (`gt` / `gT`, mouse-8 / mouse-9; a mouse move under 15 pixels is a click, not a drag); a click focuses one, a
middle click gives it a frame of its own. A busy role wears the activity mark (`…` in the run colour: a turn,
compaction included) on its tab and on the phone's strip piece, and so does the gutter of a message of the user's
that waits for it, until the session takes it. A chat ends with the busy row, the user's
message that waits (what they send meanwhile is added to it, while it can still be taken back) with `Edit`, then the message
they are writing. The busy row says what the session does: a chip (`tool`, `agent`, `thinking`, `you` for a permission, `compacting`, or `busy`), the call, the time
it has run (ticking while the row is on screen) and, only when the call passed a timeout, the limit and a bar; a compaction has a bar with `~40%`, on the board too, a guess from the time that others took. It is always
one line, blank when idle. The calls that are written or run are right below the message box, on a plate (one being written as far as it came, in one colour unless the setting neomoon-transcript-colour-written is on, with a `…`), commands whole, formatted and coloured; each
goes folded to the commands once it is done. `Hold to interrupt` is on the line above the message box for the whole turn, and while a message is queued (it is sent then); not while claude only waits for the network or the API.
Before any container restart the strip says so (`Containers restart once the update is built (step 12/29)`, `Containers
restart in a moment`, `Restarting now: manager, this editor`, `Restart waits until manager is quiet`).
While claude cannot use the API the row says why (`offline`, `API down`, `limit`, `signed out`, `API error`) and
which retry runs; when the turn gave up it stays, with `Retry`. After a lost connection or an API that did not
serve, the session gets "The connection to the API is back. Go on with what my last message asked." by itself (at
most 3 times): the broker wrote that, not the user, so take up the last request where it stopped.

A transcript's header says how full the session's context is, first in the line for the role in focus (its tab has the
name), at the right end after the name for another one (`15% · 150k` with a bar; from 70 % of the way to a
compaction in the warning colour, from 90 % `compacts soon`, after a compaction its time until the next reply; a phone has the
percentage only). A session is compacted at 60 % of its window, of which at most 666k tokens count: at 400k with a
window of 1M, at 120k with one of 200k (`managed-settings.json`). Before that a headless or 2.0 role chooses: at 300k
a line tells it once how full it is, and a reply that ends with the line `<!-- compact: what to keep -->`
(not drawn) has it compacted once the turn has ended, and then goes on with the work that is open. A click there, or `C-c n %`, shows in the stage region what takes the space, the largest first; a button goes to each
piece. The total is exact, the parts are estimates. In the text a line says where the session was compacted (the `/compact` message that asked for it is not drawn), and one where its process started or restarted (in place of the opening message and its "ready"); what is
above the last one is dim, as the agent has only a summary of it.

The tabs, short messages and the prompts are on one edge, the top; `C-c n _` (`neomoon-edge`)
moves them to the bottom, then switches it off (a phone has none of it). At the top a prompt opens under the tab bar and the minibuffer's own
row stays blank; at the bottom that row is the bar, and a prompt takes its place.

## The board

The work region holds the board: per role its container row, the session, the session's running agents (nested
under the agent that started them; one whose turn is over while a background command of its runs stays, here and in Live,
with `⏸`, that command and for how long), each command that runs in the background below the agent that started it, task records with their progress and note (`12/345 syn · <last line>` for a
tracked command, `container/cmd/neomoon-track`; an ended one keeps its row 10 minutes with `exit N`), the
tracker queue and the trains (from `~/claude/.services/manager/trains.json` and the tracker). RET, n and p focus a row and the main
region follows (a session's transcript, or the detail of an agent, task or queued entry), P pins the focus, `c`
hides or shows a column. On a queued row M-k / M-j move it, S marks it go-now, x drops it, B opens its brief;
`M-x neomoon-board-next` lists every owner's NEXT entries. x on a running background command asks, then stops it
(the detail of one has a Stop too).

## The transcript

A session's transcript is read only, in three sections: the chat above (a dense log: time, a dot on the
timeline gutter, the speaker named once per run), then Live (the role's running agents, commands and builds, each with its purpose, step, progress and estimate,
what it waits on and what is next, a build folded into the agent that runs it and a wait on you first, and a waiting
permission's card), then
the commands (tool rows, folded by default). With something in Live it sits between two bars, `chat` above and
`commands` below; with nothing running or queued and no card they are one plain rule. A command appears as it is written and then gets its layout and colours by settling into place (`neomoon-transcript-effect`, nil for none; Neomacs only). TAB on a command row (or `za`) opens it with the whole command, formatted and coloured (a program of the Nix store by its name, the path as its tooltip); elsewhere TAB, and S-TAB everywhere, go round the buttons on screen, RET presses the one at point; C-TAB all, `^` goes to the bar above
the commands (the plain rule, or `commands`),
n and p step by command row, M-n and M-p by node, ]] and [[ by node; RET on a command row opens its whole output
in a side window (asked of the session daemon when it was cut). Each task in Live, with all that runs under it, is a plate with round corners, every other one slightly lighter; the counts stand above them. A Live entry whose title (the agent's description) differs from its purpose has that title as its first line, a heading. RET or a click (a tap on the phone) on a Live agent row opens that agent's detail (type, state, model, start, goal, current tool, last output). s searches the session's blocks, S lists the
role's past sessions. An agent's type is shown without its plugin prefix ("implementer" for
`neomoon:implementer`), here and on the board; data and the tracker keep the full name. The row "earlier turns" at
the top (also asked by scrolling near the top) fetches one older turn at a time. gu goes to the next unread reply (after the last to the first), gU marks those above the one at point read, both also from the compose box (there gU marks all); ]u and [u step through all that is new.
A reply is read when point reaches it, and also as it arrives if the chat (or its compose box) is in the selected window of a focused
frame and the reply's end is on screen: judged once, when the reply is complete, never while it streams. One that arrives
while the chat is hidden, another window or application is focused, or its end is below the window stays unread.
A reply whose first line is `<!-- status -->` (not drawn) starts no unread span; between unread replies it stays part of theirs.
There is one read mark per session, which its session daemon keeps: every editor, phone and host shows and moves the same one.
R on one of the user's messages rewinds the role to just before it (the shim's `rewind` op; the words go back
into the compose box). Like every input op it is the user's: never send it for a role yourself.

## Compose and ops

`C-+`, `C--`, `C-0` and Ctrl with the wheel zoom the whole editor (setting `neomoon-preset-zoom`, kept; not the phone).
The compose box is the last entry of the chat (on a phone a box at the foot); SPC SPC goes to it and centres it, from inside it too, G leaves it. C-c C-c sends: a `say` op
with an id, kept in `ui/ops` (`~/claude/.services/editor/<slot>/ui/ops.eld`) and drawn as pending until the session
holds the text; a session socket with input off takes it through the role's bus inbox ("queued"), and a refusal
shows on the row with Retry and Edit. Edit takes a queued message back from the bus and into the message box; x on it drops it. Once the session took it (its `claimed` marker), the row goes by itself; a press that comes too late says "Already delivered, so it can't be taken back". Escape sequences and control characters are stripped from a message when it is sent. Every transition is a line of `claude-neomacs[-b]/ops.jsonl`. C-c C-i
interrupts the turn; C-c d denies the oldest permission.

## What waits on the user

The inbox (`apps/neomoon-inbox.el`, its "N for you" pill) is one list: permissions the sessions ask (Deny, also
as a card in the transcript's Live; Allow is only the host popup, `neom sign`, never the editor), the questions
of `ask/pending` (`M-x neomoon-inbox-questions` answers them one after another) and the unfinished entries of the
review inbox (a decision runs `bin/neom-review decide` and tells the manager `[decided ENTRY/DECISION=OPTION]`).

## In a reply: fences, widgets, links

- Widgets: links such as `[Yes](neomoon:click/ID)` and fenced `widgetry` blocks (buttons, checklist, table, ranking, text, form,
  chips, checks, meter, slider, toggle, selector, countdown, secret) are drawn as buttons; an answer comes back as the user's
  `[clicked ID on UUID]` or `[set ID=VALUE on UUID]` (a say op). Syntax: the `transcript-widgets` skill.
  Buttons in a row are one answer; a `checklist` takes any number of its rows, a `form` sends several widgets at once.
  A `widgetry` block that does not read is written again by the `haiku` service and drawn in place, on the desktop: with the
  same texts, ids and confirms, else it is refused and the block shows its error. The repairs are in
  `.services/emacs/widget-repairs.json`, each logged as a `warning` of `widget-repair`; the transcript keeps what you wrote.
- A click on a button, link or Live row in the text presses it only when it is short: one held longer than
  `neomoon-click-max-time` (0.3 s; nil: any click presses) only moves point, so selecting text by hand presses
  nothing. It is on the settings page (C-c n s). Not on a phone; hold and drag buttons keep their gestures.
- A `hold` button fills from the left and acts as soon as it is full (`neomoon-confirm-hold-time`, 1.2 s), with a
  green pulse; letting go or sliding off before cancels it. A `drag` button acts on its release, dragged left by
  its width, or less near the window's left edge (at least half of it). Both work with a finger on the phone.
- Blocks: ` ```status `, `result`, `choice`, `steps`, `compare` and `progress` fences are drawn as such;
  a ` ```more ` block folds (`za`).
- Code: every closed fence has Copy, an elisp fence of the manager's reply Eval (pressed twice; it sends
  `[eval HASH => RESULT]`), wide elisp and JSON are shown formatted, a ` ```mermaid ` fence is rendered by `mmdr`
  to an inline image, a one-line `nu` or `sh` fence of the manager's reply gets Run on host (it proposes the line
  to the user's host terminal, `docs/host-term.md`). A word after the language marks intent (` ```sh example `,
  ` ```nu later `): a header line says the block is not to run now, and no Run or Eval is offered.
- Changes: show a commit with a ` ```commit ` fence, one line: `<absolute repo path> <rev>` or
  `<absolute repo path> <rev>..<rev>`. It draws the subject and a row per file with +N −M; a click or RET on a file
  opens its diff, and its Magit button opens the change in magit in the user's editor. Do this in place of pasting a diff or naming a `git show` command. The repository must be under
  `~/claude`; a refused body stays code with the reason. A dotfiles range covers a configuration change.
  An Edit, MultiEdit or Write row's fold is a diff by itself. In both, difftastic marks the changed tokens once
  the diff is open (the line diff stays for a language it does not know, a parse error, no `difft`, or a file
  over 200 kB).
- Images: `![caption](FILE)` with FILE under the root is drawn inline, at most 60 % of the window high; it scrolls line by line, as text does. A phone fetches it (8 MB at most).

## The phone

A phone runs the same tree through its remote client (the Neomoon APK, `container/emacs-next/remote/INSTALL.md`):
the narrow shape, Talk with the compose box below, Settings (version, update, link). Sharing to Neomoon from any
app takes text and files of any type (25 MB each) and asks which session gets them (`neomoon-phone-share`). It pairs with
`M-x neomoon-devices-pair` on the desktop; the API entries `remote status`, `remote frame` and `remote check`
read and steer a paired device. The APK needs Android 17 or later.

Its message box has a Talk button: hold it and speak, and the words land in the box to be edited; Send stays the
user's tap, and nothing is approved by voice. A message with dictated words reaches the role with the attribute
`spoken="..."` on its `<channel>` tag: it was transcribed, so read a word that makes no sense by its sound, and ask
before acting on a doubtful name, number or command. The reply to a spoken message is read aloud sentence by sentence as
it comes in, into headphones only; code blocks and tables are not read ("See the screen."), so a reply the user
listens to says its result in a sentence. Quiet, or holding Talk, ends it. The app recognizes English by itself once Settings > Get the model
(57 MB) was tapped; before that it takes Android's on-device recognizer, without one a
recognition service that is offline only, then the popup of FUTO Voice Input, else it says (and reports) what the phone
has; nothing on the screen moves while the finger is down. Recognition and voice are always
offline ones: no audio leaves the phone (`neomoon-voice.el`; an APK from before it has no button).

## Service forwards on a device

A paired device reaches over iroh the services with a socket in `proxy/fwd/all/`, which are for every device, and those its line in `neomoon-iroh/allowed` lists as `+service` words (the user's `neom device forward add`): its client asks the gateway `GET /client/forwards` and serves each on a local port after its tunnel's (from 18444; a second app on the same phone moves its tunnel to 18543, its forwards to 18544 and up). Settings has a Forwards group (name, port, Open, Link), on a phone one button per service; `board` is the board's page, which every paired device has where the host has it on, and where a read-only one can change cards too (`docs/iroh-tunnel.md`, "The board"); `M-x neomoon-remote-forward-open` opens one in the browser anywhere. On the desktop `M-x neomoon-devices-forwards` lists each device's services with a Link button each. A device link `https://<host>/d/<service>` (host: `NEOMOON_DEVICE_LINK_HOST` in the gateway's env) or `neomoon://d/<service>` opens that forward on a device that may reach it; `M-x neomoon-devices-link` copies one and grants nothing.

The phone has no minibuffer row while it is empty: it opens for a message or a question, and a tap on it does nothing. The settings page's Messages and Run a command buttons stand in for it. That page has only the version with Update, Stable and Dev, the path, a button per forwarded service and these two: no list of settings.

## Speed test on the phone

The settings page also shows the phone's connection path with a Refresh button: `Path: direct <addr> · <ms> ms`, `Path: relay <host> · <ms> ms` or `Path: lan` (from `GET /client/path` and neomoon-iroh's `paths.json`; asked at start and on Refresh only).

M-x `neomoon-remote-speedtest` asks for a label (lan, iroh-lan, iroh-5g, vpn-5g) and a size in MB, then measures the link the phone uses at that moment: median of five pings, a download and an upload through the gateway's `/speed`. The phone shows Mbps down and up and the latency; each result is also one JSON line (ts, device, label, link host:port, bytes, latency_ms, down_mbps, up_mbps, errors) in `~/claude/.services/neomoon-gateway/speed.jsonl`, which you can read to compare paths.
