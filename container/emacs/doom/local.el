;;; local.el --- Neomoon over a Doom configuration: the Doom flavour's glue -*- lexical-binding: t -*-

;; The last file a Doom config.el loads ((load! "local" nil t), the machine-local slot),
;; laid over the host's Doom directory (host config key neomoon.config) by flake.nix.
;; Everything that is Doom's or the user's (look, evil, completion, magit) is theirs;
;; Neomoon itself is the tree container/emacs-next in the live checkout mount, started by
;; its init.el, so only a change to this file needs a new build.

(load (expand-file-name "../emacs-next/init" (or (getenv "CLAUDE_EMACS_CONF") "/opt/neomoon/emacs")) nil t)

(setq doom-font (font-spec :family "JetBrains Mono" :size 11.0))
;; A new frame is white until Doom applies the theme from
;; `server-after-make-frame-hook', which shows as a flash: start it on the
;; theme's own colours (modus-vivendi's black and white)
(push '(background-color . "#000000") default-frame-alist)
(push '(foreground-color . "#ffffff") default-frame-alist)

;; No current-line highlight anywhere: Doom's :ui hl-line module turns on
;; global-hl-line-mode from doom-first-buffer-hook, so drop that and force it off
(remove-hook 'doom-first-buffer-hook #'global-hl-line-mode)
(add-hook 'doom-first-buffer-hook (lambda () (global-hl-line-mode -1)) 90)
(global-hl-line-mode -1)

;;; local.el ends here
