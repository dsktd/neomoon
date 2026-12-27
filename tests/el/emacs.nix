# The Emacs of the ERT suite (tests/el/run.sh) and of the gate's Elisp checks (bin/neom-gate):
# the cockpit's plain Emacs (pgtk, for SVG) with the packages the phone's client set needs
# (clientDeps in container/neomoon-gateway/client.go) plus magit, evil (the evil state tests
# require it) and org-super-agenda (the Agenda page's grouping); no Doom.
(import (builtins.getFlake "nixpkgs") { }).emacs-pgtk.pkgs.withPackages (e: [
  e.consult
  e.markdown-mode
  e.timeout
  e.compat
  e.cond-let
  e.llama
  e.magit
  e.magit-section
  e.evil
  e.org-super-agenda
  # code editing (apps/neomoon-edit.el), as in container/emacs/flake.nix
  e.vertico
  e.orderless
  e.marginalia
  e.embark
  e.embark-consult
  e.corfu
  e.cape
  e.diff-hl
  e.magit
  e.nix-ts-mode
  # the parses that colour a command (apps/neomoon-command.el)
  e.nushell-ts-mode
  (e.treesit-grammars.with-grammars (g: [
    g.tree-sitter-bash
    g.tree-sitter-nu
  ]))
])
