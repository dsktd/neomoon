;;; neomoon-edit.el --- Code editing: completion, search, code buffers -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "30.1"))
;; Version: 0.1.0
;; Keywords: convenience, languages
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; Editing code in the same Emacs the agents' work is read in, with the
;; ergonomics of a Doom Emacs.  It composes known packages and owns none of
;; their work: vertico, orderless and marginalia in the minibuffer, consult for
;; buffers, lines and text in the project, corfu and cape in the text.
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


;;;; Usage:

;; SPC / searches the project, SPC s opens the search menu, SPC , and SPC b b
;; switch buffers, SPC ' brings the last minibuffer back.  In the minibuffer C-j
;; and C-k move.  In a code buffer completion opens while you type: C-j, C-k or
;; TAB move, RET takes, C-SPC asks for it; C-. acts on the thing at point.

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
(defvar cape-dabbrev-buffer-function)
(defvar consult-preview-key)
(defvar corfu-auto) (defvar corfu-auto-delay) (defvar corfu-auto-prefix) (defvar corfu-cycle) (defvar corfu-map)
(defvar corfu-preselect)
(defvar display-line-numbers-type)
(defvar orderless-matching-styles)
(defvar savehist-additional-variables)
(defvar treesit-auto-install-grammar)
(defvar vertico-cycle) (defvar vertico-map) (defvar vertico-preselect) (defvar vertico-sort-function)
(declare-function cape-dabbrev "ext:cape")
(declare-function cape-file "ext:cape")
(declare-function consult-buffer "ext:consult")
(declare-function consult-ripgrep "ext:consult")
(declare-function corfu-mode "ext:corfu")
(declare-function embark-act "ext:embark")
(declare-function evil-define-key* "ext:evil-core")
(declare-function evil-normalize-keymaps "ext:evil-core")
(declare-function marginalia-mode "ext:marginalia")
(declare-function vertico-mode "ext:vertico")
(declare-function vertico-repeat-save "ext:vertico-repeat")
(declare-function vertico-sort-history-length-alpha "ext:vertico-sort")


;;;; Customization

(defgroup neomoon-edit nil "Code editing." :group 'neomoon :prefix "neomoon-edit-")

(defcustom neomoon-edit nil
  "Whether this editor has its code editing: completion, search, code buffers."
  :type 'boolean :group 'neomoon-edit
  :initialize #'custom-initialize-default :set #'neomoon-edit--set-on)

(defcustom neomoon-edit-modes '(prog-mode conf-mode yaml-ts-mode toml-ts-mode json-ts-mode markdown-mode markdown-ts-mode)
  "The major modes, or their parents, whose file buffers are code buffers."
  :type '(repeat symbol) :group 'neomoon-edit)

(defcustom neomoon-edit-line-numbers 'relative
  "The line numbers of a code buffer, as `display-line-numbers-type'; nil for none."
  :type '(choice (const relative) (const visual) (const :tag "Absolute" t) (const :tag "None" nil))
  :group 'neomoon-edit)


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
   [("p" "Text in the project" consult-ripgrep) ("r" "Ripgrep" consult-ripgrep)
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
                    completion-styles '(orderless basic))
        (auto-revert-mode 1)
        (when neomoon-edit-line-numbers
          (setq-local display-line-numbers-type neomoon-edit-line-numbers)
          (display-line-numbers-mode 1))
        (when (derived-mode-p 'prog-mode) (electric-pair-local-mode 1) (hs-minor-mode 1))
        (when (featurep 'corfu)
          (setq-local corfu-auto (and (derived-mode-p 'prog-mode 'conf-mode 'yaml-ts-mode 'toml-ts-mode) t))
          (corfu-mode 1))
        (when (featurep 'cape)
          (add-hook 'completion-at-point-functions #'cape-file 90 t)
          (add-hook 'completion-at-point-functions #'cape-dabbrev 95 t)))
    (when (featurep 'corfu) (corfu-mode -1))
    (remove-hook 'completion-at-point-functions #'cape-file t)
    (remove-hook 'completion-at-point-functions #'cape-dabbrev t)
    (when neomoon-edit-line-numbers (display-line-numbers-mode -1))
    (when (derived-mode-p 'prog-mode) (electric-pair-local-mode -1) (hs-minor-mode -1))
    (mapc #'kill-local-variable '(create-lockfiles backup-inhibited completion-styles display-line-numbers-type corfu-auto)))
  (when (bound-and-true-p evil-local-mode) (evil-normalize-keymaps)))

(defun neomoon-edit--code-maybe ()
  "Make this buffer a code buffer when it is one."
  (when (and neomoon-edit--on (neomoon-edit-code-p)) (neomoon-edit-code-mode 1)))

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


;;;; On and off

(defun neomoon-edit--start ()
  "Turn every part on when `neomoon-edit' says so; one that fails stays off."
  (when (and neomoon-edit (not neomoon-edit--on))
    (setq neomoon-edit--on t)
    (neomoon-edit--part 'minibuffer '(vertico vertico-directory vertico-repeat vertico-sort orderless marginalia)
                        #'neomoon-edit--minibuffer-start)
    (neomoon-edit--part 'search '(consult embark embark-consult) #'neomoon-edit--search-start)
    (neomoon-edit--part 'completion '(corfu cape) #'neomoon-edit--complete-start)
    (neomoon-edit--part 'code '(autorevert hideshow) #'neomoon-edit--code-start)))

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
