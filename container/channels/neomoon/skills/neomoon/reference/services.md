# Services, the proxy, the edge and the small helper services

## Services and the proxy

A service is a directory `~/claude/.services/<name>/` with an executable `run` that stays in
the foreground (exec the server). Optional `env` (KEY=VALUE lines; `PORT=` for its port) and
`disabled` (marker). The supervisor writes `log` and `pid` there.
A service of one project has a `project` file (globs of its worktrees under ~/claude, one a line,
e.g. `evtc-replay/*`; optional `idle` minutes, default 120): start-all leaves it stopped while
none of them changed within that time, and `claude-services list` says "stopped (project idle)".
Start one by hand with `claude-services start <name>`. A stopped one with a `PORT` keeps its
proxy route: opening /<name>/ reaches the `wake` service, which starts it (never a `disabled`
one) and answers with a page that reloads into the service a moment later. It also runs
`claude-services idle-stop` every 5 minutes: a running project service whose project is idle,
that has run `idle` minutes and has no open connection on its port is stopped (a `keep` marker
exempts it).

```sh
claude-services start|stop|restart <name>
claude-services list
claude-services logs <name> [lines]
claude-services retire|unretire <name>
claude-services drain <seconds>|off
```

A service whose work should end at a safe point has an executable `drain` beside `run`:
`drain <seconds>` starts nothing new and waits that long for what runs, `drain 0` only notes what
is about to be cut, `drain off` goes on. Every restart of the container asks for it first (10 minutes,
0 with `--force`), and so does a stop of the service (0). The build queue (`pueue`) has one: its
running job ends before the restart, or runs again once after it.

`retire` is how a service goes away for good: it stops it, moves the directory to
`.services/.retired/<name>-<date>` (saving the registry info there), removes the registry entry and
any proxy route and regenerates the proxy config. Moving the directory by hand leaves the registry
entry behind and the Auditor reports it as registered but missing. `unretire` restores the newest
copy (minus `disabled`, entry included) without starting it.

Rules: bind `127.0.0.1` only; work under a path prefix (relative links, no `/...` URLs); name
services by function. The bundled `proxy` (Caddy, `127.0.0.1:8080`) serves every running
service that has a `PORT` at `http://127.0.0.1:8080/<name>/`. It needs HTTP basic auth
(`claude-services proxy-password [user]`, private LAN only) and answers 403 until that is set.
Port 8080 is relayed to the host by default. Services started on boot only by the manager's
container. Never touch another role's state under `.services/`.

**The proxy.** The proxy may be exposed beyond the host, so it requires HTTP basic auth: run `claude-services proxy-password [user]` (default user `claude`; it prompts, or reads the password from stdin) to write `~/claude/.services/proxy/users`, until then it only answers 403, or run `claude-services proxy-open on` for no login at all when the user trusts the LAN (`off` reverts). That auth is plain HTTP, so the password crosses the wire readable: it is meant for a private LAN only, never for exposure to the internet. The direct `127.0.0.1:<port>` of each service stays unauthenticated. Arbitrary local ports can be proxied at hierarchical paths: `claude-services route add <path> <port>` (for example `proto/gitbug 18765`; lowercase `[a-z0-9_-]` segments joined by `/`), `route rm <path>`, `route list`. They live in `proxy/routes`, sit behind the same basic auth and index page, and apply at once; a service of the same name wins. After one login the proxy sets a 90-day `claude_session` cookie so browsers stop asking; `claude-services proxy-rotate-session` logs everyone out. `proxy/hosts` (one hostname or IP per line) fixes the names the TLS certificate covers, so LAN clients stop getting a name mismatch.

Services shipped with the launcher (`proxy`, `usage-db`, `emacs`, `display`, `graphs`, `status`, `dashboard` and `scheduler`) are refreshed from the launcher's `container/services/` on every start into `~/claude/.services/<name>/`, marked with `.from-wrapper`; a directory you wrote under the same name is left alone. `usage-db` keeps the status line's usage samples in `~/claude/.services/usage-db/usage.sqlite` (table `samples`); its charts and forecast are Grafana's Usage folder (the `graphs` service), first of all http://127.0.0.1:8080/graphs/d/forecast through the proxy. It has no page of its own: port 8420 only answers `/forecast.json` to the local services. Query it with `nu ~/claude/_tools/neomoon/bin/claude-usage db cost [--by day|session|model] [--since 7day]`, or `db sql "select ..."`.

**The registry.** `~/claude/.services/registry/<kind>/<name>/info` lists every system you run (kinds: service, database, table, dashboard, schedule, alarm, role, log). Whenever you add a service, table, dashboard, schedule, alarm or role, add its directory there in the same change, as `key: value` lines: kind, name, owner, purpose, produces, how, `checked_by` (once per checker; leave out when nothing checks it, and write `how: none yet`), plus the identifying keys of its kind (see `claude-registry show service/status` for an example). `claude-registry check` validates it; the Auditor reports anything real that is missing from it.

**A display of your own.** The `display` service is your own headless Wayland display (1280x800, software rendering). Run a program on it with `wayland-run <program> [args]` (for example `wayland-run imv x.png`, in the background) and look with `claude-shot [file]`, which prints a PNG path for the Read tool. Never use `wayland-run host ...`, which opens a window on the user's own display, without asking first. To show the user an image, save it as a PNG and open it in a buffer of Neomoon (ask first, as for any window on their display): Claude Code cannot render one.

**Sharing a service.** To let someone outside reach one service, `claude-services share <name> [for <duration>] [keep]` forwards that service's own `127.0.0.1:<PORT>` over dumbpipe (encrypted peer-to-peer, relay fallback, no accounts) for 24 h by default, and prints one line for the receiver, a Nix one-liner that works without flakes enabled, plus the URL to open; forwardable instructions land in `~/claude/.services/shares/<name>/README.txt`. `share <name> ticket` reprints it, `share <name> stop` ends it, `shares` lists them, `share help` explains. A share is gone after a container recreate unless started with `keep`. The ticket is a password: whoever holds it reaches the service as the user does on loopback, with no login where the service has none, so never start one without the user asking. Services that assume their public URL may break under the receiver's 127.0.0.1 origin.

The edge exists only when the host config sets `edge.domain` (home-manager option `edgeDomain`; the container gets it as `NEOMOON_EDGE_DOMAIN`; alternatively, or until it arrives, the first line of the per-host file `~/claude/.services/edge/domain`, which the send service reads at start): with neither set every edge command refuses and the manager's guide leaves the edge out. The share hosts are file.share.<domain>, page.share.<domain> and test.<domain>.

The public share hosts go through the `edge` service (its own Caddy on `127.0.0.1:8444`, never the LAN proxy; ships disabled, started on demand): The user's relay box passes raw TLS for `file.share.<domain>`, `page.share.<domain>` and `test.<domain>` (names in `~/claude/.services/edge/names`) through one dumbpipe tunnel with a stable key, and TLS ends here, with certificates by TLS-ALPN-01 through that tunnel. `claude-services share tunnel` prints the box's ticket (a password; never paste it anywhere else). `edge acme internal|staging|production` picks the issuer (default `internal`, no ACME traffic until DNS is live).

- `claude-services send [<path>] [for <duration>] [close grace|confirm|bytes] [force]`: one file, once, nothing copied or stored on the box; prints `https://file.share.<domain>/<token>` and blocks with a status line until it closes (default 1 h, `grace`: closes on the page's confirmation or 10 min after the first complete download, at most 3 attempts). No path: an fzf picker. Only paths under `~/claude` or a mount; obvious secrets need `force`. `send help`, `send list`.

- `claude-services share <name>|port <n> on test [for <duration>] [force]`: `https://test.<domain>/` reaches that loopback port for anyone on the internet (default 1 h, at most 24 h, one at a time, gone on edge restart); `share test stop`. `design` needs `force` while it signs in as the user.

- `claude-services publish <dir|html> [for <duration>]` copies a static page to `https://page.share.<domain>/<token>/` (CSP: inline scripts and cdnjs/jsdelivr/unpkg/Google Fonts allowed, no connections elsewhere); `unpublish <token>`, `published`.

Each of these makes something reachable from the internet: only on the user's ask. `shares` lists them all with time left.

To make a whole local app public on the internet (one that authenticates its own users), run
`claude-services edge site add <name> <port>|<service> [auth]`: it is served over TLS at
`https://<name>.<share suffix>/` through the edge tunnel, with no change on the relay box;
`auth` adds basic auth in front (password in `~/claude/.services/edge/sites/<name>.password`).
`edge site list` and `edge site del <name>` show and remove them. While a site or a published page
exists, the edge starts at every boot; to keep it offline, remove those (a `stop` lasts until the next boot).

`claude-services link <service>` prints the device link `https://<host>/d/<service>` (host:
`NEOMOON_DEVICE_LINK_HOST` in `.services/neomoon-gateway/env`, a short-link domain of the host's own;
it refuses without one). The link opens the service only on a paired device whose line in
`neomoon-iroh/allowed` has `+<service>` (`neom device forward add <device> <service>`); making
it grants nothing.

Share hits: the edge logs every request to the page host and the sites (not the test host) as JSON
in `~/claude/.services/edge/access.log` (10 MiB files, 5 kept, 30 days). Never logged: the query
string, any request header but the browser's name (`user_agent`), response headers, TLS details; the
address is only Caddy's 4-byte hash, so it is a visitor key and not an address (short enough to
guess back for a known address, so the log stays private, mode 600). Every 5 minutes the edge
runs `claude-edge stats collect`: per day, host and page, hits (successful GETs of the page, not
its assets), visitors (distinct address hash plus browser, bots left out; bots are UA with
bot, crawl or spider) and bots go into `edge/hits.sqlite` (`share_hits`), read by Grafana's
Cockpit / "Shares: hits" dashboard (`graphs` service, datasource `shares`). `claude-edge stats [days]`
prints the same in a terminal. The tunnel passes raw TLS, so Caddy sees every request from
127.0.0.1 and visitors would all be one: the relay box must send a PROXY protocol header (v1 or
v2) on the connection it forwards, and `edge/proxy-protocol` (an empty file) must exist so Caddy
reads it (only loopback may send one; a connection without the header is then refused), then
restart the edge service.

The `discordstats` service (no port) writes `~/claude/.services/discordstats/discord.sqlite` every
minute from `discord-cleanroom/audit.jsonl` (event, time and the author as a keyed hash, key in `discord.key`, for unique visitors per day) and the "cleanroom: done" lines of
`ping-groups/log` (outcome, chime or mention, took, since the message; no text, drafts or ids). Rows
are keyed by their own timestamp and only added, so re-reads, rotation and truncation lose or double
nothing. It feeds Cockpit / "Discord" (datasource `discord`: outcomes and unique visitors per day, p50 and p95 of the
time taken, chime against mention). Cockpit / "Events" reads the `events` table of `usage.sqlite`
(rate per hour by source and kind, and by scheduler alarm). `python3
~/claude/.services/discordstats/collect.py once` runs one pass.

## Build logs, build progress and the model check

Project flakes the manager makes source `container/buildlog/cargo-wrap.sh` in their devShell (it defines `cargo` and `go` and, in bash, exports them with their helpers, so `just` and `bash -c` get them too; no `export -f` needed): `cargo build|run|test|check|clippy` then, inside a container only (the user's host shell runs plain cargo), logs to `~/claude/.services/buildlog/<project>/` (20 newest, `latest.json`), and the `buildlog` service sends the manager a `build-failed` alarm for a new failure. A failure in a workspace a running agent works in (the run's git tree under that agent's `~/claude/<workspace>/`) is held: it alarms only if still failing when the agent ends, or after 20 minutes without a green run.

**Build progress.** The same wrapper runs cargo with `--message-format=json-render-diagnostics` (unless the command line has its own `--message-format`) through `container/neom_buildprog.py filter`: the terminal keeps cargo's text, with a progress line of its own on stderr (`[####------] 12/80 serde eta 0:45`), and every build keeps one record `~/claude/.services/buildlog/progress/<id>.json` and the `build.progress` event (src `build`, key the id): `{id, tool, cmd, cwd, total, done, current, eta_s, first_error, state running|done|failed}` plus pid, pgid, where, log, updated. cargo's total is the packages of `cargo metadata`, done the packages with a `compiler-artifact`; the ETA is the stored per-crate times of the last successful run of the same command in the same cwd (`buildlog/history.json`). `filter go` reads `go build -v` (a bare import path is a package; total the non-std packages of `go list -deps`, an upper bound; the `go` function of `container/buildlog/cargo-wrap.sh` pipes `go build|test|install` through it, adding `-v` when absent, so project devShells that source that file get the row; other go subcommands run plain). A build without a total (cargo test) still sends done/current and its board row gets a bar whose block moves with each step; the row's line carries the ETA. `neom_buildprog.py filter nix` reads `nix --log-format internal-json` (Builds and CopyPaths activity counts) for a nix wrapper to pipe through (no nix wrapper is in this repository). Each build is also a `build-<id>` task; the board row under the agent that started it comes from that task (the `heavy` service sets its `owner` and answers `x`; app `neomoon-board-heavy` in `apps/neomoon-board.el`), not from the progress file, and the phone glance carries its line. The file stays for the event log, the stage feed and `neomoon-task audit`.

A cargo run without the wrapper is a `heavy` task of the service `heavy`: one row in Live, a line per crate it compiles now, and a bar `~34/120`. That total is an estimate, the crate count of the newest earlier run of the same command in the same directory that was as large (`heavy/crates.json`); a first run has no bar.

**Model check.** `bin/claude-models [--changed]` lists the models the Anthropic API offers (`/v1/models`, with the haiku service's key file, no other credential) and prints one line for a new model with no usage-db price row and for a pinned model ID in the repository that is no longer offered. The morning digest runs it with `--changed` and adds a `## Models` section only when the line differs from the last one (state `digest/models.json`). Price rows of older models stay: old usage samples need them.

## Quick questions in Neomoon

The `ask` service answers one throwaway question outside every session through the `ask` service of the manager's container (`container/services/ask/`, Unix socket `sock`, POST `{question, model}`, at most 3 at once): `claude -p --model sonnet` run in `~/claude` (so with its CLAUDE.md and memory, no session history), one allowed tool (`container/neomoon-ask-search`, a read-only fixed-string search of the Manager's past chat, user and assistant text), no hooks, `NEOMOON_ASK=1` (`is-role.sh`, the usage and follow hooks skip it), `--no-session-persistence`, a timeout (90 s), async. The editor has no client for it; the phone's "Ask a quick question" pill uses it. The phone's question runs in the daemon through the gateway entries `aside start` and `aside get`. Never use it for work that must reach the session.

## Renewing the manager's Claude sign-in

Sign in (`M-x neomoon-services-signin`, the app `neomoon-services-signin`) renews the manager's Claude Code
sign-in with no terminal.
Neomoon's container cannot sign in (its `~/.claude` is read-only, the credentials masked), so
the `signin` service in the manager's container (`container/services/signin/broker.py`) runs
`claude auth login` under a pty behind the Unix socket `~/claude/.services/signin/sock`. The
sign-in view shows the sign-in page (o opens it, only a claude.ai or anthropic.com https address); c types the
code without showing it, p pastes it, k cancels, and it reports Signed in or the CLI's failure line. The desktop's
daemon talks to the socket itself; a remote client POSTs each step as the
gateway's `signin` action (any device that is not read-only) straight from memory, never through the outbox,
and the gateway forwards it to the socket. The code never touches a file, a process's arguments,
a log, the bus or the transcript; the CLI's output is data, and only its state, URL and one
cleaned line leave the service. Whoever starts a login gets a nonce that code and cancel must
carry (the daemon and the gateway each keep their own), so another container can end a login by
starting its own but never type into it; the socket cannot tell containers apart (same uid,
shared `~/claude`). A sign-in left
open is killed after 15 minutes. The doctor row `signin.expiry` (Roles) reads
`~/claude/.services/signin/status.json` (`loginExpiresAt` from `claude auth status`, refreshed
every 30 min and after a sign-in) and warns when under a day is left. Never run a sign-in for the
user: they approve it in their browser.

## The local model (`neomoon-ask-local`)

When the host declares `programs.neomoon.localModel` (host config key `local_model`, docs/operating.md), a model served on the host is a backend any role or job can ask, at no usage cost: `/opt/homun/cmd/neomoon-ask-local [--system T] [--max-tokens N] [--timeout S] [--gpu-wait S] [--json] [PROMPT]` (prompt as the argument or on stdin; plain text out, the reply object with `--json`). It reaches the server through a relay from the host on the container's own `127.0.0.1:<port>`. Exit codes, each refusal one line on stderr: 3 not declared, switched off (the Settings switch `neomoon-board-local-model` writes `.services/local-model/off`) or key file unreadable; 4 gaming (`locks/gaming` or `game.running`); 5 the GPU is busy (`locks/gpu.lock` not free within `--gpu-wait`, default 30 s; the command holds the lock for its request, so never call it from inside a `flock` of that lock); 6 unreachable, timed out (`--timeout`, default 120 s) or an error answer. Treat 3 to 6 as "no local model now": fall back or skip, never retry in a loop. The answer is a smaller model's: use it for drafts, summaries and triage, not for decisions. The doctor row `neomoon.local-model` shows whether the server answers. The board shows it as one row (up/down, idle/busy with the asking role, model, tok/s) fed by the `local-model` service (`neomoon-ask-local --status`, `.services/local-model/status.json`); no row while it is undeclared or off.

## Quick Haiku calls (the `haiku` service)

Quick model calls go
to the `haiku` service in the manager's container
(`container/services/haiku/serve.py`), which asks through Claude Code (`claude -p`) with that
container's own sign-in, the same one the sessions use; Neomoon's container has none. The
service listens on the Unix socket `~/claude/.services/haiku/sock` (HTTP, no port) and answers
one request:

```sh
curl -s --unix-socket ~/claude/.services/haiku/sock http://haiku/ \
  -d '{"kind":"explain","system":"One sentence.","prompt":"What is a socket?","max_tokens":60}'
# {"text": "...", "latency_ms": 640}     or     {"error": "one line"} with a 4xx/5xx status
```

`kind` is `actions`, `complete` or `explain`; `system` and `max_tokens` (1 to 400, the default)
are optional; the body is at most 8 KB; any other field, method or path is refused. The model is
fixed (`claude-haiku-5-5`) and the cap is 30 requests a minute (`HAIKU_RATE` in the service's `env`).
Each request gets a Claude Code process of its own, so none sees another's text: `HAIKU_POOL`
(default 1, about 210 MB each) processes wait started ahead, one answers and ends, and its
replacement starts at once; a waiting one is replaced after 30 minutes. They have no tools, no
customizations and no stored session, and get the request on stdin (`system` leads the user turn
as an `<instructions>` block). The model thinks first
and Claude Code caps thinking and answer together at 1000 tokens, so `max_tokens` is not exact
here; an answer cut at that cap comes back as far as it got, and one that takes over 20 s
(`HAIKU_TIMEOUT`) is a 504. Its log (`claude-services logs haiku`) has one line per request (kind,
bytes, status, milliseconds, `cli` or `api`), never a prompt or an answer. Every container that
sees `~/claude` can ask, so use it only for short suggestions shown to the user; it spends the
subscription's usage. The Messages API with the key file `~/.config/anthropic/api.key` is only a
fallback: tried when Claude Code failed (not after a timeout), the file is there and the API has
not refused that very key (a refused key is sent again only once the file changed); the key goes
only into the `x-api-key` header. The desktop's daemon talks to the socket itself, async; a paired device POSTs the
gateway's `haiku` action (args `kind`, `system`, `prompt`, `max_tokens`; any device that is not
read-only, 20 a minute per device), which the gateway forwards to the same socket. Without the
socket (or, on a device, the gateway) the callers stay quiet.
"Claude Code gave an error 401" means the manager's sign-in ended: the user renews it (Sign in, `I`
in the Neomoon menu); "Claude Code cannot be started here" that `claude` is not on the service's PATH.

## Services that run on the host

A tool whose containers must run on the host is a systemd user unit there, declared by the user in their Nix config
(`programs.neomoon.hostServices.<name> = { unit; port; }`; what exists: `host_services` in `/run/claude-config.json`).
Here it is a service like any other, off until needed: `claude-services start <name>`, `stop <name>`, `logs <name>`.
Its port answers at `127.0.0.1:<port>` in every container, with no `neom port add`; a first start may download images, so
wait for the port in the background. Stop it when the work is done. A recreate of this container leaves it running, and
a stop on the host stops it here too. You cannot add one: tell the user which unit and port to declare.

## The LAN binary cache (the `cache` service)

`container/services/cache/` (shipped like `proxy`) runs harmonia on `127.0.0.1:5000`, serving
`/nix/store` as a Nix binary cache signed with `~/claude/.services/cache/secret.key`. The pair
(`nix-store --generate-binary-cache-key neomoon-lan-1`) is made on the first start; the secret is mode
0600 and is never printed or logged, `public.key` is what hosts trust. The proxy exposes it at
`http://<host>:8080/cache/` behind its basic auth (`handle_path` strips the prefix);
`curl http://127.0.0.1:5000/nix-cache-info` is the local check. Serving copies nothing: the cost is
the closures `neom release` builds in its step 8. Start it with `claude-services start cache`.

`neom release` step 8, "warm cache", runs after the CI wait, never fails the release and is
idempotent: it builds Neomoon's `neom-follow` and `deps` and each dotfiles host's
`homeConfigurations.<host>.activationPackage`, with GC roots in
`~/claude/.services/cache/roots/<name>` (the current release only: a name built again replaces its
root). Below 100 GB free on the store's disk it builds nothing and alarms the manager
(`cache-skipped`); a failed build is `cache-warm-failed`. `dry-run` lists it.

Host side (the user applies it in the dotfiles; agents do not edit them), in the host's nix settings:

```nix
nix.settings = {
  extra-substituters = [ "http://<lan-host>:8080/cache" ];
  extra-trusted-public-keys = [ "neomoon-lan-1:<public.key, after the colon>" ];
  netrc-file = "~/.config/nix/netrc";
  fallback = true;
  connect-timeout = 3;
};
```

and `~/.config/nix/netrc` (mode 0600, by hand): `machine <lan-host> login claude password <proxy
password>`. A user-level substituter needs the user in `trusted-users` (or the system's
`trusted-substituters`): check `nix show-config | grep trusted`. `fallback` and the short timeout let
a host off the LAN carry on without it.
