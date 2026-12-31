;;; neomoon-talk.el --- Input to a session: the compose box, rewind and living drafts -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; What you say to a session.  The compose box holds one draft per role in the
;; replica, so a restart gives the text back; sending is an op, drawn where the
;; message was with Retry and Edit when the owner refuses (P4).  Rewind asks
;; the owner to cut the session just before one of your messages; the living
;; edit sends the word changes of one message as one more message (P1).  Terms:
;; see neomoon.el.

;;;; Structure:

;; Three apps, one `neomoon-app' form each, so each switches off alone; :was names
;; the id rewind and living had (`nm-rewind', `nm-living').  Compose is the box
;; of the foot region: it is placed at `neomoon-start-hook', after the drafts come
;; back from their file, so core does not call it.  Rewind and living read the
;; user block at point in a transcript, one function for both.

;; `neomoon-talk-compose-emoji' (the working status) and
;; `neomoon-talk-compose-history-size' (100, what M-p reaches),
;; `neomoon-talk-compose-tuck' (t: the foot's box folds while you are elsewhere).
;; The old names still work.

;;;; Usage:

;; `neomoon-talk' opens the box of a role (C-c n t); C-c C-c sends, C-c C-k
;; clears, C-c C-i interrupts, C-c C-b moves running commands to the background,
;; M-p and M-n browse what was sent; in evil's normal state ZZ sends, ZQ clears.  R on one of your messages is
;; `neomoon-talk-rewind' and SPC e `neomoon-talk-living-edit'.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'neomoon-live)
(require 'neomoon)
(require 'neomoon-link)
(require 'neomoon-core)
(require 'neomoon-frame)
(require 'neomoon-view)

(declare-function neomoon-transcript--blocked "neomoon-transcript")
(declare-function neomoon-transcript-middle "neomoon-transcript")


;;;; Customization

(defgroup neomoon-talk nil "What you say to a session."
  :group 'neomoon :prefix "neomoon-talk-")       ; `neomoon' once neomoon.el has it (step 20)

(defconst neomoon-talk-compose-emoji "🗂️" "The emoji in the working status.")
(defconst neomoon-talk-compose-history-size 100 "How many sent messages M-p reaches.")
(defcustom neomoon-talk-compose-tuck t "Non-nil: the foot's box folds to its bar and two lines
while another window is selected, and opens to its shape's size when selected."
  :type 'boolean :group 'neomoon-talk)

;;;; Compose
;; One box per role, its draft in the document ui/draft.

(defvar-local neomoon-talk--compose-role nil "The role this box talks to.")
;; Re-running the mode (normal-mode, a theme or layout refresh) calls
;; kill-all-local-variables; the role must outlive it or a send has no target.
(put 'neomoon-talk--compose-role 'permanent-local t)
(defvar-local neomoon-talk--compose-key nil "The name of this box's draft when it is not its role's own, else nil.")
(put 'neomoon-talk--compose-key 'permanent-local t)
(defvar-local neomoon-talk--compose-subs nil "This box's subscriptions.")
(defvar-local neomoon-talk--compose-browse nil "Position in the sent history while browsing, else nil.")
(defvar-local neomoon-talk--compose-typed nil "The text typed before browsing the history.")

(defvar-keymap neomoon-talk-compose-mode-map
  :parent text-mode-map
  "C-c C-c" #'neomoon-talk-compose-send "C-<return>" #'neomoon-talk-compose-send
  "C-c C-e" #'emoji-insert "M-p" #'neomoon-talk-compose-previous "M-n" #'neomoon-talk-compose-next
  "C-c C-k" #'neomoon-talk-compose-clear "C-c C-d" #'neomoon-talk-compose-drop "C-c C-i" #'neomoon-talk-compose-interrupt
  "C-c C-b" #'neomoon-talk-compose-background)

(define-derived-mode neomoon-talk-compose-mode text-mode "Compose"
  "Major mode of a compose box: C-c C-c sends, C-c C-k clears, C-c C-i interrupts.
C-c C-b moves the running commands to the background.  In evil's normal state
ZZ sends and ZQ clears.")

(with-eval-after-load 'evil
  ;; C-k is evil's digraph prompt in insert state; a compose box wants the
  ;; Emacs kill-line there (M-j and M-k belong to the prompt navigation).
  (with-no-warnings
    (evil-define-key* 'insert neomoon-talk-compose-mode-map (kbd "C-k") #'kill-line)
    ;; SPC SPC does in the box what it does from the chat (the user, 12-27)
    (keymap-set neomoon-talk-compose-mode-map "<neomoon-space>" #'neomoon-talk-reply)
    ;; Vim's ZZ writes and quits, ZQ quits without writing: send and clear.
    (evil-define-key* 'normal neomoon-talk-compose-mode-map
      (kbd "ZZ") #'neomoon-talk-compose-send (kbd "ZQ") #'neomoon-talk-compose-clear)))

(defun neomoon-talk--compose-drafts (doc)
  "DOC as a document of drafts: an object of (ROLE-SYMBOL . TEXT).
An older file keyed by role strings is converted, an entry that is not a
pair of a role and a text is dropped."
  (when (proper-list-p doc)
    (delq nil (mapcar (lambda (c)
                        (when (and (consp c) (stringp (cdr c)) (or (stringp (car c)) (symbolp (car c))))
                          (cons (if (stringp (car c)) (intern (car c)) (car c)) (cdr c))))
                      doc))))

(defun neomoon-talk-compose-restore ()
  "Load the drafts from their file; call once, at start."
  (neomoon-state-persist "ui/draft" (neomoon-ui-file "draft"))
  (neomoon-ui-set "draft" (neomoon-talk--compose-drafts (neomoon-get "ui/draft"))))

(defun neomoon-talk--compose-draft (role)
  "The draft text of ROLE, or the empty string."
  (or (alist-get (intern role) (neomoon-talk--compose-drafts (neomoon-get "ui/draft"))) ""))

(defun neomoon-talk--compose-text ()
  "The draft: the whole buffer."
  (buffer-substring-no-properties (point-min) (point-max)))

(defun neomoon-talk--compose-store ()
  "Make the text of this box its draft, in the replica.
One with a name of its own says beside it, as NAME/to, which role it is for."
  (let* ((key neomoon-talk--compose-key) (draft (neomoon-talk--compose-drafts (neomoon-get "ui/draft")))
         (new (cons (cons (intern (or key neomoon-talk--compose-role)) (neomoon-talk--compose-text))
                    (and key (list (cons (intern (concat key "/to")) neomoon-talk--compose-role))))))
    (unless (cl-subsetp new draft :test #'equal)
      (neomoon-ui-set "draft" (append new (seq-remove (lambda (c) (assq (car c) new)) draft))))))

(defun neomoon-talk--compose-history ()
  "The sent messages, newest first."
  (neomoon-get "ui/history"))

(defun neomoon-talk--compose-remember (text)
  "Put TEXT first in the sent history."
  (neomoon-ui-set "history" (seq-take (cons text (delete text (copy-sequence (neomoon-talk--compose-history))))
                                 neomoon-talk-compose-history-size)))

(defun neomoon-talk--compose-step (n)
  "Browse the history by N (older when positive); past the newest, the typed text."
  (let* ((hist (neomoon-talk--compose-history)) (i (+ (or neomoon-talk--compose-browse -1) n)))
    (unless neomoon-talk--compose-browse (setq neomoon-talk--compose-typed (neomoon-talk--compose-text)))
    (when (>= i (length hist)) (user-error "No older message"))
    (setq neomoon-talk--compose-browse (and (>= i 0) i))
    (erase-buffer)
    (insert (if neomoon-talk--compose-browse (nth i hist) neomoon-talk--compose-typed))))

(defun neomoon-talk-compose-previous () "Show the previous sent message." (interactive) (neomoon-talk--compose-step 1))
(defun neomoon-talk-compose-next () "Show the next sent message, then the typed text." (interactive) (neomoon-talk--compose-step -1))

(defun neomoon-talk--compose-running-p ()
  "Non-nil while the role's turn runs."
  (equal (neomoon-get (concat "session/" neomoon-talk--compose-role) 'session 'state) "running"))

(defun neomoon-talk-interruptible-p (role)
  "Non-nil while ROLE's turn can be interrupted: it runs, or a message waits.
A message that stays queued says that the role is busy even when the session
document here does not (12-26: three minutes with no way to break in).  Not
while claude only waits for the API: there is nothing to stop (the user, 12-26).
Never a role of another host, which is only read."
  (let ((key (concat "session/" role)))
    (and (not (neomoon-role-host role))
         (or (member (neomoon-get key 'session 'state) '("running" "waiting"))
             (seq-some (lambda (r) (and (equal (alist-get 'op r) "say") (eq (alist-get 'state r) 'queued))) (neomoon-op-list role)))
         (not (and (neomoon-get key 'session 'trouble)
                   (memq (plist-get (neomoon-transcript--blocked role t) :kind)
                         '(offline api-down api-error limit signed-out)))))))

(defun neomoon-talk--compose-working ()
  "The working status of the role's turn, or nil when it is idle.
The clock is read at redisplay, so an idle box runs nothing (P9)."
  (when (neomoon-talk--compose-running-p)
    (let ((start (alist-get 'started (car (last (neomoon-get (concat "session/" neomoon-talk--compose-role) 'turns))))))
      (format " · %s working%s" neomoon-talk-compose-emoji
              (if (numberp start) (format " %dm" (/ (max 0 (truncate (- (float-time) start))) 60)) "")))))

(defun neomoon-talk--compose-changed (&rest _)
  "Store the draft once the editor is idle (P9: not on every key)."
  (let ((buf (current-buffer)))
    ;; the phone's Clear button follows the text: the header is drawn again once idle, not per key
    (neomoon-idle (lambda () (when (buffer-live-p buf) (with-current-buffer buf (neomoon-talk--compose-store) (force-mode-line-update))))
             (list 'neomoon-talk-compose (neomoon-talk-compose-key buf)))))

(defvar neomoon-talk-compose-bar-function #'ignore "Gives a compose box's whole header line, or nil for its status.")

(defun neomoon-talk-compose-paint ()
  "Give this box its header, and every line a bar of the role's colour."
  (setq header-line-format '(:eval (or (funcall neomoon-talk-compose-bar-function) (neomoon-talk-compose-status))))
  (setq-local line-prefix (propertize "▍ " 'face `(:foreground ,(neomoon-role-colour neomoon-talk--compose-role)))
              wrap-prefix line-prefix))

(defun neomoon-talk-compose-target ()
  "Who a message goes to, in the role's colour, and what is wrong with the link."
  (let* ((link (neomoon-get (concat "ui/shim/" neomoon-talk--compose-role)))
         (state (alist-get 'state link)) (why (alist-get 'text link)))
    (concat " To " (propertize (neomoon-role-name neomoon-talk--compose-role)
                               'face `(:foreground ,(neomoon-role-colour neomoon-talk--compose-role) :weight bold))
            (if (memq state '(live absent)) "" (format " · link %s%s" (or state "unknown") (if (string-empty-p (or why "")) "" (concat ": " why))))
            (let ((host (neomoon-role-host neomoon-talk--compose-role)))
              (cond ((not host) "") ((neomoon-shim-words-p host) (concat " on " host)) (t (format " · only read from here: write on %s" host)))))))

(defun neomoon-talk-compose-status ()
  "The header line of a box in the foot: its target, the turn, what waits."
  (let* ((ops (neomoon-op-list neomoon-talk--compose-role)) (failed (seq-count (lambda (r) (eq (alist-get 'state r) 'failed)) ops)))
    (concat (neomoon-talk-compose-target)
            (neomoon-talk--compose-working)
            (and ops (format " · %d waiting" (- (length ops) failed)))
            (and (> failed 0) (format " · %d not sent" failed)))))

;; One waiting message, not several (the user, 12-25): what is typed while one waits is added to it.
(defun neomoon-talk-say (role text &rest fields)
  "Say TEXT to ROLE, in one message with those of the user that still wait.
FIELDS are more of its op.
Only what comes back from the bus is joined: one a reader has, or that was not
written here, is on its way as it is.  An answer from a place of the UI and a
message for a subagent are never part of another."
  (let (before)
    (dolist (r (neomoon-op-list role))
      (when (and (equal (alist-get 'op r) "say") (eq (alist-get 'state r) 'queued)
                 (not (or (alist-get 'place r) (alist-get 'taken r) (string-prefix-p "[to agent " (alist-get 'text r))))
                 (eq (neomoon-shim--bus-recall role (alist-get 'id r)) 'recalled))
        (neomoon-op--log 'joined r)
        (neomoon-op--edit (alist-get 'id r) #'ignore)
        (push (alist-get 'text r) before)))
    (apply #'neomoon-op-say role (string-join (nreverse (cons text before)) "\n\n") nil fields)))

(defvar-local neomoon-talk-compose-fields nil
  "More fields of this box's message as an op: (spoken . t) if dictated.")

(defvar neomoon-talk-compose-about nil
  "The line that says which message the draft being sent is about, or nil.")

(defvar neomoon-talk-sent-functions nil
  "Called in a compose box with its role once its draft is sent.
The box still has its text.")

(defun neomoon-talk-compose-send ()
  "Send the draft as a say op, then empty the box."
  (interactive)
  (let ((text (string-trim (neomoon-talk--compose-text))))
    (when (string-empty-p text) (user-error "Nothing to send"))
    (when-let* ((host (neomoon-role-host neomoon-talk--compose-role)) ((not (neomoon-shim-words-p host))))
      (user-error "%s is only read from here: write on %s" (neomoon-role-name neomoon-talk--compose-role) host))
    (apply #'neomoon-talk-say neomoon-talk--compose-role (concat neomoon-talk-compose-about (and neomoon-talk-compose-about "\n") text)
           neomoon-talk-compose-fields)
    (run-hook-with-args 'neomoon-talk-sent-functions neomoon-talk--compose-role)
    (neomoon-talk--compose-remember text)
    (setq neomoon-talk--compose-browse nil)
    (erase-buffer)
    (neomoon-talk--compose-store)))

(defun neomoon-talk-compose-clear ()
  "Empty the box and its draft."
  (interactive)
  (erase-buffer)
  (neomoon-talk--compose-store))

(declare-function evil-insert-state "evil-states")

(defun neomoon-talk-compose-drop ()
  "Drop the newest message of this role that is not in the transcript yet.
A failed one goes at once, a waiting or queued one asks (queued may be read)."
  (interactive)
  (let ((rec (car (last (seq-filter
                         (lambda (r) (and (equal (alist-get 'op r) "say")
                                          (memq (alist-get 'state r) '(failed pending queued))))
                         (neomoon-op-list neomoon-talk--compose-role))))))
    (unless rec (user-error "No unsent message"))
    (when (or (eq (alist-get 'state rec) 'failed)
              (y-or-n-p (format "Drop %s message \"%s\"? " (alist-get 'state rec)
                                (truncate-string-to-width (alist-get 'text rec) 40 nil nil "…"))))
      (neomoon-op-discard (alist-get 'id rec)))))

(defun neomoon-talk-edit (id)
  "Take the unsent message ID back and go on writing it in its role's box.
It comes before what is there.  One the session has already stays as it is."
  (when-let* ((rec (seq-find (lambda (r) (equal (alist-get 'id r) id)) (neomoon-get "ui/ops")))
              (role (alist-get 'role rec))
              ((not (eq (neomoon-op-discard id) 'late))))
    (with-current-buffer (neomoon-talk-compose-open role)
      (let ((rest (string-trim (neomoon-talk--compose-text))))
        (erase-buffer)
        (insert (alist-get 'text rec))
        (unless (string-empty-p rest) (save-excursion (insert "\n\n" rest)))))
    (neomoon-talk role)
    (when (bound-and-true-p evil-local-mode) (evil-insert-state))))

(defun neomoon-talk-compose-interrupt ()
  "Interrupt the turn of this box's role."
  (interactive)
  (when-let* ((host (neomoon-role-host neomoon-talk--compose-role)))
    (user-error "%s can only be interrupted on %s" (neomoon-role-name neomoon-talk--compose-role) host))
  (neomoon-op-interrupt neomoon-talk--compose-role))

(defun neomoon-talk-compose-background ()
  "Move the running foreground commands of this box's role to the background."
  (interactive)
  (neomoon-op-background neomoon-talk--compose-role))

(defun neomoon-talk--compose-kill ()
  "Keep the draft and forget this box's subscriptions."
  (neomoon-talk--compose-store)
  (mapc #'neomoon-unsubscribe neomoon-talk--compose-subs))

(defun neomoon-talk-compose-role (buffer)
  "The role BUFFER's compose box talks to, or nil when it is no compose box."
  (buffer-local-value 'neomoon-talk--compose-role buffer))

(defun neomoon-talk-compose-key (buffer)
  "The name of the draft in the compose box BUFFER, or nil when it is none."
  (or (buffer-local-value 'neomoon-talk--compose-key buffer) (neomoon-talk-compose-role buffer)))

(defun neomoon-talk-compose-open (role &optional key)
  "The compose box of ROLE, holding the draft it had.
KEY names a draft that is no role's own: it keeps the role it was for, and
ROLE counts only for a new one (see `neomoon-talk-compose-address')."
  (let ((buf (get-buffer-create (format "*nm:compose %s*" (or key role)))))
    (with-current-buffer buf
      (unless (and (derived-mode-p 'neomoon-talk-compose-mode) neomoon-talk--compose-subs)
        (mapc #'neomoon-unsubscribe neomoon-talk--compose-subs)
        (erase-buffer)
        (neomoon-talk-compose-mode)
        (when key (setq role (or (alist-get (intern (concat key "/to")) (neomoon-talk--compose-drafts (neomoon-get "ui/draft"))) role)))
        (setq neomoon-talk--compose-role role neomoon-talk--compose-key key)
        (insert (neomoon-talk--compose-draft (or key role)))
        (neomoon-talk-compose-paint)
        (setq neomoon-talk--compose-subs
              (cons (neomoon-subscribe (list "role-colours")
                                       (lambda (_) (when (buffer-live-p buf)
                                                     (with-current-buffer buf (neomoon-talk-compose-paint) (force-mode-line-update)))))
                    (mapcar (lambda (p) (neomoon-subscribe p (lambda (_) (when (buffer-live-p buf)
                                                                      (with-current-buffer buf (force-mode-line-update))))))
                            (list (list "ui/ops") (list (concat "ui/shim/" role))
                                  (list (concat "session/" role))))))
        (add-hook 'after-change-functions #'neomoon-talk--compose-changed nil t)
        (add-hook 'kill-buffer-hook #'neomoon-talk--compose-kill nil t)
        (goto-char (point-max))))
    buf))

(defun neomoon-talk-compose-address (role key)
  "The compose box of the draft KEY, for ROLE from now on when it has no text."
  (let ((buf (neomoon-talk-compose-open role key)))
    (with-current-buffer buf
      (when (string-blank-p (neomoon-talk--compose-text))
        (setq neomoon-talk--compose-role role)
        (neomoon-talk-compose-paint))
      (neomoon-talk--compose-store))
    buf))

(neomoon-api-define "compose get" "The compose box: its status line, who it talks to, or the queued ops."
    ((what string :required t))
  (let* ((boxes (seq-filter (lambda (b) (string-prefix-p "*nm:compose " (buffer-name b))) (buffer-list)))
         (foot (and-let* ((w (neomoon-region-window 'foot))) (window-buffer w)))
         ;; the one on screen, else the focused role's: it may be drawn elsewhere than in the foot
         (buf (or (car (memq foot boxes)) (car (memq (get-buffer (format "*nm:compose %s*" (neomoon-focus-role))) boxes)) (car boxes)))
         (role (if buf (buffer-local-value 'neomoon-talk--compose-role buf) "manager")))
    (pcase what
      ("status" (if buf (with-current-buffer buf (neomoon-talk-compose-status)) "no compose box"))
      ("who" role)
      ("queued" (mapcar (lambda (r) (alist-get 'id r)) (neomoon-op-list role)))
      (_ (neomoon-api-fail 'invalid "what is status, who or queued")))))

;;;; Rewind
;; R on one of your messages asks the owner to restart the session from just before it.

(defun neomoon-talk--rewind-at ()
  "The role and the user block of the transcript node at point: (ROLE . BLOCK).
Nil when point is not on one of the user's messages."
  (when (and (derived-mode-p 'neomoon-view-mode)
             (eq (neomoon-view-name) 'transcript))
    (let* ((role neomoon-view-arg) (id (neomoon-view-key-at))
           (block (seq-find (lambda (b) (equal (alist-get 'id b) id))
                            (neomoon-get (concat "session/" role) 'blocks))))
      (and (equal (alist-get 'type block) "user") (cons role block)))))

(defun neomoon-talk-rewind-give-back (role text)
  "Put TEXT into ROLE's compose box when it is empty, else on the kill ring.
Non-nil when the box took it."
  (with-current-buffer (neomoon-talk-compose-open role)
    (if (> (buffer-size) 0) (ignore (kill-new text))
      (insert text)
      t)))

(defun neomoon-talk--rewound (rec)
  "Give the words of an accepted rewind op REC back to its role."
  (when-let* ((text (alist-get 'words rec)))
    (message "Rewound; your words are %s"
             (if (neomoon-talk-rewind-give-back (alist-get 'role rec) text) "in the compose box" "on the kill ring"))))

(add-hook 'neomoon-op-settled-functions #'neomoon-talk--rewound)

(defun neomoon-talk-rewind ()
  "Rewind the session to just before your message at point, after a confirm.
The owner restarts the session on a copy cut there.  Files stay as they
are and the old session is kept.  Your words go back to the compose box."
  (interactive)
  (pcase-let ((`(,role . ,block) (or (neomoon-talk--rewind-at)
                                     (user-error "Not on one of your messages"))))
    (when (y-or-n-p "Rewind the conversation to before this message? Files stay as they are. ")
      (let ((text (or (alist-get 'text block) "")))
        (neomoon-op-send role `((op . "rewind") (block . ,(alist-get 'id block)) (words . ,text)))
        (message "Rewind asked")))))

;;;; Living
;; Edit one of your messages in a buffer and send the word changes.

(defvar-local neomoon-talk--living-role nil "The role whose message this buffer edits.")
(defvar-local neomoon-talk--living-id nil "The id of the message this buffer edits.")
(defvar-local neomoon-talk--living-old nil "The words of the message before the edit.")

(defun neomoon-talk-living-diff (old new)
  "The word diff of OLD to NEW: a list of (OP . WORD), OP eq, del or ins."
  (let* ((a (vconcat (split-string old "[ \t\n]+" t)))
         (b (vconcat (split-string new "[ \t\n]+" t)))
         (n (length a)) (m (length b))
         (tab (make-vector (1+ n) nil)) out (i 0) (j 0))
    (dotimes (k (1+ n)) (aset tab k (make-vector (1+ m) 0)))
    (cl-loop for x from (1- n) downto 0 do
             (cl-loop for y from (1- m) downto 0 do
                      (aset (aref tab x) y
                            (if (equal (aref a x) (aref b y))
                                (1+ (aref (aref tab (1+ x)) (1+ y)))
                              (max (aref (aref tab (1+ x)) y) (aref (aref tab x) (1+ y)))))))
    (while (or (< i n) (< j m))
      (cond ((and (< i n) (< j m) (equal (aref a i) (aref b j)))
             (push (cons 'eq (aref a i)) out) (cl-incf i) (cl-incf j))
            ((and (< i n) (or (= j m) (>= (aref (aref tab (1+ i)) j) (aref (aref tab i) (1+ j)))))
             (push (cons 'del (aref a i)) out) (cl-incf i))
            (t (push (cons 'ins (aref b j)) out) (cl-incf j))))
    (nreverse out)))

(defun neomoon-talk-living-diff-compact (old new &optional context)
  "OLD to NEW as `{-old-}{+new+}' marks, CONTEXT (default 2) words round them.
Skipped words show as an ellipsis."
  (let* ((context (or context 2)) (ops (neomoon-talk-living-diff old new)) (len (length ops))
         (keep (make-vector len nil)) out run-del run-ins skipped)
    (dotimes (k len)
      (unless (eq (car (nth k ops)) 'eq)
        (cl-loop for x from (max 0 (- k context)) to (min (1- len) (+ k context))
                 do (aset keep x t))))
    (let ((flush (lambda ()
                   (when (or run-del run-ins)
                     (push (concat (and run-del (format "{-%s-}" (string-join (nreverse run-del) " ")))
                                   (and run-ins (format "{+%s+}" (string-join (nreverse run-ins) " "))))
                           out))
                   (setq run-del nil run-ins nil))))
      (dotimes (k len)
        (pcase (nth k ops)
          (`(del . ,w) (push w run-del))
          (`(ins . ,w) (push w run-ins))
          (`(eq . ,w)
           (funcall flush)
           (if (aref keep k)
               (progn (when skipped (push "…" out) (setq skipped nil)) (push w out))
             (setq skipped t)))))
      (funcall flush)
      (when (and skipped out) (push "…" out)))
    (string-join (nreverse out) " ")))

(defun neomoon-talk-living-message (id old new)
  "The message that tells the session message ID went from OLD to NEW."
  (format "The user edited the document, 1 entry:\nuser %s: %s\nTreat this as the current document."
          id (neomoon-talk-living-diff-compact old new)))

(defvar-keymap neomoon-talk-living-mode-map
  "C-c C-c" #'neomoon-talk-living-commit "C-c C-k" #'neomoon-talk-living-discard)

(define-derived-mode neomoon-talk-living-mode text-mode "Living"
  "Edit a message of yours: C-c C-c sends the word changes, C-c C-k drops them.")

(defun neomoon-talk-living-edit ()
  "Edit the words of your message at point in a buffer of its own."
  (interactive)
  (pcase-let ((`(,role . ,block) (or (neomoon-talk--rewind-at) (user-error "Not on one of your messages"))))
    (let ((buf (get-buffer-create (format "*nm:edit %s %s*" role (alist-get 'id block))))
          (text (string-trim (or (alist-get 'text block) ""))))
      (with-current-buffer buf
        (neomoon-talk-living-mode)
        (erase-buffer) (insert text) (goto-char (point-min))
        (setq neomoon-talk--living-role role neomoon-talk--living-id (alist-get 'id block) neomoon-talk--living-old text
              header-line-format "C-c C-c sends the word changes, C-c C-k drops them"))
      (pop-to-buffer buf))))

(defun neomoon-talk-living-commit ()
  "Send the word changes of this message to its session, and close the buffer."
  (interactive)
  (let ((new (string-trim (buffer-string))))
    (when (string-empty-p new) (user-error "A message cannot be empty"))
    (if (equal (split-string new) (split-string neomoon-talk--living-old))
        (message "Nothing changed")
      (neomoon-op-say neomoon-talk--living-role (neomoon-talk-living-message neomoon-talk--living-id neomoon-talk--living-old new))
      (message "Edit sent"))
    (quit-window t)))

(defun neomoon-talk-living-discard ()
  "Drop the edit and close the buffer."
  (interactive)
  (quit-window t)
  (message "Edit discarded"))

;;;; Start
;; The box of the foot region follows the focus: put there once the drafts are back.

(defun neomoon-talk--start ()
  "Bring the drafts back and put the focused role's compose box in the foot."
  (neomoon-talk-compose-restore)
  (neomoon-region-default 'foot (lambda () (neomoon-talk-compose-open (neomoon-focus-role)))))

(defun neomoon-talk--rewind-key (&rest _)
  "Bind R in the transcript view to rewind and SPC SPC to reply."
  (keymap-set (neomoon-view-keymap 'transcript) "R" #'neomoon-talk-rewind)
  (keymap-set (neomoon-view-keymap 'transcript) "<neomoon-space>" #'neomoon-talk-reply))


(defun neomoon-talk-reply ()
  "From a transcript: show its middle at the window's foot, then go to its
role's compose box (SPC SPC).  A box in the chat comes to the window's
centre, from inside it too.  It starts no insert state (the user, 12-27)."
  (interactive)
  (let ((chat (current-buffer)))
    (redisplay)   ; the menu of SPC just gave its rows back: until drawn, the window counts its bottom line as text (12-27)
    (unless (derived-mode-p 'neomoon-talk-compose-mode)
      (neomoon-transcript-middle)
      (recenter -1))
    (neomoon-talk neomoon-view-arg)
    (when (eq (window-buffer) chat) (recenter))))

(add-hook 'neomoon-talk-compose-mode-hook #'neomoon-frame-roomy)

(defvar neomoon-talk-goto-functions nil
  "Called with a role until one goes to where its message is written.
They come before the box in the foot.")

(defun neomoon-talk (&optional role)
  "Open the compose box of ROLE (default: the one in focus) and go to it."
  (interactive)
  (let ((role (or role (neomoon-focus-role))))
    (or (run-hook-with-args-until-success 'neomoon-talk-goto-functions role)
        (pop-to-buffer (neomoon-talk-compose-open role)))))

(defun neomoon-talk--tuck (frame)
  "Fold the foot window of FRAME to its bar and two lines while another window
is selected; open it to its shape's size when it is.  A minibuffer leaves it be."
  (when-let* ((neomoon-talk-compose-tuck)
              (selected (frame-selected-window frame)) ((not (window-minibuffer-p selected)))
              (w (with-selected-frame frame (neomoon-region-window 'foot)))
              (size (nth 2 (assq 'foot (car (neomoon-region--layout)))))
              (want (if (eq w selected) (if (floatp size) (round (* size (frame-height frame))) size)
                      (+ 2 (- (window-total-height w) (window-body-height w))))))
    (ignore-errors (window-resize w (- want (window-total-height w)) nil t))))

(add-hook 'window-selection-change-functions #'neomoon-talk--tuck)

(defun neomoon-talk--follow-main (frame)
  "Keep FRAME's foot box on the role whose transcript the main window shows.
A transcript reaches the main window by more ways than the focus (search,
the view picker, a buffer switch); the box follows each (12-16, the user)."
  (with-selected-frame frame
    (when-let* ((main (neomoon-region--main-window)) (foot (neomoon-region-window 'foot))
                ((eq (neomoon-view-name (window-buffer main)) 'transcript))
                (role (car (split-string (buffer-local-value 'neomoon-view-arg (window-buffer main)))))
                ((with-current-buffer (window-buffer foot)
                   (and (derived-mode-p 'neomoon-talk-compose-mode) (not (equal role neomoon-talk--compose-role))))))
      (set-window-buffer foot (neomoon-talk-compose-open role)))))

(add-hook 'window-buffer-change-functions #'neomoon-talk--follow-main)

;;;; Apps
;; One form per feature; :was is its id before the rename, :aliases its old variables.

(neomoon-app neomoon-talk-compose
  :commands ((neomoon-talk "t" "talk" foot))
  :aliases ((nm-compose-emoji . neomoon-talk-compose-emoji)
            (nm-compose-history-size . neomoon-talk-compose-history-size))
  :offers (neomoon-talk-goto-functions)
  :points ((neomoon-start-hook . neomoon-talk--start)))
(neomoon-app neomoon-talk-rewind :was nm-rewind
  :commands ((neomoon-talk-rewind "R" "talk"))
  :points ((neomoon-setup-hook . neomoon-talk--rewind-key)))
(neomoon-app neomoon-talk-living :was nm-living
  :commands ((neomoon-talk-living-edit "e" "talk")))
(provide 'neomoon-talk)
;;; neomoon-talk.el ends here
