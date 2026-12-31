;;; neomoon-trial.el --- A worktree's version of a view beside today's -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; A developer's tool, loaded by `M-x neomoon-trial' and by nothing else.  It reads the
;; files of a view from a worktree with `read-symbol-shorthands', so that each name they
;; define gets `trial-' in front, and opens that second view beside today's on the same
;; session.  `neomoon-trial-reload' does it again after a change of the files,
;; `neomoon-trial-remove' takes all of it out.  It is on purpose no API entry: what the
;; editor loads is the user's to say, never an agent's.


;;;; Structure:

;; What the files register under names that are no symbols of theirs (API entries, the
;; Markdown functions, sources, apps, shader kinds) would replace today's: the tables are
;; bound to copies while the files run, and what the trial needs of them is given to its
;; view alone (`neomoon-trial--load').  What stays is known by its name, so one walk over
;; the hooks, the advice and the symbols removes it (`neomoon-trial--clear').

;;; Code:

(require 'cl-lib)
(require 'nadvice)
(require 'seq)
(require 'neomoon)
(require 'neomoon-core)
(require 'neomoon-frame)
(require 'neomoon-live)
(require 'neomoon-view)

(defconst neomoon-trial-apps
  '((transcript :files "neomoon-\\(?:transcript\\|embed\\)" :open neomoon-transcript-open :tables (neomoon-transcript-kinds)
                :prefixes ("neomoon-transcript" "neomoon-embed" "transcript" "catchup")))
  "What can be tried, by the name of its view.
:files matches its files under apps/, :prefixes are those of every name they
define, :open opens the view for a role and :tables are the alists in which
other apps register something for it.")

(defconst neomoon-trial--re
  (concat "\\`trial-" (regexp-opt (mapcan (lambda (a) (copy-sequence (plist-get (cdr a) :prefixes))) neomoon-trial-apps)))
  "Matches the names of a trial.")

(defvar neomoon-trial--now nil "What is tried: (WORKTREE . VIEW), or nil.")

(defun neomoon-trial--name (symbol)
  "The trial's name for SYMBOL."
  (intern (concat "trial-" (symbol-name symbol))))

(defun neomoon-trial--today (symbol)
  "Today's name for SYMBOL, a name of the trial."
  (intern (string-remove-prefix "trial-" (symbol-name symbol))))

(defun neomoon-trial--p (x)
  "Whether X, or the first element of the list X, is a name of the trial."
  (let ((s (if (consp x) (car x) x))) (and s (symbolp s) (string-match-p neomoon-trial--re (symbol-name s)))))


;;;; Load

(defun neomoon-trial--forms (file prefixes)
  "The forms of FILE, its names with PREFIXES read as the trial's.
An Emacs that did not rename them, or a file cut short, is an error here,
before anything of it runs."
  (let ((forms (let ((read-symbol-shorthands (mapcar (lambda (p) (cons p (concat "trial-" p))) prefixes)))
                 (neomoon-source-forms file))))
    (unless (member `(provide ',(neomoon-trial--name (intern (file-name-base file)))) forms)
      (error "%s does not read to its end under the trial's names" (file-name-nondirectory file)))
    forms))

(defun neomoon-trial--wrapped (fn today)
  "FN with the wrappers other apps have put around the function TODAY."
  (advice-function-mapc (lambda (wrapper props) (add-function :around (var fn) wrapper props)) today)
  fn)

(defun neomoon-trial--wire (apps tables)
  "Give the trial what the start gives today's version.
Of the points of APPS, its app forms, only its own and the setup (its keys)
are used: the others would act for today's view.  What other apps have on
today's hooks and in today's TABLES it gets too."
  (pcase-dolist (`(,_ . ,props) apps)
    (dolist (hook (plist-get props :offers))
      (let ((today (neomoon-trial--today hook)))
        (dolist (fn (reverse (and (boundp today) (default-value today))))
          (unless (fboundp (neomoon-trial--name fn)) (add-hook hook fn)))))
    (pcase-dolist (`(,hook . ,fn) (plist-get props :points))
      (cond ((neomoon-trial--p hook) (add-hook hook fn))
            ((eq hook 'neomoon-setup-hook) (funcall fn)))))
  (dolist (table tables)
    (let* ((name (neomoon-trial--name table)) (mine (symbol-value name)))
      (set name (append mine (seq-remove (lambda (e) (assq (car e) mine)) (symbol-value table)))))))

(defun neomoon-trial--settings (forms)
  "Give the settings FORMS define the values the user has chosen for today's."
  (dolist (var (mapcar #'cadr (seq-filter (lambda (f) (eq (car f) 'defcustom)) forms)))
    (when-let* ((today (neomoon-trial--today var)) (standard (get today 'standard-value))
                ((not (equal (default-value today) (eval (car standard) t)))))
      (set-default var (default-value today)))))

(defun neomoon-trial--load (dir view)
  "Define the second VIEW from the files of the worktree DIR."
  (let* ((app (alist-get view neomoon-trial-apps))
         (names '(neomoon-md-link-function neomoon-md-fence-function neomoon-md-image-function))
         (today (mapcar #'symbol-value names))
         (files (directory-files (expand-file-name "container/emacs-next/apps" dir) t
                                 (concat "\\`" (plist-get app :files) ".*\\.el\\'")))
         (forms (mapcan (lambda (f) (neomoon-trial--forms f (plist-get app :prefixes))) (neomoon-reload-order files)))
         drawers)
    ;; what is registered in these stays here: they are copies, and today's come back with the end of the `let'
    (cl-progv names today
      (let ((neomoon-api-entries (copy-alist neomoon-api-entries)) (neomoon-source--defs (copy-alist neomoon-source--defs))
            (neomoon-fx--binds (copy-alist neomoon-fx--binds)) (neomoon-fx--kinds-more (copy-alist neomoon-fx--kinds-more))
            (neomoon-fx--on nil)   ; a kind that changed would have the shader built again
            (neomoon-apps--table nil) (neomoon--started nil)   ; an app is noted and not wired
            (after-load-alist (mapcar #'copy-sequence after-load-alist)) (abbrev-table-name-list abbrev-table-name-list)
            (custom-current-group-alist nil) (current-load-list nil))
        (dolist (form forms) (eval (macroexpand-all form) t))
        (neomoon-trial--settings forms)
        (neomoon-trial--wire (reverse neomoon-apps--table) (plist-get app :tables))
        (setq drawers (cl-mapcar #'neomoon-trial--wrapped (mapcar #'symbol-value names) today))))
    (put 'neomoon 'custom-group (seq-remove #'neomoon-trial--p (get 'neomoon 'custom-group)))   ; not in Settings
    (dolist (name (seq-filter #'neomoon-trial--p (neomoon-view-names)))
      (put name 'neomoon-view-bare-title nil)   ; its header says that it is the trial
      (let* ((def (gethash name neomoon-view--defs)) (draw (neomoon-view--def-draw def)))
        (setf (neomoon-view--def-draw def) (lambda (data arg) (cl-progv names drawers (funcall draw data arg))))))))

(defun neomoon-trial--show (view)
  "Open the second VIEW right of the main window, on the session shown there."
  (let* ((main (or (neomoon-region--main-window) (selected-window))) (buf (window-buffer main))
         (role (or (and (eq (neomoon-view-name buf) view) (buffer-local-value 'neomoon-view-arg buf)) (neomoon-focus-role)))
         (trial (funcall (neomoon-trial--name (plist-get (alist-get view neomoon-trial-apps) :open)) role))
         (window (split-window main nil 'right)))
    (set-window-parameter window 'neomoon-trial t)
    (set-window-buffer window trial)
    (neomoon-view-mark-dirty trial)   ; it was drawn before it had a width
    (neomoon-view-flush)))


;;;; Remove

(defun neomoon-trial--of (hook)
  "The trial's functions in the value HOOK of a hook."
  (and (proper-list-p hook) (seq-filter #'neomoon-trial--p hook)))

(defun neomoon-trial--clear ()
  "Take everything of the trial out of the editor."
  (dolist (window (mapcan (lambda (f) (window-list f 'no-minibuf)) (frame-list)))
    (when (window-parameter window 'neomoon-trial) (ignore-errors (delete-window window))))
  (dolist (buf (buffer-list))
    (when (or (neomoon-trial--p (buffer-local-value 'major-mode buf)) (neomoon-trial--p (neomoon-view-name buf))) (kill-buffer buf)))
  (dolist (name (hash-table-keys neomoon-sched--pending)) (when (neomoon-trial--p name) (neomoon-sched-cancel name)))
  (dolist (table (list neomoon-view--defs neomoon-sched--failed))
    (dolist (name (hash-table-keys table)) (when (neomoon-trial--p name) (remhash name table))))
  (setq features (seq-remove #'neomoon-trial--p features))
  (let (names hooks)
    (mapatoms (lambda (s)
                (cond ((neomoon-trial--p s) (push s names))
                      ((string-match-p "-\\(?:hook\\|functions\\)\\'" (symbol-name s)) (push s hooks)))
                (when (fboundp s) (advice-mapc (lambda (f _) (when (neomoon-trial--p f) (advice-remove s f))) s))))
    (dolist (hook hooks)
      (dolist (fn (and (default-boundp hook) (neomoon-trial--of (default-value hook)))) (remove-hook hook fn)))
    (dolist (buf (buffer-list))
      (with-current-buffer buf
        (dolist (hook hooks)
          (dolist (fn (and (local-variable-p hook) (neomoon-trial--of (symbol-value hook)))) (remove-hook hook fn t)))))
    ;; not unbound: an answer on its way still finds its function, and no one else does
    (dolist (s names) (unintern s obarray))))


;;;; Commands

(defun neomoon-trial--ask ()
  "Ask for what to try: (WORKTREE . VIEW)."
  (let* ((found (mapcar (lambda (d) (cons (file-name-nondirectory (directory-file-name (file-name-directory d))) d))
                        (file-expand-wildcards (neomoon-root-file "operator/*/neomoon"))))
         (pick (completing-read "Worktree (or a directory): " found))
         (views (mapcar #'car neomoon-trial-apps)))
    (cons (or (cdr (assoc pick found)) (expand-file-name pick))
          (if (cdr views) (intern (completing-read "View: " views nil t)) (car views)))))

(defun neomoon-trial-load (&optional what)
  "Open the version of a view that a worktree has beside today's.
WHAT is (WORKTREE . VIEW); without it the user is asked.  One is tried at a
time, and the worktree is only read."
  (interactive)
  (when (neomoon-reload-stable-p) (user-error "Not on the stable slot: try it on the one with live code"))
  (let ((what (or what (neomoon-trial--ask))))
    (neomoon-trial--clear)
    (setq neomoon-trial--now what)
    (condition-case err
        (progn (neomoon-trial--load (car what) (cdr what)) (neomoon-trial--show (cdr what)))
      (error (neomoon-trial--clear)
             (user-error "No trial: %s (neomoon-trial-reload tries again)" (error-message-string err))))
    (message "Trial of %s: neomoon-trial-reload, neomoon-trial-remove" (abbreviate-file-name (car what)))))

(defun neomoon-trial-reload ()
  "Load the files of the trial again and open it anew."
  (interactive)
  (neomoon-trial-load (or neomoon-trial--now (user-error "Nothing is tried: M-x neomoon-trial"))))

(defun neomoon-trial-remove ()
  "Take the trial out: its window, buffers, functions, hooks and jobs."
  (interactive)
  (neomoon-trial--clear)
  (setq neomoon-trial--now nil)
  (neomoon-region-update))   ; where the main window showed it

(provide 'neomoon-trial)
;;; neomoon-trial.el ends here
