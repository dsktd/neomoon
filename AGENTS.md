# AGENTS.md

For any coding agent (Claude Code, Codex or another tool) that has to set Neomoon up on a host or
operate it. This file is the index: what Neomoon is and
where each topic is documented. The topic docs were checked against `run.nu`, `lib/`, `bin/` and
`container/`; when a doc and the code disagree, the code is right and the doc needs a fix.

Two other documents carry what the topic docs leave out:

- [`container/channels/neomoon/skills/neomoon/SKILL.md`](container/channels/neomoon/skills/neomoon/SKILL.md):
  how the environment _inside_ a Neomoon container works (its directories, mounts, ports, services). Every session gets it as the `neomoon` skill. It is an index:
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
`neom session attach` is the terminal way in, and `neom` (a Nushell script, `run.nu`) is the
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
| The Lean models (`spec/`)                                                                                | [`docs/spec.md`](docs/spec.md)                       |
| Development reference: architecture, every command                                                       | [`docs/development.md`](docs/development.md)         |

## Rules

The working rules are one file, [`container/playbook.md`](container/playbook.md): every role's start puts it in the
session's prompt and the plugin's agent types read it. An agent outside Neomoon's containers reads it before it
changes anything here. A role's own duties are in `container/<role>/CLAUDE.md`. A rule is written once, in the
file it belongs to; the others point to it.

## Changing this repository

- User-facing changes (commands, keywords, roles, config keys, mounts, services, the update
  flow) update the skill in the same batch, and the topic doc above that covers the change. Do not bump
  the version in `container/channels/neomoon/.claude-plugin/plugin.json` on the branch: `neom-land`
  bumps it once per landing, so sessions reinstall the skill.
- Every command is a `def "main <object> <verb>"` in `run.nu` with real parameters and flags (no `...rest` words) and a doc comment: `--help` is generated from them.
