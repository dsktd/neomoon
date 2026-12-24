# Code editing in the editor (`apps/neomoon-edit.el`)

Neomoon's editor can edit code with the ergonomics of a Doom Emacs. It is off by default. `C-c n E`
(the command `neomoon-edit-toggle`) turns it on and off in the running editor and keeps the choice for
the next start; so do the setting `neomoon-edit` on the settings page and
`neom-emacs settings set var neomoon-edit value t`. A package that is missing or does not load is named in one
warning; its part stays off and everything else goes on.

What it adds holds in two places only: the minibuffer, and _code buffers_, which visit a file of one of
`neomoon-edit-modes` (programming and configuration modes, YAML, TOML, JSON, Markdown). Neomoon's own views
visit no file, so the transcript, the compose box and the board have the same keys and the same completion with it
on and off.

## Finding and completing

| Key | What it does |
| --- | --- |
| `SPC .`, `SPC f f` | find a file |
| `SPC SPC` | find a file of the project (a view with an action of its own keeps that) |
| `SPC ,`, `SPC b b`, `C-x b` | switch buffer; recent files are in the list too |
| `SPC /`, `SPC s p`, `SPC s r` | search the text of the project (ripgrep), with a preview |
| `SPC s s` | lines of this buffer; `i` its definitions, `o` its outline, `m` its marks |
| `SPC s d`, `SPC s *` | search under this directory; the symbol at point |
| `SPC p` | another project |
| `SPC '` | the last minibuffer again |
| `C-j`, `C-k`, `RET` | in the minibuffer: next, previous, take. Words match in any order |
| `C-.` | actions on the thing at point, or on the candidate (embark) |
| type, `C-SPC` | in a code buffer: completion opens after two letters, or when asked |
| `C-j`, `C-k`, `TAB`, `RET` | in the completion popup: next, previous, next, take |

A list of plain choices, such as a question's options, keeps its order, and `RET` with nothing typed or chosen
answers nothing.

## Files that agents edit too

- A file that changed on disk since it was read is never saved over without a question.
- A buffer without edits follows its file at once, by file watches.
- A code buffer puts nothing beside its file: no lock file, no backup. Its auto-save file is in the slot's
  `emacs/neomoon-auto-save/`; `M-x recover-this-file` takes it back.
- File-local variables are taken when Emacs knows them as safe and dropped when not, without a question.
