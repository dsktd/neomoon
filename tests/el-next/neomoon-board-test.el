;;; neomoon-board-test.el --- the board, its detail and sources, and the apps that act on its rows -*- lexical-binding: t -*-

;; Five apps of one file: the board with its detail view and the sources it
;; reads, the queue, the NEXT view, the heavy job's stop and the local model's
;; row.

(require 'ert)
(require 'cl-lib)
(require 'neomoon-frame)
(require 'neomoon-core)
(require 'neomoon-test-stub)
(require 'neomoon-test-util)
(require 'neomoon-board)
(require 'neomoon-preset)


;;;; Sources

(defconst neomoon-board-test--source-root
  (expand-file-name "fixtures/board/root" (file-name-directory (or load-file-name buffer-file-name)))
  "A workspace root with the data files, trimmed copies of the live ones.")

(defmacro neomoon-board-test--source-with (&rest body)
  "Run BODY on a fresh replica with `neomoon-root' on the fixtures."
  `(let ((neomoon-root neomoon-board-test--source-root) (neomoon-state--docs (make-hash-table :test #'equal))
         (neomoon-source--seen (make-hash-table :test #'equal))
         (neomoon-state--dirty nil) (neomoon-state--subs nil))
     ,@body))

(defun neomoon-board-test--tasks (records)
  "Load RECORDS as the document \"tasks\" `session docs' serves: by id."
  (neomoon-state-load "tasks" `((tasks . ,(mapcar (lambda (tk) (cons (intern (alist-get 'id tk)) tk)) records)))))

(defun neomoon-board-test--queue (entries)
  "Load ENTRIES as the document \"queue\" `session docs' serves: by id."
  (neomoon-state-load "queue" `((queue . ,(mapcar (lambda (e) (cons (intern (alist-get 'id e)) e)) entries)))))

(defun neomoon-board-test--tracker (entries)
  "Load ENTRIES as the document \"tracker\": by id, the position for one without."
  (neomoon-state-load "tracker" `((tracker . ,(cl-loop for e in entries for i from 0
                                                       collect (cons (intern (or (alist-get 'id e) (format "n%d" i))) e))))))

(defconst neomoon-board-test--queued
  '(((id . "101") (title . "Port the examples page") (repo . "context") (order . "2") (agent . "implementer"))
    ((id . "102") (title . "Fix the retry loop") (repo . "context") (order . "1") (go . t))
    ((id . "104") (title . "Unordered entry") (repo . "wrapper") (owner . "mechanic extra")))
  "The fixtures' NEXT entries as the daemon serves them.")

(defun neomoon-board-test--fixture-tasks ()
  "Load the fixtures' task records as the document \"tasks\"."
  (neomoon-board-test--tasks (mapcar #'neomoon-test-json (directory-files (neomoon-service-file "tasks/records") t "\\.json\\'"))))

(ert-deftest neomoon-board-the-served-tasks-come-oldest-first ()
  (neomoon-board-test--source-with
   (neomoon-board-test--fixture-tasks)
   (should (equal (mapcar (lambda (r) (alist-get 'id r)) (neomoon-board-detail-tasks))
                  '("agent-lost-1" "build-neomacs-1" "cmd-behaviour-1")))
   (should (equal (alist-get 'state (nth 2 (neomoon-board-detail-tasks))) "running"))))

(ert-deftest neomoon-board-source-reads-usage-without-the-series ()
  (neomoon-board-test--source-with
   (neomoon-source-read "usage")
   (should (equal (neomoon-get "usage" 'five_hour 'used) 25.0))
   (should (equal (neomoon-get "usage" 'mode) "hold"))
   (should-not (neomoon-get "usage" 'series))))


;;;; Detail

(defconst neomoon-board-detail-test--dir
  (expand-file-name "fixtures/board/" (file-name-directory (or load-file-name buffer-file-name))))

(defmacro neomoon-board-detail-test--with (&rest body)
  "Run BODY on a fresh replica holding the board fixtures: sessions and the three sources."
  `(let ((neomoon-root (concat neomoon-board-detail-test--dir "root")) (neomoon-state--docs (make-hash-table :test #'equal))
         (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil))
     (dolist (kv (neomoon-test-json (concat neomoon-board-detail-test--dir "state.json")))
       (neomoon-state-load (symbol-name (car kv)) (cdr kv)))
     (neomoon-source-read "usage")
     (neomoon-board-test--queue neomoon-board-test--queued)
     (neomoon-board-test--fixture-tasks)
     (unwind-protect (progn ,@body)
       (mapc #'kill-buffer (seq-filter (lambda (b) (string-prefix-p "*nm:detail" (buffer-name b)))
                                       (buffer-list))))))

(defun neomoon-board-detail-test--text (arg)
  "The plain text of the detail view of ARG."
  (with-current-buffer (neomoon-board-detail-open arg) (neomoon-test-visible (buffer-string))))

(ert-deftest neomoon-board-detail-agent-shows-goal-state-and-current-tool ()
  (neomoon-board-detail-test--with
   (neomoon-board-test--tasks
    (append (mapcar #'cdr (neomoon-get "tasks" 'tasks))
            '(((id . "agent-toolu_a") (kind . "agent")
               (resume . ((worktree . "~/claude/step5/repo") (branch . "feature/step5") (model . "opus")
                          (brief_head . "Build step 5\nof the plan")))))))
   (let ((text (neomoon-board-detail-test--text "manager/toolu_a")))
     (should (string-match-p "^neomoon-next step 5: sources \\+ board" text))
     (should (string-match-p "Type +implementer" text))
     (should (string-match-p "State +running" text))
     (should (string-match-p "Model +opus" text))
     (should (string-match-p "Worktree +~/claude/step5/repo (feature/step5)" text))
     (should (string-match-p "Goal +Build step 5" text))
     (should (string-match-p "Now +" text))
     (should (string-match-p "Last output +Reading the plan" text))
     (should-not (string-match-p "Tokens" text)))))

(ert-deftest neomoon-board-detail-finished-agent-shows-its-result-and-last-tool ()
  (neomoon-board-detail-test--with
   (let ((text (neomoon-board-detail-test--text "manager/toolu_c")))
     (should (string-match-p "State +done" text))
     (should (string-match-p "Back" text))
     (should-not (string-match-p "Stop" text))
     (should (string-match-p "Result +Report: two findings" text))
     (should-not (string-match-p "Model" text)))))   ; not the session model: only the one the agent was started with

(ert-deftest neomoon-board-detail-task-and-queue-entry ()
  (neomoon-board-detail-test--with
   (let ((text (neomoon-board-detail-test--text "manager/cmd-behaviour-1")))
     (should (string-match-p "Kind +cmd" text))
     (should (string-match-p "State +running" text)))
   (let ((text (neomoon-board-detail-test--text "queue/102")))
     (should (string-match-p "^#102 Fix the retry loop" text))
     (should (string-match-p "Go now +yes" text)))
   (should (string-match-p "nope is gone" (neomoon-board-detail-test--text "manager/nope")))))

(ert-deftest neomoon-board-detail-web-address-is-a-link ()
  (let ((text (neomoon-board--detail-draw '(fact "Note" "https://x.test/runs/2 · 40 min") "manager/ci-2")))
    (should (string-match "https" text))
    (should (equal (get-text-property (match-beginning 0) 'neomoon-url text) "https://x.test/runs/2"))
    (should (eq (get-text-property (match-beginning 0) 'keymap text) neomoon-md-link-map))
    (should-not (get-text-property (string-match "40 min" text) 'neomoon-url text))))

(ert-deftest neomoon-board-detail-stop-and-message-go-to-the-op-layer ()
  (neomoon-board-detail-test--with
   (with-current-buffer (neomoon-board-detail-open "manager/toolu_a")
     (let (said sent)
       (cl-letf (((symbol-function 'neomoon-op-say) (lambda (role text) (push (list role text) said)))
                 ((symbol-function 'neomoon-op-send) (lambda (role op) (push (list role op) sent)))
                 ((symbol-function 'read-string) (lambda (&rest _) "hello")))
         ;; the Stop button of a running agent arms on the first press
         (goto-char (point-min))
         (search-forward " Stop ")
         (backward-char 2)
         (neomoon-widget-press)
         (should-not sent)
         (neomoon-widget-press)
         (should (equal sent '(("manager" ((op . "stop") (agent . "toolu_a") (place . "stop manager/toolu_a"))))))
         (neomoon-board--detail-act 'message)
         (should (equal said '(("manager" "[to agent toolu_a] hello")))))))))

(ert-deftest neomoon-board-detail-a-stop-is-pending-then-refused-on-the-button ()
  (neomoon-board-detail-test--with
   (let ((neomoon-op--resumed (make-hash-table :test #'equal)))
     (cl-letf (((symbol-function 'neomoon-op--transmit) #'ignore))
       (with-current-buffer (neomoon-board-detail-open "manager/toolu_a")
         (let ((before (buffer-string)))
           (neomoon-board--detail-act 'stop)
           (neomoon-view-render)
           (should (string-match-p "… Stop" (neomoon-test-visible (buffer-string))))
           (neomoon-op--done (alist-get 'id (car (neomoon-op-list))) nil "link lost before the owner answered")
           (neomoon-view-render)
           (should (string-match-p " Stop .*✗ link lost before the owner answered" (neomoon-test-visible (buffer-string))))
           (should-not (string-match-p "…" (neomoon-test-visible (buffer-string))))
           (neomoon-board--detail-act 'stop)
           (neomoon-op--done (alist-get 'id (car (neomoon-op-list))) t nil)
           (neomoon-view-render)
           (should (equal (buffer-string) before))))))))

(ert-deftest neomoon-board-detail-back-focuses-the-whole-session ()
  (neomoon-board-detail-test--with
   (with-current-buffer (neomoon-board-detail-open "manager/toolu_a") (neomoon-board-detail-back))
   (should (equal (neomoon-get "ui/focus" 'role) "manager"))
   (should-not (neomoon-get "ui/focus" 'id))))

(ert-deftest neomoon-board-detail-tracked-command-shows-progress-last-line-time-and-exit ()
  (neomoon-board-detail-test--with
   (neomoon-board-test--tasks (append (neomoon-board-detail-tasks)
                                  '(((id . "cmd-cargo-1") (kind . "cmd") (title . "cargo build") (state . "failed")
                                     (where . "manager") (started . 1000) (ended . 1125) (note . "error: could not compile")
                                     (progress . ((done . 12) (total . 345) (current . "syn")))
                                     (result . ((exit . 101) (last . "error: could not compile")))))))
   (let ((text (neomoon-board-detail-test--text "manager/cmd-cargo-1")))
     (should (string-match-p "Progress +12/345 syn" text))
     (should (string-match-p "Note +error: could not compile" text))
     (should (string-match-p "Took +2m" text))
     (should (string-match-p "Exit +101" text)))
   ;; a running task has no time taken and no exit yet
   (let ((text (neomoon-board-detail-test--text "manager/cmd-behaviour-1")))
     (should-not (string-match-p "Took\\|Exit\\|Progress" text)))))

;;;; Board

(defvar neomoon-roles)

(defun neomoon-board-test--start (roles)
  "Start the board on ROLES, without watching any file."
  (let ((neomoon-roles roles))
    (cl-letf (((symbol-function 'neomoon-source-watch) #'ignore))
      (neomoon-board--start)
      (neomoon-preset--follow-focus))))

(defconst neomoon-board-test--dir
  (expand-file-name "fixtures/board/" (file-name-directory (or load-file-name buffer-file-name))))

(defmacro neomoon-board-test--with (&rest body)
  "Run BODY on a fresh replica with the board fixtures and the roles manager and mechanic."
  `(let ((neomoon-root (concat neomoon-board-test--dir "root")) (neomoon-state--docs (make-hash-table :test #'equal))
         (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-region--defaults nil)
         (neomoon-roles '("manager" "mechanic")))
     (dolist (kv (neomoon-test-json (concat neomoon-board-test--dir "state.json")))
       (neomoon-state-load (symbol-name (car kv)) (cdr kv)))
     (neomoon-source-read "usage")
     (neomoon-board-test--queue neomoon-board-test--queued)
     (neomoon-board-test--fixture-tasks)
     (unwind-protect (progn ,@body)
       (mapc #'kill-buffer (seq-filter (lambda (b) (string-prefix-p "*nm:" (buffer-name b))) (buffer-list))))))

(defun neomoon-board-test--labels ()
  "The label and kind of every row."
  (mapcar (lambda (r) (cons (string-trim (plist-get r :label)) (plist-get r :kind))) (neomoon-board-rows)))

(ert-deftest neomoon-board-lists-the-tree-in-order ()
  (neomoon-board-test--with
   (should (equal (neomoon-board-test--labels)
                  '(("manager" . container) ("manager" . main)
                    ("neomoon-next step 5: sources + board" . agent) ("neomoon-next step 4: input" . agent)
                    ("Behaviour agent · no pick yet, 0/6 an hour, next 09:47" . cmd)
                    ("mechanic" . container) ("mechanic" . main)
                    ("other" . container) ("Audit the docs" . agent)
                    ("QUEUED (3)" . divider) ("#102 Fix the retry loop" . queued)
                    ("#101 Port the examples page" . queued) ("#104 Unordered entry" . queued))))))

(ert-deftest neomoon-board-a-tasks-link-not-live-is-the-first-row ()
  "With the docs daemon down the board says so, not an empty list (P4)."
  (neomoon-board-test--with
   (neomoon-state-load "ui/shim/tasks" '((state . down) (text . "the socket closed")))
   (should (equal (plist-get (car (neomoon-board-rows)) :label) "tasks: link down: the socket closed"))))

(ert-deftest neomoon-board-cells-are-the-old-boards-columns ()
  (neomoon-board-test--with
   (let ((main (nth 1 (neomoon-board-rows))) (agent (nth 2 (neomoon-board-rows))))
     (should (= 10 (length (neomoon-board-cells main))))
     (should (equal (nth 2 (neomoon-board-cells main)) "opus 5.5"))
     (should (equal (nth 4 (neomoon-board-cells main)) "36%"))
     (should (equal (nth 1 (neomoon-board-cells agent)) "implementer"))
     (should (equal (nth 2 (neomoon-board-cells agent)) "sonnet 5.5"))
     ;; the latest step is the agent's record's; without one it is blank, not guessed from its blocks
     (should (equal (nth 9 (neomoon-board-cells agent)) "")))))

(ert-deftest neomoon-board-has-no-done-row-and-hides-the-finished ()
  (neomoon-board-test--with
   (let ((labels (mapcar #'car (neomoon-board-test--labels))))
     (should-not (seq-find (lambda (l) (string-match-p "[0-9]+ done" l)) labels))
     (should-not (member "Audit stage 2" labels))
     (should-not (member "neomacs build 60b5bd8" labels)))
   (should-not (seq-find (lambda (r) (eq 'done (plist-get r :kind))) (neomoon-board-rows)))))

(ert-deftest neomoon-board-a-subagent-nests-under-the-agent-that-started-it ()
  (neomoon-board-test--with
   (let ((doc (neomoon-get "session/manager")))
     (neomoon-state-load "session/manager"
                    `(,@(assq-delete-all 'agents (copy-sequence doc))
                      (agents ,@(neomoon-get "session/manager" 'agents)
                              ((id . "toolu_d") (parent_block . "a1:0") (type . "explorer") (state . "running") (task_id . ""))))))
   (should (equal (mapcar (lambda (r) (plist-get r :depth)) (seq-filter (lambda (r) (eq (plist-get r :kind) 'agent)) (neomoon-board-rows)))
                  '(2 3 2 1)))))

(ert-deftest neomoon-board-focus-pin-and-follow ()
  (neomoon-board-test--with
   (save-window-excursion
     (neomoon-region-apply 'wide)
     (neomoon-board-test--start '("manager" "mechanic"))
     (neomoon-region-update)
     (let ((main (lambda () (buffer-name (window-buffer (neomoon-region-window 'main))))))
       (should (equal (funcall main) "*nm:transcript manager*"))
       (neomoon-focus-set "manager" "toolu_a")
       (should (equal (funcall main) "*nm:detail manager/toolu_a*"))
       (neomoon-board-pin)
       (should (neomoon-get "ui/focus" 'pinned))
       (neomoon-focus-set "mechanic")
       (should (equal (funcall main) "*nm:detail manager/toolu_a*"))
       (neomoon-board-pin)
       (neomoon-focus-set "mechanic")
       (should (equal (funcall main) "*nm:transcript mechanic*"))))))

(ert-deftest neomoon-board-tab-opens-and-closes-a-peek-under-an-agent-row ()
  (neomoon-board-test--with
   (with-current-buffer (neomoon-view-open 'board)
     (goto-char (point-min))
     (while (not (equal (neomoon-view-key-at) "manager/toolu_b")) (forward-line 1))
     (should-not (string-match-p "no output yet\\|⚙" (buffer-string)))
     (neomoon-board-peek)
     (neomoon-view-render)
     (should (string-match-p "no output yet\\|⚙\\|^  " (buffer-string)))
     (should (alist-get 'manager/toolu_b (neomoon-get "ui/peeks")))
     (goto-char (point-min))
     (while (not (equal (neomoon-view-key-at) "manager/toolu_b")) (forward-line 1))
     (neomoon-board-peek)
     (should-not (neomoon-get "ui/peeks" 'manager/toolu_b))
     (goto-char (point-min))
     (should-error (neomoon-board-peek) :type 'user-error))))

(ert-deftest neomoon-board-select-on-a-row-focuses-it ()
  (neomoon-board-test--with
   (with-current-buffer (neomoon-view-open 'board)
     (goto-char (point-min))
     (while (not (equal (neomoon-view-key-at) "manager/toolu_b")) (forward-line 1))
     (neomoon-board-select)
     (should (equal (neomoon-get "ui/focus" 'id) "toolu_b"))
     (neomoon-view-render)
     (goto-char (point-min))
     (while (not (equal (neomoon-view-key-at) "manager/toolu_b")) (forward-line 1))
     (should (equal (buffer-substring (line-beginning-position) (1+ (line-beginning-position))) "▶")))))

(ert-deftest neomoon-board-a-tap-brings-the-detail-forward-where-main-is-a-tab ()
  (neomoon-board-test--with
   (save-window-excursion
     (neomoon-board-test--tasks (append (neomoon-board-detail-tasks)
                                    '(((id . "tr1") (kind . "cmd") (title . "t") (state . "running")
                                       (where . "manager") (train . "Now")))))
     (neomoon-board-test--start '("manager"))
     (neomoon-region-apply 'wide)
     (let ((text (with-current-buffer (neomoon-view-open 'board)
                   (neomoon-view-render) (substring-no-properties (buffer-string)))))
       (should (string-match-p "^ TRAINS\n Now  1 running, 0 of 1 done" text)))
     (neomoon-region-apply 'slim)
     (neomoon-region-show 'work)
     (with-current-buffer (window-buffer (neomoon-region-window 'work))
       (goto-char (point-min))
       (while (not (equal (neomoon-view-key-at) "manager/toolu_b")) (forward-line 1))
       ;; moving does not leave the list; RET or a tap opens the detail's tab
       (neomoon-board-select)
       (should (neomoon-region-window 'work))
       (neomoon-board-select nil t))
     (should (equal (buffer-name (window-buffer (neomoon-region-window 'main))) "*nm:detail manager/toolu_b*")))))

(ert-deftest neomoon-board-a-row-never-shows-a-raw-tool-use-id ()
  (neomoon-board-test--with
   (should (equal (plist-get (neomoon-board--agent-row "manager" '((id . "toolu_zz") (type . "reviewer")) 1) :label)
                  "reviewer"))
   (should (equal (plist-get (neomoon-board--agent-row "manager" '((id . "toolu_zz")) 1) :label) "agent"))
   (should (equal (plist-get (neomoon-board--task-row "manager" '((id . "toolu_t") (kind . "agent")) 1) :label)
                  "agent"))))

(ert-deftest neomoon-board-finished-agents-get-no-row ()
  "The daemon's state decides: a background agent's launch result does not end it (620)."
  (let ((blocks '(((id . "p1") (type . "tool_use") (use_id . "toolu_x"))
                  ((id . "r1") (type . "tool_result") (tool_use . "toolu_x")))))
    (should (neomoon-board--agent-live-p '((state . "running") (parent_block . "p1") (task_id . "a7f3")) blocks))
    (should-not (neomoon-board--agent-live-p '((state . "done") (parent_block . "p1")) blocks))
    (should-not (neomoon-board--agent-live-p '((state . "lost") (parent_block . "p1")) blocks))
    (should-not (neomoon-board--agent-live-p '((state . "running") (parent_block . "gone")) blocks))))

(ert-deftest neomoon-board-train-items-agree-with-neom-trains-show-tasks ()
  ;; the fixture of tests/neom-trains-test.sh: the same entries, tasks, plan and gates
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (progn
      (neomoon-state-load
       "tracker"
       `((tracker . ,(mapcar (lambda (e) `(,(intern (format "%d" (nth 0 e))) (state . ,(nth 1 e)) (title . ,(nth 2 e))
                                          (tags . ,(nth 3 e)) (milestone . "R9")))
                             '((901 "DOING" "Lost one" ("agent")) (902 "DONE" "Landed one" nil)
                               (903 "DOING" "Running one" nil) (904 "TODO" "Failed one" nil)
                               (905 "TODO" "Queued one" nil) (906 "DONE" "Landed beats running" nil)
                               (907 "DROP" "Dropped" nil))))))
          (neomoon-state-load "trains" '((trains . (((id . "R9") (name . "Drill") (state . "open") (eta . ""))))
                                    (plan . ((\905 . ((must . t) (order . 1)))))
                                    (gates . (((train . "R9") (t . "g2") (state . "queued"))))))
          (neomoon-board-test--tasks '(((id . "a") (kind . "agent") (state . "lost") (item . 901) (started . 1))
                                   ((id . "b") (kind . "agent") (state . "running") (item . 903) (started . 1))
                                   ((id . "c") (kind . "agent") (state . "failed") (item . 904) (started . 5))
                                   ((id . "c2") (kind . "agent") (state . "done") (item . 904) (started . 2))
                                   ((id . "e") (kind . "agent") (state . "running") (item . 906) (started . 2))
                                   ((id . "d") (kind . "cmd") (title . "loose") (state . "queued") (train . "R9") (started . 2))))
          (should (equal (mapcar (lambda (i) (format "[%s] %s" (alist-get 'state i) (alist-get 't i)))
                                 (neomoon-board--train-items (car (neomoon-get "trains" 'trains))))
                         '("[queued] #905 Queued one" "[lost] #901 Lost one" "[landed] #902 Landed one"
                           "[working] #903 Running one" "[failed] #904 Failed one"
                           "[landed] #906 Landed beats running" "[queued] g2" "[queued] loose"))))))

(ert-deftest neomoon-board-trains-are-rebuilt-only-when-their-documents-change ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
        (neomoon-board--trains-memo nil) (builds 0))
    (neomoon-state-load "trains" '((trains . (((id . "R9") (name . "Drill") (state . "open"))))))
    (advice-add 'neomoon-board--trains-build :before (lambda () (cl-incf builds)) '((name . count)))
    (unwind-protect
        (progn
          (neomoon-board--trains)
          (neomoon-state-load "session/manager" '((blocks)))
          (neomoon-board--trains)
          (should (= builds 1))
          (neomoon-board-test--tasks '(((id . "d") (kind . "cmd") (state . "queued") (train . "R9"))))
          (should (member "queued d" (mapcar (lambda (r) (format "%s %s" (plist-get r :latest) (plist-get r :label)))
                                               (neomoon-board--trains))))
          (should (= builds 2)))
      (advice-remove 'neomoon-board--trains-build 'count))))

(ert-deftest neomoon-board-task-row-shows-progress-before-the-last-line ()
  (neomoon-board-test--with
   (neomoon-board-test--tasks (append (neomoon-board-detail-tasks)
                                  '(((id . "cmd-cargo-1") (kind . "cmd") (title . "cargo build") (state . "running")
                                     (where . "manager") (started . 1000) (note . "Compiling syn v2.0.0")
                                     (progress . ((done . 12) (total . 345) (current . "syn"))))
                                    ((id . "cmd-pv-1") (kind . "cmd") (title . "pv image") (state . "running")
                                     (where . "manager") (started . 1001) (progress . ((done . 45) (total . 100)))))))
   (let ((latest (lambda (label) (nth 9 (neomoon-board-cells (seq-find (lambda (r) (equal (plist-get r :label) label))
                                                                  (neomoon-board-rows)))))))
     (should (equal (funcall latest "cargo build") "12/345 syn · Compiling syn v2.0.0"))
     (should (equal (funcall latest "pv image") "45/100"))
     (should (equal (funcall latest "Behaviour agent · no pick yet, 0/6 an hour, next 09:47") "")))))

(ert-deftest neomoon-board-an-ended-task-lingers-ten-minutes-with-its-exit ()
  (neomoon-board-test--with
   (let ((now (float-time)))
     (neomoon-board-test--tasks (append (neomoon-board-detail-tasks)
                                    `(((id . "cmd-a") (kind . "cmd") (title . "just failed") (state . "failed")
                                       (where . "manager") (started . ,(- now 100)) (ended . ,(- now 60))
                                       (note . "error: boom") (result . ((exit . 2))))
                                      ((id . "cmd-b") (kind . "cmd") (title . "just done") (state . "done")
                                       (where . "manager") (started . ,(- now 100)) (ended . ,(- now 599)))
                                      ((id . "cmd-c") (kind . "cmd") (title . "long done") (state . "done")
                                       (where . "manager") (started . ,(- now 900)) (ended . ,(- now 601)))))))
   (let* ((rows (neomoon-board-rows)) (labels (mapcar (lambda (r) (plist-get r :label)) rows))
          (failed (neomoon-board-cells (seq-find (lambda (r) (equal (plist-get r :label) "just failed")) rows))))
     (should (member "just done" labels))
     (should-not (member "long done" labels))
     (should (equal (nth 9 failed) "exit 2 · error: boom")))))

(ert-deftest neomoon-board-toggle-column-hides-and-shows-a-column ()
  (neomoon-board-test--with
   (let ((neomoon-board-hidden-columns nil) (row (car (neomoon-board-rows))))
     (cl-letf (((symbol-function 'neomoon-settings-set)
                (lambda (_var value) (setq neomoon-board-hidden-columns value)))
               ((symbol-function 'neomoon-view-render) #'ignore))
       (should (string-match-p (regexp-quote (nth 8 (neomoon-board-cells row)))
                               (neomoon-board--draw row nil)))
       (neomoon-board-toggle-column 'status)
       (should (equal neomoon-board-hidden-columns '(status)))
       (should-not (string-match-p (regexp-quote (nth 8 (neomoon-board-cells row)))
                                   (neomoon-board--draw row nil)))
       (neomoon-board-toggle-column 'status)
       (should-not neomoon-board-hidden-columns)
       (should-error (neomoon-board-toggle-column 'bogus) :type 'user-error)))))

;;;; Queue

(defmacro neomoon-board-queue-test--with (&rest body)
  "Run BODY in the board of a fresh replica with two queued entries.
`ran' collects the tracker's argument lists, `code' and `out' are what it
answers, `on' puts point on a row and `asked' collects the confirms."
  (declare (indent 0))
  `(let* ((neomoon-root (make-temp-file "neomoon-board-queue" t)) (neomoon-state--docs (make-hash-table :test #'equal))
          (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-roles nil)
          (neomoon-source--watches nil) (ran nil) (code 0) (out "") (asked nil) (answer t)
          (neomoon-board-queue-runner (lambda (argv done) (push (cdr argv) ran) (funcall done code out))))
     (neomoon-board-test--queue '(((id . "7") (title . "First") (repo . "launcher") (agent . "implementer"))
                              ((id . "9") (title . "Second") (repo . "launcher"))))
     (cl-letf (((symbol-function 'y-or-n-p) (lambda (prompt) (push prompt asked) answer)))
       (cl-flet ((on (key) (goto-char (neomoon-view-pos key))))
         (unwind-protect (with-current-buffer (neomoon-view-open 'board) ,@body)
           (mapc (lambda (b) (when (buffer-live-p b) (kill-buffer b))) neomoon-view--live)
           (delete-directory neomoon-root t))))))

(ert-deftest neomoon-board-queue-keys-run-the-tracker-on-a-queued-row ()
  (neomoon-board-queue-test--with
    (neomoon-board--queue-keys)
    (should (eq (key-binding (kbd "M-k")) #'neomoon-board-row-key))
    (on "queue/9")
    (dolist (key '("M-k" "M-<up>" "M-j" "M-<down>" "S")) (neomoon-board-row-key key))
    (should (equal (reverse ran) '(("move" "9" "up") ("move" "9" "up") ("move" "9" "down")
                                   ("move" "9" "down") ("go" "9"))))
    ;; the divider and a key the app does not know are not taken
    (on "queue")
    (should-error (neomoon-board-row-key "S") :type 'user-error)
    (on "queue/9")
    (should-error (neomoon-board-row-key "z") :type 'user-error)))

(ert-deftest neomoon-board-queue-drop-asks-first ()
  (neomoon-board-queue-test--with
    (on "queue/7")
    (setq answer nil)
    (neomoon-board-row-key "x")
    (should (equal asked '("Drop #7 First? ")))
    (should-not ran)
    (setq answer t)
    (neomoon-board-row-key "x")
    (should (equal ran '(("state" "7" "drop"))))))

(ert-deftest neomoon-board-queue-a-failing-tracker-is-reported ()
  (neomoon-board-queue-test--with
    (setq code 2 out "no such entry\n")
    (let (warned)
      (cl-letf (((symbol-function 'display-warning) (lambda (_ text &rest _) (push text warned))))
        (on "queue/7")
        (neomoon-board-row-key "S"))
      (should (equal warned '("tracker go 7 failed (2): no such entry"))))))

(ert-deftest neomoon-board-queue-brief-is-made-from-the-entry-once ()
  (neomoon-board-queue-test--with
    (setq out "{\"id\":9,\"body\":\"Do the thing.\\n\"}")
    (on "queue/9")
    (save-window-excursion
      (neomoon-board-row-key "B")
      (let ((file (neomoon-board-queue-brief-file "9")))
        (should (equal (neomoon-source-text file) "task: 9\n\n# Second\n\nRepo: launcher\n\nDo the thing.\n"))
        ;; the entry had no agent type: it gets the default, then the brief is named
        (should (equal (reverse ran) `(("show" "9") ("set" "9" "AGENT" "implementer")
                                       ("set" "9" "BRIEF" ,file))))
        (should (equal (buffer-file-name) file))
        ;; an existing brief is only opened
        (setq ran nil)
        (with-current-buffer "*nm:board*" (neomoon-board-row-key "B"))
        (should-not ran)
        (kill-buffer (get-file-buffer file))))))

(defun neomoon-board-queue-test--org (today yesterday)
  "A tracker file with entries closed TODAY, YESTERDAY and long ago."
  (concat "* launcher\n"
          "** DONE [#B] Ship it :enhancement:\n   CLOSED: [" today " Fri 10:00]\n"
          "   :PROPERTIES:\n   :ID:       41\n   :END:\n"
          "** NEXT Still queued\n   :PROPERTIES:\n   :ID:       42\n   :END:\n"
          "** DROP Not this\n   CLOSED: [" today " Fri 11:00]\n   :PROPERTIES:\n   :ID:       43\n   :END:\n"
          "* context\n"
          "** DONE Old\n   CLOSED: [2026-01-02 Fri 09:00]\n   :PROPERTIES:\n   :ID:       5\n   :END:\n"
          "** DONE Late\n   CLOSED: [" yesterday " Thu 23:00]\n   :PROPERTIES:\n   :ID:       6\n   :END:\n"))

(ert-deftest neomoon-board-queue-done-today-lists-what-closed-today-and-reopens ()
  (neomoon-board-queue-test--with
    (let ((today (format-time-string "%Y-%m-%d"))
          (yesterday (format-time-string "%Y-%m-%d" (time-subtract nil 86400)))
          (file (neomoon-root-file "context/tracker.org")))
      (make-directory (file-name-directory file) t)
      (write-region (neomoon-board-queue-test--org today yesterday) nil file nil 'silent)
      (neomoon-source-read "queue-done")
      (should (equal (mapcar (lambda (e) (alist-get 'id e)) (neomoon-get "queue-done")) '("41" "43" "6")))
      (with-current-buffer (neomoon-view-open 'queue-done)
        (should (equal (neomoon-test-visible (buffer-string))
                       "DONE TODAY (2)\n✓ #41 Ship it  launcher   Reopen \n✗ #43 Not this  launcher   Reopen"))
        (should-error (neomoon-board-queue-reopen-at) :type 'user-error)
        (goto-char (neomoon-view-pos "43"))
        (neomoon-board-queue-reopen-at)
        (should (equal ran '(("state" "43" "todo"))))
        (save-window-excursion
          (neomoon-board-queue-visit)
          (should (looking-at-p "\\*\\* DROP Not this"))
          (kill-buffer))))))

(ert-deftest neomoon-board-queue-a-remote-client-reads-the-served-map-and-changes-nothing ()
  (neomoon-board-queue-test--with
    (let ((neomoon-transport 'remote))
      (neomoon-state-load "queue" '((queue ("9" (id . "9") (title . "Second") (order . "5"))
                                      ("7" (id . "7") (title . "First") (order . "2"))
                                      ("8" (id . "8") (title . "Last")))))
      (should (equal (mapcar (lambda (e) (alist-get 'id e)) (neomoon-board-detail-queue)) '("7" "9" "8")))
      (should (alist-get 'title (neomoon-board--queue-entry "9")))
      (should-error (neomoon-board--queue-tracker '("go" "9")) :type 'user-error)
      (should-not ran))))

(ert-deftest neomoon-board-queue-is-an-app-with-its-source-and-points ()
  (should (assq 'neomoon-board-queue neomoon-apps--table))
  (should (memq 'neomoon-board-queue-key neomoon-board-row-functions))
  (should (assoc "queue-done" neomoon-source--defs))
  (should (assq 'neomoon-board-queue-done neomoon-keys--rows)))

;;;; Next

(defmacro neomoon-board-next-test--with (&rest body)
  "Run BODY on a fresh replica holding two queued entries; `ran' collects tracker calls."
  (declare (indent 0))
  `(let* ((neomoon-root (make-temp-file "neomoon-board-next" t)) (neomoon-state--docs (make-hash-table :test #'equal))
          (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-roles nil)
          (ran nil) (neomoon-board-queue-runner (lambda (argv done) (push (cdr argv) ran) (funcall done 0 ""))))
     (neomoon-board-test--queue '(((id . "7") (title . "First") (agent . "implementer") (model . "opus") (go . t))
                              ((id . "9") (title . "Second") (owner . "mechanic"))))
     (unwind-protect (progn ,@body)
       (mapc (lambda (b) (when (buffer-live-p b) (kill-buffer b))) neomoon-view--live)
       (delete-directory neomoon-root t))))

(ert-deftest neomoon-board-next-lists-entries-and-takes-the-queue-keys ()
  (neomoon-board-next-test--with
    (with-current-buffer (neomoon-view-open 'next)
      (let ((text (substring-no-properties (buffer-string))))
        (should (string-match-p "#7 +manager +go implementer opus · First" text))
        (should (string-match-p "#9 +mechanic +Second" text)))
      (goto-char (neomoon-view-pos "9"))
      (neomoon-board-next-key "M-k") (neomoon-board-next-key "S")
      (should (equal (reverse ran) '(("move" "9" "up") ("go" "9"))))
      (should-error (neomoon-board-next-key "z") :type 'user-error))))

(ert-deftest neomoon-board-shows-the-schedule-and-who-waits ()
  (neomoon-board-next-test--with
    (neomoon-state-load "trains" '((trains . (((id . "r1") (name . "Done one") (state . "released") (eta . ""))
                                         ((id . "r2") (name . "Now") (state . "open") (eta . "21:00"))))
                              (plan . ((\7 . ((must . t) (order . 1))) (\8 . ((must . t) (order . 2)))))))
    (neomoon-board-test--tracker '(((id . "6") (state . "DONE") (title . "x") (tags . ("fix")) (milestone . "r1"))
                               ((id . "7") (state . "DONE") (title . "Fix it") (tags . ("fix")) (milestone . "r2"))
                               ((id . "8") (state . "DOING") (title . "Add it") (tags . ("feat")) (milestone . "Now"))))
    (neomoon-board-test--tasks '(((id . "a") (kind . "agent") (state . "running") (item . 8) (started . 1))))
    (neomoon-state-load "session/manager" '((permissions . (((id . "p") (state . "asked"))))))
    (let ((neomoon-roles '("manager")))
      (should (string-match-p "wait input" (plist-get (nth 1 (neomoon-board-rows)) :latest))))))

;;;; Heavy

(defmacro neomoon-board-heavy-test--with (&rest body)
  "Run BODY in the board of a fresh replica with one heavy job and one agent task.
`on' puts point on the row of a key; `asked' collects the confirm prompts."
  `(let* ((neomoon-root (make-temp-file "neomoon-board-heavy" t)) (neomoon-state--docs (make-hash-table :test #'equal))
          (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-roles '("manager"))
          (asked nil) (answer t))
     (neomoon-board-test--tasks '(((id . "heavy-7") (kind . "heavy") (title . "cargo: build") (state . "running")
                               (where . "manager") (started . 10))
                              ((id . "heavy-8") (kind . "heavy") (title . "nix: old") (state . "done")
                               (where . "manager") (started . 5))
                              ((id . "a1") (kind . "agent") (title . "Audit") (state . "running")
                               (where . "manager") (started . 20))))
     (cl-letf (((symbol-function 'y-or-n-p) (lambda (prompt) (push prompt asked) answer)))
       (cl-flet ((on (key) (goto-char (neomoon-view-pos key)))
                 (stops () (let ((dir (neomoon-service-file "heavy/stop")))
                             (and (file-directory-p dir) (directory-files dir nil "\\`[^.]")))))
         (unwind-protect (with-current-buffer (neomoon-view-open 'board) ,@body)
           (kill-buffer "*nm:board*")
           (delete-directory neomoon-root t))))))

(ert-deftest neomoon-board-heavy-x-is-a-key-of-the-board ()
  (neomoon-board-heavy-test--with
   (neomoon-board--heavy-keys)
   (should (eq (key-binding "x") #'neomoon-board-row-key))
   (should (memq 'neomoon-board-heavy-key neomoon-board-row-functions))
   (on "task/heavy-7")
   (neomoon-board-row-key "x")
   (should (equal (stops) '("heavy-7")))
   ;; a row no app takes says so, and so does a key none of them knows
   (on "task/a1")
   (should-error (neomoon-board-row-key "x") :type 'user-error)
   (on "task/heavy-7")
   (should-error (neomoon-board-row-key "y") :type 'user-error)))

(ert-deftest neomoon-board-heavy-stop-asks-then-writes-the-request ()
  (neomoon-board-heavy-test--with
   (on "task/heavy-7")
   (neomoon-board-heavy-stop)
   (should (equal asked '("Stop cargo: build (SIGTERM)? ")))
   (should (equal (stops) '("heavy-7")))))

(ert-deftest neomoon-board-heavy-a-refused-confirm-writes-nothing ()
  (neomoon-board-heavy-test--with
   (setq answer nil)
   (on "task/heavy-7")
   (neomoon-board-heavy-stop)
   (should asked)
   (should-not (stops))))

(ert-deftest neomoon-board-heavy-other-rows-and-ended-jobs-are-refused ()
  (neomoon-board-heavy-test--with
   (on "task/a1")
   (should-error (neomoon-board-heavy-stop) :type 'user-error)
   (on "main/manager")
   (should-error (neomoon-board-heavy-stop) :type 'user-error)
   (should-not asked)
   (should-not (stops))))

;;;; Local model

(defun neomoon-board-local-model-test--row (status)
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (neomoon-state-load "local-model" status)
    (car (neomoon-board-local-model-rows))))

(ert-deftest neomoon-board-local-model-row-states ()
  (let ((now (float-time)))
    (should-not (neomoon-board-local-model-test--row nil))
    (should-not (neomoon-board-local-model-test--row `((at . ,(- now 100)) (up . t))))
    (let ((row (neomoon-board-local-model-test--row `((at . ,now) (up . t) (busy . :false) (model . "q.gguf") (tps . 42.5) (caller . "mechanic")))))
      (should (equal (plist-get row :state) "running"))
      (should (equal (plist-get row :latest) "busy: mechanic · q.gguf · 42.5 tok/s")))
    (should (equal (plist-get (neomoon-board-local-model-test--row `((at . ,now) (up . t) (busy . :false))) :latest) "idle"))
    (let ((row (neomoon-board-local-model-test--row `((at . ,now) (up . :false)))))
      (should (equal (plist-get row :state) "failed"))
      (should (equal (plist-get row :latest) "server down")))))

(ert-deftest neomoon-board-local-model-setting-writes-the-off-file ()
  (let* ((neomoon-root (make-temp-file "lm" t)) (off (neomoon-service-file "local-model/off")))
    (unwind-protect
        (progn (set-default 'neomoon-board-local-model nil)
               (should (file-exists-p off))
               (set-default 'neomoon-board-local-model t)
               (should-not (file-exists-p off)))
      (set-default 'neomoon-board-local-model t)
      (delete-directory neomoon-root t))))


;;;; Start

(ert-deftest neomoon-board-start-sets-the-regions-and-watches-the-sources ()
  (let ((neomoon-region--defaults nil)
        (neomoon-state--subs nil) watched (neomoon-transport 'local))
    (cl-letf (((symbol-function 'neomoon-source-watch) (lambda (name) (push name watched))))
      (neomoon-board--start))
    (should (assq 'work neomoon-region--defaults))
    (should (equal (sort watched #'string<) '("trains" "usage")))))

(ert-deftest neomoon-board-get-is-an-api-entry ()
  (should (assoc "board get" neomoon-api-entries)))

(ert-deftest neomoon-board-middle-shows-live-agents-and-commands-apart ()
  "The middle of a transcript shows the role's running agents and commands, a summary
line first when there are several; a done agent or one whose call is gone from the
session (a restart) has none."
  (let ((neomoon-widget-renderer 'text) (neomoon-region-shape 'wide) (neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
        (neomoon-state--subs nil) (now (float-time)))
    (neomoon-state-load
     "session/manager"
     `((blocks ((id . "c1") (type . "tool_use") (use_id . "u1") (name . "Agent") (input (description . "Done long ago")))
               ((id . "r1") (type . "tool_result") (tool_use . "u1") (text . "ok"))
               ((id . "c2") (type . "tool_use") (use_id . "u2") (name . "Agent") (started . ,(- now 125))
                (input (description . "Still at it")))
               ((id . "b2") (type . "tool_use") (agent . "a2") (tool . "Bash")))
       (agents ((id . "a1") (state . "done") (parent_block . "c1"))
               ((id . "a2") (state . "running") (type . "implementer") (parent_block . "c2"))
               ((id . "a0") (state . "running") (parent_block . "gone")))))
    (cl-letf (((symbol-function 'neomoon-board-detail-tasks)
               (lambda () `(((id . "cmd-1") (kind . "cmd") (title . "neom-land x") (state . "running") (where . "manager")
                             (started . ,(- now 30)) (note . "gate fast"))
                            ((id . "heavy-1") (kind . "heavy") (title . "nix: build .#wayfarer") (state . "running")
                             (where . "manager") (started . ,(- now 60)))
                            ((id . "svc-x") (kind . "service") (title . "proxy") (state . "running") (where . "manager"))
                            ((id . "cmd-2") (kind . "cmd") (title . "old") (state . "done") (where . "manager")
                             (started . 1) (ended . ,now))
                            ((id . "agent-x") (kind . "agent") (title . "old") (state . "lost") (where . "manager"))))))
      (let ((lines (mapcar (lambda (w) (neomoon-test-visible (funcall (nth 2 w) (nth 3 w) "manager")))
                           (neomoon-board-middle "manager"))))
        (should (= (length lines) 4))
        (should (string-match-p "Still at it" (nth 1 lines)))
        (should (string-match-p "neom-land x" (nth 2 lines)))
        ;; a heavy build left running shows; a service does not (12-19)
        (should (string-match-p "nix: build" (nth 3 lines)))
        (should-not (string-match-p "Done long ago\\|old\\|proxy" (string-join lines "\n")))))))

(ert-deftest neomoon-board-middle-agent-row-opens-its-detail ()
  "RET on a Live agent row (the property its text carries) opens that agent's detail; a command row has none."
  (let ((neomoon-widget-renderer 'text) (neomoon-region-shape 'wide) (neomoon-state--docs (make-hash-table :test #'equal))
        (neomoon-state--dirty nil) (neomoon-state--subs nil) opened)
    (neomoon-state-load
     "session/manager"
     '((blocks ((id . "c2") (type . "tool_use") (use_id . "u2") (name . "Agent") (input (description . "Still at it"))))
       (agents ((id . "a2") (state . "running") (type . "implementer") (parent_block . "c2")))))
    (cl-letf (((symbol-function 'neomoon-board-detail-tasks) (lambda () nil))
              ((symbol-function 'neomoon-board-detail-open) (lambda (arg) (setq opened arg))))
      (let ((text (funcall (nth 2 (car (neomoon-board-middle "manager"))) (nth 3 (car (neomoon-board-middle "manager"))) "manager")))
        (with-temp-buffer
          (insert text) (goto-char (point-min))
          (cl-letf (((symbol-function 'neomoon-view-key-at) #'ignore)) (neomoon-transcript-modal-enter))
          (should (equal opened "manager/a2")))))))

(ert-deftest neomoon-board-shows-an-agents-type-without-its-plugin ()
  "Every place that shows a type leaves out the plugin's prefix; the row keeps the
full name, and the agent still finds its record by it."
  (should (equal (mapcar #'neomoon-agent-type-name '("neomoon:implementer" "a:b:scout" "general-purpose" "Fix: the run" nil))
                 '("implementer" "scout" "general-purpose" "Fix: the run" nil)))
  (let ((neomoon-widget-renderer 'text) (neomoon-region-shape 'wide) (neomoon-state--docs (make-hash-table :test #'equal))
        (neomoon-state--dirty nil) (neomoon-state--subs nil) (now (float-time)))
    (neomoon-state-load
     "session/manager"
     `((blocks ((id . "c1") (type . "tool_use") (use_id . "u1") (name . "Agent") (started . ,now) (input)))
       (agents ((id . "a1") (state . "running") (type . "neomoon:implementer") (parent_block . "c1")))))
    (neomoon-board-test--tasks
     `(((id . "agent-z") (kind . "agent") (title . "neomoon:implementer") (state . "running") (where . "manager") (started . ,now))
       ((id . "agent-y") (kind . "agent") (title . "neomoon:scout") (state . "running") (where . "manager") (started . ,now))))
    (neomoon-board-test--queue '(((id . "7") (title . "First") (agent . "neomoon:reviewer"))))
    (let* ((rows (neomoon-board-rows))
           (agent (seq-find (lambda (r) (eq (plist-get r :kind) 'agent)) (seq-filter (lambda (r) (plist-get r :state)) rows)))
           (shown (concat (neomoon-board-text) "\n"
                          (mapconcat (lambda (w) (neomoon-test-visible (funcall (nth 2 w) (nth 3 w) "manager")))
                                     (neomoon-board-middle "manager") "")
                          (format "%S" (mapcar #'neomoon-board--detail-facts '("manager/a1" "manager/agent-y" "queue/7"))))))
      (should (equal (plist-get agent :type) "neomoon:implementer"))
      (should (equal (plist-get agent :record) "agent-z"))
      (should (string-match-p "implementer" shown))
      (should (string-match-p "scout" shown))
      (should (string-match-p "reviewer" shown))
      (should-not (string-match-p "neomoon:" shown)))))

(ert-deftest neomoon-board-middle-sums-up-several-live-items ()
  "More than one item puts a summary line first, with the steps of all that report them."
  (cl-letf (((symbol-function 'neomoon-board--role-rows)
             (lambda (_) '((:key "a" :depth 2 :kind agent :state "running" :label "A" :since 1)
                           (:key "c" :depth 2 :kind cmd :state "running" :label "C" :since 1 :progress ((done . 2) (total . 5)))
                           (:key "d" :depth 2 :kind cmd :state "running" :label "D" :since 1 :progress ((done . 1) (total . 3)))))))
    (let* ((neomoon-widget-renderer 'text) (nodes (neomoon-board-middle "r"))
           (first (nth 3 (car nodes))))
      (should (equal (mapcar #'car nodes) '("live/summary" "live/a" "live/c" "live/d")))
      (should (equal (plist-get first :progress) '((done . 3) (total . 8)))))))

(ert-deftest neomoon-board-middle-bands-every-other-task-with-what-is-under-it ()
  (cl-letf (((symbol-function 'neomoon-board--role-rows)
             (lambda (_) '((:key "a" :depth 2 :kind agent :state "running" :label "A" :since 1)
                           (:key "a/1" :depth 3 :kind agent :state "running" :label "A1" :since 1)
                           (:key "b" :depth 2 :kind agent :state "running" :label "B" :since 1)
                           (:key "b/1" :depth 3 :kind cmd :state "running" :label "B1" :since 1)
                           (:key "c" :depth 2 :kind cmd :state "running" :label "C" :since 1)))))
    (let* ((neomoon-widget-renderer 'text) (nodes (cdr (neomoon-board-middle "r")))
           (tint (lambda (n) (plist-get (car (last (ensure-list (get-text-property 0 'face (neomoon-transcript--draw (cdr n) "r"))))) :background))))
      (should (equal (mapcar (lambda (n) (plist-get (nth 3 n) :alt)) nodes) '(nil nil t t nil)))
      (should (equal (mapcar (lambda (n) (plist-get (nth 3 n) :last)) nodes) '(nil t nil t t)))
      (should (equal (funcall tint (nth 0 nodes)) (plist-get (neomoon-transcript-tint-of 'live) :background)))
      (should (equal (funcall tint (nth 2 nodes)) (plist-get (neomoon-transcript-tint-of 'live-alt) :background))))))

(ert-deftest neomoon-board-a-task-of-live-is-a-round-plate-with-nothing-left-of-it ()
  "The counts have no tint; a phone, or a frame without images, has bands."
  (cl-letf (((symbol-function 'neomoon-widget--svg) (lambda (cells &rest _) (make-string cells ?\s))))
    (let* ((neomoon-region-shape 'wide) (row '(:kind agent :type "scout" :purpose "P" :ago "2m" :step "S" :task "a" :detail "r/a"))
           (draw (lambda (data) (neomoon-transcript--draw (list 'widget #'neomoon-board-middle-draw data) "r")))
           (left (lambda (s) (string-search ":background" (format "%S" (get-text-property 0 'face (get-text-property 0 'line-prefix s))))))
           (rows (lambda (s) (cl-count ?\n s))) (bands (let ((neomoon-widget-renderer 'text)) (funcall draw row)))
           (neomoon-widget-renderer 'svg))
      (should (funcall left bands))
      (should-not (funcall left (funcall draw row)))
      (should (equal (get-text-property 0 'neomoon-detail (funcall draw row)) "r/a"))
      (should (= (funcall rows (funcall draw row)) (funcall rows bands)))
      (should (= (funcall rows (funcall draw (append row '(:first t :last t)))) (+ 2 (funcall rows bands))))
      (should-not (string-search ":background" (format "%S" (get-text-property 2 'face (funcall draw '(:kind summary :agents 2 :cmds 0))))))
      (let ((neomoon-region-shape 'narrow)) (should (= (funcall rows (funcall draw '(:kind cmd :label "x" :ago "1m" :task "a" :first t))) 1))))))

(ert-deftest neomoon-board-the-timeline-runs-through-live-with-each-tasks-mark ()
  "Every line has the timeline; the purpose's line has the ring, full when it waits on the user.
The elapsed time is left of it; a phone has no room there."
  (let ((neomoon-widget-renderer 'text))
    (dolist (neomoon-region-shape '(wide narrow))
      (let ((time (if (eq neomoon-region-shape 'wide) "2m " ""))
            (marks (lambda (row)
                     (mapcar (lambda (l) (string-trim (substring-no-properties (get-text-property 0 'line-prefix l))))
                             (split-string (neomoon-transcript--draw (list 'widget #'neomoon-board-middle-draw row) "r") "\n" t))))
            (row '(:kind agent :type "scout" :label "Title" :purpose "P" :step "S" :ago "2m" :task "a")))
        (should (equal (funcall marks row) (list "│" (concat time "○") "│")))
        (should (equal (funcall marks (append '(:wait "user") row)) (list "│" (concat time "●") "│" "│")))
        (should (equal (funcall marks '(:kind summary :agents 2)) '("│")))))
    (should (string-search "│" (get-text-property 0 'line-prefix (neomoon-transcript--draw '(rule "chat") "r"))))))

(ert-deftest neomoon-board-middle-shows-project-progress-only-while-something-runs ()
  "Idle, Live is empty; with something running or queued, a milestone with a DOING, STRT or NEXT item (or a running task) has
its items done of all, dropped ones left out; TODO/WAIT-only and finished ones are hidden."
  (let ((neomoon-widget-renderer 'text) (neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (neomoon-board-test--tracker '(((state . "DONE") (milestone . "Now")) ((state . "DOING") (milestone . "Now"))
                                    ((state . "DROP") (milestone . "Now")) ((state . "NEXT") (milestone . "Later")) ((state . "DONE"))
                                    ((state . "TODO") (milestone . "Idle")) ((state . "WAIT") (milestone . "Idle"))
                                    ((state . "DONE") (milestone . "Old"))))
    (cl-letf (((symbol-function 'neomoon-board--role-rows) (lambda (_) nil)))
      (should-not (neomoon-board-middle "r")))
    (dolist (state '("running" "queued"))
      (cl-letf (((symbol-function 'neomoon-board--role-rows)
                 (lambda (_) `((:key "c" :depth 2 :kind cmd :state ,state :label "C" :since 1)))))
        (should (equal (mapcar #'car (neomoon-board-middle "r")) '("live/c" "live/project/Now" "live/project/Later")))))
    (should (equal (neomoon-board--projects) '(("Now" 1 2) ("Later" 0 1))))
    (should (string-match-p "Now.*1/2" (neomoon-test-visible (neomoon-board-middle-draw '(:kind project :label "Now" :progress ((done . 1) (total . 2))) "r"))))))

(ert-deftest neomoon-board-middle-shows-the-foreground-call-while-the-turn-runs ()
  "A tool call of the role's own without its result is a Live row while the turn runs;
an answered one, an agent's, an Agent call, one still being written or one a restart cut off is not; an
idle session has none."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
        (doc (lambda (state)
               `((session (state . ,state)) (turns ((id . "t1") (state . "interrupted")) ((id . "t2") (state . "running")))
                 (blocks ((id . "c0") (turn . "t1") (type . "tool_use") (use_id . "u0") (tool . "Bash") (input (description . "Cut off")))
                         ((id . "c1") (turn . "t2") (type . "tool_use") (use_id . "u1") (tool . "Bash") (input (description . "Build it")))
                         ((id . "c2") (type . "tool_use") (use_id . "u2") (tool . "Read") (input))
                         ((id . "r2") (type . "tool_result") (tool_use . "u2"))
                         ((id . "c3") (type . "tool_use") (use_id . "u3") (tool . "Agent") (input (description . "Sub")))
                         ((id . "c4") (type . "tool_use") (use_id . "u4") (tool . "Bash") (agent . "a1"))
                         ;; still being written: nothing runs, and there is no input to name it by
                         ((id . "c5") (turn . "t2") (type . "tool_use") (use_id . "u5") (tool . "Bash") (state . "open") (input)))))))
    (neomoon-state-load "session/r" (funcall doc "running"))
    (should (equal (mapcar (lambda (row) (plist-get row :label)) (neomoon-board--foreground "r")) '("Build it")))
    (neomoon-state-load "session/r" (funcall doc "idle"))
    (should-not (neomoon-board--foreground "r"))))

(ert-deftest neomoon-board-rows-use-one-block-index ()
  "The agent rows and the live check read the index, not the blocks, while one is bound (12-12);
an agent's step is its record's."
  (let* ((blocks '(((id . "p1") (type . "tool_use") (use_id . "toolu_1") (started . 5)
                    (input . ((description . "Fix it"))))
                   ((id . "b1") (type . "tool_use") (agent . "a1") (tool . "Bash"))))
         (neomoon-board--index (neomoon-board--block-index blocks))
         (agent '((id . "a1") (state . "running") (parent_block . "p1"))))
    (should (neomoon-board--agent-live-p agent nil))
    (cl-letf (((symbol-function 'neomoon-board--blocks) (lambda (_) nil)))
      (let ((row (neomoon-board--agent-row "manager" agent 2 '(((id . "agent-f1") (kind . "agent") (state . "running")
                                                                  (title . "Fix it") (step . "Run the tests"))))))
        (should (equal (plist-get row :since) 5))
        (should (equal (plist-get row :record) "agent-f1"))
        (should (equal (plist-get row :latest) "Run the tests"))))))

(ert-deftest neomoon-board-an-agent-and-its-record-are-one-row ()
  "A background agent's record is agent-<task id>, a foreground one's carries its description:
either way the agent has one row, not a second for its record."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (neomoon-state-load
     "session/manager"
     '((blocks ((id . "c1") (type . "tool_use") (use_id . "u1") (name . "Agent") (input (description . "Back")))
               ((id . "c2") (type . "tool_use") (use_id . "u2") (name . "Agent") (input (description . "Fore"))))
       (agents ((id . "u1") (state . "running") (parent_block . "c1") (task_id . "A7F3"))
               ((id . "u2") (state . "running") (parent_block . "c2")))))
    (neomoon-board-test--tasks '(((id . "agent-a7f3") (kind . "agent") (title . "Back") (state . "running") (where . "manager"))
                                 ((id . "agent-b9") (kind . "agent") (title . "Fore") (state . "running") (where . "manager"))
                                 ((id . "cmd-1") (kind . "cmd") (title . "x") (state . "running") (where . "manager"))))
    (should (equal (mapcar (lambda (r) (plist-get r :key)) (cddr (neomoon-board--role-rows "manager")))
                   '("manager/u1" "manager/u2" "task/cmd-1")))))

(ert-deftest neomoon-board-live-item-has-the-five-fields ()
  "Purpose: the item's said, the agent's said, the item's title, the record's title; step, progress,
wait and next from the record; a running build of the agent is its wait; stale after a quiet spell."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
        (now (float-time)))
    (neomoon-board-test--tracker '(((id . "7") (state . "DOING") (title . "Live window") (said . "never ask what's going on"))
                                    ((id . "8") (state . "DOING") (title . "Other"))))
    (let* ((agent `((id . "agent-a1") (kind . "agent") (state . "running") (title . "Draw it") (item . 7) (updated . ,now)
                    (step . "Read the guide") (progress (done . 3) (total . 7) (eta_s . 240)) (next . "write tests")))
           (build `((id . "build-1") (kind . "build") (state . "running") (owner . "A1") (title . "cargo build")
                    (progress (done . 16) (total . 43) (current . "exr")) (updated . ,(- now 60))))
           (index (neomoon-board--record-index (list agent build)))
           (item (neomoon-board-live-item agent index)))
      (should (equal (plist-get item :purpose) "never ask what's going on"))
      (should (equal (plist-get item :step) "Read the guide"))
      (should (equal (plist-get item :progress) '((done . 3) (total . 7) (eta_s . 240))))
      (should (equal (plist-get item :wait) "build: exr 16/43"))
      (should (equal (plist-get item :next) "write tests"))
      (should-not (plist-get item :stale))
      ;; the build inherits its agent's purpose; it has been quiet for a minute
      (let ((b (neomoon-board-live-item build index)))
        (should (equal (plist-get b :purpose) "never ask what's going on"))
        (should (equal (plist-get b :step) "exr"))
        (should (plist-get b :stale)))
      (should (equal (plist-get (neomoon-board-live-item '((item . 8) (title . "t")) index) :purpose) "Other"))
      (should (equal (plist-get (neomoon-board-live-item '((said . "my words") (item . 8)) index) :purpose) "my words"))
      (should (equal (plist-get (neomoon-board-live-item '((title . "t")) index) :purpose) "t"))
      ;; a wait on the user wins over the build
      (should (equal (plist-get (neomoon-board-live-item (cons '(wait . "user") agent) index) :wait) "user")))))

(ert-deftest neomoon-board-middle-folds-builds-and-lifts-a-wait-on-the-user ()
  "A build its agent runs is the agent's wait line, not an item; an item waiting on the user is first."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (neomoon-board-test--tasks '(((id . "agent-a1") (kind . "agent") (title . "A") (state . "running") (where . "r"))
                                 ((id . "build-1") (kind . "build") (title . "B") (state . "running") (where . "r") (owner . "a1"))
                                 ((id . "agent-a2") (kind . "agent") (title . "C") (state . "running") (where . "r") (wait . "user"))))
    (let ((nodes (neomoon-board-middle "r")))
      (should (equal (mapcar #'car nodes) '("live/summary" "live/task/agent-a2" "live/task/agent-a1")))
      (should (equal (plist-get (nth 3 (nth 2 nodes)) :wait) "build: B"))
      ;; a command of the agent (neomoon-track's cmd task) is folded too, its note the step
      (neomoon-board-test--tasks '(((id . "agent-a1") (kind . "agent") (title . "A") (state . "running") (where . "r"))
                                   ((id . "cmd-x") (kind . "cmd") (title . "cargo build") (state . "running") (where . "r") (owner . "a1")
                                    (note . "Compiling syn v2") (progress (done . 12) (total . 345)))))
      (let ((nodes (neomoon-board-middle "r")))
        (should (equal (mapcar #'car nodes) '("live/task/agent-a1")))
        (should (equal (plist-get (nth 3 (car nodes)) :wait) "cmd: Compiling syn v2 12/345"))))))

(ert-deftest neomoon-board-middle-gives-each-crate-of-a-build-one-line-under-it ()
  "One entry for the build, on its own or as its agent's wait, then a line for each crate."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
        (neomoon-widget-renderer 'text)
        (agent '((id . "agent-a1") (kind . "agent") (title . "A") (state . "running") (where . "r")))
        (build '((id . "heavy-1") (kind . "heavy") (title . "cargo: rustc app") (state . "running") (where . "r")
                 (step . "compiling 2 crates (9 so far)\ntokio  12s\nring  9s") (progress (done . 7) (total . 120) (about . t)))))
    (dolist (tasks (list (list build) (list agent (cons '(owner . "a1") build))))
      (neomoon-board-test--tasks tasks)
      (dolist (neomoon-region-shape '(wide narrow))
        (let* ((nodes (neomoon-board-middle "r"))
               (lines (split-string (neomoon-test-visible (neomoon-board-middle-draw (nth 3 (car nodes)) "r")) "\n" t)))
          (should (= (length nodes) 1))
          (should (= (cl-count-if (lambda (l) (string-search "compiling 2 crates" l)) lines) 1))
          (should (= (cl-count-if (lambda (l) (string-search "~7/120" l)) lines) 1))   ; the whole build's bar, once
          (should (equal (mapcar #'string-trim (last lines 2)) '("tokio  12s" "ring  9s"))))))
    (should-not (string-search "\n" (plist-get (neomoon-board--task-row "r" build 1) :latest)))))

(ert-deftest neomoon-board-middle-draw-lays-out-the-five-fields ()
  "Narrow and wide: up to three lines; a line without data is left out; a wait on the user
takes the warning face."
  (let* ((neomoon-widget-renderer 'text)
         (row '(:kind agent :type "implementer" :label "Draw Live" :purpose "Live as a live window" :ago "12m"
                :step "Read the guide" :progress ((done . 3) (total . 7) (eta_s . 240)) :wait "build: exr 16/43" :next "write tests"))
         (draw (lambda (shape row) (let ((neomoon-region-shape shape)) (neomoon-board-middle-draw row "r")))))
    (let ((lines (split-string (neomoon-test-visible (funcall draw 'narrow row)) "\n" t)))
      (should (= (length lines) 4))
      (should (equal (nth 0 lines) "Draw Live"))
      (should (string-match-p "implementer Live as a live window.*12m" (nth 1 lines)))
      (should (string-match-p "└ Read the guide.*3/7 ~4m" (nth 2 lines)))
      (should (string-match-p "⏸ +build +exr 16/43 · then: write tests" (nth 3 lines))))
    (let ((lines (split-string (neomoon-test-visible (funcall draw 'wide row)) "\n" t)))
      (should (= (length lines) 4))
      (should (equal (nth 0 lines) "Draw Live"))
      (should (string-match-p "implementer.*Live as a live wi" (nth 1 lines)))
      (should (string-match-p "└ Read the guide$" (nth 2 lines)))
      (should (string-match-p "\\` *⏸ +build +exr 16/43" (nth 3 lines))))
    (should (= 1 (length (split-string (neomoon-test-visible (funcall draw 'narrow '(:kind cmd :label "x" :ago "1m"))) "\n" t))))
    (let ((s (funcall draw 'narrow '(:kind agent :label "x" :ago "1m" :wait "user"))))
      (should (eq (get-text-property (string-search "x" s) 'face s) 'neomoon-pending))
      (should (string-match-p "⏸ +you" (neomoon-test-visible s))))))

(ert-deftest neomoon-board-middle-draw-gives-the-purpose-the-window ()
  "A wide window shows a long purpose; the meter and the time keep to its end."
  (let ((neomoon-widget-renderer 'text) (neomoon-region-shape 'wide) (purpose (make-string 90 ?p)))
    (cl-letf (((symbol-function 'neomoon-widget-room) (lambda () 170)))
      (should (string-search purpose (neomoon-test-visible
                                      (neomoon-board-middle-draw `(:kind agent :type "scout" :purpose ,purpose :ago "2m") "r")))))))

(ert-deftest neomoon-board-an-agent-without-a-title-has-its-type-in-the-pill ()
  "Its record is titled by the type (12-25: an empty pill, the type as the purpose);
it says its step, and quiet once nothing came for long."
  (let* ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (neomoon-widget-renderer 'text) (neomoon-region-shape 'wide) (now (float-time))
         (line (lambda (updated)
                 (neomoon-board-test--tasks `(((id . "agent-a1") (kind . "agent") (title . "neomoon:researcher") (state . "running") (where . "r")
                                               (step . "WebFetch x.org") (started . ,(- now 20000)) (updated . ,updated) (resume (agent . "a1")))))
                 (neomoon-test-visible (neomoon-board-middle-draw (nth 3 (car (neomoon-board-middle "r"))) "r")))))
    (should (string-match-p "\\` *researcher +WebFetch x.org" (funcall line now)))
    (should-not (string-search "\n" (funcall line now)))   ; the step once, no line of its own
    (should (string-match-p " quiet 5h" (funcall line (- now 19000))))
    (should (equal (neomoon-board--task-type '((kind . "agent") (title . "Fix the board"))) ""))
    (should (equal (neomoon-board--task-type '((kind . "agent") (title . "Fix") (resume (brief . "/b")))) ""))))

(ert-deftest neomoon-board-middle-draw-puts-the-title-above-as-a-heading ()
  "A title that differs from the purpose is the entry's first line, not dim, with the
row's detail; the same text is shown once, on the pill's line."
  (let ((neomoon-widget-renderer 'text) (title "#24 scroll path: why not native"))
    (dolist (neomoon-region-shape '(wide narrow))
      (let* ((s (neomoon-board-middle-draw `(:kind agent :type "scout" :label ,title :purpose "Reading xdisp" :ago "2m"
                                             :kids 2 :detail "r/a1")
                                           "r"))
             (lines (split-string (neomoon-test-visible s) "\n" t)))
        (should (equal (car lines) title))
        (should (string-match-p "scout.*Reading xdisp · 2 agents" (nth 1 lines)))
        (should (= (length lines) 2))
        (should (memq 'bold (ensure-list (get-text-property 0 'face s))))
        (should (equal (get-text-property 0 'neomoon-detail s) "r/a1")))
      (dolist (row `((:kind agent :type "scout" :label ,title :purpose ,title :ago "2m" :kids 2)
                     (:kind cmd :label "cargo test" :ago "8s")))
        (let ((lines (split-string (neomoon-test-visible (neomoon-board-middle-draw row "r")) "\n" t)))
          (should (= (length lines) 1))))
      (let ((long (car (split-string (neomoon-test-visible
                                      (neomoon-board-middle-draw `(:kind agent :label ,(make-string 200 ?x) :purpose "p" :ago "2m") "r"))
                                     "\n"))))
        (should (string-suffix-p "…" long))
        (should (<= (string-width long) (neomoon-widget-room)))))))

(ert-deftest neomoon-board-a-lost-task-lingers-like-an-ended-one ()
  (let ((now (float-time)))
    (should (neomoon-board--task-shown-p `((state . "lost") (updated . ,(- now 60)))))
    (should-not (neomoon-board--task-shown-p `((state . "lost") (updated . ,(- now 172800)))))
    (should (neomoon-board--task-shown-p '((state . "running"))))))

;;; neomoon-board-test.el ends here

(ert-deftest neomoon-widget-an-image-is-as-wide-as-its-cells-in-a-large-font ()
  "Emacs scales images up where a character is wider than 10 pixels (12-26)."
  (let (made (neomoon-widget--images (make-hash-table :test #'equal)))
    (cl-letf (((symbol-function 'create-image) (lambda (_data &rest props) (setq made props) '(image)))
              ((symbol-function 'frame-char-width) (lambda (&rest _) 13)))
      (neomoon-widget--svg 2 (lambda (w _) (format "%d" w)) 6)
      (should (eql 1 (plist-get (cddr made) :scale))))))
