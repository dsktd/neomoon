# AGENTS.md

For any coding agent (Claude Code, Codex or another tool) that has to set Neomoon up on a host or
operate it. This file is the index: what Neomoon is and
where each topic is documented. The topic docs were checked against `run.nu`, `lib/`, `bin/` and
`container/`; when a doc and the code disagree, the code is right and the doc needs a fix.

Two other documents carry what the topic docs leave out:

- [`container/channels/neomoon/skills/neomoon/SKILL.md`](container/channels/neomoon/skills/neomoon/SKILL.md):
  how the environment of a session works (its sandbox or container, directories, paths, services). Every session gets it as the `neomoon` skill. It is an index:
  the reference for each topic is in the `reference/` directory beside it. Read it before acting
  in a container; it is not repeated here.
- [`docs/development.md`](docs/development.md): the development reference of this repository (architecture, every
  command in detail).

## What Neomoon is

Neomoon runs long-lived Claude Code sessions in rootless Podman containers and puts them in front
of the user. A session has a _role_; the `manager` role is the one that is always on, in the
container `claude-manager`. Its primary interface is an Emacs daemon (GNU Emacs, or Neomacs by default, GNU Emacs with `neomoon.neomacs` false) in its
own container, `claude-emacs`: transcripts, a compose buffer, a board of running agents and tasks,
questions and permission prompts, on the desktop and, through the gateway, on a paired phone.
`neom talk` is the terminal way in, and `neom` (a Nushell script, `run.nu`) is the
launcher. The containers see `~/claude` and nothing else of the host unless the user mounts it.
The full description: [`docs/neomoon.md`](docs/neomoon.md).

## Where to read what

| Topic                                                                                                    | Doc                                                  |
| -------------------------------------------------------------------------------------------------------- | ---------------------------------------------------- |
| Neomoon and its Emacs UI: board, phone, pairing, wisps, review inbox, `neom` itself                      | [`docs/neomoon.md`](docs/neomoon.md)                 |
| Rules for every Emacs view                                                                               | [`docs/emacs-ui.md`](docs/emacs-ui.md)               |
| Host prerequisites, install, first start                                                                 | [`docs/setup.md`](docs/setup.md)                     |
| Operating: commands, doctor, roles, session mode, configuration, renderers, mounts, ports, `neom-report` | [`docs/operating.md`](docs/operating.md)             |
| Custom (host-local) roles                                                                                | [`docs/custom-roles.md`](docs/custom-roles.md)       |
| Host terminal (`neomoon-term`)                                                                           | [`docs/host-term.md`](docs/host-term.md)             |
| Host signer (`neom sign`), the threat model of an allow                                                  | [`docs/ask-sign.md`](docs/ask-sign.md)               |
| Between hosts: reading commands (`on`), notes to another host's roles, who is there (`neom-msg who`)     | [`docs/remote-run.md`](docs/remote-run.md)           |
| The launcher's commits between the user's hosts                                                          | [`docs/host-commits.md`](docs/host-commits.md)       |
| Nix packages between the user's hosts                                                                    | [`docs/host-packages.md`](docs/host-packages.md)     |
| What iroh offers between hosts and devices, and which part to use                                        | [`docs/iroh-toolbox.md`](docs/iroh-toolbox.md)       |
| Session shim (`shim.sock`), the relay to devices                                                         | [`docs/session-shim.md`](docs/session-shim.md)       |
| The editor tree (`container/emacs-next/`)                                                                | [`docs/emacs-next.md`](docs/emacs-next.md)           |
| Code editing in the editor (`neomoon-edit`)                                                              | [`docs/editing.md`](docs/editing.md)                 |
| Updates, release, auto-follow, rolls, the host service                                                   | [`docs/updates.md`](docs/updates.md)                 |
| Upgrade steps for a host's configuration                                                                 | [`docs/upgrading.md`](docs/upgrading.md)             |
| The Emacs eval log, where state lives, budget governor                                                   | [`docs/state.md`](docs/state.md)                     |
| Troubleshooting                                                                                          | [`docs/troubleshooting.md`](docs/troubleshooting.md) |
| The Lean models (`dev/spec/`)                                                                            | [`docs/spec.md`](docs/spec.md)                       |
| Development reference: architecture, every command                                                       | [`docs/development.md`](docs/development.md)         |

## Rules

What holds for any project is in [`container/playbook.md`](container/playbook.md): every role's start puts it in the
session's prompt and the plugin's agent types read it. An agent outside Neomoon reads it before it changes anything
here. What holds for this repository is below, and the operator's prompt has it too. A role's own duties are in
`container/<role>/CLAUDE.md`. A rule is written once, in the file it belongs to; the others point to it.

## Changing this repository

What it is for:

- Neomoon is an application, and its users do not develop it: a default holds what each of them needs. What only a
  developer or one host needs (rules for our forks and checkouts) goes into that host's dotfiles.
- Since 2.0 work began (2026-12-28) 1.0 takes bug fixes only. When the user asks for something new, say so in one
  sentence and offer to put it on 2.0 in the tracker; build it in 1.0 only when they then say so.
- Before you design, decide or change any feature (Elisp, UI, wisps, board, services the editor uses), read
  `container/emacs-next/MISSION.md` and judge the choice against its principles. A brief, plan or design names the
  principles it serves; a choice that breaks one says so and why.
- A design that moves data between hosts, devices or roles names the iroh protocol it uses, or why none
  (`docs/iroh-toolbox.md`).
- A setting is declared in the Nix configuration, not made by a script or a manual step.
- Text in the UI is as short as a reply: labels and status lines without extra detail.
- An animation shows a change on the screen, where it happens; nothing moves for something the user cannot see.
- User-facing changes (commands, keywords, roles, config keys, mounts, services, the update
  flow) update the skill in the same batch, and the topic doc above that covers the change.
- Every command is a `def "main <object> <verb>"` in `run.nu` with real parameters and flags (no `...rest` words) and a doc comment: `--help` is generated from them.

Landing:

- Branch from local `main`; never a commit to `main` by hand. Landing and live reload need no one's word.
- Land only with `bin/neom-land <branch> <worktree> wait 1800 as <role>`: the merge queue takes the lease,
  rebases, runs the gate, bumps the plugin version (never on the branch) and merges. On `conflict`, `gate-failed` or
  `failed` fix it in the worktree and run it again.
- To edit the checkout itself, take the lease first (`bin/neom-lease take <role> "<scope>"`, then `release`);
  while another role holds it, wait. Never write or delete the lease file by hand.
- Say a change is live only when the running containers have it (`rev` in `~/claude/.services/update/images.json`). A
  restart of a container is rare: only for host code, the image and compiled programs, collected into one.

Checks:

- `bin/neom-gate fast` and the test file of what you changed; the full suite is `nu tests/run.nu`.
- What needs a host is tested in a test machine built from Nix (`docs/development.md`, "Batches"): Neomoon works without
  anyone's dotfiles. Host changes are collected into one `just home`.
- Focused ERT: `dev/neom-ert tests/el-next/<name>-test.el [...]` (optional `SEL='"regexp"'`). It builds
  the suite's Emacs and packages from `tests/el/emacs.nix`, uses a temp HOME and the right
  load-path; do not hand-roll `nix shell nixpkgs#emacs-nox`.
- Neomacs is not built on a laptop without the user's word.

The editor (`container/emacs-next/`; `dev/neomoon-next-check` holds its rules and the gate runs it):

- Live Emacs code reaches an editor (the slot named DEV) only through the daemon (`live reload`), never by loading
  single files, and you look that it is in. Talk to Emacs through Neomoon's emacs MCP tools, never raw `emacsclient`;
  develop in the development slot and never restart the one in use.
- No bare timers: every deferred or idle job goes through `neomoon-defer` or `neomoon-idle` of
  neomoon-core; the check refuses `run-with-timer` and its kin anywhere else.
- One file reader: views read the replica (core's sources), never files with their own
  `insert-file-contents` or file timers.
- One file writer: whole files are written with `neomoon-file-write` (atomic, with modes), never with
  `write-region` or `with-temp-file` outside core.
- A new view is a `neomoon-defview` (`:reads`, `:nodes`, `:draw`, `:keys`), drawn by
  `neomoon-view-render`, not a hand-written redraw.
