;;; init.el --- The daemon's init -*- lexical-binding: t -*-

;; Loaded by each Neomacs slot's run (services/claude-neomacs/run).  It puts
;; this directory, its compiled copy and the plain configuration's packages
;; on load-path and starts.

;;; Code:

;; No file locks, before anything is written: the slots write some of the same files, each in a
;; container of its own, and a file the other one holds makes Emacs ask whether to steal the lock.  At
;; the start nobody can answer, and one of the two hung after every boot (2026-12-25)
(setq create-lockfiles nil)

(let ((site (getenv "NEOMOON_SITE_LISP")))
  (when (and site (file-directory-p site))
    (let ((default-directory site))
      (add-to-list 'load-path site)
      (normal-top-level-add-subdirs-to-load-path)
      ;; -q and a load-path added this late skip package activation: read each package's autoloads
      (dolist (f (file-expand-wildcards (expand-file-name "elpa/*/*-autoloads.el")))
        (load f t t)))))
;; the plain configuration's tree-sitter grammars (libtree-sitter-<lang>.so, container/emacs/flake.nix)
(let ((grammars (getenv "NEOMOON_GRAMMARS")))
  (when (and grammars (file-directory-p grammars))
    (add-to-list 'treesit-extra-load-path grammars)))
(declare-function neomoon-elc-use nil)
(declare-function neomoon-elc-start nil)
(let ((tree (file-name-directory (or load-file-name buffer-file-name))))
  (add-to-list 'load-path tree)
  ;; the tree's compiled copy goes ahead of it, when there is one for these sources (neomoon-elc.el);
  ;; a failure there costs speed, never the start
  (condition-case err (progn (load (expand-file-name "neomoon-elc.el" tree) nil t t) (neomoon-elc-use tree))
    (error (display-warning 'neomoon-elc (format "No compiled copy, the tree runs from source: %s"
                                                 (error-message-string err))))))
(require 'neomoon)
(neomoon-start)
(when (fboundp 'neomoon-elc-start) (neomoon-elc-start))
;;; init.el ends here
