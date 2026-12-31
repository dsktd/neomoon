;;; neomoon-inbox.el --- What waits on the user: permission cards, reviews, questions -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; Everything that waits on the user is one list (MISSION 12: calm, so one place
;; and one pill instead of a nag from each source): the permissions that are
;; `asked' in every followed session, the questions of the document "questions",
;; and the unfinished reviews of "inbox", which `session docs' serves to every
;; client.  The view `inbox' draws them in that order, each with its buttons
;; (P11), and why "inbox" is not live when it is not (P4); it only reads the
;; replica (P1).  The view `approve' is the cards of one role's permissions
;; alone.  Acting is not optimistic: a button runs the owner's own CLI
;; (`bin/neom-review', `claude-question') through `neomoon-proc' and the entry changes
;; when its document changes; a CLI that fails says so where the user
;; looks (P4).  A review decision also tells the manager, as a `say' op
;; `[decided ENTRY/DECISION=OPTION]', once the CLI recorded it.  There is no
;; Allow on a card: the owner refuses one from a device, and allowing stays the
;; terminal's (or the host popup's) until the verifier answers it.  Terms: see
;; neomoon.el.

;;;; Structure:

;; Three parts in one file: the permission cards (`approve'), the inbox (items,
;; acting, cards, the pill) and the keyboard's way through the questions.  The
;; app `neomoon-inbox' puts the pill on the strip and the inbox in its region
;; at `neomoon-start-hook'; `neomoon-inbox-questions' (once `nm-questions') needs the
;; owner's CLI, so a remote client does not start it.  On a device (no `cli')
;; a review decision is only the `say' op, shown as chosen from ui/decided
;; until the owner's entry says so, and a permission of a session in a
;; terminal is a card without buttons.

;; `neomoon-inbox-manager' ("manager"), the role a review decision is told to,
;; and `neomoon-inbox-questions-chain' (t), whether the next pending question
;; follows an answer.  The old names of both still work.

;;;; Usage:

;; `neomoon-inbox-open' shows the inbox (its tab, or a window), SPC a
;; `neomoon-inbox-approvals' the cards of one role, d on a card denies,
;; `neomoon-inbox-questions' (q) answers the pending questions in the minibuffer.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'neomoon)
(require 'neomoon-board)
(require 'neomoon-link)
(require 'neomoon-core)
(require 'neomoon-frame)
(require 'neomoon-view)
(require 'neomoon-transcript)

;;;; Customization

(defgroup neomoon-inbox nil "What waits on the user."
  :group 'neomoon :prefix "neomoon-inbox-")       ; `neomoon' once neomoon.el has it (step 20)

(defconst neomoon-inbox-manager (or (getenv "NEOMOON_SPEAKER") "manager")
  "The role a review decision is told to.")
(defconst neomoon-inbox-questions-chain t
  "Non-nil: after an answer, ask the next pending question.")

;;;; Approve
;; One card per permission that waits; Deny is an op.

(defun neomoon-inbox-approve-summary (input)
  "What the tool wants, from its INPUT: the whole command or path, lines kept."
  (let ((key (seq-find (lambda (k) (stringp (alist-get k input)))
                       '(command file_path path url pattern query))))
    (if key (alist-get key input) (if input (format "%S" input) ""))))

(defun neomoon-inbox-approve-answers (role id)
  "The records of ui/ops that answer permission ID of ROLE."
  (seq-filter (lambda (r) (equal (alist-get 'permission r) id)) (neomoon-op-list role)))

(defun neomoon-inbox-approve-allow-text (role ask)
  "What the card of ROLE says about allowing: ASK (an askd id) the host popup, a
headless ROLE the mode that has an allow, else the terminal."
  (let ((mode (ignore-errors
                (string-trim (neomoon-source-text (neomoon-service-file (format "%s/session-mode" role)))))))
    (cond (ask "allow in the host popup (neom sign)")
          ((equal mode "headless") (format "allowing needs the terminal: neom role mode %s terminal" role))
          (t "allow in the terminal"))))

(defun neomoon-inbox--asked (role)
  "The permissions of ROLE's session that wait for an answer."
  (seq-filter (lambda (p) (equal (alist-get 'state p) "asked"))
              (neomoon-get (concat "session/" role) 'permissions)))

(defun neomoon-inbox--approve-card (role p &optional fold)
  "The card (perm ID TOOL SUMMARY ANSWERS ASK WHY FOLDED) of ROLE's permission P.
FOLDED says whether TAB folded a long command (ui/folds, FOLD or perm/ID)."
  (let ((id (alist-get 'id p)))
    (list 'perm id (alist-get 'tool p) (neomoon-inbox-approve-summary (alist-get 'input p))
          (neomoon-inbox-approve-answers role id) (alist-get 'ask p)
          (neomoon-transcript-tools-str (alist-get 'input p) 'description)
          (and (alist-get (intern (or fold (concat "perm/" id))) (neomoon-get "ui/folds")) t))))

(defun neomoon-inbox--approve-nodes (role)
  "The cards of ROLE's asked permissions, each (ID . CARD)."
  (or (cl-loop for p in (neomoon-inbox--asked role)
               collect (cons (alist-get 'id p) (neomoon-inbox--approve-card role p)))
      (list (cons "none" '(none)))))

(defun neomoon-inbox-approve-deny (role id)
  "Deny permission ID of ROLE."
  (dolist (r (neomoon-inbox-approve-answers role id)) (neomoon-op-discard (alist-get 'id r)))
  (neomoon-op-deny role id))

(defun neomoon-inbox--approve-actions (role id answers ask)
  "What follows a permission's summary, on one line: that its answer is under way,
or a refusal with Deny and what is true about allowing.  ANSWERS are the records
of ui/ops for permission ID of ROLE, ASK its askd id."
  (let ((failed (seq-find (lambda (r) (eq (alist-get 'state r) 'failed)) answers)))
    (if (and answers (not failed)) (propertize "… answering" 'face 'neomoon-pending)
      (concat (and failed (propertize (format "✗ not answered: %s " (alist-get 'error failed)) 'face 'neomoon-error))
              (neomoon-widget-button "Deny" 'danger (lambda () (neomoon-inbox-approve-deny role id)))
              " " (propertize (neomoon-inbox-approve-allow-text role ask) 'face 'neomoon-time)))))

(defun neomoon-inbox-approve-draw (data role)
  "The card DATA of ROLE."
  (pcase data
    ('(none) (propertize "Nothing waits for approval.\n" 'face 'neomoon-time))
    (`(perm ,id ,tool ,summary ,answers . ,more)
     (pcase-let* ((`(,ask ,why ,folded) more)
                  (lines (split-string (string-trim-right summary) "\n")) (n (length lines))
                  (long (> n (neomoon-transcript-token :fold :long)))
                  (shown (if (and long folded) (seq-take lines (neomoon-transcript-token :fold :folded)) lines))
                  (card (concat
                         (propertize (concat (neomoon-transcript-glyph :ask) " ") 'face (neomoon-transcript-face 'ask))
                         neomoon-transcript-owner
                         (propertize (format "%s%s wants to %s" (if neomoon-transcript-owner ": " "") (or tool "tool") (if (equal tool "Bash") "run" "use"))
                                     'face (neomoon-transcript-face 'ask))
                         (neomoon-transcript-tools-right
                          (propertize (if long (format "%d lines · za %s" n (if folded "open" "fold")) (format "%d line%s" n (if (= n 1) "" "s"))) 'face 'neomoon-time))
                         "\n" (and why (concat why "\n"))
                         (mapconcat (lambda (l) (propertize (concat " " l "\n") 'face (neomoon-transcript-face 'code))) shown "")
                         (and (< (length shown) n) (propertize (format " … %d more lines\n" (- n (length shown))) 'face 'neomoon-time))
                         (neomoon-inbox--approve-actions role id answers ask) "\n")))
       (add-face-text-property 0 (length card) (neomoon-transcript-tint-of 'card) t card)
       (neomoon-transcript-logged card (neomoon-transcript-colour :ask) nil (neomoon-transcript-glyph :dot))))))

(neomoon-transcript-register 'permission 'live "7 Combined: permission card" #'neomoon-inbox-approve-draw)

(defun neomoon-inbox--approve-at (answer)
  "Call ANSWER, a function of role and permission id, for the card at point."
  (let ((id (neomoon-view-key-at)))
    (if (member id '(nil "none")) (user-error "No permission here") (funcall answer neomoon-view-arg id))))

(defun neomoon-inbox-approve-deny-at () "Deny the permission at point." (interactive) (neomoon-inbox--approve-at #'neomoon-inbox-approve-deny))

(defun neomoon-inbox-approve-deny-first ()
  "Deny the oldest permission of this transcript's role that waits."
  (interactive)
  (let ((p (car (neomoon-inbox--asked neomoon-view-arg))))
    (unless p (user-error "No permission waits"))
    (neomoon-inbox-approve-deny neomoon-view-arg (alist-get 'id p))))

;; A waiting permission is a widget of the middle of its role's transcript, which the
;; window returns to, so it is in front of the user; C-c d there denies the oldest.
(defun neomoon-inbox-middle (role)
  "The cards of ROLE's asked permissions, for the middle of its transcript."
  (cl-loop for p in (neomoon-inbox--asked role)
           collect (list (concat "perm/" (alist-get 'id p)) 'widget #'neomoon-inbox-approve-draw
                         (neomoon-inbox--approve-card role p))))

(define-key (neomoon-view-keymap 'transcript) (kbd "C-c d") #'neomoon-inbox-approve-deny-first)

;; Where several agents are read together each card says whose it is, and only the card's node says
;; who gets the answer: permission ids are counted per session.
(defun neomoon-inbox--middle-several (_on all)
  "The cards of what the agents ALL ask, oldest first, each (KEY ROLE . DATA)."
  (cl-loop for (role . p) in (seq-sort-by (lambda (ask) (or (alist-get 'at (cdr ask)) 0)) #'<
                                          (cl-loop for r in all append (mapcar (apply-partially #'cons r) (neomoon-inbox--asked r))))
           for key = (format "%s/perm/%s" role (alist-get 'id p))
           collect (list key role 'widget #'neomoon-inbox-approve-draw (neomoon-inbox--approve-card role p key))))

(put 'neomoon-inbox-middle 'neomoon-transcript-several #'neomoon-inbox--middle-several)

(defun neomoon-inbox-approve-deny-oldest ()
  "Deny the oldest request on the cards of several agents, once you agreed.
One whose answer is on its way is passed over."
  (interactive)
  (neomoon-view-render)
  (pcase-let ((`(,role ,id ,tool ,summary)
               (or (cl-loop for (_ data) in neomoon-view--cells
                            do (pcase data
                                 (`(,role widget neomoon-inbox-approve-draw (perm ,id ,tool ,summary ,answers . ,_))
                                  (when (cl-every (lambda (r) (eq (alist-get 'state r) 'failed)) answers)
                                    (cl-return (list role id tool summary))))))
                   (user-error "No permission waits"))))
    (when (y-or-n-p (format "Deny %s's %s: %s? " (neomoon-role-name role) (or tool "tool") (neomoon-transcript-tools-first-line summary 60)))
      ;; it can have been answered elsewhere while this asked
      (unless (seq-some (lambda (p) (equal (alist-get 'id p) id)) (neomoon-inbox--asked role))
        (user-error "%s's request no longer waits" (neomoon-role-name role)))
      (neomoon-inbox-approve-deny role id))))

(with-eval-after-load 'neomoon-timeline
  (define-key (neomoon-view-keymap 'timeline) (kbd "C-c d") #'neomoon-inbox-approve-deny-oldest))

(neomoon-defview approve
  :reads (lambda (role) (list (list (concat "session/" role) 'permissions) (list "ui/ops")))
  :nodes #'neomoon-inbox--approve-nodes
  :draw #'neomoon-inbox-approve-draw
  :keys (define-keymap "d" #'neomoon-inbox-approve-deny-at)
  :args (lambda () (cl-loop for k in (neomoon-state-keys)
                            when (string-prefix-p "session/" k) collect (substring k 8))))

(defun neomoon-inbox-approve-open (role)
  "The buffer of ROLE's permission cards."
  (neomoon-view-open 'approve role))

;;;; Inbox
;; Permissions, then questions, then unfinished reviews, as one list of nodes.

;; The pending questions, one JSON file each, are the document "questions" of
;; the daemon; the reviews and the open permission requests are the items of the
;; served "inbox".

(defun neomoon-inbox--question-list ()
  "The open questions, oldest first."
  (sort (mapcar #'cdr (neomoon-get "questions" 'questions))
        (lambda (a b) (< (or (alist-get 'created a) 0) (or (alist-get 'created b) 0)))))

(defun neomoon-inbox--served (source)
  "The items of the served document \"inbox\" whose source is SOURCE."
  (cl-loop for (_ . e) in (neomoon-get "inbox" 'items)
           when (equal (alist-get 'source e) source) collect e))

(defvar neomoon-inbox--busy (make-hash-table :test #'equal)
  "The actions under way, so a second press of the same one does nothing.")

(defun neomoon-inbox-items ()
  "What waits: permissions, questions, then reviews.
Each is (KEY . DATA), the node of the view."
  (append
   (cl-loop for role in neomoon-roles
            append (cl-loop for p in (neomoon-inbox--asked role)
                            for (_ id . rest) = (neomoon-inbox--approve-card role p)
                            collect (cons (format "perm/%s/%s" role id) (cl-list* 'perm role id rest))))
   (cl-loop for p in (and (not (neomoon-can 'cli)) (neomoon-inbox--served "permission"))
            collect (cons (concat "asked/" (alist-get 'id p))
                          (list 'asked (alist-get 'tool p) (or (alist-get 'summary p) ""))))
   (cl-loop for q in (neomoon-inbox--question-list) collect (cons (concat "question/" (alist-get 'id q)) (list 'question q)))
   (cl-loop for e in (sort (neomoon-inbox--served "review")
                           (lambda (a b) (string> (or (alist-get 'date a) "") (or (alist-get 'date b) ""))))
            collect (cons (concat "review/" (alist-get 'id e))
                          (list 'review e (and (not (neomoon-can 'cli)) (cons (neomoon-get "ui/decided") (neomoon-op-list neomoon-inbox-manager))))))))

(defun neomoon-inbox-count ()
  "How many things wait on the user."
  (length (neomoon-inbox-items)))

;;;; Acting
;; A button runs the owner's CLI; the entry changes when its document does.

(defvar neomoon-inbox-runner #'neomoon-proc-run
  "Runs a command line: called with ARGV and a callback of (CODE OUTPUT).")

(defun neomoon-inbox--cli (key argv done)
  "Run the command ARGV for the action KEY.
DONE is called when it succeeds; a failure is reported, and KEY is free again."
  (unless (gethash key neomoon-inbox--busy)
    (puthash key t neomoon-inbox--busy)
    (funcall neomoon-inbox-runner argv
             (lambda (code out)
               (remhash key neomoon-inbox--busy)
               (if (eql code 0) (funcall done)
                 (display-warning 'neomoon-inbox (format "%s failed (%s): %s" (car (last argv 3)) code (string-trim out))
                                  :error))))))

(defun neomoon-inbox--review-cli (&rest args)
  "The command line of the review CLI with ARGS."
  (append (list "nu" (neomoon-launcher-file "bin/neom-review")) args))

(defun neomoon-inbox-decide (id decision option)
  "Record OPTION for DECISION of review ID, then tell the manager.
A device only tells the manager; ui/decided has the choice once that op settles."
  (let ((tell (lambda ()
                (neomoon-op-send neomoon-inbox-manager
                            `((op . "say") (text . ,(format "[decided %s/%s=%s]" id decision option))
                              (place . ,(format "decide %s/%s=%s" id decision option))
                              ,@(unless (neomoon-can 'cli) `((decided ,(concat id "/" decision) ,option))))))))
    (if (neomoon-can 'cli)
        (neomoon-inbox--cli (list 'decide id decision) (neomoon-inbox--review-cli "decide" id decision option) tell)
      (funcall tell))))

(defun neomoon-inbox--settled (rec)
  "Remember the choice of an accepted op's `decided', (KEY OPTION), in ui/decided."
  (pcase (alist-get 'decided rec)
    (`(,key ,option)
     (neomoon-ui-set "decided" (cons (cons key option)
                                (seq-remove (lambda (c) (equal (car c) key)) (neomoon-get "ui/decided")))))))

(add-hook 'neomoon-op-settled-functions #'neomoon-inbox--settled)

(defun neomoon-inbox-review-status (id status)
  "Set review ID to STATUS, `read' or `done'."
  (neomoon-inbox--cli (list 'status id status) (neomoon-inbox--review-cli "set" id status) #'ignore))

(defun neomoon-inbox--answer-argv (id choices text)
  "The command line that answers question ID with the list CHOICES and TEXT."
  (append (list "python3" (neomoon-launcher-file "container/claude-question") "answer" id)
          (mapcan (lambda (c) (list "--choice" c)) choices)
          (and text (not (string-empty-p text)) (list "--text" text))))

(defun neomoon-inbox-answer (id &optional option text)
  "Answer question ID with the choice OPTION and/or TEXT."
  (neomoon-inbox--cli (list 'answer id) (neomoon-inbox--answer-argv id (and option (list option)) text)
                      #'ignore))

;;;; Drawing
;; The cards of a review, a question and a permission of a session in a terminal.

(defun neomoon-inbox--review (e &optional decided)
  "The card of the review entry E.
DECIDED is the device's own choices, an alist of \"ID/DECISION\" to option,
and the manager's ops after them (their state is the buttons')."
  (let* ((id (alist-get 'id e)) (unread (equal (alist-get 'status e) "unread")))
    (concat
     (propertize (if unread "● " "○ ") 'face (if unread 'neomoon-pending 'neomoon-time))
     (propertize (format "%s  " (alist-get 'kind e)) 'face 'neomoon-time)
     (propertize (or (alist-get 'title e) "") 'face 'neomoon-title) "\n"
     (mapconcat (lambda (l) (concat "  " l "\n")) (split-string (or (alist-get 'summary e) "") "\n") "")
     (mapconcat
      (lambda (d)
        (let* ((did (alist-get 'id d))
               (chosen (or (alist-get 'chosen d) (cdr (assoc (concat id "/" did) (car decided))))))
          (concat "  " (propertize (or (alist-get 'question d) "") 'face 'neomoon-note) "\n  "
                  (mapconcat (lambda (o)
                               (neomoon-widget-op-button
                                (format "decide %s/%s=%s" id did o) o
                                (cond ((equal o chosen) 'chip-on) (chosen 'disabled)
                                      ((equal o (alist-get 'recommended d)) 'primary)
                                      (t 'secondary))
                                (and (not chosen) (lambda () (neomoon-inbox-decide id did o)))))
                             (alist-get 'options d) " ")
                  "\n")))
      (alist-get 'decisions e) "")
     (and (neomoon-can 'cli)
          (concat "  "
                  (and unread (concat (neomoon-widget-button "Mark read" 'secondary (lambda () (neomoon-inbox-review-status id "read"))) " "))
                  (neomoon-widget-button "Done" 'secondary (lambda () (neomoon-inbox-review-status id "done")))
                  "\n"))
     "\n")))

(defun neomoon-inbox--question (q)
  "The card of the question Q."
  (let ((id (alist-get 'id q)))
    (concat (propertize (format "Question · %s\n" (or (alist-get 'asker q) "")) 'face 'neomoon-title)
            "  " (replace-regexp-in-string "\n" "\n  " (or (alist-get 'text q) "")) "\n  "
            (mapconcat (lambda (o) (neomoon-widget-button o 'secondary (lambda () (neomoon-inbox-answer id o))))
                       (alist-get 'options q) " ")
            (and (eq t (alist-get 'free_text q))
                 (concat " " (neomoon-widget-button "Reply…" 'secondary
                                               (lambda () (neomoon-inbox-answer id nil (read-string "Reply: "))))))
            "\n\n")))

(defun neomoon-inbox--draw (data _arg)
  "The card DATA."
  (pcase data
    ('(none) (propertize "Nothing waits for you.\n" 'face 'neomoon-time))
    (`(down ,why) (propertize (format "Not up to date: %s\n\n" why) 'face 'neomoon-pending))
    (`(perm ,role . ,rest) (neomoon-inbox-approve-draw (cons 'perm rest) role))
    (`(asked ,tool ,summary)
     (concat (propertize (format "Permission · %s" (or tool "tool")) 'face 'neomoon-title) "\n  " summary "\n"
             (propertize "  waits in the session's terminal\n\n" 'face 'neomoon-time)))
    (`(question ,q) (neomoon-inbox--question q))
    (`(review ,e ,decided) (neomoon-inbox--review e decided))))

(defun neomoon-inbox--nodes (_arg)
  "Why \"inbox\" is not live, if so, then the cards or the line that says
nothing waits."
  (append (when-let* ((why (neomoon-link-down "inbox"))) (list (list "link" 'down why)))
          (or (neomoon-inbox-items) (list (cons "none" '(none))))))

(neomoon-defview inbox
  :reads (lambda (_) (append '(("questions") ("ui/ops") ("inbox") ("ui/shim/inbox") ("ui/decided"))
                             (mapcar (lambda (r) (list (concat "session/" r) 'permissions)) neomoon-roles)))
  :nodes #'neomoon-inbox--nodes
  :draw #'neomoon-inbox--draw)

(defun neomoon-inbox-open ()
  "Show the inbox: its tab where the shape has one, else a window."
  (interactive)
  (or (neomoon-region-show 'inbox) (pop-to-buffer (neomoon-view-open 'inbox))))

(defun neomoon-inbox-pill ()
  "\"N for you\" while something waits, else nothing; none on the phone (P12)."
  (let ((n (neomoon-inbox-count)))
    (if (or (zerop n) (eq neomoon-region-shape 'narrow)) ""
      (propertize (neomoon-region-tap (format " %d for you " n) #'neomoon-inbox-open 'neomoon-pending)
                  'help-echo "mouse-1: the inbox"))))

;;;; Questions
;; The keyboard's way through the pending questions.

(defvar neomoon-inbox--questions-sent nil "The ids answered whose file has not gone yet.")

(defun neomoon-inbox-questions-pending ()
  "The questions that wait, oldest first, without those just answered."
  (seq-remove (lambda (q) (member (alist-get 'id q) neomoon-inbox--questions-sent)) (neomoon-inbox--question-list)))

(defun neomoon-inbox--questions-line (q)
  "The one line that offers the question Q for choosing."
  (format "%s  %s: %s" (alist-get 'id q) (or (alist-get 'asker q) "?")
          (truncate-string-to-width
           (replace-regexp-in-string "[ \t\n]+" " " (or (alist-get 'text q) "")) 70 nil nil "…")))

(defun neomoon-inbox--questions-prompt (q)
  "The minibuffer prompt of the question Q: its text and what it blocks."
  (let ((blocks (alist-get 'blocks q)))
    (concat (propertize (format "%s asks" (or (alist-get 'asker q) "?")) 'face 'neomoon-title)
            (if (and (stringp blocks) (not (string-empty-p blocks))) (format " (blocks: %s)" blocks) "")
            "\n" (string-trim (or (alist-get 'text q) "")) "\n")))

(defun neomoon-inbox-questions-read (q)
  "Ask the user the question Q; (CHOICES . TEXT), either may be empty.
A choice outside its options is free text when Q takes that."
  (let* ((options (alist-get 'options q)) (free (eq t (alist-get 'free_text q)))
         (prompt (neomoon-inbox--questions-prompt q)))
    (cond ((null options) (cons nil (read-string (concat prompt "Reply: "))))
          ((eq t (alist-get 'multiple q))
           (cons (completing-read-multiple (concat prompt "Choices (comma separated): ") options nil t)
                 (if free (read-string "Note (empty for none): ") "")))
          (t (let ((pick (completing-read (concat prompt (if free "Choice or reply: " "Choice: "))
                                          options nil (not free))))
               (if (member pick options) (cons (list pick) "") (cons nil pick)))))))

(defun neomoon-inbox-questions-answer (id choices text)
  "Answer question ID with CHOICES, a list, and TEXT.
The question stays out of the pending ones once the CLI took it."
  (when (and (null choices) (string-empty-p (or text "")))
    (user-error "An answer needs a choice or some text"))
  (funcall neomoon-inbox-runner (neomoon-inbox--answer-argv id choices text)
           (lambda (code out)
             (if (eql code 0)
                 (progn (push id neomoon-inbox--questions-sent)
                        (message "Answered %s" id)
                        (when neomoon-inbox-questions-chain (neomoon-inbox--questions-next)))
               (display-warning 'neomoon-inbox-questions (format "answer %s failed (%s): %s" id code (string-trim out))
                                :error)))))

(defun neomoon-inbox--questions-next ()
  "Ask the next pending question, when one waits."
  (when (neomoon-inbox-questions-pending) (neomoon-inbox-questions)))

(defun neomoon-inbox-questions (&optional id)
  "Answer a pending question: the one with ID, the only one, or one chosen."
  (interactive)
  (let* ((pending (or (neomoon-inbox-questions-pending) (user-error "No question waits for an answer")))
         (q (cond (id (or (seq-find (lambda (q) (equal (alist-get 'id q) id)) pending)
                          (user-error "No pending question %s" id)))
                  ((null (cdr pending)) (car pending))
                  (t (let ((lines (mapcar (lambda (q) (cons (neomoon-inbox--questions-line q) q)) pending)))
                       (cdr (assoc (completing-read
                                    (format "%d questions wait: " (length pending))
                                    (lambda (string pred action)
                                      (if (eq action 'metadata)
                                          '(metadata (display-sort-function . identity))
                                        (complete-with-action action lines string pred)))
                                    nil t)
                                   lines))))))
         (answer (neomoon-inbox-questions-read q)))
    (neomoon-inbox-questions-answer (alist-get 'id q) (car answer) (cdr answer))))

;;;; Start
;; The inbox's region and its pill are put at start, not by core.

(defun neomoon-inbox--start ()
  "Put the inbox in its region and the pill on the strip."
  (neomoon-region-default 'inbox (lambda () (neomoon-view-open 'inbox)))
  (neomoon-region-strip-add #'neomoon-inbox-pill))

(defun neomoon-inbox-approvals (&optional role)
  "Open the permission cards of ROLE (default: the one in focus)."
  (interactive)
  (pop-to-buffer (neomoon-inbox-approve-open (or role (neomoon-focus-role)))))

;;;; Apps
;; One form per feature; :was is its id before the rename, :aliases its old variables.

(neomoon-app neomoon-inbox
  :commands ((neomoon-inbox-approvals "a" "talk" main))
  :aliases ((nm-inbox-manager . neomoon-inbox-manager))
  :points ((neomoon-start-hook . neomoon-inbox--start) (neomoon-transcript-middle-functions . neomoon-inbox-middle)))
(neomoon-app neomoon-inbox-questions :was nm-questions
  :needs (cli "answers through the owner's claude-question")
  :commands ((neomoon-inbox-questions "q" "talk"))
  :aliases ((nm-questions-chain . neomoon-inbox-questions-chain)))
(provide 'neomoon-inbox)
;;; neomoon-inbox.el ends here
