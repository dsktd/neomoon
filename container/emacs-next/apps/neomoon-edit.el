;;; neomoon-edit.el --- Code editing: completion, search, code buffers -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "30.1"))
;; Version: 0.1.0
;; Keywords: convenience, languages
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; Editing code in the same Emacs the agents' work is read in, with the
;; ergonomics of a Doom Emacs.  It composes known packages and owns none of
;; their work: vertico, orderless and marginalia in the minibuffer, consult for
;; buffers, lines and text in the project, corfu and cape in the text, eglot for
;; the language servers.
;;
;; `neomoon-edit' turns all of it on and off in the running editor.  What it
;; adds is of two kinds.  The minibuffer's part holds while it is on.  The rest
;; is `neomoon-edit-code-mode', a minor mode of a code buffer: a buffer that
;; visits a file of `neomoon-edit-modes'.  Neomoon's own views visit no file,
;; so their keys and behaviour are the same with it on and off.
;;
;; A package that is missing or fails to load is named in one warning, its part
;; stays off and the rest goes on; the editor starts as without this app.


;;;; Files that agents edit too

;; A file that changed on disk is never written over unasked: Emacs's own
;; question at the save stays (`verify-visited-file-modtime').  A buffer without
;; edits follows its file at once (`auto-revert-mode', by file watches, no
;; polling).  A code buffer leaves nothing beside the file: no lock (a lock would
;; stop no agent, and shows in git status), no backup, and its auto-save file is
;; in `neomoon-edit--auto-save-dir', where M-x recover-this-file finds it.
;; File-local variables are taken when Emacs knows them as safe and dropped
;; when not, with no question.


;;;; Projects and trust

;; Opening a file runs nothing of its repository.  A language server may (cargo
;; runs build scripts, a dev shell its hook), so it starts only in a project the
;; user trusted once (Start in the file's top line, or SPC c l), kept in `neomoon-edit-trusted'.  An .envrc is
;; blocked by direnv until SPC c e allows it, in a trusted project too.
;;
;; A trusted project's environment comes from its .envrc, else the dev shell of
;; its flake.nix, once per session (`neomoon-edit--environment'); the server is
;; the one on that PATH, else the one of container/emacs/flake.nix, fetched at the
;; first use of the language.  All of it is asynchronous and has a time limit, and
;; nothing eglot asks while one types waits for the answer.  A server that stops
;; reading is ended, else a write to its full pipe would hold the editor.


;; Git runs what a repository's config and hooks name, even to look.  In a
;; project that is not trusted no hook and no fsmonitor runs, and where the
;; config names another command git finds no repository (`neomoon-edit-trust').


;;;; Usage:

;; SPC / searches the project, SPC s opens the search menu, SPC , and SPC b b
;; switch buffers, SPC ' brings the last minibuffer back.  In the minibuffer C-j
;; and C-k move.  In a code buffer completion opens while you type: C-j, C-k or
;; TAB move, RET takes, C-SPC asks for it; C-. acts on the thing at point.  gd,
;; gD, gI, gy and K are definition, references, implementation, type and
;; documentation; ]e, [e, C-j and C-k step the errors; SPC c is the code menu.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'transient)
(require 'treesit)
(require 'neomoon)
(require 'neomoon-core)
(require 'neomoon-preset)

(defvar auto-revert-avoid-polling)
(defvar consult-preview-key)
(defvar corfu-auto) (defvar corfu-auto-delay) (defvar corfu-auto-prefix) (defvar corfu-cycle) (defvar corfu-map)
(defvar corfu-preselect)
(defvar eglot--servers-by-project) (defvar eglot-connect-timeout) (defvar eglot-events-buffer-config)
(defvar eglot-ignored-server-capabilities) (defvar eglot-lsp-context) (defvar eglot-server-programs)
(defvar eglot-sync-connect)
(defvar display-line-numbers-type)
(defvar magit-git-global-arguments)
(defvar flymake-fringe-indicator-position)
(defvar markdown-fontify-code-blocks-natively)
(defvar treesit-auto-install-grammar)
(defvar vertico-cycle) (defvar vertico-map) (defvar vertico-preselect) (defvar vertico-sort-function)
(declare-function cape-dabbrev "ext:cape")
(declare-function cape-file "ext:cape")
(declare-function consult-buffer "ext:consult")
(declare-function consult-ripgrep "ext:consult")
(declare-function corfu-mode "ext:corfu")
(declare-function diff-hl-mode "ext:diff-hl")
(declare-function diff-hl-magit-post-refresh "ext:diff-hl")
(declare-function diff-hl-next-hunk "ext:diff-hl")
(declare-function diff-hl-previous-hunk "ext:diff-hl")
(declare-function consult-flymake "ext:consult-flymake")
(declare-function eglot "eglot")
(declare-function eglot--TextDocumentIdentifier "eglot")
(declare-function eglot--apply-text-edits "eglot")
(declare-function eglot-server-capable "eglot")
(declare-function eglot--guess-contact "eglot")
(declare-function eglot-current-server "eglot")
(declare-function eglot-find-implementation "eglot")
(declare-function eglot-find-typeDefinition "eglot")
(declare-function eglot-inlay-hints-mode "eglot")
(declare-function eglot-managed-p "eglot")
(declare-function eglot--maybe-activate-editing-mode "eglot")
(declare-function eglot--managed-buffers "eglot")
(declare-function eglot--shutdown-requested "eglot")
(declare-function jsonrpc--process "jsonrpc")
(declare-function jsonrpc-async-request "jsonrpc")
(declare-function jsonrpc-notify "jsonrpc")
(declare-function jsonrpc-running-p "jsonrpc")
(declare-function eldoc-doc-buffer "eldoc")
(declare-function object-of-class-p "eieio-core")
(declare-function evil-add-command-properties "ext:evil-common")
(declare-function embark-act "ext:embark")
(declare-function evil-define-key* "ext:evil-core")
(declare-function evil-make-intercept-map "ext:evil-core")
(declare-function evil-normalize-keymaps "ext:evil-core")
(declare-function marginalia-mode "ext:marginalia")
(declare-function markdown-toggle-markup-hiding "ext:markdown-mode")
(declare-function markdown-update-header-faces "ext:markdown-mode")
(declare-function magit-diff-working-tree "ext:magit-diff")
(declare-function magit-display-buffer-same-window-except-diff-v1 "ext:magit-mode")
(declare-function magit-diff-range "ext:magit-diff")
(declare-function magit-git-string "ext:magit-git")
(declare-function magit-git-success "ext:magit-git")
(declare-function magit-rev-verify-commit "ext:magit-git")
(declare-function magit-show-commit "ext:magit-diff")
(declare-function project-root "project")
(declare-function vertico-mode "ext:vertico")
(declare-function vertico-repeat-save "ext:vertico-repeat")
(declare-function vertico-sort-history-length-alpha "ext:vertico-sort")


;;;; Customization

(defgroup neomoon-edit nil "Code editing." :group 'neomoon :prefix "neomoon-edit-")

(defcustom neomoon-edit t
  "Whether this editor has its code editing: completion, search, code buffers."
  :type 'boolean :group 'neomoon-edit
  :initialize #'custom-initialize-default :set #'neomoon-edit--set-on)

(defconst neomoon-edit-modes '(prog-mode conf-mode yaml-ts-mode toml-ts-mode json-ts-mode markdown-mode markdown-ts-mode)
  "The major modes, or their parents, whose file buffers are code buffers.")

(defcustom neomoon-edit-line-numbers 'relative
  "The line numbers of a code buffer, as `display-line-numbers-type'; nil for none."
  :type '(choice (const relative) (const visual) (const :tag "Absolute" t) (const :tag "None" nil))
  :group 'neomoon-edit)

(defconst neomoon-edit-format-on-save t
  "Whether a save has the project's language server format the file.
Only a buffer you edited is saved, so a file others change is left alone.")

(defvar neomoon-edit-trusted nil
  "Directories whose projects may run code: their build, their dev shell.
A language server starts only in these and below them.  The user's answers,
kept in this slot's ui directory, not a setting.")

(defconst neomoon-edit-servers
  '((rust (rust-ts-mode rust-mode) "Cargo.toml" ("rust-analyzer"))
    (go (go-ts-mode go-mode go-mod-ts-mode) "go.mod" ("gopls"))
    (nix (nix-ts-mode nix-mode) nil ("nixd") ("nil"))
    (python (python-base-mode) "pyproject.toml"
            ("basedpyright-langserver" "--stdio") ("pyright-langserver" "--stdio") ("ty" "server") ("pylsp"))
    (shell (bash-ts-mode sh-mode) nil ("bash-language-server" "start")))
  "The language servers: (NAME MODES MARKER COMMAND...).
The first COMMAND whose program the project's environment has is run, else
the first one of all from the flake's output server-NAME.  MARKER is the
file at the root of a package, for a repository that holds several.")


;;;; Parts
;; Turned on, a part records how to undo what it changed; off runs that, newest first.

(defvar neomoon-edit--undo nil "Functions that take back what turning on changed, newest first.")
(defvar neomoon-edit--on nil "Non-nil while the parts are on.")
(defvar neomoon-edit--warned nil "The parts already warned of, so that each is named once.")

(defun neomoon-edit--put (var value)
  "Set the default of VAR to VALUE until the app is turned off."
  (let ((bound (default-boundp var)) (old (and (default-boundp var) (default-value var))))
    (set-default var value)
    (push (lambda () (if bound (set-default var old) (makunbound var))) neomoon-edit--undo)))

(defun neomoon-edit--hook (hook fn)
  "Add FN to HOOK until the app is turned off."
  (add-hook hook fn)
  (push (lambda () (remove-hook hook fn)) neomoon-edit--undo))

(defun neomoon-edit--mode (mode)
  "Turn the global minor MODE on, unless it is, until the app is turned off."
  (unless (and (boundp mode) (symbol-value mode))
    (funcall mode 1)
    (push (lambda () (funcall mode -1)) neomoon-edit--undo)))

(defun neomoon-edit--part (name libraries fn)
  "Load LIBRARIES and call FN, the start of the part NAME.
What fails is said once and leaves the part out."
  (condition-case err (progn (mapc #'require libraries) (funcall fn) t)
    (error
     (unless (memq name neomoon-edit--warned)
       (push name neomoon-edit--warned)
       (display-warning 'neomoon-edit (format "No %s: %s" name (error-message-string err))))
     nil)))


;;;; Minibuffer
;; vertico draws every prompt.  The styles are set in the minibuffer, not globally: completion
;; in a Neomoon view (the compose box) stays as it is.

(defun neomoon-edit--sort (candidates)
  "Sort CANDIDATES by use and length where they have a category (files, commands).
A plain list of choices, like a question's, keeps its order."
  (if (completion-metadata-get
       (completion-metadata (minibuffer-contents) minibuffer-completion-table minibuffer-completion-predicate) 'category)
      (vertico-sort-history-length-alpha candidates)
    candidates))

(defun neomoon-edit--preselect (&rest _)
  "Select no candidate of a plain list before something is typed.
RET on an empty question then answers nothing, as without vertico, and where
a text of one's own is an answer, the text typed is taken as it is."
  (unless (completion-metadata-get
           (completion-metadata "" minibuffer-completion-table minibuffer-completion-predicate) 'category)
    (setq-local vertico-preselect
                (if (and minibuffer-completion-confirm (not (equal (minibuffer-contents) ""))) 'first 'prompt))))

(defun neomoon-edit--minibuffer ()
  "Match words in any order in this minibuffer."
  (setq-local completion-styles '(orderless basic)
              completion-category-defaults nil
              completion-category-overrides '((file (styles partial-completion))))
  (when minibuffer-completion-table
    (neomoon-edit--preselect)
    (add-hook 'after-change-functions #'neomoon-edit--preselect nil t)))

(defun neomoon-edit--minibuffer-start ()
  "Start vertico, orderless and marginalia."
  (neomoon-edit--put 'vertico-cycle t)
  (neomoon-edit--put 'vertico-sort-function #'neomoon-edit--sort)
  (neomoon-edit--put 'read-extended-command-predicate #'command-completion-default-include-p)
  (dolist (key '(("C-j" . vertico-next) ("C-k" . vertico-previous) ("RET" . vertico-directory-enter)
                 ("DEL" . vertico-directory-delete-char) ("M-DEL" . vertico-directory-delete-word)
                 ("C-w" . vertico-directory-delete-word) ("C-." . embark-act)))
    (keymap-set vertico-map (car key) (cdr key)))
  (neomoon-edit--hook 'minibuffer-setup-hook #'neomoon-edit--minibuffer)
  (neomoon-edit--hook 'minibuffer-setup-hook #'vertico-repeat-save)
  (neomoon-edit--mode 'marginalia-mode)
  (neomoon-edit--mode 'vertico-mode))


;;;; Search

(defun neomoon-edit-buffers ()
  "Switch to a buffer, a recent file or a project's file.
Nothing is previewed on the way: that would swap the buffers of the regions."
  (interactive)
  (let ((consult-preview-key nil)) (consult-buffer)))

(defvar-keymap neomoon-edit-mode-map
  :doc "While the app is on: a buffer list with recent files in place of the plain one."
  "<remap> <switch-to-buffer>" #'neomoon-edit-buffers)

(define-minor-mode neomoon-edit-mode
  "Holds `neomoon-edit-mode-map'; `neomoon-edit' turns it on and off."
  :global t :group 'neomoon-edit)

(defun neomoon-edit-search-here ()
  "Search the text of the files under this buffer's directory."
  (interactive)
  (consult-ripgrep default-directory))

(defun neomoon-edit-search-symbol ()
  "Search the project for the symbol at point."
  (interactive)
  (consult-ripgrep nil (or (thing-at-point 'symbol t) "")))

(transient-define-prefix neomoon-edit-search-menu ()
  "Search (SPC s)."
  ["Search"
   [("s" "Lines of this buffer" consult-line) ("i" "Definitions here" consult-imenu)
    ("o" "Outline" consult-outline) ("m" "Marks" consult-mark)]
   [("r" "This transcript" neomoon-transcript-rg) ("R" "All transcripts" neomoon-transcript-rg-all)]
   [("p" "Text in the project" consult-ripgrep)
    ("d" "Text under this directory" neomoon-edit-search-here) ("*" "Symbol at point" neomoon-edit-search-symbol)
    ("B" "Lines of the project's buffers" consult-line-multi) ("f" "Files by name" consult-fd)]])

(defun neomoon-edit--search-start ()
  "Start consult; what it finds from a side region opens in the main window."
  (neomoon-edit--put 'switch-to-buffer-obey-display-actions t)
  (neomoon-edit--mode 'neomoon-edit-mode))

(defun neomoon-edit--leader ()
  "The rows of the leader menu while the app is on."
  (when neomoon-edit--on
    '(("/" "Search project" consult-ripgrep) ("s" "+search" neomoon-edit-search-menu)
      ("c" "+code" neomoon-edit-code-menu) ("g" "+git" neomoon-edit-git-menu)
      ("p" "Project" project-switch-project) ("'" "Last minibuffer" vertico-repeat))))


;;;; Code buffers
;; Everything here is local to a buffer that visits a file.

(defvar-keymap neomoon-edit-code-mode-map :doc "The keys of a code buffer."
  "C-." #'embark-act)

(defun neomoon-edit-code-p ()
  "Non-nil when this buffer visits a file of `neomoon-edit-modes'."
  (and buffer-file-name (not (file-remote-p buffer-file-name)) (derived-mode-p neomoon-edit-modes)))

(defun neomoon-edit--auto-save-dir ()
  "The directory of the auto-save files, the slot's own."
  (file-name-as-directory (expand-file-name "neomoon-auto-save" user-emacs-directory)))

(define-minor-mode neomoon-edit-code-mode
  "Editing a file of code: completion, line numbers, following the file on disk.
No lock and no backup beside the file: see the Commentary."
  :lighter nil :keymap neomoon-edit-code-mode-map
  (if neomoon-edit-code-mode
      (progn
        (setq-local create-lockfiles nil backup-inhibited t
                    completion-styles '(orderless basic)
                    completion-category-overrides '((eglot (styles orderless)) (eglot-capf (styles orderless))))
        (auto-revert-mode 1)
        (when neomoon-edit-line-numbers
          (setq-local display-line-numbers-type neomoon-edit-line-numbers)
          (display-line-numbers-mode 1))
        (when (derived-mode-p 'prog-mode) (electric-pair-local-mode 1) (hs-minor-mode 1))
        (when (derived-mode-p 'markdown-mode)
          (setq-local markdown-fontify-code-blocks-natively t)
          (markdown-update-header-faces t)
          (markdown-toggle-markup-hiding 1))
        (when (featurep 'corfu)
          (setq-local corfu-auto (and (derived-mode-p 'prog-mode 'conf-mode 'yaml-ts-mode 'toml-ts-mode) t))
          (corfu-mode 1))
        (when (featurep 'cape)
          (add-hook 'completion-at-point-functions #'cape-file 90 t)
          (add-hook 'completion-at-point-functions #'cape-dabbrev 95 t))
        (add-hook 'after-save-hook #'neomoon-edit--format-saved 90 t)
        (neomoon-edit--serve-maybe))
    (remove-hook 'after-save-hook #'neomoon-edit--format-saved t)
    (when (featurep 'corfu) (corfu-mode -1))
    (remove-hook 'completion-at-point-functions #'cape-file t)
    (remove-hook 'completion-at-point-functions #'cape-dabbrev t)
    (when neomoon-edit-line-numbers (display-line-numbers-mode -1))
    (when (derived-mode-p 'prog-mode) (electric-pair-local-mode -1) (hs-minor-mode -1))
    (when (derived-mode-p 'markdown-mode)
      (kill-local-variable 'markdown-fontify-code-blocks-natively)
      (markdown-toggle-markup-hiding -1))
    (mapc #'kill-local-variable '(header-line-format create-lockfiles backup-inhibited completion-styles completion-category-overrides
                                  display-line-numbers-type corfu-auto process-environment exec-path eglot-server-programs)))
  (when (bound-and-true-p evil-local-mode) (evil-normalize-keymaps)))

(defun neomoon-edit--code-maybe ()
  "Make this buffer a code buffer when it is one."
  (when (and neomoon-edit--on (not neomoon-edit-code-mode) (neomoon-edit-code-p)) (neomoon-edit-code-mode 1)))

(defun neomoon-edit--complete-start ()
  "Set corfu up; each code buffer turns it on for itself."
  (pcase-dolist (`(,var . ,value) '((corfu-auto-delay . 0.2) (corfu-auto-prefix . 2) (corfu-cycle . t) (corfu-preselect . prompt)))
    (neomoon-edit--put var value))
  (dolist (key '(("C-j" . corfu-next) ("C-k" . corfu-previous) ("TAB" . corfu-next) ("<tab>" . corfu-next)
                 ("S-TAB" . corfu-previous) ("<backtab>" . corfu-previous) ("C-SPC" . corfu-insert-separator)))
    (keymap-set corfu-map (car key) (cdr key)))
  (with-eval-after-load 'evil
    (evil-define-key* 'insert neomoon-edit-code-mode-map (kbd "C-SPC") #'completion-at-point (kbd "C-@") #'completion-at-point)))

(defun neomoon-edit--code-start ()
  "Set code buffers up, those already open included."
  (let ((dir (neomoon-edit--auto-save-dir)))
    (make-directory dir t)
    (neomoon-edit--put 'auto-save-file-name-transforms
                       (append auto-save-file-name-transforms `((".*" ,dir t)))))
  (neomoon-edit--put 'auto-revert-avoid-polling t)
  (neomoon-edit--put 'enable-local-variables :safe)
  (neomoon-edit--put 'treesit-auto-install-grammar 'never)   ; it asks at the first file, and downloads and compiles
  (neomoon-edit--put 'major-mode-remap-alist
                     (append (cl-loop for (lang . remap) in '((python python-mode . python-ts-mode) (bash sh-mode . bash-ts-mode)
                                                              (json js-json-mode . json-ts-mode) (toml conf-toml-mode . toml-ts-mode)
                                                              (nix nix-mode . nix-ts-mode))
                                      when (treesit-language-available-p lang) collect remap)
                             major-mode-remap-alist))
  (neomoon-edit--hook 'find-file-hook #'neomoon-edit--code-maybe)
  (neomoon-edit--hook 'after-change-major-mode-hook #'neomoon-edit--code-maybe)
  (with-eval-after-load 'evil
    (evil-define-key* '(normal visual) neomoon-edit-code-mode-map (kbd "C-.") #'embark-act))
  (dolist (b (buffer-list)) (with-current-buffer b (neomoon-edit--code-maybe))))


;;;; Projects

(defvar neomoon-edit--environments (make-hash-table :test #'equal)
  "What each project's own shell sets, by root: a list of \"VAR=VALUE\", or `none'.")
(defvar neomoon-edit--waiting (make-hash-table :test #'equal)
  "The functions to call when a root's environment or a server is there, by key.")
(defvar neomoon-edit--declined nil "The roots whose offer of a language server was put away.")

(defun neomoon-edit--root ()
  "The root of this buffer's project, a repository, or nil."
  (when-let* ((project (project-current))) (file-name-as-directory (expand-file-name (project-root project)))))

(defun neomoon-edit--trusted-p (root)
  "Non-nil when ROOT is in or below a directory of `neomoon-edit-trusted'."
  (let ((true (file-name-as-directory (file-truename root))))
    (seq-some (lambda (dir) (string-prefix-p (file-name-as-directory (file-truename dir)) true)) neomoon-edit-trusted)))

(defun neomoon-edit--package (dir)
  "The package DIR is in, for a language server; one of `project-find-functions'.
In a repository of several it is the outermost directory with the language's
marker, and the repository where there is none."
  (when-let* (((bound-and-true-p eglot-lsp-context))
              (marker (nth 2 (neomoon-edit--server)))
              (top (let ((eglot-lsp-context nil)) (neomoon-edit--root)))
              (at (locate-dominating-file dir marker)))
    (while-let ((up (locate-dominating-file (file-name-directory (directory-file-name at)) marker))
                ((string-prefix-p top (expand-file-name up))))
      (setq at up))
    (when (string-prefix-p top (expand-file-name at)) (cons 'transient (expand-file-name at)))))

(defun neomoon-edit--once (key start then)
  "Call THEN with the value START gives for KEY; one START runs per KEY.
START gets the function to hand the value to."
  (let ((running (gethash key neomoon-edit--waiting)))
    (puthash key (cons then running) neomoon-edit--waiting)
    (unless running
      (funcall start (lambda (value)
                       (let ((fns (gethash key neomoon-edit--waiting)))
                         (remhash key neomoon-edit--waiting)
                         (dolist (f (reverse fns)) (funcall f value))))))))

(defun neomoon-edit--base-environment ()
  "The editor's environment without the libraries of its own graphics."
  (seq-remove (lambda (v) (string-match-p "\\`\\(?:LD_LIBRARY_PATH\\|LIBGL_DRIVERS_PATH\\|VK_ICD_FILENAMES\\)=" v))
              (default-value 'process-environment)))

(defun neomoon-edit--parse-environment (out)
  "The variables in OUT, what a shell printed: those of `env -0' after the mark."
  (when (string-match "\0neomoon-env\0" out)
    (seq-filter (lambda (v) (and (string-match-p "\\`[A-Za-z_][A-Za-z0-9_]*=" v)
                                 ;; the shell's own directory is deleted with it
                                 (not (string-match-p "\\`\\(?:TMP\\|TMPDIR\\|TEMP\\|TEMPDIR\\|NIX_BUILD_TOP\\|PWD\\|OLDPWD\\|SHLVL\\|_\\)=" v))))
                (split-string (substring out (match-end 0)) "\0" t))))

(defun neomoon-edit--shell (root)
  "The command that runs another in the shell of the project at ROOT, or nil."
  (cond ((file-exists-p (expand-file-name ".envrc" root)) (list "direnv" "exec" root))
        ((file-exists-p (expand-file-name "flake.nix" root))
         (list "nix" "develop" "--no-write-lock-file" (concat "path:" (directory-file-name root)) "--command"))))

(defun neomoon-edit--environment (root then)
  "Call THEN with the variables the project at ROOT sets, a list, maybe empty.
They are read once per session, in the background, for at most ten minutes."
  (let ((known (gethash root neomoon-edit--environments)) (shell (neomoon-edit--shell root)))
    (cond
     (known (funcall then (if (eq known 'none) nil known)))
     ((null shell) (funcall then nil))
     (t (message "Reading the environment of %s" (abbreviate-file-name root))
        (neomoon-edit--once
         root
         (lambda (done)
           (let ((default-directory root) (process-environment (neomoon-edit--direnv-environment)))
             (neomoon-proc-run
              (append shell '("sh" "-c" "printf '\\0neomoon-env\\0'; exec env -0"))
              (lambda (code out)
                (let ((env (and (eql code 0) (neomoon-edit--parse-environment out))))
                  (puthash root (or env 'none) neomoon-edit--environments)
                  (unless env
                    (message "%s" (if (string-match-p "is blocked" out)
                                      (format "%s has an .envrc that is not allowed: read it, then SPC c e allows it" (abbreviate-file-name root))
                                    (format "No environment from %s (%s): %s" (abbreviate-file-name root) code
                                            (string-trim (substring out (max 0 (- (length out) 200))))))))
                  (funcall done env)))
              600)))
         then)))))

(defun neomoon-edit--direnv-environment ()
  "The environment direnv runs in: with nix-direnv where the packages have it."
  (let ((conf (expand-file-name "../share/claude-direnv" (or (getenv "NEOMOON_GRAMMARS") "/"))))
    (append (and (file-directory-p conf) (list (concat "DIRENV_CONFIG=" conf))) (neomoon-edit--base-environment))))

(defun neomoon-edit--use-environment (env)
  "Give this buffer's commands the variables ENV over the editor's own."
  (setq-local process-environment (append env (neomoon-edit--base-environment)))
  (setq-local exec-path (append (parse-colon-path (getenv "PATH")) (list exec-directory))))


;;;; Language servers

(defvar neomoon-edit--formatting nil "Non-nil during the save of what the server formatted.")

(defun neomoon-edit--server ()
  "The row of `neomoon-edit-servers' for this buffer's mode."
  (seq-find (lambda (row) (derived-mode-p (nth 1 row))) neomoon-edit-servers))

(defun neomoon-edit--fetched (name then)
  "Call THEN with the bin directory of the flake's server NAME, or nil.
It is fetched at the first use; the link that keeps it is every slot's."
  (let ((link (neomoon-service-file (format "editor/servers/%s" name)))
        (flake (expand-file-name "../emacs" neomoon-dir)))
    (if (file-directory-p (expand-file-name "bin" link)) (funcall then (expand-file-name "bin" link))
      (neomoon-edit--once
       name
       (lambda (done)
         (message "Fetching the %s language server" name)
         (make-directory (file-name-directory link) t)
         (neomoon-proc-run (list "nix" "build" "--no-update-lock-file" "-o" link (format "path:%s#server-%s" (file-truename flake) name))
                           (lambda (code out)
                             (unless (eql code 0)
                               (display-warning 'neomoon-edit (format "No %s language server (%s): %s" name code
                                                                      (string-trim (substring out (max 0 (- (length out) 400)))))))
                             (funcall done (and (eql code 0) (expand-file-name "bin" link))))
                           1200))
       then))))

(defvar neomoon-edit--connecting nil "The servers being started: ((ROOT . MODE) . TIME).")

(defun neomoon-edit--connecting-p ()
  "Non-nil when this buffer's server is being started; else note that it is now.
Eglot takes every buffer of the project in once it is there."
  (let* ((key (cons (neomoon-edit--root) major-mode)) (at (alist-get key neomoon-edit--connecting nil nil #'equal)))
    (or (and at (< (- (float-time) at) 60))
        (ignore (setf (alist-get key neomoon-edit--connecting nil nil #'equal) (float-time))))))

(defun neomoon-edit--connect (buffer command)
  "Start COMMAND as the language server of BUFFER, or join the one that runs."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (unless (or (eglot-managed-p) (not neomoon-edit-code-mode))
        (setq-local eglot-server-programs (list (cons major-mode command)))
        (condition-case err
            (cond ((eglot-current-server) (eglot--maybe-activate-editing-mode))
                  ((not (neomoon-edit--connecting-p)) (apply #'eglot (eglot--guess-contact))))
          (error (message "No language server for %s: %s" (buffer-name) (error-message-string err))))))))

(defun neomoon-edit--serve (buffer)
  "Give BUFFER, of a trusted project, its environment and its language server."
  (with-current-buffer buffer
    (when-let* ((row (neomoon-edit--server)) (root (neomoon-edit--root)))
      (neomoon-edit--environment
       root
       (lambda (env)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer
             (neomoon-edit--use-environment env)
             (if-let* ((command (seq-find (lambda (c) (executable-find (car c))) (nthcdr 3 row))))
                 (neomoon-edit--connect buffer command)
               (neomoon-edit--fetched
                (car row)
                (lambda (bin)
                  (when (and bin (buffer-live-p buffer))
                    (with-current-buffer buffer
                      ;; last: the project's own cargo or go goes before the one that came with the server
                      (setq-local exec-path (append exec-path (list bin)))
                      (setq-local process-environment
                                  (cons (concat "PATH=" (getenv "PATH") path-separator bin) process-environment))
                      (neomoon-edit--connect buffer (seq-find (lambda (c) (executable-find (car c))) (nthcdr 3 row)))))))))))))))

(defun neomoon-edit--serve-maybe ()
  "Give this code buffer its server when its project is trusted, else offer it."
  (when-let* (((featurep 'eglot)) (buffer-file-name) ((neomoon-edit--server)) (root (neomoon-edit--root)))
    (cond ((neomoon-edit--trusted-p root)
           (let ((buffer (current-buffer)))
             (neomoon-defer (lambda () (when (buffer-live-p buffer) (neomoon-edit--serve buffer))) 0.1)))
          ((not (member root neomoon-edit--declined))
           (setq header-line-format '(:eval (neomoon-edit--offer)))))))

(defun neomoon-edit--offer ()
  "The top line of a code buffer whose project the user has not trusted yet.
A line and not a question: an agent may show the file, and keys typed on must
not answer it."
  (cl-flet ((button (text help fn)
              (propertize (format " %s " text) 'face 'neomoon-button 'mouse-face 'highlight 'help-echo help
                          'keymap (define-keymap "<header-line> <mouse-1>"
                                    (lambda (event) (interactive "e")
                                      (with-selected-window (posn-window (event-start event))
                                        (funcall fn (neomoon-edit--root))))))))
    (list " Errors, completion and gd for this project?  Its build code may run.  "
          (button "Start" "Trust this project and start its language server, from now on by itself (SPC c l)"
                  #'neomoon-edit--trust-and-serve)
          " " (button "Not now" "Put this line away until the next start" #'neomoon-edit--decline))))

(defun neomoon-edit--offer-end (root)
  "Take the offer from the buffers of the project at ROOT."
  (dolist (b (buffer-list))
    (with-current-buffer b
      (when (and (equal header-line-format '(:eval (neomoon-edit--offer))) (equal root (neomoon-edit--root)))
        (kill-local-variable 'header-line-format)
        (force-mode-line-update)))))

(defun neomoon-edit--decline (root)
  "Offer no server in the project at ROOT until the next start."
  (cl-pushnew root neomoon-edit--declined :test #'equal)
  (neomoon-edit--offer-end root))

(defun neomoon-edit--trust-and-serve (root)
  "Trust the project at ROOT, for good, and give its buffers their server."
  (unless (neomoon-edit--trusted-p root)
    (neomoon-edit--trust root))
  (neomoon-edit--offer-end root)
  (neomoon-edit--serve-project root))

(defun neomoon-edit--server-end (server)
  "Ask SERVER to stop and end it two seconds later, without waiting for it.
Eglot's own shutdown holds the editor for a server that hangs."
  (funcall (gv-setter 'eglot--shutdown-requested) t server)   ; eglot is not loaded when this compiles
  (when (jsonrpc-running-p server)
    (ignore-errors
      (jsonrpc-async-request server :shutdown :jsonrpc-omit :error-fn #'ignore :timeout-fn #'ignore
                             :success-fn (lambda (_) (jsonrpc-notify server :exit nil)))))
  (neomoon-defer (lambda () (when (jsonrpc-running-p server) (delete-process (jsonrpc--process server)))) 2))

(defun neomoon-edit--server-reap ()
  "End the servers whose last buffer is gone."
  (dolist (server (apply #'append (hash-table-values eglot--servers-by-project)))
    (unless (or (eglot--shutdown-requested server) (seq-some #'buffer-live-p (eglot--managed-buffers server)))
      (neomoon-edit--server-end server))))

(defvar neomoon-edit--send-timeout 2 "Seconds a message to a language server may take to be written.")

(defun neomoon-edit--send (fn server &rest args)
  "Call FN, `jsonrpc-connection-send', on SERVER with ARGS.
End a server that takes nothing.
The pipe to a server that stopped reading fills up, and Emacs then waits in the
write for ever, at a typed character too.  Timers still run there."
  (if (not (object-of-class-p server 'eglot-lsp-server)) (apply fn server args)
    (let ((watch (list 'neomoon-edit-send server)) stuck)
      (neomoon-defer (lambda ()
                       (setq stuck t)
                       ;; no new start of it: the next one would hang the same way
                       (funcall (gv-setter 'eglot--shutdown-requested) t server)
                       (delete-process (jsonrpc--process server)))
                     neomoon-edit--send-timeout watch)
      (unwind-protect
          (condition-case err (apply fn server args)
            (error (if (not stuck) (signal (car err) (cdr err))
                     (display-warning 'neomoon-edit "The language server takes no more messages: it was ended"))))
        (neomoon-sched-cancel watch)))))

(defvar neomoon-edit--request-timeout 5 "Seconds a request made by hand waits for its answer.")

(defun neomoon-edit--request (fn server method params &rest args)
  "Call FN, `eglot--request', with a time limit.
SERVER, METHOD, PARAMS and ARGS are its own.
Eglot gives most requests none: the editor waited for a hung server until C-g.
Its own handling of a timeout fails with a type error, so say what it is."
  (condition-case err
      (apply fn server method params
             (if (plist-member args :timeout) args `(:timeout ,neomoon-edit--request-timeout ,@args)))
    (wrong-type-argument (if (equal (cdr err) '(number-or-marker-p nil))
                             (user-error "The language server does not answer")
                           (signal (car err) (cdr err))))))

(defun neomoon-edit-server-start ()
  "Start the language server of this project; ask first whether it is trusted."
  (interactive)
  (unless (neomoon-edit--server) (user-error "No language server for %s" major-mode))
  (let ((root (or (neomoon-edit--root) (user-error "This file is in no project"))))
    (unless (neomoon-edit--trusted-p root)
      (unless (yes-or-no-p (format "Trust %s?  Its language server may run its build code, and its dev shell is loaded. "
                                   (abbreviate-file-name root)))
        (user-error "Not trusted, nothing started")))
    (neomoon-edit--trust-and-serve root)))

(defun neomoon-edit--serve-project (root)
  "Give every code buffer of the project at ROOT its server."
  (setq neomoon-edit--connecting nil)
  (dolist (b (buffer-list))
    (with-current-buffer b
      (when (and neomoon-edit-code-mode (neomoon-edit--server) (equal root (neomoon-edit--root))) (neomoon-edit--serve b)))))

(defun neomoon-edit-server-stop ()
  "Stop the language server of this buffer."
  (interactive)
  (neomoon-edit--server-end (or (eglot-current-server) (user-error "No language server runs here"))))

(defun neomoon-edit-direnv-allow ()
  "Show this project's .envrc, ask, and let direnv run it in this editor."
  (interactive)
  (let* ((root (or (neomoon-edit--root) (user-error "This file is in no project"))) (file (expand-file-name ".envrc" root)))
    (unless (file-exists-p file) (user-error "%s has no .envrc" (abbreviate-file-name root)))
    (save-window-excursion
      (display-buffer (find-file-noselect file))
      (unless (yes-or-no-p (format "Let direnv run %s? " (abbreviate-file-name file))) (user-error "Still blocked")))
    (let ((process-environment (neomoon-edit--direnv-environment)))
      (neomoon-proc-run (list "direnv" "allow" file)
                        (lambda (code out)
                          (if (not (eql code 0)) (message "direnv allow: %s %s" code (string-trim out))
                            (remhash root neomoon-edit--environments)
                            (message "Allowed %s" (abbreviate-file-name file))
                            (when (neomoon-edit--trusted-p root) (neomoon-edit--serve-project root))))))))

(defun neomoon-edit-definition ()
  "Go to the definition of the symbol at point; without a server, search for it."
  (interactive)
  (if (or (eglot-managed-p) (derived-mode-p 'emacs-lisp-mode)) (call-interactively #'xref-find-definitions)
    (neomoon-edit-search-symbol)))

(defun neomoon-edit-references ()
  "List the uses of the symbol at point; without a server, search for it."
  (interactive)
  (if (eglot-managed-p) (xref-find-references (or (thing-at-point 'symbol t) "LSP identifier at point."))
    (neomoon-edit-search-symbol)))

(defun neomoon-edit-documentation ()
  "Show the documentation of the thing at point in a window."
  (interactive)
  (if (derived-mode-p 'emacs-lisp-mode) (describe-symbol (or (symbol-at-point) (user-error "No symbol here")))
    (let ((display-buffer-overriding-action '((display-buffer-reuse-window display-buffer-below-selected) (window-height . 0.3))))
      (eldoc-doc-buffer t))))

(defun neomoon-edit--format-saved ()
  "Have the language server format this buffer after the user saved edits to it.
The answer is taken and saved only when neither the buffer nor the file
changed meanwhile; otherwise the next save has another go."
  (when (and neomoon-edit-format-on-save (not neomoon-edit--formatting)
             (eglot-managed-p) (eglot-server-capable :documentFormattingProvider))
    (let ((buffer (current-buffer)) (tick (buffer-chars-modified-tick)))
      (jsonrpc-async-request
       (eglot-current-server) :textDocument/formatting
       (list :textDocument (eglot--TextDocumentIdentifier)
             :options (list :tabSize tab-width :insertSpaces (if indent-tabs-mode :json-false t)))
       :error-fn #'ignore :timeout-fn #'ignore :timeout neomoon-edit--request-timeout
       :success-fn
       (lambda (edits)
         (when (and (buffer-live-p buffer) (length> edits 0))
           (with-current-buffer buffer
             (when (and (eql tick (buffer-chars-modified-tick)) (not (buffer-modified-p)) (verify-visited-file-modtime buffer))
               (let ((neomoon-edit--formatting t) (inhibit-message t))
                 (eglot--apply-text-edits edits nil t)
                 (save-buffer))))))))))

(transient-define-prefix neomoon-edit-code-menu ()
  "Code (SPC c)."
  ["Code"
   [("a" "Action here" eglot-code-actions) ("r" "Rename" eglot-rename) ("f" "Format" eglot-format)
    ("k" "Documentation" neomoon-edit-documentation) ("h" "Inlay hints" eglot-momentary-inlay-hints)]
   [("d" "Definition" neomoon-edit-definition) ("D" "References" neomoon-edit-references)
    ("i" "Implementation" eglot-find-implementation) ("t" "Type" eglot-find-typeDefinition)
    ("j" "Symbol of the project" xref-find-apropos)]
   [("x" "Errors of this file" consult-flymake) ("X" "Errors of the project" flymake-show-project-diagnostics)]
   [("l" "Start the language server" neomoon-edit-server-start) ("q" "Stop it" neomoon-edit-server-stop)
    ("e" "Allow the .envrc" neomoon-edit-direnv-allow) ("T" "Trust the project" neomoon-edit-trust)]])

(defun neomoon-edit--managed ()
  "A buffer eglot took over has no inlay hints until asked for.
One it lets go of may have been its server's last."
  (if (eglot-managed-p) (eglot-inlay-hints-mode -1)
    (neomoon-defer #'neomoon-edit--server-reap 1 'neomoon-edit-reap)))

(defun neomoon-edit--servers-start ()
  "Set eglot up so that no server is waited for."
  (pcase-dolist (`(,var . ,value)
                 `((eglot-sync-connect . nil) (eglot-connect-timeout . 60)
                   (eglot-events-buffer-config . (:size 0 :format short))
                   ;; the requests that a typed character and a save would wait for
                   (eglot-ignored-server-capabilities . (:documentOnTypeFormattingProvider :willSaveWaitUntil))
                   (xref-show-xrefs-function . consult-xref) (xref-show-definitions-function . consult-xref)
                   (xref-prompt-for-identifier . nil)))
    (neomoon-edit--put var value))
  (neomoon-edit--hook 'project-find-functions #'neomoon-edit--package)
  (neomoon-edit--hook 'eglot-managed-mode-hook #'neomoon-edit--managed)
  (advice-add 'eglot--request :around #'neomoon-edit--request)
  (advice-add 'jsonrpc-connection-send :around #'neomoon-edit--send)
  (push (lambda () (advice-remove 'jsonrpc-connection-send #'neomoon-edit--send)) neomoon-edit--undo)
  (push (lambda () (advice-remove 'eglot--request #'neomoon-edit--request)) neomoon-edit--undo)
  (push (lambda () (mapc #'neomoon-edit--server-end (apply #'append (hash-table-values eglot--servers-by-project)))) neomoon-edit--undo)
  (with-eval-after-load 'evil
    (dolist (row '(("gd" . neomoon-edit-definition) ("gD" . neomoon-edit-references) ("gI" . eglot-find-implementation)
                   ("gy" . eglot-find-typeDefinition) ("K" . neomoon-edit-documentation)
                   ("]e" . flymake-goto-next-error) ("[e" . flymake-goto-prev-error)
                   ("\C-j" . flymake-goto-next-error) ("\C-k" . flymake-goto-prev-error)))
      (evil-define-key* 'normal neomoon-edit-code-mode-map (car row) (cdr row))
      ;; C-o comes back from it
      (evil-add-command-properties (cdr row) :jump t))
    ;; ahead of the minor modes loaded later: evil-collection's unimpaired moves the line on ]e
    (evil-make-intercept-map neomoon-edit-code-mode-map 'normal t))
  (dolist (b (buffer-list)) (with-current-buffer b (when neomoon-edit-code-mode (neomoon-edit--serve-maybe)))))


;;;; Git in a project that is not trusted
;; Agents write in these repositories, config and hooks included, and git runs what they name: a
;; status runs the fsmonitor, filters and hooks.  Emacs's own vc, the change marks and magit all
;; run git by `process-file' or `make-process', so the guard sits there.

(defconst neomoon-edit--git-quiet
  '(("core.fsmonitor" . "false") ("core.hooksPath" . "/dev/null")
    ("diff.ignoreSubmodules" . "dirty") ("diff.submodule" . "short") ("protocol.ext.allow" . "never"))
  "What git is told in an untrusted project, over its repository's config.")

(defconst neomoon-edit--git-lookers '("status" "diff" "diff-files" "diff-index")
  "The commands of git that look for changes inside a submodule, by its config.
Only an option stops them: .gitmodules is read over diff.ignoreSubmodules.")

(defconst neomoon-edit--git-commands
  (concat "\\`\\(?:filter\\..*\\.\\(?:clean\\|smudge\\|process\\)\\|diff\\.external\\|diff\\..*\\.\\(?:textconv\\|command\\)"
          "\\|merge\\..*\\.driver\\|\\(?:mergetool\\|difftool\\)\\..*\\.\\(?:cmd\\|path\\)\\|interactive\\.difffilter"
          "\\|core\\.\\(?:editor\\|pager\\|sshcommand\\|askpass\\|gitproxy\\|alternaterefscommand\\)\\|sequence\\.editor\\|pager\\..*"
          "\\|gpg\\.program\\|gpg\\..*\\.\\(?:program\\|defaultkeycommand\\)\\|credential\\(?:\\..*\\)?\\.helper"
          "\\|remote\\..*\\.\\(?:uploadpack\\|receivepack\\|vcs\\)\\|uploadpack\\.packobjectshook\\)\\'")
  "The keys of a repository's config that name a command no setting above stops.")

(defvar neomoon-edit--git-told nil "The directories whose git was refused and said so.")

(defun neomoon-edit--git-named (dir)
  "The keys of the config of the repository at DIR that name commands."
  (with-temp-buffer
    (when (eql 0 (call-process "git" nil '(t nil) nil "-C" dir "config" "--includes" "--show-scope" "--list" "-z"))
      (cl-loop for (scope entry) on (split-string (buffer-string) "\0") by #'cddr
               for key = (and entry (car (split-string entry "\n")))
               when (and (member scope '("local" "worktree")) (let (case-fold-search) (string-match-p neomoon-edit--git-commands key)))
               collect key))))

(defun neomoon-edit--git-guarded (args)
  "How git runs here with ARGS: (ENVIRONMENT . ARGS).
In a project that is not trusted it is told to run no hook and no fsmonitor
and to look into no submodule; where its config names other commands, it
finds no repository, except to answer where it is."
  (let ((dir default-directory) (rest args) command)
    (while (and rest (not command))
      (let ((arg (pop rest)))
        (cond ((equal arg "-C") (setq dir (file-name-as-directory (expand-file-name (pop rest) dir))))
              ((equal arg "-c") (pop rest))
              ((not (string-prefix-p "-" arg)) (setq command arg)))))
    (if (or (file-remote-p dir) (not (file-directory-p dir)) (neomoon-edit--trusted-p dir))
        (cons process-environment args)
      (let* ((n (string-to-number (or (getenv "GIT_CONFIG_COUNT") "0")))
             (env (cl-loop for (key . value) in neomoon-edit--git-quiet for i from n
                           append (list (format "GIT_CONFIG_KEY_%d=%s" i key) (format "GIT_CONFIG_VALUE_%d=%s" i value))))
             (named (and (not (member command '(nil "rev-parse" "config" "symbolic-ref" "version")))
                         (neomoon-edit--git-named (expand-file-name dir)))))
        (when (and named (not (member dir neomoon-edit--git-told)))
          (push dir neomoon-edit--git-told)
          (message "Git is off in %s, whose config runs commands (%s): M-x neomoon-edit-trust allows it"
                   (abbreviate-file-name dir) (string-join named ", ")))
        (cons (append (and named '("GIT_DIR=/dev/null"))
                      (list (format "GIT_CONFIG_COUNT=%d" (+ n (length neomoon-edit--git-quiet))))
                      env process-environment)
              (if (member command neomoon-edit--git-lookers)
                  (append (butlast args (length rest)) '("--ignore-submodules=dirty") rest)
                args))))))

(defun neomoon-edit--git-program-p (program)
  "Non-nil when PROGRAM is git."
  (and (stringp program) (equal (file-name-nondirectory program) "git")))

(defun neomoon-edit--git-process-file (fn program &optional infile buffer display &rest args)
  "Call FN, `process-file', with its arguments; guard git.
They are PROGRAM, INFILE, BUFFER, DISPLAY and ARGS."
  (let* ((run (if (neomoon-edit--git-program-p program) (neomoon-edit--git-guarded args) (cons process-environment args)))
         (process-environment (car run)))
    (apply fn program infile buffer display (cdr run))))

(defun neomoon-edit--git-make-process (fn &rest plist)
  "Call FN, `make-process', with PLIST; guard git."
  (let ((command (plist-get plist :command)))
    (if (not (neomoon-edit--git-program-p (car command))) (apply fn plist)
      (let* ((run (neomoon-edit--git-guarded (cdr command))) (process-environment (car run)))
        (apply fn (plist-put (copy-sequence plist) :command (cons (car command) (cdr run))))))))

(defun neomoon-edit-trust ()
  "Trust this project: its git config, its build code and its dev shell may run."
  (interactive)
  (let ((root (or (neomoon-edit--root) (file-name-as-directory (expand-file-name default-directory)))))
    (unless (neomoon-edit--trusted-p root)
      (unless (yes-or-no-p (format "Trust %s?  Its git config, its build code and its dev shell may run. " (abbreviate-file-name root)))
        (user-error "Not trusted"))
      (neomoon-edit--trust root))
    (message "Trusted %s" (abbreviate-file-name root))))

(defun neomoon-edit--guard-start ()
  "Guard the git that Emacs runs."
  (advice-add 'process-file :around #'neomoon-edit--git-process-file)
  (advice-add 'make-process :around #'neomoon-edit--git-make-process)
  (push (lambda () (advice-remove 'process-file #'neomoon-edit--git-process-file)
          (advice-remove 'make-process #'neomoon-edit--git-make-process))
        neomoon-edit--undo))


;;;; Git
;; Magit, and change marks beside the text (diff-hl): git runs in the background for these, at a save
;; or a revert, never at a typed character.

(transient-define-prefix neomoon-edit-git-menu ()
  "Git (SPC g), on the keys of Doom."
  ["Git"
   [("g" "Status" magit-status) ("G" "Status here" magit-status-here) ("/" "Dispatch: diff, log..." magit-dispatch)
    ("." "This file" magit-file-dispatch) ("cc" "Commit" magit-commit-create)]
   [("b" "Switch branch" magit-branch-checkout) ("B" "Who wrote this" magit-blame-addition)
    ("L" "Log of this file" magit-log-buffer-file) ("S" "Stage this file" magit-file-stage)
    ("U" "Unstage this file" magit-file-unstage) ("F" "Fetch" magit-fetch)]
   [("]" "Next change" diff-hl-next-hunk) ("[" "Previous change" diff-hl-previous-hunk) ("p" "Show this change" diff-hl-show-hunk)
    ("s" "Stage this change" diff-hl-stage-current-hunk) ("r" "Undo this change" diff-hl-revert-hunk)]])

(defun neomoon-edit-show-changes (repository &optional rev file)
  "Show in magit the commit or range REV of REPOSITORY, or its working tree.
REV is a commit or A..B.  Without REV it is the difference from HEAD, staged
or not.  With FILE, only what changed in it; when that is nothing, the last
commit that changed it."
  (let ((default-directory (file-name-as-directory (expand-file-name repository)))
        (files (and file (list (file-relative-name (file-truename file) (file-truename repository))))))
    (unless neomoon-edit--on (user-error "Code editing is off (C-c n E)"))
    (unless (file-directory-p default-directory) (user-error "No directory %s" repository))
    (neomoon-edit--git-check default-directory)
    (require 'magit)
    (when (and files (not rev) (magit-git-success "diff" "--quiet" "HEAD" "--" (car files)))
      (setq rev (or (magit-git-string "log" "-1" "--format=%H" "--" (car files))
                    (user-error "Git does not follow %s yet" (abbreviate-file-name file)))))
    (if (null rev) (magit-diff-working-tree "HEAD" nil files)
      (let ((ends (split-string rev "\\.\\.")))
        ;; a REV out of a transcript is not an option of git
        (dolist (end ends)
          (when (or (string-prefix-p "-" end) (not (magit-rev-verify-commit end))) (user-error "No commit %s here" end)))
        (pcase ends
          (`(,_) (magit-show-commit rev nil files))
          (`(,_ ,_) (magit-diff-range rev nil files))
          (_ (user-error "No range %s" rev)))))))

(defun neomoon-edit--git-check (dir)
  "Say why magit does not open in DIR, when its repository may not be run."
  (when-let* (((not (neomoon-edit--trusted-p dir))) (named (neomoon-edit--git-named (expand-file-name dir))))
    (user-error "Git is off here, the repository's config runs commands (%s): SPC c T trusts it" (string-join named ", "))))

(cl-defun neomoon-edit--magit-buffer (_mode _locked _bindings &key directory &allow-other-keys)
  "Refuse a magit view of DIRECTORY whose repository may not be run."
  (neomoon-edit--git-check (or directory default-directory)))

(defun neomoon-edit--git-start ()
  "Set magit and the change marks up, for the code buffers open already too."
  (unless (locate-library "magit") (error "Cannot open load file, magit"))
  (neomoon-edit--put 'magit-display-buffer-function #'magit-display-buffer-same-window-except-diff-v1)
  ;; a question at each look at a status; the buffers follow their files here anyway
  (neomoon-edit--put 'magit-save-repository-buffers nil)
  ;; agents run git in the same worktrees: reading the status takes no lock of the index
  (with-eval-after-load 'magit-git
    (when neomoon-edit--on
      (neomoon-edit--put 'magit-git-global-arguments (cons "--no-optional-locks" magit-git-global-arguments))))
  (with-eval-after-load 'magit-mode
    (when neomoon-edit--on
      (advice-add 'magit-setup-buffer-internal :before #'neomoon-edit--magit-buffer)
      (push (lambda () (advice-remove 'magit-setup-buffer-internal #'neomoon-edit--magit-buffer)) neomoon-edit--undo)))
  (neomoon-edit--hook 'magit-post-refresh-hook #'diff-hl-magit-post-refresh)
  (neomoon-edit--put 'diff-hl-update-async t)
  ;; the errors' marks move over, else they cover these
  (neomoon-edit--put 'flymake-fringe-indicator-position 'right-fringe)
  (neomoon-edit--hook 'neomoon-edit-code-mode-hook #'neomoon-edit--marks)
  (with-eval-after-load 'evil
    (evil-define-key* 'normal neomoon-edit-code-mode-map "]d" #'diff-hl-next-hunk "[d" #'diff-hl-previous-hunk))
  (dolist (b (buffer-list)) (with-current-buffer b (when neomoon-edit-code-mode (diff-hl-mode 1)))))

(defun neomoon-edit--marks ()
  "The change marks of a code buffer come and go with its mode."
  (diff-hl-mode (if neomoon-edit-code-mode 1 -1)))


;;;; On and off

(defun neomoon-edit--trust (root)
  "Add ROOT to `neomoon-edit-trusted' and keep the list."
  (neomoon-edit--trust-restore)         ; editing may be off: the kept list is not read over
  (push root neomoon-edit-trusted)
  (neomoon-file-write (neomoon-ui-file "trust") (prin1-to-string neomoon-edit-trusted)))

(defun neomoon-edit--trust-restore ()
  "Take the trusted directories kept from an earlier run."
  (let ((file (neomoon-ui-file "trust")))
    (when (file-readable-p file)
      (setq neomoon-edit-trusted (neomoon-source-cached file 'trust (lambda (text) (car (read-from-string text))))))))

(defun neomoon-edit--start ()
  "Turn every part on when `neomoon-edit' says so; one that fails stays off."
  (when (and neomoon-edit (not neomoon-edit--on))
    (setq neomoon-edit--on t)
    (neomoon-edit--trust-restore)
    (neomoon-edit--part 'git-guard nil #'neomoon-edit--guard-start)
    (neomoon-edit--part 'minibuffer '(vertico vertico-directory vertico-repeat vertico-sort orderless marginalia)
                        #'neomoon-edit--minibuffer-start)
    (neomoon-edit--part 'search '(consult embark embark-consult) #'neomoon-edit--search-start)
    (neomoon-edit--part 'completion '(corfu cape) #'neomoon-edit--complete-start)
    (neomoon-edit--part 'code '(autorevert hideshow) #'neomoon-edit--code-start)
    (neomoon-edit--part 'servers '(eglot flymake consult-xref consult-flymake) #'neomoon-edit--servers-start)
    (neomoon-edit--part 'git '(diff-hl diff-hl-show-hunk) #'neomoon-edit--git-start)))

(defun neomoon-edit--stop ()
  "Turn every part off and put back what they changed."
  (when neomoon-edit--on
    (setq neomoon-edit--on nil)
    (dolist (b (buffer-list))
      (with-current-buffer b (when neomoon-edit-code-mode (neomoon-edit-code-mode -1))))
    (while neomoon-edit--undo (funcall (pop neomoon-edit--undo)))))

(defun neomoon-edit--set-on (var on)
  "Set VAR, `neomoon-edit', to ON; once Neomoon runs, turn the parts on or off."
  (set-default var on)
  (when neomoon--started (if on (neomoon-edit--start) (neomoon-edit--stop))))

(defun neomoon-edit-toggle ()
  "Turn code editing on or off, now and at the next start."
  (interactive)
  (neomoon-settings-set 'neomoon-edit (not neomoon-edit))
  (message "Code editing %s" (if neomoon-edit "on" "off")))

(neomoon-app neomoon-edit
  :needs (files "edits host files")
  :commands ((neomoon-edit-toggle "E" "tools"))
  :points ((neomoon-start-hook . neomoon-edit--start)
           (neomoon-stop-hook . neomoon-edit--stop)
           (neomoon-preset-leader-functions . neomoon-edit--leader)))

(provide 'neomoon-edit)
;;; neomoon-edit.el ends here
