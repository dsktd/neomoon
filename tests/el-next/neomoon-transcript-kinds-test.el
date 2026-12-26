;;; neomoon-transcript-kinds-test.el --- the element kinds of the transcript and their snapshots -*- lexical-binding: t -*-

;; Every kind of element the transcript draws is registered with its section, renderer and
;; the board of the design; each is drawn here from fixture data and its text, faces and
;; properties are compared to tests/el-next/snapshots/transcript.eld.  A drift fails the
;; test until it is accepted on purpose: NEOMOON_SNAPSHOT_ACCEPT=1 rewrites the file.

(require 'ert)
(require 'cl-lib)
(require 'pp)
(require 'neomoon-frame)
(require 'neomoon-core)
(require 'neomoon-test-util)
(require 'neomoon-transcript)
(require 'neomoon-board)
(require 'neomoon-inbox)

(defconst neomoon-transcript-kinds-test--file
  (expand-file-name "snapshots/transcript.eld" (file-name-directory (or load-file-name buffer-file-name))))

(defconst neomoon-transcript-kinds-test--started 1794975000.0)

(defconst neomoon-transcript-kinds-test--tool
  '((id . "t1") (tool . "Bash") (started . 1794975000.0) (input (command . "ls /tmp") (description . "List the temp files"))))

(defconst neomoon-transcript-kinds-test--long
  (string-join (cl-loop for i below 14 collect (format "step %d" i)) "\n"))

(defconst neomoon-transcript-kinds-test--cases
  `(("user" (user ((id . "u1") (text . "Fix run.nu\nplease")) ,neomoon-transcript-kinds-test--started name))
    ("user, after a reply" (user ((id . "u2") (text . "And then?")) nil gap))
    ("text, first of its turn" (text ((id . "m1") (text . "Done.\n\nSecond **para**")) ,neomoon-transcript-kinds-test--started nil name))
    ("text, continued" (text ((id . "m2") (text . "More.")) nil nil more))
    ("text, last read" (text ((id . "m3") (text . "Read.")) nil nil more read))
    ("text, new" (text ((id . "m4") (text . "New one.\nTwo lines.")) nil nil more bar))
    ("unread marker" (unread 3))
    ("tool, folded" (tool ,neomoon-transcript-kinds-test--tool ((text . "a\nb") (ok . t) (started . 1794975065.0)) "closed" nil))
    ("tool, failed" (tool ,neomoon-transcript-kinds-test--tool ((text . "Exit code 2\nno") (ok . :false)) "closed" nil))
    ("tool, running" (tool ,neomoon-transcript-kinds-test--tool nil "running" nil))
    ("tool, open" (tool ,neomoon-transcript-kinds-test--tool ((text . "a\nb") (ok . t)) "closed" nil) ((t1 . t)))
    ("command, running" (widget ,#'neomoon-transcript--draw-running (:kind shell :task running :first t :last t :id "t1" :block ,neomoon-transcript-kinds-test--tool)))
    ("note" (note ((id . "n1") (type . "note") (text . "Hand-off: x"))))
    ("op, sending" (op ((id . "o1") (op . "say") (text . "typed") (state . pending))))
    ("op, failed" (op ((id . "o2") (op . "say") (text . "typed") (state . failed) (error . "input disabled"))))
    ("blocked, a young call" (blocked (:kind tool :what "Run the tests" :secs 4 :wait t :room 80)))
    ("blocked, a long call" (blocked (:kind tool :what "Run the tests" :secs 65 :limit 600 :more 1 :wait t :room 80)))
    ("blocked, an agent" (blocked (:kind agent :what "Fix the board" :secs 200 :step "Read board.el" :wait t :room 80)))
    ("blocked, compacting" (blocked (:kind compacting :what "the context" :secs 30 :wait t :room 80)))
    ("blocked, offline, retrying" (blocked (:kind offline :what "no DNS, retry 4 of 10" :secs 65 :room 80)))
    ("blocked, API down, ended" (blocked (:kind api-down :what "the API answers 529, sends again in a while" :retry t :room 80)))
    ("blocked, signed out, ended" (blocked (:kind signed-out :what "sign in again" :stuck t :room 80)))
    ("more, chat" (more 3 chat))
    ("more, commands" (more 3 commands))
    ("earlier turns" (earlier "t3" nil))
    ("earlier turns, loading" (earlier "t3" "loading"))
    ("rule" (rule "commands"))
    ("rule, chat" (rule "chat"))
    ("rule, Live empty" (rule))
    ("divider" (divider ((id . "divider:now") (type . "divider"))))
    ("live, summary" (widget ,#'neomoon-board-middle-draw (:kind summary :agents 2 :cmds 1 :progress ((done . 7) (total . 12)))))
    ("live, agent" (widget ,#'neomoon-board-middle-draw
                           (:kind agent :depth 2 :type "implementer" :label "fix history" :ago "12m" :step "Run the tests")))
    ("live, agent with five fields" (widget ,#'neomoon-board-middle-draw
                                            (:kind agent :depth 2 :type "implementer" :label "Draw Live" :purpose "Live as a live window"
                                             :ago "12m" :step "Read the guide" :progress ((done . 3) (total . 7) (eta_s . 240))
                                             :wait "build: exr 16/43" :next "write tests")))
    ("live, agent waiting on you, stale" (widget ,#'neomoon-board-middle-draw
                                                 (:kind agent :depth 2 :type "implementer" :label "fix history" :ago "3m"
                                                  :step "rm -rf target" :stale t :wait "user")))
    ("live, agent with agents" (widget ,#'neomoon-board-middle-draw
                                       (:kind agent :depth 2 :type "workflow" :label "redesign" :ago "18m" :kids 2)))
    ("live, command with progress" (widget ,#'neomoon-board-middle-draw
                                           (:kind cmd :depth 2 :label "nix build .#x" :ago "1m" :progress ((done . 3) (total . 6)) :step "compiling")))
    ("live, command" (widget ,#'neomoon-board-middle-draw (:kind cmd :depth 2 :label "cargo test" :ago "8s" :step "test a ... ok")))
    ("permission" (widget ,#'neomoon-inbox-approve-draw
                          (perm "p1" "Bash" "rm -rf x" nil nil "Clean up" nil)))
    ("permission, long" (widget ,#'neomoon-inbox-approve-draw
                                (perm "p1" "Bash" ,neomoon-transcript-kinds-test--long nil nil nil nil)))
    ("permission, long, folded" (widget ,#'neomoon-inbox-approve-draw
                                        (perm "p1" "Bash" ,neomoon-transcript-kinds-test--long nil nil nil t))))
  "The snapshot cases: (NAME NODE-DATA [FOLDS]), the data a node of each kind holds
and the ui/folds it is drawn with.")

(defun neomoon-transcript-kinds-test--norm (x)
  "X for a snapshot: functions as <fn>."
  (cond ((consp x) (cons (neomoon-transcript-kinds-test--norm (car x)) (neomoon-transcript-kinds-test--norm (cdr x))))
        ((and x (not (symbolp x)) (not (stringp x)) (functionp x)) '<fn>)
        (t x)))

(defun neomoon-transcript-kinds-test--runs (string)
  "STRING as a list of (TEXT PROPERTIES) runs; the margin strings are runs too."
  (let ((pos 0) runs)
    (while (< pos (length string))
      (let ((next (next-property-change pos string (length string))) (props nil))
        (cl-loop for (k v) on (text-properties-at pos string) by #'cddr
                 do (setq props (append props (list k (if (and (memq k '(line-prefix wrap-prefix)) (stringp v))
                                                          (neomoon-transcript-kinds-test--runs v)
                                                        (neomoon-transcript-kinds-test--norm v))))))
        (push (list (substring-no-properties string pos next) props) runs)
        (setq pos next)))
    (nreverse runs)))

(defmacro neomoon-transcript-kinds-test--with (&rest body)
  "Run BODY in a clean replica with the roles named, in UTC-5."
  (declare (indent 0))
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
     (set-time-zone-rule "EST5")
     (neomoon-state-load "roles" '((manager . "Manager")))
     (unwind-protect (progn ,@body) (set-time-zone-rule nil))))

(defun neomoon-transcript-kinds-test--drawn ()
  "Every case drawn: ((NAME . SNAPSHOT) ...)."
  (neomoon-transcript-kinds-test--with
    (mapcar (lambda (c)
              (neomoon-state-load "ui/folds" (nth 2 c))
              (cons (car c) (neomoon-transcript-kinds-test--runs (neomoon-transcript--draw (copy-tree (cadr c) t) "manager"))))
            neomoon-transcript-kinds-test--cases)))

(ert-deftest neomoon-transcript-kinds-every-kind-is-registered-with-section-renderer-and-board ()
  (dolist (entry neomoon-transcript-kinds)
    (let ((p (cdr entry)))
      (should (or (memq (plist-get p :section) '(chat live commands)) (functionp (plist-get p :section))))
      (should (functionp (plist-get p :draw)))
      (should (string-prefix-p "7 Combined" (plist-get p :board)))))
  (dolist (kind '(rule user text op more earlier tool note live permission))
    (should (assq kind neomoon-transcript-kinds))))

(ert-deftest neomoon-transcript-kinds-an-unregistered-kind-fails-to-draw ()
  (should-error (neomoon-transcript--draw '(bogus 1) "manager") :type 'error)
  (should-error (neomoon-transcript--draw `(widget ,(lambda (&rest _) "x") nil) "manager") :type 'error))

(ert-deftest neomoon-transcript-kinds-every-kind-has-a-snapshot-case ()
  "A kind added without a case here fails: its look would go unwatched."
  (dolist (entry neomoon-transcript-kinds)
    (should (seq-some (lambda (c) (equal (car (neomoon-transcript--kind-of (cadr c))) (car entry)))
                      neomoon-transcript-kinds-test--cases))))

(ert-deftest neomoon-transcript-kinds-every-node-of-a-session-is-a-registered-kind ()
  (neomoon-transcript-kinds-test--with
    (neomoon-state-load "session/manager" (neomoon-test-json (expand-file-name "fixtures/mixed.state.json"
                                                                          (file-name-directory (directory-file-name (file-name-directory neomoon-transcript-kinds-test--file))))))
    (dolist (node (neomoon-transcript--nodes "manager"))
      (should (neomoon-transcript--kind-of (cdr node))))))

(ert-deftest neomoon-transcript-kinds-drawn-from-fixtures-match-their-snapshots ()
  "Text, faces and properties of each kind; NEOMOON_SNAPSHOT_ACCEPT=1 accepts a change."
  (let ((drawn (neomoon-transcript-kinds-test--drawn)))
    (if (getenv "NEOMOON_SNAPSHOT_ACCEPT")
        (with-temp-file neomoon-transcript-kinds-test--file
          (insert ";; Snapshots of neomoon-transcript-kinds-test.el; NEOMOON_SNAPSHOT_ACCEPT=1 rewrites them.\n")
          (let ((print-length nil) (print-level nil)) (pp drawn (current-buffer))))
      (let ((stored (with-temp-buffer (insert-file-contents neomoon-transcript-kinds-test--file) (read (current-buffer)))))
        (dolist (d drawn)
          (should (equal (cdr d) (cdr (assoc (car d) stored)))))
        (should (= (length drawn) (length stored)))))))

(provide 'neomoon-transcript-kinds-test)
;;; neomoon-transcript-kinds-test.el ends here
