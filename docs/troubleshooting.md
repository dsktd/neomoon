# Troubleshooting

Start with `neom doctor`, then `podman ps` and
`podman logs claude-manager`.

**`neom session attach` shows a shell or nothing, not Claude Code.** Check the container first:

1. `podman ps`, then `podman logs claude-manager`.
2. `neom session attach` attaches to the container's main process (`container/start.sh`, which
   runs `claude`); if this shows Claude Code, the container is fine.
3. If the container keeps exiting, read `podman logs claude-manager`: the entrypoint could not
   install Claude Code (network), or another session holds the role lock
   (`~/.claude/<role>.lock`, "a manager session is already running").

**A session does not resume.** `container/start.sh` picks the conversation in this order: the id
pinned in `~/.claude/<role>-session`, else the last prompt in `~/.claude/history.jsonl` whose
project is the start directory, else `claude --continue`, else a fresh session.
`~/claude/.services/manager/start.log` shows which was used (`start.sh: claude --resume`,
`refused ...`, `rotating ...`). Usual causes: the state directory `~/.local/share/claude/claude`
is missing, empty or was moved (transcripts are stored per absolute project path, so a changed
home or root path orphans them); the pin names a session pinned to another role, which is
refused; the marker `~/claude/.services/manager/session-rotate` exists and a large transcript
was rotated into a new session on purpose. Do not edit the pin or transcripts without the
user's say-so.

**A session cannot reach the API.** The last row of its chat in Neomoon says why; claude first
retries by itself (`retry 4 of 10`), then the turn gives up and the row stays.

| Row                                         | What it means                                       | What to do                                                                              |
| ------------------------------------------- | --------------------------------------------------- | --------------------------------------------------------------------------------------- |
| `offline` no DNS                            | the API's name does not resolve in the container    | check the host's network and DNS; the session goes on by itself when it is back         |
| `offline` no route to the API               | the name resolves, no connection comes up           | check the network, a VPN or a firewall; the session goes on by itself when it is back   |
| `API down` the API answers 5xx or 529       | the API has a fault or is overloaded                | nothing: it is asked again after 1, 5 and 15 minutes; `Retry` asks now                  |
| `API down` the API does not answer          | a connection comes up, claude's requests still fail | the same; if it lasts, look for a proxy between the two                                 |
| `limit` the usage limit is reached          | HTTP 429                                            | wait for the reset, then `Retry`                                                        |
| `signed out` sign in again                  | HTTP 401 or 403                                     | the view "Sign in to Claude" (`M-x neomoon-services-signin`), then say something        |
| `API error`                                 | any other failure                                   | read claude's own message above the row, then `Retry`                                   |
| `... not back after 3 tries`                | it was sent on 3 times and failed again             | find the cause as above, then `Retry`                                                   |

The strip at the top of Neomoon names a bad network by itself (no connection, lost packets, slow or dead DNS, the API
down), with a desktop notification when it breaks and when it is back. The machine's side of it is saved in
`~/claude/.services/netwatch/evidence/` (the newest 10); `sh ~/claude/_tools/neomoon/bin/neom-netlog` on the host
saves one by hand: run it before a restart, which can hide the fault.

If the host is online and the row still says `offline`, look from inside:
`podman exec claude-manager getent hosts api.anthropic.com`. No answer there and one on the host
means that the containers' network (podman's `pasta`) does not pass lookups on; `journalctl -b | grep pasta`
on the host has its messages. Restarting the containers does not always help (it did not on 2026-12-24).

**A stale clone.** The launcher runs from the checkout its `neom` symlink points to, and the
containers mount _that_ checkout's `container/`. Pulling or editing another clone changes
nothing.

1. Find the checkout in use: `ls -l (which neom)`, then `git -C <checkout> log -1` and
   `git -C <checkout> status`.
2. The checkout follows the pin (`~/.config/neomoon/pin`, written by a home-manager switch) and is
   moved by the host service only while it has no uncommitted changes and no unpublished commits;
   `neom host show` prints the pin, the checked-out commit and why it was not moved.
   `neom host sync --force` moves it over local commits: discarding them is the user's call, so
   ask first. On a `just install` host, `just update` pulls with `--ff-only` instead.
3. After the checkout moved, the host service builds and rolls (`journalctl --user -u
neomoon-host`, `~/claude/.services/update/stage.log`); `neom container restart` for
   a change of plan. Restarts requested from inside are only granted for a clean checkout at
   the pinned commit.
4. `neom internal image show` tells a staged image from the running one.

**An editor slot does not come up after a boot.** The daemon can hang before its socket exists or just
after. Its service watches for that (`container/start-watch`): after 60 s without a reply it writes what every
thread waits for to `hung-<time>.txt` in the slot's service directory (`~/claude/.services/claude-neomacs`
or `claude-neomacs-b`), files a repair request for the mechanic (`editor-hung: ...`) and starts the
daemon again. The wait doubles after each hang in a row, to at most 8 minutes. By hand:
`neom container restart editor-stable`.
