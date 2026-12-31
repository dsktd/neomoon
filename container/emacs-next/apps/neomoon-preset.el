;;; neomoon-preset.el --- The default workspace: evil and the SPC leader, role tabs, plan, notes, history -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; What makes the default workspace the user's own, and no part of the framework
;; (MISSION 1: presets compose parts): Evil turned on at start when it is installed,
;; SPC as the leader in its states with the menus of buffers, windows, files and
;; toggles, gt and gT stepping the tabs, a tab bar with one tab per role, the plan
;; view beside a plan document, a note capture window, the recent files and the
;; minibuffer history saved while Emacs runs.  The command table they use is core's
;; (`neomoon-keys').  Terms: see neomoon.el.


;;;; Structure:

;; Six apps, one `neomoon-app' form each, so each switches off alone; :was names the id
;; role tabs, plan and notes had (`nm-role-tabs', `nm-plan', `nm-notes'; the
;; notes need host files, so a remote client does not start them).  An app puts
;; rows of its own in the leader menu with `neomoon-preset-leader-functions'.  The preset
;; itself, `neomoon-preset', is evil, the leader menus and the winner mode, all put
;; at `neomoon-start-hook'.  The role tabs also take
;; gt and gT (`neomoon-preset-step-function') and the mouse's back and forward
;; buttons; the mouse buttons are not on the phone.

;; `neomoon-preset-evil' (t): turn Evil on (with evil-collection) when it is
;; installed.  `neomoon-preset-role-tab-attention' is the face of the tab of a role
;; that waits on the user.  The old `neomoon-keys-evil' still works.


;;;; Usage:

;; SPC (in Evil) opens the leader menu: SPC the buffer's own action (a transcript's reply) or a project file, b buffers, w windows, f files, t toggles, h help, n
;; the command table, T tools, W the work region, z focus, o the next tab.  `neomoon-preset-plan-toggle'
;; (SPC t p) puts the plan document in main and the transcript beside it;
;; `neomoon-preset-notes-capture' (SPC n) opens a window at the bottom of the frame,
;; C-c C-c files the note, C-c C-k throws it away.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'dired)
(require 'ibuffer)
(require 'recentf)
(require 'savehist)
(require 'transient)
(require 'windmove)
(setq windmove-allow-all-windows t)   ; C-w hjkl reach every region, the compose box too; at load, so a promote sets it
(require 'winner)
(require 'neomoon)
(require 'neomoon-core)
(require 'neomoon-view)
(require 'neomoon-frame)
(require 'neomoon-board)
(require 'neomoon-transcript)

(defvar tab-bar-format)
(defvar tab-bar-map)
(declare-function tab-bar-mode "tab-bar")
(declare-function tab-bar--event-to-item "tab-bar")
(declare-function evil-insert-state "evil-states")


;;;; Customization

(defgroup neomoon-preset nil "The default workspace."
  :group 'neomoon :prefix "neomoon-preset-")      

(defcustom neomoon-preset-evil t "Turn evil on (with evil-collection) when it is installed."
  :type 'boolean :group 'neomoon-preset
  :initialize #'custom-initialize-default :set #'neomoon-preset--evil-set)

;; The tab bar's look: padding and height in the settings, icons from one set.
(defmacro neomoon-preset--tab-option (name default doc type)
  "Define the setting NAME, redrawing the tab bar when it is set."
  `(defcustom ,name ,default ,doc :type ,type :group 'neomoon-preset
     :set (lambda (s v) (set-default s v) (force-mode-line-update t))))

(neomoon-preset--tab-option neomoon-preset-tab-padding 2 "Spaces each side of a tab's text." 'natnum)
(neomoon-preset--tab-option neomoon-preset-tab-height 5 "Pixels above and below a tab." 'natnum)
(neomoon-preset--tab-option
 neomoon-preset-tab-icons 'auto
 "Where a role tab's icon comes from: `auto' (nerd-icons when installed, else
SVG on a graphic frame, else plain glyphs), `nerd', `svg', `glyph' or nil."
 '(choice (const auto) (const nerd) (const svg) (const glyph) (const :tag "None" nil)))

(defconst neomoon-preset-tab-icon-table
  '(("manager" "nf-md-account_tie" "◆" "M12 4a4 4 0 1 0 0 8a4 4 0 1 0 0-8M4 20c0-4 4-6 8-6s8 2 8 6")
    ("mechanic" "nf-md-wrench" "✱" "M14 6a4 4 0 0 0 5 5l-9 9a2 2 0 0 1-3-3l9-9")
    ("scout" "nf-md-magnify" "◎" "M10 4a6 6 0 1 0 0 12a6 6 0 1 0 0-12M15 15l5 5")
    ("planner" "nf-md-clipboard_text" "▤" "M6 5h12v16H6zM9 3h6v4H9zM9 12h6M9 16h6")
    (t "nf-md-robot" "●" "M5 8h14v10H5zM12 4v4M9 12v2M15 12v2"))
  "A role tab's icon: (ROLE NERD-ICON-NAME GLYPH SVG-PATH); t is every other role.
The path is drawn as a line icon on a 24 by 24 grid.")

(defface neomoon-preset-role-tab-attention '((t :inherit (bold neomoon-pending)))
  "The tab of a role that waits on the user." :group 'neomoon-preset)


;;;; Evil
;; Evil on at start, SPC and gt/gT in its states, the quiet digraph prompt.

(defvar evil-want-keybinding) (defvar evil-want-integration)
(defvar evil-undo-system) (defvar evil-want-C-u-scroll)


(defvar neomoon-preset-step-function #'neomoon-preset--region-step
  "Called with 1 (gt) or -1 (gT) by the tab keys; an app may replace it.")

(defun neomoon-preset--region-step (n)
  "Step the region tab forward on gt; there is no way back."
  (when (> n 0) (neomoon-region-next)))

(defun neomoon-preset-tab-next () "Step to the next tab." (interactive) (funcall neomoon-preset-step-function 1))
(defun neomoon-preset-tab-prev () "Step to the previous tab." (interactive) (funcall neomoon-preset-step-function -1))

(defvar-keymap neomoon-preset-evil-map :doc "SPC and gt/gT for evil, as an intercept map.")
(define-minor-mode neomoon-preset-evil-mode
  "Holds `neomoon-preset-evil-map' active everywhere."
  :global t :group 'neomoon :keymap neomoon-preset-evil-map)

(defun neomoon-preset-evil-install ()
  "Make SPC the leader and gt the tab key in evil's normal, motion, visual states."
  (when (featurep 'evil)
    (with-no-warnings
      (dolist (state '(normal motion visual))
        (when (evil-state-p state)
          (evil-define-key* state neomoon-preset-evil-map
            (kbd "SPC") #'neomoon-preset-leader-menu (kbd "gt") #'neomoon-preset-tab-next
            (kbd "gT") #'neomoon-preset-tab-prev)
          (evil-make-intercept-map neomoon-preset-evil-map state t))))
    (neomoon-preset-evil-mode 1)
    ;; C-w o / C-x 1 keep the side windows; C-w = restores their sizes
    (dolist (k '(("o" . neomoon-region-only) ("=" . neomoon-region-balance)))
      (keymap-set (symbol-value 'evil-window-map) (car k) (cdr k)))
    (keymap-global-set "C-x 1" #'neomoon-region-only)))

(defun neomoon-preset--evil-start ()
  "Turn evil on or off as `neomoon-preset-evil' says, on only where it is
installed and never in batch, and give it the leader.  A remote waits for the
desktop's look, which carries the setting, so evil never shows before it."
  (with-eval-after-load 'evil
    (advice-add 'evil-read-digraph-char-with-overlay :around #'neomoon-preset--digraph-quiet))
  (cond ((not neomoon-preset-evil) (when (bound-and-true-p evil-mode) (with-no-warnings (evil-mode -1))))
        ((and (neomoon-source-relayed-p "look") (not (neomoon-get "look"))))
        ((or noninteractive (bound-and-true-p evil-mode) (not (locate-library "evil"))))
        ((featurep 'evil) (with-no-warnings (evil-mode 1)))
        (t (setq evil-want-keybinding nil evil-want-integration t
                 evil-undo-system 'undo-redo evil-want-C-u-scroll t)
           (require 'evil)
           (with-no-warnings (evil-mode 1))
           (when (require 'evil-collection nil t)
             (with-no-warnings (evil-collection-init)))))
  (neomoon-preset-evil-install))

(defun neomoon-preset--evil-set (var on)
  "Set VAR, `neomoon-preset-evil', to ON; once Neomoon runs, turn evil on or off.
The settings page and a remote's copy of the desktop's look set it so."
  (set-default var on)
  (when neomoon--started (neomoon-preset--evil-start)))

(defun neomoon-preset--digraph-quiet (fn &rest args)
  "Call FN with ARGS; a mouse event in the digraph prompt is a quiet quit."
  (condition-case err
      (apply fn args)
    (wrong-type-argument
     (if (and (eq (nth 1 err) 'characterp) (consp (nth 2 err)))
         (signal 'quit nil)
       (signal (car err) (cdr err))))))


;;;; Leader
;; Doom's menus for the keys the user uses (b, w, t, f, h), as transients.

(defvar neomoon-preset-leader-functions nil
  "Functions that each return rows of the leader menu, (KEY LABEL COMMAND)...
They are asked whenever the menu opens: an app that is off returns nil.")

(defun neomoon-preset--leader-suffixes (_)
  "The leader menu's rows of the apps, from `neomoon-preset-leader-functions'."
  (transient-parse-suffixes 'neomoon-preset-leader-menu
                            (mapcan (lambda (f) (copy-sequence (funcall f))) neomoon-preset-leader-functions)))

(defun neomoon-preset-switch-buffer ()
  "Switch to a buffer, with the command an app put in place of the plain one."
  (interactive)
  (call-interactively (or (command-remapping 'switch-to-buffer) #'switch-to-buffer)))

(transient-define-prefix neomoon-preset-buffer-menu ()
  "Buffers (SPC b)."
  ["Buffer"
   [("b" "Switch" neomoon-preset-switch-buffer) ("l" "Last" mode-line-other-buffer)
    ("n" "Next" next-buffer) ("p" "Previous" previous-buffer)]
   [("k" "Kill" kill-current-buffer) ("s" "Save" save-buffer)
    ("r" "Revert" revert-buffer) ("i" "List" ibuffer)]])

(transient-define-prefix neomoon-preset-window-menu ()
  "Windows (SPC w)."
  ["Window"
   [("h" "Left" windmove-left) ("j" "Down" windmove-down)
    ("k" "Up" windmove-up) ("l" "Right" windmove-right) ("w" "Next" other-window)]
   [("v" "Split right" split-window-right) ("s" "Split below" split-window-below)
    ("d" "Close window" delete-window) ("=" "Balance" balance-windows)]
   [("e" "View of this window" neomoon-region-pick) ("m" "Focus toggle" neomoon-region-focus-toggle)
    ("o" "Next tab" neomoon-region-next) ("u" "Undo" winner-undo)]])

(transient-define-prefix neomoon-preset-toggle-menu ()
  "Toggle (SPC t)."
  ["Toggle"
   [("l" "Line numbers" display-line-numbers-mode) ("w" "Visual lines" visual-line-mode)
    ("r" "Read only" read-only-mode) ("f" "Focus" neomoon-region-focus-toggle)]])

(transient-define-prefix neomoon-preset-file-menu ()
  "Files (SPC f)."
  ["File"
   [("f" "Find file" find-file) ("r" "Recent" recentf-open) ("d" "Directory" dired)]
   [("s" "Save" save-buffer) ("S" "Save as" write-file)]])

(transient-define-prefix neomoon-preset-help-menu ()
  "Help (SPC h), Doom's: what a key, command, variable or mode does."
  ["Help"
   [("k" "Key" describe-key) ("f" "Function" describe-function) ("v" "Variable" describe-variable)]
   [("m" "Mode and its keys" describe-mode) ("b" "All bindings" describe-bindings) ("w" "Where is" where-is)]
   [("F" "Face" describe-face) ("n" "Neomoon commands" neomoon-keys-menu) ("i" "Manual" info)]])

(defun neomoon-preset-space ()
  "The buffer's own SPC SPC (its key <neomoon-space>), else find a project file."
  (interactive)
  (call-interactively (or (key-binding [neomoon-space]) (if (project-current) #'project-find-file #'find-file))))

(transient-define-prefix neomoon-preset-leader-menu ()
  "The leader menu (SPC)."
  [["Go" ("SPC" "Reply or find file" neomoon-preset-space) ("." "Find file" find-file) ("," "Switch buffer" neomoon-preset-switch-buffer)
    (":" "M-x" execute-extended-command) (";" "Eval" eval-expression)]
   ["Menus" ("b" "+buffer" neomoon-preset-buffer-menu) ("w" "+window" neomoon-preset-window-menu)
    ("f" "+file" neomoon-preset-file-menu) ("t" "+toggle" neomoon-preset-toggle-menu)
    ("h" "+help" neomoon-preset-help-menu)]
   ["Neomoon" ("n" "Commands" neomoon-keys-menu) ("T" "Tools" neomoon-keys-tools)
    ("r" "Role" neomoon-preset-role-pick) ("W" "Work" neomoon-region-work) ("z" "Focus" neomoon-region-focus-toggle) ("o" "Next tab" neomoon-region-next)]
   [:class transient-column :setup-children neomoon-preset--leader-suffixes]])


;;;; History
;; Recent files and minibuffer history, saved while Emacs runs.

(defconst neomoon-preset-history-interval 30 "Seconds between two saves of the history.")

(defun neomoon-preset-history-save ()
  "Save the recent files and the minibuffer history, then queue the next save."
  (let ((inhibit-message t))
    (when recentf-mode (recentf-save-list))
    (when savehist-mode (savehist-autosave)))
  (neomoon-defer #'neomoon-preset-history-save neomoon-preset-history-interval 'history-save))

(defun neomoon-preset-history-start ()
  "Turn `recentf-mode' and `savehist-mode' on and start saving them."
  (recentf-mode 1)
  (savehist-mode 1)
  (neomoon-defer #'neomoon-preset-history-save neomoon-preset-history-interval 'history-save))


;;;; Role tabs
;; One tab per role in the frame's tab bar; the phone has none, so the strip names the role (12-13).


(defvar neomoon-preset--role-tabs-sig nil "The tab states last drawn, to redraw only on a change.")

(defun neomoon-preset--role-mark (role)
  "ROLE's state on its tab and strip piece: asking, busy or nothing."
  (let ((key (concat "session/" role)))
    (cond ((or (equal (neomoon-get key 'session 'state) "waiting")
               (seq-some (lambda (p) (equal (alist-get 'state p) "asked")) (neomoon-get key 'permissions)))
           " !")
          ((equal (neomoon-get key 'session 'state) "running") (concat " " (neomoon-transcript-busy-mark)))
          (t ""))))

(defun neomoon-preset--busy-colour (s)
  "S with its activity mark in the busy colour, over the face of the whole piece."
  (when-let* ((i (text-property-any 0 (length s) 'neomoon-busy t s)))
    (add-face-text-property i (1+ i) (car (get-text-property 0 'face (neomoon-transcript-busy-mark))) nil s))
  s)

(defun neomoon-preset--role-tabs-state (role)
  "(MARK UNREAD ATTENTION OFF) of ROLE: waiting, working, the unread replies.
OFF: it is on another host, which does not answer; its last state says nothing."
  (let ((mark (neomoon-preset--role-mark role)))
    (if (and (neomoon-role-host role) (not (eq (neomoon-get (concat "ui/shim/" role) 'state) 'live)))
        (list "" (neomoon-transcript-catchup-count role) nil t)
      (list mark (neomoon-transcript-catchup-count role) (equal mark " !") nil))))

(defun neomoon-preset-role-frame (role)
  "The other frame that shows ROLE, if any."
  (seq-find (lambda (f) (and (not (eq f (selected-frame))) (equal role (frame-parameter f 'neomoon-role))))
            (frame-list)))

(declare-function nerd-icons-mdicon "nerd-icons")

(defvar neomoon-preset--tab-images (make-hash-table :test #'equal) "Tab icon images by (PATH COLOUR HEIGHT).")

(defun neomoon-preset--tab-svg (path colour)
  "A space showing PATH as a line icon in COLOUR, as tall as a line; cached."
  (let* ((h (default-font-height)) (key (list path colour h)))
    (propertize " " 'display
                (or (gethash key neomoon-preset--tab-images)
                    (puthash key (create-image
                                  (format "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' fill='none' stroke='%s' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'><path d='%s'/></svg>"
                                          colour path)
                                  'svg t :height h :ascent 'center)
                             neomoon-preset--tab-images)))))

(defun neomoon-preset-tab-icon (role &optional colour)
  "ROLE's tab icon per `neomoon-preset-tab-icons' (SVG in COLOUR), or nil."
  (when-let* ((row (or (assoc (neomoon-role-key role) neomoon-preset-tab-icon-table) (assq t neomoon-preset-tab-icon-table)))
              (set neomoon-preset-tab-icons))
    (or (and (memq set '(auto nerd)) (display-graphic-p) (require 'nerd-icons nil t)
             (ignore-errors (let ((icon (nerd-icons-mdicon (nth 1 row))))
                              (and (stringp icon) (not (string-empty-p icon)) icon))))
        (and (memq set '(auto svg)) (display-graphic-p) (image-type-available-p 'svg)
             (neomoon-preset--tab-svg (nth 3 row) (or colour "#a3a9b3")))
        (and (memq set '(auto glyph)) (nth 2 row)))))

(defun neomoon-preset--tab-face (faces)
  "FACES with `neomoon-preset-tab-height' of padding, a box as the ground."
  (append faces (list `(:box (:line-width (0 . ,neomoon-preset-tab-height) :color ,(neomoon-theme-color 'bg))))))

(defun neomoon-preset--role-tabs-item (role current)
  "The tab bar item of ROLE; CURRENT is the role in focus.
That one has a line in the role's colour; the others are plain (the user,
12-27).  The attention colour is for a question, and for the unread count."
  (pcase-let* ((`(,mark ,unread ,waiting ,off) (neomoon-preset--role-tabs-state role))
               (here (equal role current))
               (colour (cond (waiting (face-foreground 'neomoon-preset-role-tab-attention nil t))
                             ((and here (not off)) (neomoon-role-colour role)) (t (neomoon-theme-color 'dim))))
               (pad (make-string neomoon-preset-tab-padding ?\s))
               (icon (neomoon-preset-tab-icon role colour))
               (text (concat pad (and icon (concat (propertize icon 'face `(:foreground ,colour)) " "))
                             (propertize (neomoon-role-name role) 'face (and here `(:underline (:color ,colour :position t)))) mark
                             (and (> unread 0) (propertize (format " %d" unread) 'face 'neomoon-preset-role-tab-attention))
                             (if (neomoon-preset-role-frame role) " ⧉") pad)))
    (dolist (face (neomoon-preset--tab-face (append (and waiting '(neomoon-preset-role-tab-attention)) (list (if here 'tab-bar-tab 'tab-bar-tab-inactive)))))
      (add-face-text-property 0 (length text) face t text))
    `(,(intern (concat "neomoon-role-" role)) menu-item
      ,(neomoon-preset--busy-colour text)
      ,(lambda () (interactive) (neomoon-preset-role-show role))
      :help ,(concat "Show " (neomoon-role-name role) (and-let* ((host (neomoon-role-host role))) (concat " on " host))
                     (and off (format ": %s" (or (neomoon-get (concat "ui/shim/" role) 'text) "not connected")))))))

(defvar neomoon-preset-tab-bar-format '(neomoon-preset-role-tabs-format tab-bar-format-align-right neomoon-preset-slot-tab)
  "What the tab bar shows, as `tab-bar-format'; an app may add to it.")

(defun neomoon-preset-tab-bar-install (&rest _)
  "Fill the tab bar: a tab per role, the slot's name at the right end.
Emacs's own tab, which names the current buffer, is not there (the user,
12-26).  A reload does it again."
  (when (bound-and-true-p tab-bar-mode)
    (setq tab-bar-format neomoon-preset-tab-bar-format)))

(add-hook 'neomoon-reload-functions #'neomoon-preset-tab-bar-install)

;; The machine, beside the slot's name: the tab bar tells what holds for the whole host.  Nothing
;; while it is fine, else the most pressing thing alone (the user, 12-28).
(defconst neomoon-preset-machine-memory 5 "The GB of memory below which it is low: a build needs as many.")
(defconst neomoon-preset-machine-disk 100 "The GB of disk below which it is low, as for the governor.")
(defconst neomoon-preset-machine-load '(40 . 25)
  "Percent of the processors: a job is told from the first, until under the second.")
(defvar neomoon-preset--machine-cpu nil "The processors' time at the last look, (BUSY . ALL).")

(defun neomoon-preset--machine-load ()
  "The percent of the processors in use since the last look, or nil at the first.
The load average is no measure: 8 of 32 at rest, 11 in a build on 21."
  (let* ((times (mapcar #'string-to-number (seq-subseq (split-string (neomoon-source-text "/proc/stat")) 1 9)))
         (all (apply #'+ times)) (busy (- all (nth 3 times) (nth 4 times)))   ; less idle and waiting for a disk
         (last neomoon-preset--machine-cpu))
    (setq neomoon-preset--machine-cpu (cons busy all))
    (and last (> all (cdr last)) (/ (* 100 (- busy (car last))) (- all (cdr last))))))

(defun neomoon-preset--machine-read (_)
  "What presses on this machine: low `memory' or `disk' in GB, and `load'.
What is fine is left out, so that the document changes seldom."
  (let ((memory (let ((text (neomoon-source-text "/proc/meminfo")))
                  (and (string-match "^MemAvailable: +\\([0-9]+\\)" text) (/ (string-to-number (match-string 1 text)) 1048576))))
        (disk (and-let* ((free (nth 2 (file-system-info neomoon-root)))) (floor free 1073741824)))
        (load (neomoon-preset--machine-load)))
    `(,@(and memory (< memory neomoon-preset-machine-memory) `((memory . ,memory)))
      ,@(and disk (< disk neomoon-preset-machine-disk) `((disk . ,disk)))
      ,@(and load (>= load (funcall (if (neomoon-get "machine" 'load) #'cdr #'car) neomoon-preset-machine-load)) '((load . t))))))

(defun neomoon-preset--machine ()
  "What the tab bar says of the machine, (TEXT HELP TASK), or nil.
A load is told with the newest job that runs, so without one it is not."
  (let-alist (neomoon-get "machine")
    (cond (.memory (list "memory low" (format "%d GB of memory left on this machine" .memory) nil))
          (.disk (list "disk low" (format "%d GB of disk left on this machine" .disk) nil))
          (.load (when-let* ((job (car (last (seq-filter (lambda (tk) (and (equal (alist-get 'state tk) "running")
                                                                           (member (alist-get 'kind tk) '("build" "cmd"))))
                                                         (neomoon-board-detail-tasks))))))
                   (let ((title (or (alist-get 'title job) "")))
                     (list (format "%s · %s" (if (string-match-p "\\_<\\(?:cargo\\|rustc\\|nix\\|build\\)\\_>" title) "building" "busy")
                                   (neomoon-role-name (alist-get 'where job)))
                           title job)))))))

(defvar neomoon-preset--machine-now nil
  "What the tab bar says of the machine: redisplay asks on every scroll step.")

(defun neomoon-preset--machine-show ()
  "Show the job the tab bar names, or say the figure behind its word."
  (interactive)
  (pcase neomoon-preset--machine-now
    (`(,_ ,_ ,(and job (pred identity)))
     (neomoon-focus-set (alist-get 'where job) (alist-get 'id job)) (neomoon-region-show 'main))
    (`(,_ ,help . ,_) (message "%s" help))))

;; What is left of the plan, for the whole host too: a ring, the percentage, the time to the reset
;; (the user, 12-29).
(defcustom neomoon-preset-usage-estimate nil
  "Non-nil: the tab bar says what will be left of the plan at its reset."
  :type 'boolean :group 'neomoon-preset)

(defvar neomoon-preset--usage-now nil "What the tab bar says of the plan, as `neomoon-preset--usage' gives it.")

(defun neomoon-preset--usage ()
  "What is left of the plan, (RING LEFT TIME COLOUR HELP), or nil.
It is the limit with the least left; one past its reset is not told, as its
figure is old.  COLOUR is the governor's mode: red hold, yellow frugal (or it
runs out before the reset), blue normal, green burn."
  (let* ((now (float-time))
         (limits (cl-loop for (key . name) in '((five_hour . "5 hours") (seven_day . "Week"))
                          for doc = (neomoon-get "usage" key) for used = (alist-get 'used doc) for reset = (alist-get 'resets_at doc)
                          when (and (numberp used) (numberp reset) (> reset now))
                          collect (let ((end (alist-get 'exhausted_at doc)))
                                    (list (max 0 (- 100 (round used))) reset (and (numberp end) (< end reset)) name
                                          (let ((use (alist-get 'projected_at_reset doc))) (and (numberp use) (max 0 (- 100 (round use))))))))))
    (pcase (car (sort (copy-sequence limits) (lambda (a b) (< (car a) (car b)))))
      (`(,left ,reset ,short ,_ ,then)
       (let* ((minutes (ceiling (- reset now) 60)) (then (and neomoon-preset-usage-estimate then)) (shown (or then left)))
         (list (string (aref "○◔◑◕●" (round shown 25))) (format (if then "≈%d" "%d") shown)
               (cond ((>= minutes 2880) (format "%dd" (round minutes 1440))) ((>= minutes 60) (format "%dh" (round minutes 60)))
                     (t (format "%dm" minutes)))
               (pcase (neomoon-get "usage" 'mode)
                 ("hold" 'bad) ("frugal" 'warn) ((guard short) 'warn) ("normal" 'link) ("burn" 'done) (_ 'text))
               (mapconcat (pcase-lambda (`(,left ,reset ,short ,name ,then))
                            (format "%s: %d%% left, resets %s%s" name left (format-time-string "%a %H:%M" reset)
                                    (cond (short ", runs out before") (then (format " with about %d%% left" then)) (t ""))))
                          limits "; ")))))))

(defun neomoon-preset-usage-toggle ()
  "Show what will be left of the plan at its reset, or what is left now."
  (interactive)
  (neomoon-settings-set 'neomoon-preset-usage-estimate (not neomoon-preset-usage-estimate))
  (neomoon-preset--role-tabs-changed))

(defun neomoon-preset--usage-tab ()
  "What is left of the plan as an item of the tab bar."
  (pcase neomoon-preset--usage-now
    (`(,ring ,left ,time ,colour ,help)
     `((neomoon-usage menu-item
                      ,(concat (propertize (concat ring " " left)
                                           'face (neomoon-preset--tab-face `((:inherit neomoon-time :foreground ,(neomoon-theme-color colour)))))
                               (propertize (concat " · " time " ") 'face (neomoon-preset--tab-face '(neomoon-time))))
                      neomoon-preset-usage-toggle :help ,help)))))

(defun neomoon-preset-told-p ()
  "Whether a view in this frame has the bar's notices and the plan itself.
The name of such a view has the property `neomoon-preset-tells'."
  (seq-some (lambda (w) (get (neomoon-view-name (window-buffer w)) 'neomoon-preset-tells)) (window-list nil 'no-minibuf)))

(defun neomoon-preset-slot-tab ()
  "The end of the tab bar: what presses on the machine, the plan, the slot's name.
The first two are not said twice in a frame (`neomoon-preset-told-p').
The name is yellow with live code, else green: the slots look alike
otherwise, and a glance at the bar tells them apart."
  (append (unless (neomoon-preset-told-p) (append (neomoon-preset--machine-tab) (neomoon-preset--usage-tab)))
          (neomoon-preset--slot-name-tab)))

(defun neomoon-preset--machine-tab ()
  "What presses on the machine as an item of the tab bar."
  (pcase neomoon-preset--machine-now
    (`(,text ,help . ,_)
     `((neomoon-machine menu-item ,(propertize (concat text "  ") 'face (neomoon-preset--tab-face '(neomoon-time)))
                        neomoon-preset--machine-show :help ,help)))))

(defun neomoon-preset--slot-name-tab ()
  "The slot's name as an item of the tab bar."
  (when-let* ((name (neomoon-slot-name)))
    `((neomoon-slot menu-item
                    ,(propertize (format "%s%s%s" (make-string neomoon-preset-tab-padding ?\s) (upcase name)
                                         (make-string neomoon-preset-tab-padding ?\s))
                                 'face (neomoon-preset--tab-face
                                        `((:inherit neomoon-time :foreground
                                                    ,(neomoon-theme-color (if (neomoon-slot-live-p) 'wait 'done))))))
                    ignore :help "The editor slot this frame belongs to"))))

;; Redisplay asks for the tab bar on every scroll step: the items are built
;; once per frame and kept until a tab's state, the frames or the theme change.
(defvar neomoon-preset--role-tabs-items nil "The tab items last built, (FRAME . ITEMS).")

(defun neomoon-preset--role-tabs-forget (&rest _)
  "Build the tab items again at the next redisplay."
  (setq neomoon-preset--role-tabs-items nil))

(dolist (hook '(after-make-frame-functions delete-frame-functions enable-theme-functions neomoon-reload-functions))
  (add-hook hook #'neomoon-preset--role-tabs-forget))

(defun neomoon-preset-role-tabs-format ()
  "The tab bar entry: one tab per role, a gap between those of two hosts."
  (with-memoization (alist-get (selected-frame) neomoon-preset--role-tabs-items)
    (let ((current (neomoon-focus-role)) (roles (neomoon-board-session-roles)))
      (cl-loop for role in roles for host = (neomoon-role-host role) for last = host then before
               unless (equal host last) collect '(neomoon-hosts-gap menu-item "    " ignore)
               collect (neomoon-preset--role-tabs-item role current)
               for before = host))))

(defun neomoon-preset-role-show (role)
  "Show ROLE: raise the frame that has it, else focus its session here."
  (if-let* ((frame (neomoon-preset-role-frame role)))
      (select-frame-set-input-focus frame)
    (neomoon-focus-set role)))

(defun neomoon-preset-role-step (n)
  "Show the role N places on in the tab bar, wrapping."
  (let* ((roles (neomoon-board-session-roles)) (i (seq-position roles (neomoon-focus-role))))
    (when roles (neomoon-preset-role-show (nth (mod (+ (or i 0) n) (length roles)) roles)))))

(defun neomoon-preset-role-tab-detach (&optional role)
  "Give ROLE (default: the one in focus) a frame of its own, laid out as usual.
A frame that has ROLE already is raised."
  (interactive)
  (let ((role (or role (neomoon-focus-role))))
    (cond
     ((or noninteractive (not (display-graphic-p))))
     ((neomoon-preset-role-frame role) (neomoon-preset-role-show role))
     (t (let ((frame (make-frame `((name . ,(format "Neomoon: %s" (neomoon-role-name role)))
                                   (neomoon-role . ,role)))))
          (with-selected-frame frame (neomoon-region-apply) (neomoon-focus-set role))
          (select-frame-set-input-focus frame))))))

(defun neomoon-preset-role-tab-mouse-2 (event)
  "Middle click: detach the role of the tab at EVENT."
  (interactive "e")
  (let ((key (symbol-name (or (car (tab-bar--event-to-item (event-start event))) 'none))))
    (when (string-prefix-p "neomoon-role-" key)
      (neomoon-preset-role-tab-detach (substring key (length "neomoon-role-"))))))

(defun neomoon-preset--role-tabs-changed ()
  "Draw the tab bar again when a tab's state is not the one drawn."
  (setq neomoon-preset--machine-now (neomoon-preset--machine)
        neomoon-preset--usage-now (neomoon-preset--usage))
  (let ((sig (list (take 2 neomoon-preset--machine-now) neomoon-preset--usage-now (neomoon-focus-role) (mapcar (lambda (r) (cons r (neomoon-preset--role-tabs-state r)))
                                                      (neomoon-board-session-roles)))))
    (unless (equal sig neomoon-preset--role-tabs-sig)
      (setq neomoon-preset--role-tabs-sig sig)
      (neomoon-preset--role-tabs-forget)
      (force-mode-line-update t))))

(defun neomoon-preset--role-strip ()
  "Without the tab bar, the role in focus as a strip piece; a tap steps on."
  (unless (bound-and-true-p tab-bar-mode)
    (concat " " (neomoon-preset--busy-colour
                 (neomoon-region-tap (concat " " (neomoon-role-name (neomoon-focus-role)) (neomoon-preset--role-mark (neomoon-focus-role)) " ▸ ")
                                     (lambda () (neomoon-preset-role-step 1)) 'neomoon-button)))))

(defun neomoon-preset-role-pick (role)
  "Show ROLE, chosen from the sessions."
  (interactive (list (completing-read "Role: " (neomoon-board-session-roles) nil t)))
  (neomoon-preset-role-show role))

(defvar neomoon-preset-tab-bar t "Non-nil: the role tabs are in the tab bar; the phone has none.")

(defun neomoon-preset--named-p (arg)
  "Whether the tab of the role in focus says whose transcript ARG's is."
  (and neomoon-preset-tab-bar (not (eq neomoon-region-shape 'narrow)) (equal (car (split-string arg)) (neomoon-focus-role))))
(put 'transcript 'neomoon-view-untitled #'neomoon-preset--named-p)

(defun neomoon-preset-role-tabs-start ()
  "Take the role keys and the strip piece; show the tabs if the tab bar is on."
  (setq neomoon-preset-step-function #'neomoon-preset-role-step)
  (neomoon-region-strip-add #'neomoon-preset--role-strip -50)   ; first: no other piece pushes it off the phone
  (when neomoon-preset-tab-bar
    (require 'tab-bar)
    (keymap-set tab-bar-map "<mouse-2>" #'neomoon-preset-role-tab-mouse-2)
    (tab-bar-mode 1)
    (neomoon-preset-tab-bar-install)))

(defun neomoon-preset--side-buttons ()
  "The mouse's back and forward buttons step the tabs, as gT and gt.
Neomacs sends them as mouse-4 and mouse-5 (its wheel is wheel-up and
wheel-down), GNU Emacs on X as mouse-8 and mouse-9 (12-19)."
  (pcase-let ((`(,back ,fwd) (if (fboundp 'neomacs-frame-shader) '("<mouse-4>" "<mouse-5>") '("<mouse-8>" "<mouse-9>"))))
    (keymap-global-set back #'neomoon-preset-tab-prev)
    (keymap-global-set fwd #'neomoon-preset-tab-next)))


;;;; Zoom
;; All text larger or smaller at once: the size of the `default' face, so columns, images and
;; text grow together.  Stock C-wheel scales one buffer's text alone, and the timeline and
;; the columns of a view stay the frame's (the user, 12-26); C-x C-= still does that.

(defcustom neomoon-preset-zoom 0
  "Steps by which all text is larger, a tenth each; below 0 smaller."
  :type 'integer :group 'neomoon-preset :initialize #'custom-initialize-default
  :set (lambda (var value) (set-default var (max -6 (min 12 value)))
         (neomoon-defer #'neomoon-preset--zoom-apply 0.05 'neomoon-preset-zoom)))

(defvar neomoon-preset--zoom-base nil "The height of the `default' face without the zoom.")
(defvar neomoon-preset--zoom-height nil "The height the zoom gave the `default' face.")
(defvar neomoon-preset--zoom-turned 0 "Pixels of a precise wheel not yet made a step.")

(defconst neomoon-preset--zoom-rounding 5
  "How far the display may put a height from the one asked for: half a pixel.
A face's height is in tenths of a point, a pixel at most a point.")

(defun neomoon-preset--zoom-own-p (height)
  "Whether HEIGHT is the zoom's, as the display rounded it.
84 came back as 83, was taken for a new font and was zoomed again at each
new window and reload (12-26)."
  (and neomoon-preset--zoom-height (<= (abs (- height neomoon-preset--zoom-height)) neomoon-preset--zoom-rounding)))

(defun neomoon-preset-unzoomed (height)
  "HEIGHT of the `default' face as it is without the zoom."
  (if (neomoon-preset--zoom-own-p height) neomoon-preset--zoom-base height))

(defun neomoon-preset--zoom-apply ()
  "Give the `default' face the size of `neomoon-preset-zoom', if a window is open.
A height that is not the zoom's own (a new font) is the new base."
  (when-let* ((frame (if (display-graphic-p) (selected-frame) (seq-find #'display-graphic-p (frame-list))))
              (height (face-attribute 'default :height frame)))
    (setq neomoon-preset--zoom-base (neomoon-preset-unzoomed height))
    (let ((new (round (* neomoon-preset--zoom-base (expt 1.1 neomoon-preset-zoom)))) (frame-inhibit-implied-resize t))
      (unless (eql new (if (neomoon-preset--zoom-own-p height) neomoon-preset--zoom-height height))
        (set-face-attribute 'default nil :height new)
        (setq neomoon-preset--zoom-height new)
        (neomoon-view-redraw-all)))))

(defun neomoon-preset-zoom-in (&optional steps)
  "Make all text STEPS steps larger, and keep it so."
  (interactive "p")
  (let ((new (max -6 (min 12 (+ neomoon-preset-zoom (or steps 1))))))
    (unless (eql new neomoon-preset-zoom) (neomoon-settings-set 'neomoon-preset-zoom new))
    (message "Zoom %d%%" (round (* 100 (expt 1.1 new))))))

(defun neomoon-preset-zoom-out (&optional steps)
  "Make all text STEPS steps smaller, and keep it so."
  (interactive "p")
  (neomoon-preset-zoom-in (- (or steps 1))))

(defun neomoon-preset-zoom-reset ()
  "Give all text its own size again."
  (interactive)
  (neomoon-preset-zoom-in (- neomoon-preset-zoom)))

(defun neomoon-preset-zoom-wheel (event)
  "Zoom by the wheel EVENT: a notch is a step, on a touchpad 40 pixels are."
  (interactive "e")
  (let ((up (memq (event-basic-type event) '(wheel-up mouse-4))) (pixels (neomoon-scroll--pixels event)))
    (if (not pixels) (neomoon-preset-zoom-in (if up 1 -1))
      (let ((steps (truncate (cl-incf neomoon-preset--zoom-turned pixels) 40)))
        (cl-decf neomoon-preset--zoom-turned (* 40 steps))
        (unless (zerop steps) (neomoon-preset-zoom-in steps))))))

(defun neomoon-preset-zoom-start ()
  "Bind the zoom keys; a window opened later has the size too."
  (pcase-dolist (`(,key . ,command) '(("C-+" . neomoon-preset-zoom-in) ("C-=" . neomoon-preset-zoom-in)
                                      ("C--" . neomoon-preset-zoom-out) ("C-0" . neomoon-preset-zoom-reset)
                                      ("C-<wheel-up>" . neomoon-preset-zoom-wheel) ("C-<wheel-down>" . neomoon-preset-zoom-wheel)))
    (keymap-global-set key command))
  (add-hook 'server-after-make-frame-hook #'neomoon-preset--zoom-apply)
  (neomoon-preset--zoom-apply))


;;;; Plan
;; The plan document beside the transcript.

(defvar neomoon-preset--plan-doc nil "The plan document shown while the mode is on.")
(defvar neomoon-preset--plan-declined nil "The plan document the user turned off.")

(defun neomoon-preset-plan-doc-p (buffer)
  "Non-nil when BUFFER is an Org buffer with a `#+PLAN:' line."
  (and (buffer-live-p buffer)
       (with-current-buffer buffer
         (and (derived-mode-p 'org-mode)
              (save-excursion
                (save-restriction
                  (widen) (goto-char (point-min))
                  (let ((case-fold-search t))
                    (re-search-forward "^#\\+PLAN:[ \t]*\\(?:[^ \t\n]\\)" nil t))))))))

(defun neomoon-preset--plan-find ()
  "The plan document to show: one in a window first, else any."
  (let ((docs (seq-filter #'neomoon-preset-plan-doc-p (buffer-list))))
    (or (seq-find #'get-buffer-window docs) (car docs))))

(defun neomoon-preset--plan-buffer (region)
  "The buffer REGION shows in the plan view, or nil."
  (when (buffer-live-p neomoon-preset--plan-doc)
    (pcase region
      ('main neomoon-preset--plan-doc)
      ('stage (let ((neomoon-preset--plan-doc nil)) (neomoon-region-buffer 'main))))))

(defun neomoon-preset--plan-shown ()
  "A plan document shown in a window outside the plan view, or nil."
  (seq-some (lambda (w) (and (neomoon-preset-plan-doc-p (window-buffer w)) (window-buffer w)))
            (window-list nil 'no-minibuf)))

(define-minor-mode neomoon-preset-plan-mode
  "Plan view: the plan document in main, the transcript beside it in stage."
  :global t :lighter nil :group 'neomoon
  (cond
   (neomoon-preset-plan-mode
    (let ((doc (neomoon-preset--plan-find)))
      (unless doc (setq neomoon-preset-plan-mode nil) (user-error "No plan document is open"))
      (setq neomoon-preset--plan-doc doc neomoon-preset--plan-declined nil)
      (add-hook 'neomoon-region-buffer-functions #'neomoon-preset--plan-buffer) (setq neomoon-region--hidden (delq 'stage neomoon-region--hidden))))
   (t (setq neomoon-preset--plan-declined neomoon-preset--plan-doc neomoon-preset--plan-doc nil)
      (remove-hook 'neomoon-region-buffer-functions #'neomoon-preset--plan-buffer)))
  (neomoon-region-update)
  (when neomoon-preset-plan-mode (when-let* ((w (neomoon-region-window 'main))) (select-window w))))

(defun neomoon-preset-plan-toggle ()
  "Toggle the plan view."
  (interactive)
  (neomoon-preset-plan-mode (if neomoon-preset-plan-mode -1 1)))

(defun neomoon-preset--plan-sync ()
  "Turn the plan view on for a plan document that is shown; reset a refusal."
  (let ((shown (neomoon-preset--plan-shown)))
    (cond ((and (not shown) (not (buffer-live-p neomoon-preset--plan-doc))) (setq neomoon-preset--plan-declined nil))
          ((and shown (not neomoon-preset-plan-mode) (not (eq shown neomoon-preset--plan-declined)))
           (condition-case nil (neomoon-preset-plan-mode 1) (user-error nil))))
    (when (and neomoon-preset-plan-mode (not (buffer-live-p neomoon-preset--plan-doc))) (neomoon-preset-plan-mode -1))))

(defun neomoon-preset--plan-changed (&rest _)
  "Queue a sync once windows show other buffers."
  (neomoon-defer #'neomoon-preset--plan-sync nil 'neomoon-preset-plan-sync))

(defun neomoon-preset--plan-start ()
  "Watch the windows' buffers, to show a plan document in the plan view."
  (add-hook 'window-buffer-change-functions #'neomoon-preset--plan-changed))


;;;; Notes
;; Capture a note into context/notes.org, with no AI.


(defun neomoon-preset-notes-file ()
  "The Org file notes are filed in, newest first."
  (neomoon-root-file "context/notes.org"))

(defun neomoon-preset-notes-add (title &optional body)
  "File a note with heading TITLE and text BODY at the top of the notes file.
Create the file when missing.  Return the heading line."
  (let* ((title (string-trim (replace-regexp-in-string "[\n\r]+" " " title)))
         (body (string-trim-right (or body "")))
         (heading (format "* %s %s" (format-time-string "%Y-%m-%d %H:%M") title))
         (file (neomoon-preset-notes-file))
         (old (if (file-exists-p file) (neomoon-source-text file) ""))
         (at (progn (string-match "\\`\\(?:#\\+.*\n?\\)*" old) (match-end 0))))
    (when (string-empty-p title) (user-error "A note needs a first line"))
    (neomoon-file-write
     file
     (concat (substring old 0 at)
             (if (string-match-p "[^\n]\\'" (substring old 0 at)) "\n" "")
             heading "\n"
             ;; a leading star in the body would read as a heading
             (if (string-empty-p body) ""
               (concat (replace-regexp-in-string "^\\(\\*+ \\)" ",\\1" body) "\n"))
             (substring old at)))
    heading))

(defvar-keymap neomoon-preset-notes-mode-map
  "C-c C-c" #'neomoon-preset-notes-submit "C-c C-k" #'neomoon-preset-notes-cancel)

(define-derived-mode neomoon-preset-notes-mode text-mode "Note"
  "Capture buffer: C-c C-c files the note, C-c C-k cancels."
  (setq-local header-line-format " New note: C-c C-c files, C-c C-k cancels"))

(defun neomoon-preset-notes-cancel ()
  "Throw the note away."
  (interactive)
  (quit-window t)
  (message "Note discarded"))

(defun neomoon-preset-notes-submit ()
  "File the note in this buffer and close its window.
A note that cannot be filed stays in the buffer (P4)."
  (interactive)
  (let* ((lines (split-string (string-trim (buffer-string)) "\n"))
         (heading (neomoon-preset-notes-add (car lines) (string-join (cdr lines) "\n"))))
    (quit-window t)
    (message "Filed: %s" heading)))

(defun neomoon-preset-notes-capture ()
  "Open the capture window: an empty note at the bottom of the frame."
  (interactive)
  (let ((buf (get-buffer-create "*nm:note*")))
    (with-current-buffer buf (neomoon-preset-notes-mode) (erase-buffer))
    (pop-to-buffer buf '(display-buffer-at-bottom (window-height . 10)))
    (when (bound-and-true-p evil-local-mode) (evil-insert-state))))


;;;; Start
;; What goes on at start: the window history, evil.

(defun neomoon-preset--main-buffer ()
  "The buffer the main region shows: the focused row's detail, else its session."
  (let ((id (neomoon-get "ui/focus" 'id)) (role (neomoon-focus-role)))
    (if id (neomoon-board-detail-open (concat role "/" id)) (neomoon-transcript-open role))))

(defun neomoon-preset--follow-focus ()
  "Make the main region show what the focus names, now and when it moves."
  (neomoon-region-default 'main #'neomoon-preset--main-buffer)
  (neomoon-subscribe '("ui/focus") (lambda (_) (neomoon-region-update))))

(defun neomoon-preset--start ()
  "Turn on the window history, follow the focus, start evil."
  (winner-mode 1)
  (neomoon-preset--follow-focus)
  (neomoon-subscribe '("look") (lambda (_) (neomoon-preset--evil-start)))   ; a remote's evil waits for it
  (neomoon-preset--evil-start))


;;;; Apps
;; One form per feature; :was is its id before the rename, :aliases its old variables.

(neomoon-app neomoon-preset
  :aliases ((neomoon-keys-evil . neomoon-preset-evil))
  :offers (neomoon-preset-leader-functions)
  :points ((neomoon-start-hook . neomoon-preset--start)))
(neomoon-app neomoon-preset-history
  :points ((neomoon-start-hook . neomoon-preset-history-start)))
(neomoon-app neomoon-preset-role-tabs :was nm-role-tabs
  ;; the file only says when to look: the host service writes it every 30 s, without any container
  :sources (("machine" (lambda () (neomoon-service-file "host/status.json")) neomoon-preset--machine-read))
  :points ((neomoon-start-hook . neomoon-preset-role-tabs-start)
           (neomoon-setup-hook . neomoon-preset--side-buttons)
           (neomoon-state-flush-hook . neomoon-preset--role-tabs-changed)))
(neomoon-app neomoon-preset-zoom
  :points ((neomoon-setup-hook . neomoon-preset-zoom-start)))
(neomoon-app neomoon-preset-plan :was nm-plan
  :commands ((neomoon-preset-plan-toggle "p" "view"))
  :points ((neomoon-start-hook . neomoon-preset--plan-start)))
(neomoon-app neomoon-preset-notes :was nm-notes
  :needs (files "writes context/notes.org")
  :commands ((neomoon-preset-notes-capture "n" "talk")))
(provide 'neomoon-preset)
;;; neomoon-preset.el ends here
