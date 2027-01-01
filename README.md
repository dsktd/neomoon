# Neomoon

Long-lived Claude Code sessions in rootless Podman containers, with an Emacs front end.

A session has a role; the manager is the one that is always on. Its front end is Neomoon, the
Elisp tree in `container/emacs-next/` that runs in an Emacs daemon (GNU Emacs, or Neomacs, the default; a host opts out with `neomoon.neomacs = false`) in its own container:
transcripts, a compose buffer, a board of the running agents and tasks, questions and permission
prompts, on the desktop and on a paired phone. The containers see `~/claude` and nothing else of the
host unless the user mounts it.

Needs Linux, a normal user, rootless Podman and Nix with flakes. Then:

```nu
nix run github:dsktd/neomoon -- talk
```

That builds the image, starts the containers with one primary agent and attaches this terminal to
it. `nix run github:dsktd/neomoon -- emacs` opens Neomoon (a Wayland compositor is needed for the
frame; the phone needs none).

## The phone

On the desktop run `M-x neomoon-devices-pair`: it shows a one-time code and a QR code. One scan
downloads the Neomoon APK with the pairing link stamped into it; install it, and at its first start
the app pairs itself. Device keys by hand: `neom device add <name>`.

## The command

`neom` is the launcher, a Nushell script (`run.nu`): `neom <object> <verb> [<operand>] [--flag]`.
`neom --help` lists every command, `neom <object> --help` the verbs of an object and
`neom <command> --help` its parameters. With no words it says what runs, in which version,
and what is wrong.

| Words                                         | What                                                                               |
| --------------------------------------------- | ---------------------------------------------------------------------------------- |
| `neom doctor [--all] [--json]`                | the health of every container, service and component                               |
| `neom emacs [stable\|dev] [<file> [<line>]]`  | a frame of the editor                                                              |
| `neom talk [<name>] [--shell]`                | follow an agent and write to it, or a shell in its container                       |
| `neom restart\|start\|stop <name>`            | an agent, service, editor slot or `phone`; `neom restart` alone: all that is older |
| `neom undo <name>`                            | back to the version before (`stable`: the code before its last load)               |
| `neom log <name>`                             | its log                                                                            |
| `neom role show\|mode\|enable\|disable`       | the roles and how their session runs                                               |
| `neom editor use [stable\|dev\|gnu]`          | which daemon is active (slots and their roles are declared in Nix)                 |
| `neom host show\|sync\|pin\|systemd`          | the host service that follows the pin and keeps the containers up                  |
| `neom mount`, `neom port`                     | host paths and ports into the manager's container (1.0)                            |
| `neom device add\|del\|show`                  | the keys of paired devices                                                         |
| `<command> \| neom in [<note>] [--to <role>]` | a command's output, however large, to a role as a file                             |
| `neom cmd`, `neom sign`, `neom release`       | host scripts, the permission popup, the maintainer's publish                       |

Setup, operation and troubleshooting: [`AGENTS.md`](AGENTS.md), the index of the docs under `docs/`.
