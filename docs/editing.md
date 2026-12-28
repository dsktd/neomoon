# Code editing in the editor (`apps/neomoon-edit.el`)

Neomoon's editor can edit code with the ergonomics of a Doom Emacs. It is on by default: open a file. `C-c n E`
(the command `neomoon-edit-toggle`) turns it on and off in the running editor and keeps the choice for
the next start; so do the setting `neomoon-edit` on the settings page and
`neomoond rpc call settings set var neomoon-edit value t`. A package that is missing or does not load is named in one
warning; its part stays off and everything else goes on.

What it adds holds in two places only: the minibuffer, and _code buffers_, which visit a file of one of
`neomoon-edit-modes` (programming and configuration modes, YAML, TOML, JSON, Markdown). Neomoon's own views
visit no file, so the transcript, the compose box and the board have the same keys and the same completion with it
on and off.

## Finding and completing

| Key                         | What it does                                                              |
| --------------------------- | ------------------------------------------------------------------------- |
| `SPC .`, `SPC f f`          | find a file                                                               |
| `SPC SPC`                   | find a file of the project (a view with an action of its own keeps that)  |
| `SPC ,`, `SPC b b`, `C-x b` | switch buffer; recent files are in the list too                           |
| `SPC /`, `SPC s p`          | search the text of the project (ripgrep), with a preview                  |
| `SPC s r`, `SPC s R`        | lines of this transcript, of all tabs; turns older than 20: load them     |
| `SPC s s`                   | lines of this buffer; `i` its definitions, `o` its outline, `m` its marks |
| `SPC s d`, `SPC s *`        | search under this directory; the symbol at point                          |
| `SPC p`                     | another project                                                           |
| `SPC '`                     | the last minibuffer again                                                 |
| `C-j`, `C-k`, `RET`         | in the minibuffer: next, previous, take. Words match in any order         |
| `C-.`                       | actions on the thing at point, or on the candidate (embark)               |
| type, `C-SPC`               | in a code buffer: completion opens after two letters, or when asked       |
| `C-j`, `C-k`, `TAB`, `RET`  | in the completion popup: next, previous, next, take                       |

A list of plain choices, such as a question's options, keeps its order, and `RET` with nothing typed or chosen
answers nothing.

## Code

Rust, Go, Nix, Python and shell files have a language server (eglot). The first file opened in
a project has a line at its top with a **Start** button (`SPC c l` does the same, after a question): it trusts the project,
since a language server may run its build scripts and its dev shell is loaded. **Not now** puts the line away until the
next start. The answer is kept (`neomoon-edit-trusted`, a list of directories in the slot's `ui/trust.eld`; what is below one is trusted
too), and from then on the server starts with the first file.

| Key                      | What it does                                                                    |
| ------------------------ | ------------------------------------------------------------------------------- |
| `gd`, `gD`               | definition; references. Without a server both search the project for the symbol |
| `gI`, `gy`               | implementation; type                                                            |
| `K`                      | documentation of the thing at point                                             |
| `C-o`                    | back from a jump                                                                |
| `]e`, `[e`, `C-j`, `C-k` | next and previous error                                                         |
| `SPC c a`, `r`, `f`      | code action, rename, format                                                     |
| `SPC c x`, `X`           | errors of the file, of the project                                              |
| `SPC c j`, `h`           | a symbol of the project by name; inlay hints while the key is held              |
| `SPC c l`, `q`           | start the language server, stop it                                              |
| `SPC c e`                | show this project's `.envrc`, ask, and let direnv run it                        |

**Where the server comes from.** A project's own environment is its `.envrc` (direnv), else the dev shell of its
`flake.nix`; it is read once per session, in the background, for at most ten minutes. The server is the first of
`neomoon-edit-servers` on that `PATH`, else the one of the flake `container/emacs` (its outputs `server-rust`, `server-go`,
`server-nix`, `server-python`, `server-shell`), fetched at the first use of the language and kept in
`~/claude/.services/editor/servers/`. An `.envrc` stays blocked until `SPC c e`; the editor's list of allowed ones is the slot's own.

**Nothing waits for a server.** It starts in the background with a limit of 60 seconds. A request made by hand
(`gd`, rename) gives up after 5 seconds, and `C-g` ends it before; a server that does not answer never holds a typed
character, a save or the closing of a buffer. A server that stops reading its pipe is ended when a message to
it has not been written for 2 seconds, with a warning; `SPC c l` starts it again.

## Markdown

A Markdown file in `markdown-mode` is shown with its markup hidden, its headings scaled and its fenced code
coloured by the block's language. The text stays editable and viewing changes nothing in the file.

## Git

magit, on the keys of Doom. It takes no lock of the index for a look, so it does not get in the way of an
agent's git in the same worktree.

| Key            | What it does                                         |
| -------------- | ---------------------------------------------------- |
| `SPC g g`, `G` | status of the repository, of the one here            |
| `SPC g /`, `.` | magit's menu (diff, log, ...); the menu of this file |
| `SPC g c c`    | commit                                               |
| `SPC g b`, `B` | switch branch; who wrote each line                   |
| `SPC g L`      | log of this file                                     |
| `SPC g S`, `U` | stage, unstage this file                             |
| `SPC g F`      | fetch                                                |

In a magit buffer `j` and `k` move, `TAB` folds, `s` stages, `u` unstages, `c c` commits (`C-c C-c` finishes
the message, `C-c C-k` gives up), `q` closes. After a commit the windows are as before it, with the status.

In a transcript, the **Magit** button of a commit card opens that commit or range in magit. The one under an
opened Edit or Write diff opens what changed in that file since the last commit, or, when nothing did, the last
commit that changed it. With code editing off (`C-c n E`) a press says so. Code calls
`(neomoon-edit-show-changes REPOSITORY &optional REV FILE)`.

## Change marks

A code buffer of a repository marks beside the text what differs from the index (diff-hl): read at
opening, at a save and when the file changed on disk, never while you type.

| Key                 | What it does                          |
| ------------------- | ------------------------------------- |
| `]d`, `[d`          | next and previous change              |
| `SPC g ]`, `[`      | the same, from the menu               |
| `SPC g p`, `s`, `r` | show, stage, undo the change at point |

## Format on save

When you save your edits, the language server of a trusted project formats the file, with the project's
own formatter settings (rustfmt, gofmt, nixfmt, shfmt), and the result is saved. It is asked in the
background: the save does not wait, and nothing is written when you typed on meanwhile or the file
changed on disk. A server without formatting (basedpyright for Python) leaves the file as it is. The
setting `neomoon-edit-format-on-save` turns it off.

## Files that agents edit too

- A file that changed on disk since it was read is never saved over without a question.
- A buffer without edits follows its file at once, by file watches.
- A code buffer puts nothing beside its file: no lock file, no backup. Its auto-save file is in the slot's
  `emacs/neomoon-auto-save/`; `M-x recover-this-file` takes it back.
- Opening a file runs nothing of its repository: no language server, no dev shell and no direnv before the project
  is trusted.
- File-local variables are taken when Emacs knows them as safe and dropped when not, without a question.

## Git in a project you have not trusted

Agents write in these repositories, `.git/config` and hooks included, and git runs what they name, even to
look: a status runs the fsmonitor, the filters and hooks. While code editing is on, every git that Emacs
runs in a project that is not trusted (its own version control, the change marks, magit) has no hook
and no fsmonitor. Where the repository's own config names any other command (a filter, an external diff
or textconv, a merge driver, an editor or pager, a gpg or ssh program, a credential helper), git is off
there and a message names the keys. `SPC c T` (`M-x neomoon-edit-trust`) trusts the project, after a
question: then git does there what its config says, hooks on commit included.
