;;; neomoon-board-test.el --- the board, its detail and sources, and the apps that act on its rows -*- lexical-binding: t -*-

;; Five apps of one file: the board with its detail view and the sources it
;; Four apps of one file: the board with its detail view and the sources it
;; reads, the queue, the NEXT view and a command's stop.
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

(ert-deftest neomoon-board-a-tasks-link-not-live-is-the-first-row ()
  "With the docs daemon down the board says so, not an empty list (P4)."
  (neomoon-board-test--with
   (neomoon-state-load "ui/shim/tasks" '((state . down) (text . "the socket closed")))
   (should (equal (plist-get (car (neomoon-board-rows)) :label) "tasks: link down: the socket closed"))))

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

(ert-deftest neomoon-board-the-sorted-tasks-are-kept-until-a-task-changes ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (neomoon-board-test--tasks '(((id . "b") (state . "running") (started . 2)) ((id . "a") (state . "running") (started . 1))))
    (let ((tasks (neomoon-board-detail-tasks)))
      (should (equal (mapcar (lambda (r) (alist-get 'id r)) tasks) '("a" "b")))
      (should (eq tasks (neomoon-board-detail-tasks)))
      (neomoon-state-apply "tasks" 'set '("tasks" "a" "state") "done")
      (should (equal (alist-get 'state (car (neomoon-board-detail-tasks))) "done")))))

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

(ert-deftest neomoon-board-queue-done-today-lists-what-closed-today-and-reopens ()
  (neomoon-board-queue-test--with
    (let ((today (format-time-string "[%Y-%m-%d Fri "))
          (yesterday (format-time-string "[%Y-%m-%d Thu " (time-subtract nil 86400))))
      (neomoon-state-load
       "tracker"
       `((tracker (\43 (title . "Not this") (repo . "launcher") (state . "DROP") (closed . ,(concat today "11:00]")))
                  (\41 (title . "Ship it") (repo . "launcher") (state . "DONE") (closed . ,(concat today "10:00]")))
                  (\42 (title . "Still queued") (repo . "launcher") (state . "NEXT"))
                  (\6 (title . "Late") (repo . "context") (state . "DONE") (closed . ,(concat yesterday "23:00]"))))))
      (with-current-buffer (neomoon-view-open 'queue-done)
        (should (equal (neomoon-test-visible (buffer-string))
                       "DONE TODAY (2)\n✓ #41 Ship it  launcher   Reopen \n✗ #43 Not this  launcher   Reopen"))
        (should-error (neomoon-board-queue-reopen-at) :type 'user-error)
        (goto-char (neomoon-view-pos "43"))
        (neomoon-board-queue-reopen-at)
        (should (equal ran '(("state" "43" "todo"))))))))

(ert-deftest neomoon-board-queue-an-entry-is-its-heading-or-its-card-and-no-link-or-pipe ()
  (neomoon-board-queue-test--with
    (let* ((file (neomoon-root-file "context/tracker.org"))
           (card (neomoon-root-file "context/backlog/completed/task-43 - Not-this.md")))
      (make-directory (file-name-directory card) t)
      (should (eq 0 (call-process "mkfifo" nil nil nil file)))
      (should-error (neomoon-board-queue-visit-entry "43") :type 'user-error)
      (delete-file file)
      (write-region "* r\n** DONE Old\n   :ID: 4\n** DROP Not this\n   :ID: 43\n" nil file nil 'silent)
      (save-window-excursion
        (neomoon-board-queue-visit-entry "43")
        (should (looking-at-p "\\*\\* DROP Not this"))
        (kill-buffer))
      ;; the host goes over to the board
      (rename-file file (neomoon-root-file "context/tracker-history.org"))
      (make-symbolic-link "tracker-history.org" file)
      (should-error (neomoon-board-queue-visit-entry "43") :type 'user-error)
      (write-region "id: TASK-43\n" nil card nil 'silent)
      (save-window-excursion
        (neomoon-board-queue-visit-entry "43")
        (should (equal (list (buffer-file-name) buffer-read-only) (list card t)))
        (kill-buffer))
      (delete-file card)
      (make-symbolic-link file card)
      (should-error (neomoon-board-queue-visit-entry "43") :type 'user-error))))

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
      (should (string-match-p "wait input" (plist-get (nth 1 (neomoon-board-rows)) :latest)))
      (neomoon-state-load "session/manager" `((session (compacting . ,(- (float-time) 18)))))
      (should (string-match-p "compacting .*~4[0-9]%" (plist-get (nth 1 (neomoon-board-rows)) :latest))))))

;;;; Commands in the background

(ert-deftest neomoon-board-a-build-is-one-row-under-its-agent-and-x-stops-it ()
  "Claude's list says who started a command, and `neomoon-track''s record how far it is: a sandbox shows both."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
        (neomoon-view--live nil) (neomoon-roles '("manager")) (answer nil) asked sent)
    (neomoon-state-load
     "session/manager"
     '((blocks ((id . "c1") (type . "tool_use") (use_id . "u1") (input (description . "Fix it"))))
       (agents ((id . "u1") (state . "running") (type . "implementer") (parent_block . "c1") (task_id . "a1")))
       (todos ((id . "a1") (text . "Fix it") (state . "running") (first_seen . 5) (kind . "local_agent"))
              ((id . "b1") (text . "Build it") (state . "running") (first_seen . 6) (kind . "local_bash") (agent . "a1"))
              ((id . "b2") (text . "Land it") (state . "running") (first_seen . 7) (kind . "local_bash"))
              ((id . "b0") (text . "Old") (state . "completed") (first_seen . 1) (kind . "local_bash")))))
    ;; a command that builds twice has a record of each, and the one that ended tells nothing of it
    (neomoon-board-test--tasks '(((id . "cmd-0") (kind . "cmd") (title . "nix build") (state . "done") (where . "manager") (owner . "b1") (started . 1) (ended . 2))
                                 ((id . "cmd-1") (kind . "cmd") (title . "cargo build") (state . "running") (where . "manager") (started . 3)
                                  (owner . "b1") (progress (done . 12) (total . 345) (current . "syn")))))
    (should (equal (mapcar (lambda (r) (list (plist-get r :key) (plist-get r :depth))) (cddr (neomoon-board--role-rows "manager")))
                   '(("manager/u1" 2) ("manager/b1" 3) ("manager/b2" 2))))
    (let ((build (nth 3 (assoc "live/manager/b1" (neomoon-board-middle "manager")))))
      (should (equal (plist-get build :progress) '((done . 12) (total . 345) (current . "syn"))))
      (should (equal (plist-get build :step) "syn"))
      (should (equal (plist-get build :detail) "manager/b1")))
    (should (equal (car (neomoon-board--detail-facts "manager/b1")) "Build it"))
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (prompt) (push prompt asked) answer))
              ((symbol-function 'neomoon-op-send) (lambda (role op) (push (list role (alist-get 'op op) (alist-get 'agent op)) sent))))
      (unwind-protect
          (with-current-buffer (neomoon-view-open 'board)
            (should (eq (key-binding "x") #'neomoon-board-row-key))
            (goto-char (neomoon-view-pos "manager/b1"))
            (neomoon-board-row-key "x")
            (should (equal asked '("Stop Build it? ")))
            (should-not sent)
            (setq answer t)
            (neomoon-board-row-key "x")
            (should (equal sent '(("manager" "stop" "b1"))))
            ;; a row no app takes says so, and so does a key none of them knows
            (should-error (neomoon-board-row-key "y") :type 'user-error)
            (goto-char (neomoon-view-pos "main/manager"))
            (should-error (neomoon-board-row-key "x") :type 'user-error))
        (kill-buffer "*nm:board*")))))

;;;; Start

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
                            ((id . "build-1") (kind . "build") (title . "nix: build .#wayfarer") (state . "running")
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
        ;; a build shows; a service does not (12-19)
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

(ert-deftest neomoon-board-an-agent-that-waits-on-its-own-command-keeps-its-row ()
  "Claude ends an agent whose turn is over while a command of its runs (88)."
  (let* ((neomoon-root (make-temp-file "jobs" t)) (neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
         (neomoon-state--subs nil) (file (neomoon-service-file "manager/stream/tasks.json"))
         (load (lambda (job)
                 (neomoon-state-load
                  "session/manager"
                  `((agents ((id . "u1") (state . "done") (type . "implementer") (parent_block . "gone") (task_id . "a1"))
                            ((id . "u2") (state . "done") (parent_block . "gone") (task_id . "a2"))
                            ((id . "u3") (state . "done") (parent_block . "gone") (task_id . "a3")))
                    (todos ((id . "a1") (text . "Fix it") (state . "completed") (first_seen . 5))
                           ((id . "b1") (text . "Build it") (state . ,job) (first_seen . ,(- (float-time) 125)))
                           ((id . "a3") (text . "Woken") (state . "running")))))))
         (rows (lambda () (mapcar (lambda (r) (list (plist-get r :key) (plist-get r :label) (and (plist-get r :wait) t))) (cddr (neomoon-board--role-rows "manager"))))))
    (unwind-protect
        (progn
          (make-directory (file-name-directory file) t)
          (write-region (format "{\"tasks\":[{\"task_id\":\"b1\",\"description\":\"Build it\",\"start_time\":%d,\"parent_task_id\":\"a1\"},{\"task_id\":\"a3\"}]}"
                                (* 1000 (- (floor (float-time)) 125)))
                        nil file nil 'silent)
          (funcall load "running")
          (should (equal (funcall rows) '(("manager/u1" "Fix it" t) ("manager/u3" "Woken" nil))))
          (let ((row (nth 2 (neomoon-board--role-rows "manager"))))
            (should (equal (plist-get row :latest) "waits on job: Build it, 2m"))
            (should (string-match-p "implementer" (neomoon-board--status row)))
            (should-not (string-match-p "●" (neomoon-board--status row))))
          (should (equal (plist-get (nth 3 (assoc "live/manager/u1" (neomoon-board-middle "manager"))) :wait) "job: Build it, 2m"))
          ;; the document says that the command ended: an old list keeps no row
          (funcall load "completed")
          (should (equal (funcall rows) '(("manager/u3" "Woken" nil)))))
      (delete-directory neomoon-root t))))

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
wait and next from the record; stale after a quiet spell."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
        (now (float-time)))
    (neomoon-board-test--tracker '(((id . "7") (state . "DOING") (title . "Live window") (said . "never ask what's going on"))
                                    ((id . "8") (state . "DOING") (title . "Other"))))
    (let* ((agent `((id . "agent-a1") (kind . "agent") (state . "running") (title . "Draw it") (item . 7) (updated . ,now)
                    (step . "Read the guide") (progress (done . 3) (total . 7) (eta_s . 240)) (next . "write tests")))
           (build `((id . "build-1") (kind . "build") (state . "running") (title . "cargo build")
                    (progress (done . 16) (total . 43) (current . "exr")) (updated . ,(- now 60))))
           (item (neomoon-board-live-item agent)))
      (should (equal (plist-get item :purpose) "never ask what's going on"))
      (should (equal (plist-get item :step) "Read the guide"))
      (should (equal (plist-get item :progress) '((done . 3) (total . 7) (eta_s . 240))))
      (should (equal (plist-get item :next) "write tests"))
      (should-not (plist-get item :stale))
      ;; it has been quiet for a minute
      (let ((b (neomoon-board-live-item build)))
        (should (equal (plist-get b :purpose) "cargo build"))
        (should (equal (plist-get b :step) "exr"))
        (should (plist-get b :stale)))
      (should (equal (plist-get (neomoon-board-live-item '((item . 8) (title . "t"))) :purpose) "Other"))
      (should (equal (plist-get (neomoon-board-live-item '((said . "my words") (item . 8))) :purpose) "my words"))
      (should (equal (plist-get (neomoon-board-live-item '((title . "t"))) :purpose) "t"))
      (should (equal (plist-get (neomoon-board-live-item (cons '(wait . "user") agent)) :wait) "user")))))

(ert-deftest neomoon-board-middle-shows-the-card-an-agent-works-on ()
  "Number and title on a row of an agent with a card, one of the session document's (2.0, no
record) or of a record; a narrow row cuts the title, never the number; nothing without a card."
  (let ((neomoon-widget-renderer 'text) (neomoon-state--docs (make-hash-table :test #'equal))
        (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (neomoon-board-test--tracker '(((id . "364") (title . "See the card an agent works on, wherever it runs and however long its title is"))
                                    ((id . "365") (title . "Link to the card"))))
    (neomoon-state-load
     "session/r"
     '((blocks ((id . "c1") (type . "tool_use") (use_id . "u1") (input (description . "#364 Draw the number")))
               ((id . "c2") (type . "tool_use") (use_id . "u2") (input (description . "#999 Unknown card"))))
       (agents ((id . "a1") (state . "running") (parent_block . "c1") (item . 364))
               ((id . "a2") (state . "running") (parent_block . "c2") (item . 999)))))
    (neomoon-board-test--tasks '(((id . "agent-f") (kind . "agent") (title . "Link to the card") (item . 365) (state . "running") (where . "r"))))
    (dolist (neomoon-region-shape '(wide narrow))
      (cl-letf (((symbol-function 'neomoon-widget-room) (lambda () (if (eq neomoon-region-shape 'wide) 120 44))))
        (let* ((rows (mapcar (lambda (w) (neomoon-test-visible (funcall (nth 2 w) (nth 3 w) "r"))) (cdr (neomoon-board-middle "r"))))
               (all (string-join rows)))
          (should (string-match-p "^#364 See the card an" all))
          (should (eq (not (string-match-p "its title is$" all)) (eq neomoon-region-shape 'narrow)))
          (should (string-match-p "Draw the number" all))
          (should-not (string-match-p "#364 Draw" all))
          ;; the purpose is the card's title: said once, the number before it
          (should (string-match-p "#365 Link to the card" all))
          (should (= (cl-count-if (lambda (l) (string-match-p "Link to the card" l)) (split-string all "\n")) 1))
          (should (string-match-p "#999 Unknown card" all)))))))

(ert-deftest neomoon-board-middle-lifts-a-wait-on-the-user ()
  "An item waiting on the user is first."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (neomoon-board-test--tasks '(((id . "agent-a1") (kind . "agent") (title . "A") (state . "running") (where . "r"))
                                 ((id . "agent-a2") (kind . "agent") (title . "C") (state . "running") (where . "r") (wait . "user"))))
    (should (equal (mapcar #'car (neomoon-board-middle "r")) '("live/summary" "live/task/agent-a2" "live/task/agent-a1")))))


;;; neomoon-board-test.el ends here
