;;; neomoon-board.el --- The work tree: sessions, agents, tasks and the queue, with focus and detail -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; The view `board' is a tree of rows built from the replica and nothing else
;; (P1, P7): per role a container row, the session's row, then the agents of
;; `session/ROLE' (running ones nested under the agent that started them) and the
;; task records that ran there; finished work gets no row; then the tracker queue
;; and the trains.  A row is data, (KEY . PLIST), and its cells
;; (`neomoon-board-cells') are its columns.  The clock is read when a row is drawn, never
;; kept in a row, so an idle board does not redraw (P9).  Columns the session
;; document does not carry yet (activity, tokens, where) are empty, not guessed
;; (P4).  Focus is the document ui/focus: {role, id?, pinned?}.  RET (or n and p)
;; on a row focuses it and the main region follows: the session's transcript for
;; a session row, the detail for any other; with the pin on (P) the focus stays
;; where it is (P12: calm).  The view `detail' is the one view of an agent, a
;; task or a queued entry, whichever list it came from.  Terms: see neomoon.el.

;;;; Structure:

;; The package holds the documents the board reads (the sources "queue",
;; "usage", "trains" and "tracker"; "tasks" comes through the link), the
;; detail view, the board and four apps that act on its rows: queue (move, go
;; now, drop, brief, and DONE TODAY), next (the same keys on a view of the NEXT
;; entries), heavy (stop a heavy job) and local-model (one row for the local
;; model).  One `neomoon-app' form each, so each switches off alone; :was names the
;; id the app had (`nm-queue', `nm-next', `nm-heavy', `nm-local-model') and
;; :needs what it asks of the transport.  The board offers two points,
;; `neomoon-board-row-functions' (a key on a row, taken by the first function
;; that acts) and `neomoon-board-rows-functions' (rows listed after the queue).
;; Its regions, its focus subscription and its sources go on at `neomoon-start-hook';
;; stopping an agent or messaging it goes straight to the op layer.

;;;; Configuration:

;; `neomoon-board-context-window', `-linger' (600 s an ended task stays),
;; `-peek-lines', `-hidden-columns', `-queue-tracker', `-queue-agent' and
;; `-local-model' (nil writes local-model/off).  The old nm- names still work.

;;;; Usage:

;; RET, n and p focus a row, P pins, TAB peeks under an agent.  M-k and M-j move a
;; queued row, S goes now, x drops it (or stops a heavy job), B opens its brief.
;; `neomoon-board-next' lists the NEXT entries, `neomoon-board-queue-done' shows
;; DONE TODAY, `neomoon-board-text' is `board get''s text.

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
(require 'neomoon-transcript)
(require 'neomoon-widget)

(defvar neomoon-roles)

;;;; Customization

(defgroup neomoon-board nil "The work tree and its rows."
  :group 'neomoon :prefix "neomoon-board-")      ; `neomoon' once neomoon.el has it (step 20)

(defconst neomoon-board-context-window 1000000
  "Tokens that make a session's context 100 percent.")
(defconst neomoon-board-linger 600
  "Seconds an ended task keeps its row, as on the old board.")
(defconst neomoon-board-stale-after 20
  "Seconds a running record may go without an update before Live shows its
step as stale: two of the heavy service's idle ticks.")
(defconst neomoon-board-quiet-after 900
  "Seconds without an update before Live says quiet and not running.
An agent whose parent was stopped goes without a word, so its record stays.")
(defconst neomoon-board-peek-lines 4
  "Lines of an agent's last output a peek shows.")
(defcustom neomoon-board-hidden-columns nil
  "Columns of `neomoon-board-optional-columns' a board row leaves out."
  :type '(repeat symbol) :group 'neomoon-board)
(defconst neomoon-board-queue-tracker "tracker" "The tracker's command.")
(defconst neomoon-board-queue-agent "implementer" "The agent type a new brief sets.")
(defcustom neomoon-board-local-model t
  "Non-nil: roles and jobs may use the local model.
Nil writes local-model/off under the services."
  :type 'boolean :group 'neomoon-board)

;;;; Sources
;; The files the board reads: the trains and the plan's use, and the tracker
;; until the daemon serves it (the documents "queue" and "tracker" come through
;; the link).

(defun neomoon-board--read-usage (file)
  "The use of the plan in FILE, without the series the forecast carries."
  (let ((doc (neomoon-source-json file)))
    (mapcar (lambda (k) (assq k doc)) '(now mode five_hour seven_day))))

(defun neomoon-board--read-trains (file)
  "The schedule FILE: {\"trains\": [...], \"plan\": {...}, \"gates\": [...]}.
The document keeps those three keys; the items of a train come from the
tracker and the tasks (`neomoon-board--train-items')."
  (let* ((doc (neomoon-source-json file)) (trains (alist-get 'trains doc)))
    (unless (listp trains) (error "trains is not a list"))
    `((trains . ,(append trains nil)) (plan . ,(alist-get 'plan doc))
      (gates . ,(append (alist-get 'gates doc) nil)))))

(defun neomoon-board--tracker ()
  "The tracker's entries of the document \"tracker\", each with its `id'."
  (cl-loop for (id . e) in (neomoon-get "tracker" 'tracker) collect `((id . ,(symbol-name id)) ,@e)))

;;;; Detail
;; One view of one row: an agent, a task or a queued entry.

(defun neomoon-board-detail-ago (since)
  "How long ago the epoch SINCE was, as 43s, 2m, 10h or 3d; empty without one."
  (if (not since) ""
    (let ((s (max 0 (- (float-time) since))))
      (cond ((< s 60) (format "%ds" s)) ((< s 3600) (format "%dm" (/ s 60)))
            ((< s 86400) (format "%dh" (/ s 3600))) (t (format "%dd" (/ s 86400)))))))

(defun neomoon-board-detail-find (id list)
  "The element of LIST whose id is ID."
  (seq-find (lambda (x) (equal (alist-get 'id x) id)) list))

(defvar neomoon-board--tasks-memo nil "(TASKS . RECORDS): the sorted records of the value TASKS.")

(defun neomoon-board-detail-tasks ()
  "The task records of the document \"tasks\" (by id), oldest first.
The same list until a task changes, so a caller never changes it: there are
over a thousand records, and every draw of a transcript asks."
  (let ((tasks (neomoon-get "tasks" 'tasks)))
    (unless (and neomoon-board--tasks-memo (eq tasks (car neomoon-board--tasks-memo)))
      (setq neomoon-board--tasks-memo
            (cons tasks (sort (mapcar #'cdr tasks)
                              (lambda (a b) (< (or (alist-get 'started a) 0) (or (alist-get 'started b) 0)))))))
    (cdr neomoon-board--tasks-memo)))

(defun neomoon-board-detail-queue ()
  "The queued entries in queue order.
The document is the map by id its owner serves, sorted here by order, then id."
  (let ((key (lambda (e) (cons (string-to-number (or (alist-get 'order e) "1000000"))
                               (string-to-number (or (alist-get 'id e) "0"))))))
    (sort (mapcar #'cdr (neomoon-get "queue" 'queue))
          (lambda (a b) (let ((x (funcall key a)) (y (funcall key b)))
                          (or (< (car x) (car y)) (and (= (car x) (car y)) (< (cdr x) (cdr y)))))))))

(defun neomoon-board--task-title (task)
  "TASK's title as shown.
An agent record without a description is titled by its type."
  (let ((title (alist-get 'title task)))
    (if (equal (alist-get 'kind task) "agent") (neomoon-agent-type-name title) title)))

(defun neomoon-board--detail-agent (role agent)
  "The facts of AGENT, an entry of session/ROLE's agents."
  (let* ((key (concat "session/" role)) (blocks (neomoon-get key 'blocks)) (id (alist-get 'id agent))
         (parent (neomoon-board-detail-find (alist-get 'parent_block agent) blocks))
         (input (alist-get 'input parent))
         (own (seq-filter (lambda (b) (equal (alist-get 'agent b) id)) blocks))
         (kind (lambda (type bs) (seq-filter (lambda (b) (equal (alist-get 'type b) type)) bs)))
         (answered (mapcar (lambda (b) (alist-get 'tool_use b)) (funcall kind "tool_result" own)))
         (uses (funcall kind "tool_use" own))
         (open (cl-find-if-not (lambda (b) (or (member (alist-get 'use_id b) answered)
                                               (member (alist-get 'id b) answered)))
                               uses :from-end t))
         (call (or open (car (last uses))))
         (wrap (lambda (b) (or (alist-get 'use_id b) (alist-get 'id b))))
         (result (cl-find-if (lambda (b) (member (alist-get 'tool_use b)
                                                 (list (funcall wrap parent) (alist-get 'id parent))))
                             (funcall kind "tool_result" blocks)))
         (how (alist-get 'resume (neomoon-board-detail-find (downcase (concat "agent-" id)) (neomoon-board-detail-tasks)))))
    (list (or (neomoon-transcript-tools-str input 'description) id)
          (cons "Type" (neomoon-agent-type-name (alist-get 'type agent))) (cons "State" (alist-get 'state agent))
          (cons "Model" (or (alist-get 'model how) (neomoon-transcript-tools-str input 'model)))
          (cons "Worktree" (and (alist-get 'worktree how)
                                (concat (alist-get 'worktree how)
                                        (and (alist-get 'branch how) (format " (%s)" (alist-get 'branch how))))))
          (cons "Started" (neomoon-board-detail-ago (alist-get 'started parent)))
          (cons "Goal" (or (alist-get 'brief_head how)
                           (neomoon-transcript-tools-first-line (neomoon-transcript-tools-str input 'prompt) 300)))
          (cons (if open "Now" "Last tool") (and call (neomoon-transcript-tools-label (alist-get 'tool call))))
          (cons "Last output" (neomoon-transcript-tools-first-line (alist-get 'text (car (last (funcall kind "text" own)))) 300))
          (cons "Result" (and result (neomoon-transcript-tools-first-line (alist-get 'text result) 300))))))

(defun neomoon-board-detail-progress (task)
  "The progress of TASK as \"12/345 syn\", or nil without one.
That is done, total and the current step."
  (let ((progress (alist-get 'progress task)))
    (and progress (string-trim-right (format "%s/%s %s" (alist-get 'done progress) (alist-get 'total progress)
                                             (or (alist-get 'current progress) ""))))))

(defun neomoon-board--detail-task (task)
  "The facts of TASK, a record of the task store."
  (let ((started (alist-get 'started task)) (ended (alist-get 'ended task))
        (exit (alist-get 'exit (alist-get 'result task))))
    (list (neomoon-board--task-title task)
          (cons "Kind" (alist-get 'kind task)) (cons "State" (alist-get 'state task))
          (cons "Where" (alist-get 'where task))
          (cons "Started" (neomoon-board-detail-ago started))
          (cons "Took" (and started ended (neomoon-board-detail-ago (- (float-time) (- ended started)))))
          (cons "Exit" (and exit (format "%s" exit)))
          (cons "Progress" (neomoon-board-detail-progress task))
          (cons "Note" (alist-get 'note task)) (cons "Lost" (alist-get 'lost task))
          (cons "Resumed" (and (alist-get 'resumes task) (format "%s times" (alist-get 'resumes task))))
          (cons "Log" (alist-get 'log task))
          (cons "Result" (and (alist-get 'result task) (format "%S" (alist-get 'result task)))))))

(defun neomoon-board--detail-entry (entry)
  "The facts of ENTRY, a queued tracker entry."
  (list (format "#%s %s" (alist-get 'id entry) (alist-get 'title entry))
        (cons "State" "queued") (cons "Repo" (alist-get 'repo entry))
        (cons "Type" (neomoon-agent-type-name (alist-get 'agent entry))) (cons "Model" (alist-get 'model entry))
        (cons "Order" (alist-get 'order entry)) (cons "Go now" (and (alist-get 'go entry) "yes"))))

(defun neomoon-board--detail-facts (arg)
  "The facts of the row ARG, \"ROLE/ID\": its title, then (LABEL . TEXT) pairs."
  (let* ((i (string-search "/" arg)) (role (substring arg 0 i)) (id (substring arg (1+ i)))
         (agent (neomoon-board-detail-find id (neomoon-get (concat "session/" role) 'agents)))
         (task (neomoon-board-detail-find id (neomoon-board-detail-tasks)))
         (entry (neomoon-board-detail-find id (neomoon-board-detail-queue))))
    (cond (agent (neomoon-board--detail-agent role agent)) (task (neomoon-board--detail-task task))
          (entry (neomoon-board--detail-entry entry)) (t (list (format "%s is gone" id))))))

(defun neomoon-board--detail-nodes (arg)
  "The nodes of the detail of ARG: its title, then one per fact that has a value."
  (let* ((facts (neomoon-board--detail-facts arg)) (i (string-search "/" arg))
         (agent (neomoon-board-detail-find (substring arg (1+ i))
                                 (neomoon-get (concat "session/" (substring arg 0 i)) 'agents))))
    (cl-list* (cons "head" `(head ,(car facts)))
              (cons "actions" `(actions ,(equal (alist-get 'state agent) "running") ,(neomoon-op-at (neomoon-board--stop-place arg))))
          (cl-loop for (label . text) in (cdr facts)
                   when (and text (not (equal text ""))) collect (cons label `(fact ,label ,(format "%s" text)))))))

(defun neomoon-board--stop-place (arg)
  "Where the stop op of the agent row ARG shows."
  (concat "stop " arg))

(defun neomoon-board--detail-draw (data arg)
  "The text of the node DATA, drawn for ARG.
DATA: (head TITLE), (actions RUNNING STOP), (fact LABEL TEXT).  STOP is the
stop op's record, in the data so a change redraws."
  (pcase data
    (`(head ,title) (concat (propertize title 'face 'neomoon-title) "\n"))
    (`(actions ,running ,_)
     (concat (neomoon-widget-button "‹ Back" 'secondary #'neomoon-board-detail-back :help "q")
             (and running (concat " " (neomoon-widget-op-button (neomoon-board--stop-place arg) "Stop" 'danger
                                                           (lambda () (neomoon-board--detail-act 'stop))
                                                           :confirm t :help "s")))
             "\n\n"))
    (`(fact ,label ,text) (format "%-12s %s\n" (propertize label 'face 'neomoon-time) (neomoon-md-plain text)))))

(defun neomoon-board--detail-act (op)
  "Stop the agent of the row shown, or message it (OP: `stop' or `message').
A stop is the shim's `stop' op for that agent; a message is a say to the
session that names the agent."
  (let* ((arg neomoon-view-arg) (i (string-search "/" arg))
         (role (substring arg 0 i)) (id (substring arg (1+ i))))
    (pcase op
      ('message (neomoon-op-say role (format "[to agent %s] %s" id (read-string "Message: "))))
      (_ (neomoon-op-send role `((op . "stop") (agent . ,id) (place . ,(neomoon-board--stop-place arg))))))))

(defun neomoon-board-detail-back ()
  "Bring the whole session of this row back to the main region."
  (interactive)
  (neomoon-ui-set "focus" `((role . ,(car (split-string neomoon-view-arg "/"))))))

(neomoon-defview detail
  :reads (lambda (arg) (append (mapcar (lambda (seg) (list (concat "session/" (car (split-string arg "/"))) seg)) '(blocks agents session)) '(("tasks") ("queue") ("ui/ops"))))
  :nodes #'neomoon-board--detail-nodes
  :draw #'neomoon-board--detail-draw
  :keys (define-keymap "s" (lambda () (interactive) (neomoon-board--detail-act 'stop))
                       "m" (lambda () (interactive) (neomoon-board--detail-act 'message))
                       "q" #'neomoon-board-detail-back "g" #'neomoon-view-render))

(defun neomoon-board-detail-open (arg)
  "The buffer showing the detail of ARG, \"ROLE/ID\"."
  (neomoon-view-open 'detail arg))

;;;; Board
;; The rows, the view and the focus.

(neomoon-theme--defaces
 (neomoon-board-container "A board's container row: on the panel grey." :inherit bold :background surf :extend t))

;; An overline's colour is not resolved by `neomoon-theme--defaces'
(defface neomoon-board-session `((t :inherit bold :overline ,(neomoon-theme-color 'line) :extend t))
  "A board's session divider: its speaker colours it." :group 'neomoon)


(defun neomoon-board--blocks (role) (neomoon-get (concat "session/" role) 'blocks))

(defvar neomoon-board--index nil
  "While one role's rows are built: (BY-ID ANSWERED), its blocks by id and the
tool uses that have a result.")

(defun neomoon-board--block-index (blocks)
  "The index of BLOCKS for `neomoon-board--index', built in one pass."
  (let ((by-id (make-hash-table :test #'equal)) (answered (make-hash-table :test #'equal)))
    (dolist (b blocks (list by-id answered))
      (puthash (alist-get 'id b) b by-id)
      (when (equal (alist-get 'type b) "tool_result") (puthash (alist-get 'tool_use b) t answered)))))

(defun neomoon-board--block (id blocks)
  "The block ID of BLOCKS, from the index while one is bound."
  (if neomoon-board--index (gethash id (nth 0 neomoon-board--index)) (neomoon-board-detail-find id blocks)))

(defun neomoon-board--agent-record (agent label records)
  "The task record of AGENT among RECORDS, the role's.
A background agent's is agent-<its task id>; before that id comes, and for a
foreground agent, it is the running agent record titled LABEL (the hook names
the record by the Agent call's description)."
  (let ((task (alist-get 'task_id agent)))
    (seq-find (lambda (r) (and (equal (alist-get 'kind r) "agent")
                               (if (member task '(nil ""))
                                   (and (equal (alist-get 'state r) "running") (equal (alist-get 'title r) label))
                                 (equal (alist-get 'id r) (concat "agent-" (downcase task))))))
              records)))

(defun neomoon-board--open-jobs (role)
  "The background tasks open in ROLE's session: its agents and commands.
Claude's list, as the broker keeps it: only there a command names the agent
that started it (`parent_task_id').  The document says which of them still
run.  Nil for a role of another host, whose list is not here."
  (let ((open (cl-loop for td in (neomoon-get (concat "session/" role) 'todos)
                       when (equal (alist-get 'state td) "running") collect (alist-get 'id td)))
        (file (neomoon-service-file (format "%s/stream/tasks.json" role))))
    (and open (not (neomoon-role-host role)) (file-readable-p file)
         (seq-filter (lambda (j) (member (alist-get 'task_id j) open)) (alist-get 'tasks (neomoon-source-json file))))))

(defun neomoon-board--agent-jobs (agent key jobs)
  "Those of JOBS whose KEY, `task_id' or `parent_task_id', is AGENT's task id."
  (let ((task (alist-get 'task_id agent)))
    (and (neomoon-board--text task) (seq-filter (lambda (j) (equal (alist-get key j) task)) jobs))))

(defun neomoon-board--agent-wait (agent jobs)
  "What AGENT waits on, its turn over: its own of JOBS, as \"job: WHAT, 5m\".
Nil while it works. Claude ends such an agent and wakes it when the job ends."
  (when-let* (((not (neomoon-board--agent-jobs agent 'task_id jobs))) (own (neomoon-board--agent-jobs agent 'parent_task_id jobs)))
    (format "job: %s, %s%s" (or (alist-get 'description (car own)) "a command")
            (neomoon-board-detail-ago (/ (or (alist-get 'start_time (car own)) 0) 1000.0))
            (if (cdr own) (format " (+%d more)" (length (cdr own))) ""))))

(defun neomoon-board--agent-row (role agent depth &optional records jobs)
  "The row of AGENT, an entry of the agents of ROLE's session, at DEPTH.
Its record among RECORDS (`neomoon-board--agent-record') gives its id and step,
JOBS (`neomoon-board--open-jobs') what it waits on.  Its call may have left the
document: the session's task list has its description and start too."
  (let* ((blocks (neomoon-board--blocks role)) (id (alist-get 'id agent))
         (todo (neomoon-board-detail-find (alist-get 'task_id agent) (neomoon-get (concat "session/" role) 'todos)))
         (wait (neomoon-board--agent-wait agent jobs))
         (parent (neomoon-board--block (alist-get 'parent_block agent) blocks))
         (input (alist-get 'input parent))
         (label (or (neomoon-transcript-tools-str input 'description) (neomoon-board--text (alist-get 'text todo) (alist-get 'type agent)) "agent"))
         (record (and records (neomoon-board--agent-record agent label records))))
    (list :key (concat role "/" id) :depth depth :kind 'agent
          :label (neomoon-agent-type-name label) :type (alist-get 'type agent)
          :model (or (neomoon-transcript-tools-str input 'model) "") :since (or (alist-get 'started parent) (alist-get 'first_seen todo))
          :state (if (equal (alist-get 'state agent) "queued") "queued" "running") :target (cons role id) :wait wait
          :record (alist-get 'id record)
          :latest (if wait (concat "waits on " wait) (car (split-string (or (alist-get 'step record) "") "\n"))))))

(defun neomoon-board--task-type (task)
  "The type of TASK, an agent's record titled by it: one without a description.
Such a title is one word, and the record has no brief (an agent's agent)."
  (let ((title (alist-get 'title task)))
    (if (and (equal (alist-get 'kind task) "agent") title (not (string-match-p "[ \t\n]" title))
             (not (alist-get 'brief (alist-get 'resume task))))
        title "")))

(defun neomoon-board--task-row (role task depth)
  "The row of TASK, a record of the task store, under ROLE."
  (list :key (concat "task/" (alist-get 'id task)) :depth depth :kind (intern (or (alist-get 'kind task) "task"))
        :label (or (neomoon-board--task-title task) (alist-get 'kind task) "task") :type (neomoon-board--task-type task) :model "" :since (alist-get 'started task)
        :state (alist-get 'state task) :target (cons role (alist-get 'id task))
        :progress (alist-get 'progress task) :record (alist-get 'id task)
        :latest (let ((exit (alist-get 'exit (alist-get 'result task))))
                  (string-join (delq nil (list (if exit (format "exit %s" exit) (neomoon-board-detail-progress task))
                                               (alist-get 'note task)))
                               " · "))))

(defun neomoon-board--live-p (state) (member state '("running" "queued")))

(defun neomoon-board--task-shown-p (task)
  "Whether TASK gets a row: live, or ended less than `neomoon-board-linger' ago.
A lost task ended when it was lost (its last update): the primary role got a
tasks-lost alarm for it, so its row does not stay for days.
The board draws on a change, so the row goes with the first one after that."
  (or (neomoon-board--live-p (alist-get 'state task))
      (let ((ended (or (alist-get 'ended task)
                       (and (equal (alist-get 'state task) "lost") (alist-get 'updated task)))))
        (and ended (< (- (float-time) ended) neomoon-board-linger)))))

(defun neomoon-board--agent-live-p (agent blocks &optional jobs)
  "Whether AGENT gets a row: it or a command it started is among JOBS.
Else it is running or queued with its call still in BLOCKS.
The daemon's state is the truth there: a result ends a foreground agent, while a
background one gets a launch result at once and runs on until its task ends.
A lost agent or one whose call is gone (a session restart) has no row."
  (and (or (neomoon-board--agent-jobs agent 'task_id jobs) (neomoon-board--agent-jobs agent 'parent_task_id jobs)
           (and (member (alist-get 'state agent) '("running" "queued"))
                (neomoon-board--block (alist-get 'parent_block agent) blocks)))
       t))

(defun neomoon-board-context (role)
  "(TOKENS . WINDOW) of ROLE's session: its context's size and the most it takes.
TOKENS is nil when it has none."
  (let ((usage (neomoon-get (concat "session/" role) 'usage)))
    (cons (let ((n (alist-get 'context_tokens usage))) (and n (> n 0) n))
          (or (alist-get 'context_window usage) neomoon-board-context-window))))

(defun neomoon-board--role-rows (role)
  "The rows of ROLE: container, session, then its agents and tasks."
  (let* ((key (concat "session/" role)) (blocks (neomoon-board--blocks role))
         (neomoon-board--index (neomoon-board--block-index blocks))
         (agents (neomoon-get key 'agents)) (jobs (neomoon-board--open-jobs role))
         (mine (seq-filter (lambda (tk) (equal (alist-get 'where tk) role)) (neomoon-board-detail-tasks)))
         (parent (lambda (a) (alist-get 'agent (neomoon-board--block (alist-get 'parent_block a) blocks))))
         (live (seq-filter (lambda (a) (neomoon-board--agent-live-p a blocks jobs)) agents))
         (tree (lambda (self up depth)
                 (mapcan (lambda (a) (cons (neomoon-board--agent-row role a depth mine jobs)
                                           (funcall self self (alist-get 'id a) (1+ depth))))
                         (seq-filter (lambda (a) (if up (equal (funcall parent a) up)
                                                   (not (member (funcall parent a) (mapcar (lambda (l) (alist-get 'id l)) live)))))
                                     live))))
         (agent-rows (funcall tree tree nil 2))
         ;; an agent's own record is its row, not a second one
         (linked (delq nil (mapcar (lambda (r) (plist-get r :record)) agent-rows)))
         (context (neomoon-board-context role)))
    (append
     (list (list :key (concat "role/" role) :depth 0 :kind 'container :label role :type "" :model "")
           (list :key (concat "main/" role) :depth 1 :kind 'main :label role :type ""
                 :model (or (neomoon-get key 'session 'model) "") :since (neomoon-get key 'session 'started)
                 :state (neomoon-get key 'session 'state) :target (cons role nil)
                 :latest (let ((compacting (or (neomoon-get key 'session 'compacting) 0)))
                           (cond ((seq-some (lambda (p) (equal (alist-get 'state p) "asked")) (neomoon-get key 'permissions))
                                  (propertize "wait input" 'face 'neomoon-pending))
                                 ((> compacting 0)
                                  (concat (propertize "compacting " 'face 'neomoon-pending) (neomoon-transcript-compact-guess compacting)))
                                 (t "")))
                 :ctx (and (car context) (/ (* 100 (car context)) (cdr context)))))
     agent-rows
     (mapcar (lambda (tk) (neomoon-board--task-row role tk 2))
             (seq-filter (lambda (tk) (and (not (member (alist-get 'id tk) linked)) (neomoon-board--task-shown-p tk))) mine)))))

;; Live, the middle of a role's transcript, draws its running work from the same rows, each
;; with the five fields of its record (`neomoon-board-live-item'): purpose, step, progress with
;; its estimate, what it waits on and what comes next.  A field without data is left out, never
;; made up.  A build, heavy job or command an agent runs is that agent's wait line, not a row of its own;
;; a row waiting on the user comes first.  :ago is in the data so a redraw refreshes it; :kids
;; counts the agents under an agent row; a lost one (an agent's record too) stays on the board only.
(defvar neomoon-board--index-memo nil "(RECORDS . INDEX): the index of the list RECORDS.")

(defun neomoon-board--record-index (records)
  "The index of RECORDS, built once for the same list.
It is (BY-ID . OWNED), the records by id and, by the id of the running agent
record owning them, its running build, heavy and cmd records."
  (unless (and neomoon-board--index-memo (eq records (car neomoon-board--index-memo)))
    (setq neomoon-board--index-memo (cons records (neomoon-board--record-index-build records))))
  (cdr neomoon-board--index-memo))

(defun neomoon-board--record-index-build (records)
  "Build the index of RECORDS for `neomoon-board--record-index'."
  (let ((by-id (make-hash-table :test #'equal)) (owned (make-hash-table :test #'equal)))
    (dolist (r records) (puthash (alist-get 'id r) r by-id))
    (dolist (r records (cons by-id owned))
      (let* ((owner (alist-get 'owner r)) (agent (and (stringp owner) (concat "agent-" (downcase owner)))))
        (when (and agent (member (alist-get 'kind r) '("build" "heavy" "cmd")) (equal (alist-get 'state r) "running")
                   (equal (alist-get 'state (gethash agent by-id)) "running"))
          (push r (gethash agent owned)))))))

(defun neomoon-board--text (&rest texts)
  "The first of TEXTS that is a non-empty string."
  (seq-find (lambda (x) (and (stringp x) (not (string-empty-p x)))) texts))

(defun neomoon-board-live-item (record index)
  "The five fields of RECORD for Live, and whether it is stale.
A plist (:purpose :step :parts :build :progress :wait :next :stale :quiet).
INDEX is `neomoon-board--record-index''s.  Purpose: the user's words (`said')
of the tracker item the record or its owning agent names, else that agent's
`said', the item's title, the record's title.  Step: `step', else the
progress's current, else the note.  Wait: user first, then a build or heavy
job the agent owns, as \"build: STEP N/M\", else the record's.  Parts: the lines
of a step below its first, the build's or its own: what it runs side by side;
then the build's progress is :build, a bar above them, and not in the wait.
Stale: running and not updated for `neomoon-board-stale-after' seconds; after
`neomoon-board-quiet-after' :quiet is how long ago that was."
  (let* ((by-id (car index)) (owner (alist-get 'owner record))
         (agent (or (and (stringp owner) (gethash (concat "agent-" (downcase owner)) by-id)) record))
         (item (or (alist-get 'item record) (alist-get 'item agent)))
         (entry (and item (neomoon-get "tracker" 'tracker (intern (format "%s" item)))))
         (progress (alist-get 'progress record))
         (build (car (gethash (alist-get 'id record) (cdr index))))   ; a build, heavy job or command of this agent
         (lines (lambda (r) (split-string (or (alist-get 'step r) "") "\n" t)))   ; a step, then what it runs side by side
         (wait (alist-get 'wait record)) (updated (alist-get 'updated record)))
    (list :purpose (neomoon-board--text (alist-get 'said entry) (alist-get 'said agent) (alist-get 'title entry) (neomoon-board--task-title record))
          :step (neomoon-board--text (car (funcall lines record)) (alist-get 'current progress) (alist-get 'note record))
          :parts (cdr (funcall lines (or build record)))
          :build (and build (cdr (funcall lines build)) (alist-get 'progress build))
          :progress progress
          :wait (if (or (equal wait "user") (not build)) (neomoon-board--text wait)
                  (let ((p (alist-get 'progress build)))
                    (string-trim-right (format "%s: %s %s" (if (equal (alist-get 'kind build) "cmd") "cmd" "build")
                                               (or (neomoon-board--text (car (funcall lines build)) (alist-get 'current p) (alist-get 'note build)) (alist-get 'title build))
                                               (if (and p (> (or (alist-get 'total p) 0) 0) (not (cdr (funcall lines build)))) (format "%s%s/%s" (if (eq (alist-get 'about p) t) "~" "") (alist-get 'done p) (alist-get 'total p)) "")))))
          :next (neomoon-board--text (alist-get 'next record))
          :stale (and (equal (alist-get 'state record) "running") (numberp updated)
                      (> (- (float-time) updated) neomoon-board-stale-after))
          :quiet (and (equal (alist-get 'state record) "running") (numberp updated)
                      (> (- (float-time) updated) neomoon-board-quiet-after) (neomoon-board-detail-ago updated)))))

(defun neomoon-board--live-bands (items)
  "ITEMS with :alt on those of every other task, a second tint (the user, 12-25).
The first item of a task has :first, its last one :last, and :gap when
another task follows."
  (let ((task (lambda (i) (plist-get (nth 3 i) :task))) (first t) alt)
    (cl-loop for (i next) on items for last = (not (and next (equal (funcall task i) (funcall task next))))
             collect (append (take 3 i) (list (append (nth 3 i) (and alt '(:alt t)) (and first '(:first t)) (and last '(:last t)) (and last next '(:gap t)))))
             do (setq first last) when last do (setq alt (not alt)))))

(defun neomoon-board-middle (role)
  "Widgets for the middle of ROLE's transcript: its running agents and
background jobs, and, while there are any, the milestones being worked on.
Its own calls are not here: they run at the top of the commands."
  (let* ((rows (neomoon-board--role-rows role))
         (index (neomoon-board--record-index (neomoon-board-detail-tasks)))
         (folded (cl-loop for row in rows append (gethash (plist-get row :record) (cdr index))))
         (items (cl-loop for tail on rows for row = (car tail) for kind = (plist-get row :kind)
                         for record = (gethash (plist-get row :record) (car index))
                         for task = (if (and task (> (plist-get row :depth) 2)) task (plist-get row :key))   ; with all below it
                         ;; every running piece of work: agents, commands and the store's other kinds (a heavy
                         ;; build an agent left running, 12-19); not the role, its session or its services
                         when (and (not (memq kind '(container main service))) (member (plist-get row :state) '("running" "queued"))
                                   (not (memq record folded)))
                         collect (list (concat "live/" (plist-get row :key)) 'widget #'neomoon-board-middle-draw
                                       (append (list :kind kind :type (plist-get row :type) :label (plist-get row :label) :task task :queued (equal (plist-get row :state) "queued")
                                                     :detail (and (eq kind 'agent) (plist-get row :key))   ; RET or a click opens it
                                                     :ago (neomoon-board-detail-ago (plist-get row :since)) :room (neomoon-widget-room)   ; a resize redraws
                                                     :kids (cl-loop for r in (cdr tail) while (> (plist-get r :depth) (plist-get row :depth))
                                                                    count (eq (plist-get r :kind) 'agent)))
                                               ;; its last step started what it waits on: said once
                                               (and (plist-get row :wait) (list :wait (plist-get row :wait) :step nil))
                                               (if record (neomoon-board-live-item record index) (list :progress (plist-get row :progress)))))))
         (items (append (seq-filter (lambda (i) (equal (plist-get (nth 3 i) :wait) "user")) items)   ; waits on the user: first
                        (seq-remove (lambda (i) (equal (plist-get (nth 3 i) :wait) "user")) items)))
         (steps (delq nil (mapcar (lambda (i) (plist-get (nth 3 i) :progress)) items)))
         (sum (lambda (k) (apply #'+ (mapcar (lambda (p) (or (alist-get k p) 0)) steps)))))
    (append (and (cdr items)
                 (list (list "live/summary" 'widget #'neomoon-board-middle-draw
                             (list :kind 'summary :agents (cl-count 'agent items :key (lambda (i) (plist-get (nth 3 i) :kind)))
                                   :cmds (cl-count-if-not (lambda (i) (eq (plist-get (nth 3 i) :kind) 'agent)) items)
                                   :progress (and steps (list (cons 'done (funcall sum 'done)) (cons 'total (funcall sum 'total))))))))
            (neomoon-board--live-bands
             (append items
                     (and items   ; a milestone alone does not keep Live open
                          (mapcar (lambda (p) (list (concat "live/project/" (car p)) 'widget #'neomoon-board-middle-draw
                                                    (list :kind 'project :task 'projects :label (car p) :progress `((done . ,(nth 1 p)) (total . ,(nth 2 p))))))
                                  (neomoon-board--projects))))))))

(defun neomoon-board--projects ()
  "The tracker's milestones being worked on: each (NAME DONE TOTAL), dropped items
left out of the count.  Live is a focus aid (the user, 12-18): a milestone shows
only with an item DOING, STRT or NEXT, or with a running task naming it (its
train) or one of its items."
  (let ((running (cl-loop for r in (neomoon-board-detail-tasks) when (equal (alist-get 'state r) "running")
                          append (list (format "%s" (alist-get 'train r)) (format "%s" (alist-get 'item r)))))
        ms live)
    (dolist (e (neomoon-board--tracker))
      (let ((m (alist-get 'milestone e)) (state (alist-get 'state e)))
        (when (and m (not (equal state "DROP")))
          (let ((c (or (assoc m ms) (car (push (list m 0 0) ms)))))
            (cl-incf (nth 2 c))
            (when (equal state "DONE") (cl-incf (nth 1 c)))
            (when (or (member state '("DOING" "STRT" "NEXT")) (member (alist-get 'id e) running) (member m running))
              (cl-pushnew m live :test #'equal))))))
    (seq-filter (lambda (c) (member (car c) live)) (nreverse ms))))

(defun neomoon-board--resized (frame)
  "Draw FRAME's transcripts again: their Live rows are cut to the window's width."
  (dolist (w (window-list frame 'no-mini))
    (when (eq (neomoon-view-name (window-buffer w)) 'transcript) (neomoon-view-mark-dirty (window-buffer w))))
  (neomoon-defer #'neomoon-view-flush 0.2 'neomoon-view-flush))
(add-hook 'window-size-change-functions #'neomoon-board--resized)

(defun neomoon-board-live-open (&optional event)
  "Open the detail of the Live agent row at point, or clicked with EVENT."
  (interactive (list last-nonmenu-event))
  (when (mouse-event-p event) (mouse-set-point event))
  (neomoon-board-detail-open (get-text-property (point) 'neomoon-detail)))

(put 'neomoon-board-live-open 'neomoon-click t)
(defvar neomoon-board--live-map (define-keymap "<mouse-1>" #'neomoon-board-live-open)
  "The keys of a Live agent row: a click opens its detail.")

;; An item never wraps: every piece is cut to the room that is left, so the window's edge clips it.
;; A title that differs from the purpose is the entry's heading, a line of its own above it.
;; Then, narrow (a phone), at most three lines: the kind in its colour, the purpose and the elapsed
;; time; "└ step" with the meter and estimate; "⏸ wait · then: next".  Wide, at most three: the
;; elapsed time left of the timeline (the user, 12-26), the chip, purpose and meter; "└ step" across
;; the window (a column of its own cut it to a word, 12-19); the wait and next.  A line without data is left out.
(defun neomoon-board--live-line (text &optional detail time &rest mark)
  "TEXT on the timeline, its first line with TIME and MARK.
MARK is of `neomoon-widget-gutter'.
With DETAIL, \"ROLE/ID\", RET or a click opens that agent's detail."
  (let ((rest (neomoon-transcript-live-margin)))
    (setq text (apply #'propertize text 'line-prefix rest 'wrap-prefix rest
                      (and detail (list 'neomoon-detail detail 'keymap neomoon-board--live-map 'help-echo "Details (RET)"))))
    (when mark (put-text-property 0 (1+ (string-search "\n" text)) 'line-prefix (apply #'neomoon-transcript-live-margin time mark) text))
    text))

(defun neomoon-board--live-summary (row)
  "The line above several live items: how many of each, and their steps together;
or a project's line: its name and its items done of all."
  (let ((agents (or (plist-get row :agents) 0)) (cmds (or (plist-get row :cmds) 0)) (progress (plist-get row :progress)))
    (neomoon-board--live-line
     (concat (propertize (string-join (delq nil (list (and (plist-get row :label) (concat (neomoon-transcript-glyph :project) " " (plist-get row :label)))
                                                      (and (> agents 0) (format "%s %d agent%s" (neomoon-transcript-glyph :agent) agents (if (= agents 1) "" "s")))
                                                      (and (> cmds 0) (format "%s %d cmd%s" (neomoon-transcript-glyph :command) cmds (if (= cmds 1) "" "s")))))
                                      " · ")
                         'face 'neomoon-time)
             (neomoon-transcript-tools-right (neomoon-widget-meter (alist-get 'done progress) (alist-get 'total progress))) "\n"))))

(defun neomoon-board--fit (text room &optional face)
  "TEXT on one line cut to ROOM columns with …, in FACE; empty without either."
  (if (or (not (neomoon-board--text text)) (< room 2)) ""
    (propertize (truncate-string-to-width (replace-regexp-in-string "[\n\t]+" " " text) room nil nil "…") 'face face)))

(defun neomoon-board--live-then (wait next room)
  "\"⏸ WAIT · then: NEXT\" in ROOM columns, WAIT's class (before a colon) as the
wait chip; nil with neither."
  (when (or wait next)
    (let* ((class (and wait (car (split-string wait ":"))))
           (chip (if wait (concat (neomoon-widget-wait class) " ") ""))
           (text (string-join (delq nil (list (and wait (neomoon-board--text (string-trim (substring wait (length class)) ":? *"))) (and next (concat "then: " next))))
                              " · ")))
      (concat (neomoon-transcript-glyph :wait) " " chip (neomoon-board--fit text (- room 2 (string-width chip)) 'neomoon-time)))))

(defun neomoon-board-middle-draw (row _role)
  "The entry of ROW in a transcript's middle: title, kind, purpose, step,
a meter where the record reports steps, the elapsed time, the wait and next.
That it runs is the ring on the timeline (the user, 12-26): a full dot when it
waits on them, grey while it is queued or has been quiet."
  (if (memq (plist-get row :kind) '(summary project))
      (neomoon-board--live-summary row)
    (let* ((agent (eq (plist-get row :kind) 'agent)) (kind (if agent :agent :command)) (progress (plist-get row :progress))
           (kids (or (plist-get row :kids) 0)) (narrow (eq neomoon-region-shape 'narrow))
           (type (if agent (or (neomoon-board--text (neomoon-agent-type-name (plist-get row :type))) "agent") (format "%s" (plist-get row :kind))))
           (bar (lambda (p) (neomoon-widget-meter (alist-get 'done p) (alist-get 'total p) (alist-get 'eta_s p) (eq (alist-get 'about p) t))))
           (meter (funcall bar progress)) (build (funcall bar (plist-get row :build)))
           (ago (propertize (plist-get row :ago) 'face 'neomoon-time))
           (room (- (neomoon-widget-room) (neomoon-transcript-token :cols :text))) (cw (+ 2 (string-width type)))
           (title (plist-get row :label)) (purpose (or (plist-get row :purpose) title type))
           (untitled (and (equal purpose type) (plist-get row :step)))   ; its pill has the type: what it does now, once
           (purpose (or untitled purpose))
           (heading (and (neomoon-board--text title) (not (equal title type)) (not (equal title purpose))   ; the same text: once
                         (concat (neomoon-board--fit title (- room 1) (neomoon-transcript-face 'heading)) "\n")))
           (purpose (concat purpose (and (> kids 0) (format " · %d agents" kids))))
           (face (and (equal (plist-get row :wait) "user") 'neomoon-pending))   ; waits on the user: the warning colour
           (step (and (not untitled) (plist-get row :step))) (sface (and (plist-get row :stale) 'shadow))
           (parts (concat (and build (concat "    " build "\n")) (mapconcat (lambda (p) (concat "    " (neomoon-board--fit p (- room 5) 'neomoon-time) "\n")) (plist-get row :parts))))
           (stepped (lambda (width) (and step (concat "  " (neomoon-transcript-glyph :step) " " (neomoon-board--fit step (- width 4) sface))))))
      (concat
       (and heading (neomoon-board--live-line heading (plist-get row :detail)))
       (neomoon-board--live-line
        (if narrow
            (let ((lead (propertize (concat type " ") 'face `(:foreground ,(neomoon-transcript-colour kind))))
                  (then (neomoon-board--live-then (plist-get row :wait) (plist-get row :next) (- room 2))))
              (concat lead (neomoon-board--fit purpose (- room (string-width lead) 3 (string-width ago)) face)
                      (neomoon-transcript-tools-right ago) "\n"
                      (and (or step meter)
                           (concat (funcall stepped (- room 3 (string-width (or meter ""))))
                                   (neomoon-transcript-tools-right meter) "\n"))
                      (and then (concat "  " then "\n")) parts))
          ;; the purpose takes the width, less the meter's or the silence's column when there is one
          (let* ((end (or meter (and (plist-get row :quiet) (propertize (format "quiet %s" (plist-get row :quiet)) 'face 'neomoon-time))))
                 (at (if end (max 40 (- (neomoon-widget-room) 26)) (neomoon-widget-room)))
                 (then (neomoon-board--live-then (plist-get row :wait) (plist-get row :next) (- room 2))))
            (concat (neomoon-widget-chip type kind) " " (neomoon-board--fit purpose (- at (neomoon-transcript-token :cols :text) cw 2) face)
                    (and end (concat (neomoon-widget-col at) end)) "\n"
                    (and step (concat (funcall stepped (- room 1)) "\n"))
                    (and then (concat "  " then "\n")) parts)))
        (plist-get row :detail) (and (not narrow) (plist-get row :ago))   ; a phone has no column for it
        (if (or (plist-get row :queued) (plist-get row :quiet)) :muted kind) (and face t))))))

(neomoon-transcript-register 'live 'live "7 Combined: subagent widget B, running command" #'neomoon-board-middle-draw)

(defun neomoon-board--queue-rows ()
  "A divider and a row per queued entry, in queue order."
  (let ((queue (neomoon-board-detail-queue)) (rank 0))
    (when queue
      (cons (list :key "queue" :depth 0 :kind 'divider :label (format "QUEUED (%d)" (length queue)))
            (mapcar (lambda (e)
                      (list :key (concat "queue/" (alist-get 'id e)) :depth 1 :kind 'queued
                            :label (format "#%s %s" (alist-get 'id e) (alist-get 'title e))
                            :type (or (alist-get 'agent e) "implementer") :model (or (alist-get 'model e) "")
                            :state "queued" :rank (cl-incf rank) :go (alist-get 'go e)
                            :target (cons "queue" (alist-get 'id e))))
                    queue)))))

(defun neomoon-board-session-roles ()
  "The roles with a session document, and those of the other hosts, on or off.
In the order of `neomoon-role-order'; this host's are `neomoon-roles', then
the rest."
  (let ((known (append neomoon-roles (neomoon-role-others))))
    (neomoon-role-order
     (append known (cl-loop for k in (neomoon-state-keys)
                            for r = (and (string-prefix-p "session/" k) (substring k 8))
                            when (and r (not (member r known))) collect r)))))

(defvar neomoon-board-rows-functions nil
  "A point: functions of no argument that return rows to list after the queue.")

(defun neomoon-board-rows ()
  "Every row of the board, each a plist with :key, :depth, :kind and :label."
  (let* ((roles (neomoon-board-session-roles))
         (loose (seq-remove (lambda (tk) (member (alist-get 'where tk) roles)) (neomoon-board-detail-tasks))))
    (append (when-let* ((why (neomoon-link-down "tasks"))) (list (list :key "tasks" :depth 0 :kind 'divider :label why)))
            (mapcan #'neomoon-board--role-rows roles)
            (and loose (cons (list :key "role/other" :depth 0 :kind 'container :label "other")
                             (mapcar (lambda (tk) (neomoon-board--task-row "other" tk 1)) loose)))
            (neomoon-board--queue-rows)
            (mapcan #'funcall neomoon-board-rows-functions))))

(defun neomoon-board--model (name)
  "The model NAME short: claude-opus-5-5 reads opus 5.5."
  (replace-regexp-in-string "-" " " (replace-regexp-in-string "\\([0-9]\\)-\\([0-9]\\)" "\\1.\\2"
                                                              (string-remove-prefix "claude-" (or name "")))))

(defun neomoon-board--status (row)
  "The status cell of ROW: a mark and a word."
  (pcase (plist-get row :kind)
    ('container "◌ container") ((or 'divider 'train 'item) "")
    ('queued (format "◌ %s %d" (if (plist-get row :go) "go" "queued") (plist-get row :rank)))
    (kind (format "%s %s" (pcase (if (plist-get row :wait) "waiting" (plist-get row :state))
                            ("waiting" (neomoon-transcript-glyph :wait))
                            ((or "running" "queued") "●") ("done" "✓") ((or "failed" "ended") "✗") ("lost" "⚠") (_ "○"))
                  (if (eq kind 'agent) (neomoon-agent-type-name (plist-get row :type)) kind)))))

(defun neomoon-board-cells (row)
  "The ten cells of ROW, in the old board's columns.
They are task, type, model, age, context, activity, tokens, where, status
and latest."
  (let ((depth (plist-get row :depth)) (ctx (plist-get row :ctx)))
    (list (concat (make-string (max 0 (1- depth)) ?\s) (plist-get row :label))
          (or (neomoon-agent-type-name (plist-get row :type)) "") (neomoon-board--model (plist-get row :model))
          (neomoon-board-detail-ago (plist-get row :since)) (if ctx (format "%d%%" ctx) "") "" "" "–"
          (neomoon-board--status row) (or (plist-get row :latest) ""))))

(defun neomoon-board-text ()
  "The rows as lines of cells joined by \" | \", the form of `board get'."
  (mapconcat (lambda (row) (string-join (neomoon-board-cells row) " | ")) (neomoon-board-rows) "\n"))

(defconst neomoon-board--train-marks
  '(("open" . "●") ("closed" . "▶") ("planned" . "○") ("released" . "✓"))
  "A train's state, in the order the board lists them, and its mark.")

(defun neomoon-board--item-state (done tasks)
  "An item's state from its tracker entry being DONE and the TASKS that name it.
Landed, working (a task runs), lost, failed (the newest failed), else queued;
the same order as `bin/neom-trains show tasks'."
  (let ((states (mapcar (lambda (r) (alist-get 'state r)) tasks))
        (newest (car (sort (copy-sequence tasks) (lambda (a b) (> (or (alist-get 'started a) 0)
                                                                  (or (alist-get 'started b) 0)))))))
    (cond (done "landed") ((member "running" states) "working") ((member "lost" states) "lost")
          ((equal (alist-get 'state newest) "failed") "failed") (t "queued"))))

(defun neomoon-board--train-items (train)
  "The items of TRAIN in plan order, derived as `neom-trains show tasks' does.
The tracker entries of its milestone (id or name, not DROP), the tasks that
name no item but carry the train, and the hand-kept gates; plan fields come
from the document \"trains\", keyed by tracker id (or task id)."
  (let* ((plan (neomoon-get "trains" 'plan)) (tasks (neomoon-board-detail-tasks)) (id (format "%s" (alist-get 'id train)))
         (name (alist-get 'name train))
         ;; the tasks by item, once: each entry filtered them all (12-12: 222 ms a build)
         (by-item (let ((h (make-hash-table :test #'equal)))
                    (dolist (r tasks h) (push r (gethash (format "%s" (alist-get 'item r)) h)))))
         (mk (lambda (key text kind state p)
               `((id . ,key) (t . ,text) (kind . ,kind) (state . ,state) (must . ,(and (alist-get 'must p) t))
                 (order . ,(or (alist-get 'order p) 1000000)))))
         (own (cl-loop for e in (neomoon-board--tracker)
                       for key = (alist-get 'id e)
                       when (and key (member (alist-get 'milestone e) (list id name))
                                 (not (equal (alist-get 'state e) "DROP")))
                       collect (funcall mk key (format "#%s %s" key (alist-get 'title e))
                                        (or (car (alist-get 'tags e)) "work")
                                        (neomoon-board--item-state
                                         (equal (alist-get 'state e) "DONE")
                                         (gethash key by-item))
                                        (alist-get (intern key) plan))))
         (loose (cl-loop for r in tasks
                         when (and (member (alist-get 'item r) '(nil "")) (equal (alist-get 'train r) id))
                         collect (funcall mk (alist-get 'id r) (or (neomoon-board--task-title r) (alist-get 'id r))
                                          (alist-get 'kind r) (neomoon-board--item-state nil (list r))
                                          (or (alist-get (intern (alist-get 'id r)) plan) (alist-get 'plan r)))))
         (gates (cl-loop for g in (neomoon-get "trains" 'gates)
                         when (equal (alist-get 'train g) id)
                         collect (funcall mk "" (alist-get 't g) "gate" (alist-get 'state g) g))))
    (sort (append own loose gates)
          (lambda (a b) (let ((x (alist-get 'order a)) (y (alist-get 'order b)))
                          (or (< x y) (and (= x y) (string< (alist-get 't a) (alist-get 't b)))))))))

(defun neomoon-board--train-rows (train)
  "The row of TRAIN, an entry of the document \"trains\", and, when open, its items."
  (let* ((items (neomoon-board--train-items train)) (must (seq-filter (lambda (i) (alist-get 'must i)) items))
         (landed (seq-count (lambda (i) (equal (alist-get 'state i) "landed")) must))
         (state (alist-get 'state train)) (id (format "%s" (alist-get 'id train))))
    (cons (list :key (concat "train/" id) :depth 1 :kind 'train
                :label (format "%s %s  %s  %d/%d must" (alist-get state neomoon-board--train-marks "○" nil #'equal)
                               (alist-get 'name train) (or (alist-get 'eta train) "")
                               (if (equal state "released") (length must) landed) (length must)))
          (and (equal state "open")
               (cl-loop for i in items for n from 0
                        collect (list :key (format "train/%s/%d" id n) :depth 2 :kind 'item
                                      :label (alist-get 't i) :type (or (alist-get 'kind i) "")
                                      :latest (or (alist-get 'state i) "")))))))

(defvar neomoon-board--trains-memo nil "(DOCS . ROWS): the trains rows built from the documents DOCS.")

(defun neomoon-board--trains ()
  "The trains' divider and rows, rebuilt only when a document they read changes.
Every flush draws the board, and the rows walk the tracker and the tasks."
  (let ((docs (list (neomoon-get "trains") (neomoon-get "tracker") (neomoon-get "tasks"))))
    (unless (and neomoon-board--trains-memo (cl-every #'eq docs (car neomoon-board--trains-memo)))
      (setq neomoon-board--trains-memo (cons docs (neomoon-board--trains-build))))
    (copy-sequence (cdr neomoon-board--trains-memo))))

(defun neomoon-board--trains-build ()
  "A divider and the rows of the trains.
They come from the document \"trains\" (the manager's schedule), else a row
per train the task records name, with its counts."
  (if-let*((trains (neomoon-get "trains" 'trains)) ((consp trains)))
      (let ((rank (lambda (tr) (or (seq-position (mapcar #'car neomoon-board--train-marks) (alist-get 'state tr)) 9))))
        (cons (list :key "trains" :depth 0 :kind 'divider :label "TRAINS")
              (mapcan #'neomoon-board--train-rows
                      (sort (copy-sequence trains) (lambda (a b) (< (funcall rank a) (funcall rank b)))))))
    (let (groups)
      (dolist (tk (neomoon-board-detail-tasks))
        (when (alist-get 'train tk)
          (push (alist-get 'state tk) (alist-get (alist-get 'train tk) groups nil nil #'equal))))
      (and groups
           (cons (list :key "trains" :depth 0 :kind 'divider :label "TRAINS")
                 (mapcar (lambda (g)
                           (list :key (concat "train/" (car g)) :depth 1 :kind 'train
                                 :label (format "%s  %d running, %d of %d done" (car g)
                                                (seq-count #'neomoon-board--live-p (cdr g))
                                                (cl-count "done" (cdr g) :test #'equal) (length (cdr g)))))
                         (nreverse groups)))))))

(defun neomoon-board--use (window)
  "The plan's use over WINDOW, a percentage: the forecast's, else a session's."
  (or (neomoon-get "usage" window 'used)
      (let ((u (neomoon-get (concat "session/" (or (car neomoon-roles) "")) 'usage 'rate_limits window 'utilization)))
        (and (numberp u) (round (if (<= u 1) (* 100 u) u))))))

(defun neomoon-board--peek (row)
  "The peek of the agent ROW: its last output, then its last three tools.
Nil unless ROW is an agent whose peek is open (`neomoon-board-peek')."
  (when (and (eq (plist-get row :kind) 'agent) (alist-get (intern (plist-get row :key))
                                                           (neomoon-get "ui/peeks")))
    (let* ((id (cdr (plist-get row :target)))
           (mine (seq-filter (lambda (b) (equal (alist-get 'agent b) id))
                             (neomoon-board--blocks (car (plist-get row :target)))))
           (text (alist-get 'text (car (last (seq-filter (lambda (b) (equal (alist-get 'type b) "text"))
                                                         mine)))))
           (tools (last (seq-filter (lambda (b) (equal (alist-get 'type b) "tool_use")) mine) 3))
           (lines (append (or (last (split-string (string-trim (or text "")) "\n" t)
                                    neomoon-board-peek-lines)
                              '("(no output yet)"))
                          (mapcar (lambda (b) (concat "⚙ " (downcase (or (alist-get 'tool b) "")))) tools))))
      (mapconcat (lambda (l) (concat "  " (truncate-string-to-width l 100 nil nil "…") "\n")) lines ""))))

(defun neomoon-board-peek ()
  "Open or close the peek under the agent row at point."
  (interactive)
  (let* ((row (neomoon-board--row-at)) (key (and row (eq (plist-get row :kind) 'agent) (plist-get row :key)))
         (open (neomoon-get "ui/peeks")))
    (unless key (user-error "No agent on this row"))
    (neomoon-ui-set "peeks" (if (alist-get (intern key) open) (assq-delete-all (intern key) (copy-sequence open))
                         (cons (cons (intern key) t) open)))))

(defun neomoon-board--nodes (_arg)
  "The nodes of the board: the usage line, a node per row, then the trains."
  (let ((focus (neomoon-get "ui/focus")))
    (cons (cons "usage" (list :kind 'usage :five (neomoon-get "usage" 'five_hour 'used) :seven (neomoon-board--use 'seven_day)))
          (mapcar (lambda (row)
                    (cons (plist-get row :key)
                          (plist-put (plist-put row :peek (neomoon-board--peek row)) :focus
                                     (and (plist-get row :target)
                                          (equal (car (plist-get row :target)) (alist-get 'role focus))
                                          (equal (cdr (plist-get row :target)) (alist-get 'id focus))))))
                  (append (neomoon-board-rows) (neomoon-board--trains))))))

(defconst neomoon-board-optional-columns '(type model age context status latest)
  "The columns of a row that `neomoon-board-toggle-column' can hide.")

(defun neomoon-board-toggle-column (column)
  "Show or hide COLUMN of the board's rows; the choice is kept."
  (interactive
   (list (intern (completing-read
                  (format "Toggle column (hidden: %s) "
                          (or (mapconcat #'symbol-name neomoon-board-hidden-columns " ") "none"))
                  (mapcar #'symbol-name neomoon-board-optional-columns) nil t))))
  (unless (memq column neomoon-board-optional-columns) (user-error "No column %s" column))
  (neomoon-settings-set 'neomoon-board-hidden-columns
                   (if (memq column neomoon-board-hidden-columns)
                       (delq column (copy-sequence neomoon-board-hidden-columns))
                     (cons column neomoon-board-hidden-columns)))
  (neomoon-view-render))

(defun neomoon-board--draw (row _arg)
  "The text of the node ROW, one line."
  (if (eq (plist-get row :kind) 'usage)
      (propertize (format "%s7d %s%%\n" (if (plist-get row :five) (format "5h %s%% · " (plist-get row :five)) "") (or (plist-get row :seven) "–")) 'face 'neomoon-time)
    (let* ((cells (neomoon-board-cells row))
           (shown (lambda (name i) (and (not (memq name neomoon-board-hidden-columns)) (nth i cells))))
           (rest (seq-remove #'string-empty-p
                             (delq nil
                                   (mapcar (lambda (c) (funcall shown (car c) (cdr c)))
                                           '((type . 1) (model . 2) (age . 3) (status . 8)))))))
      (propertize
       (concat (if (plist-get row :focus) "▶" " ") (nth 0 cells)
               (propertize (if rest (concat "  " (string-join rest "  ")) "") 'face 'neomoon-time)
               "\n" (and (plist-get row :peek) (propertize (plist-get row :peek) 'face 'shadow)))
       'face (pcase (plist-get row :state)
               ((or "failed" "lost") 'neomoon-error) ("queued" 'neomoon-pending)
               (_ (pcase (plist-get row :kind)
                    ('container 'neomoon-board-container)
                    ('main `(neomoon-board-session (:foreground ,(neomoon-role-colour (plist-get row :label))))))))))))

(defun neomoon-board-pin ()
  "Pin the focus where it is, or unpin it."
  (interactive)
  (let ((focus (neomoon-get "ui/focus")))
    (neomoon-ui-set "focus" (if (alist-get 'pinned focus) (assq-delete-all 'pinned (copy-sequence focus))
                         (cons '(pinned . t) (or focus `((role . ,(neomoon-focus-role)))))))))

(defun neomoon-board--row-at ()
  "The row at point."
  (let ((key (neomoon-view-key-at))) (and key (seq-find (lambda (r) (equal (plist-get r :key) key)) (neomoon-board-rows)))))

(defvar neomoon-board-row-functions nil
  "A point: functions of (KEY ROW) for a key an app binds on the rows.
KEY is the key's description and ROW the row at point, or nil; the first
function that returns non-nil has acted.")

(defun neomoon-board-row-key (key)
  "Give KEY, the key just pressed, and the row at point to the apps (P10).
An app binds its key on the board to this command and takes it at
`neomoon-board-row-functions'; a key no app takes on that row says so (P4)."
  (interactive (list (key-description (this-command-keys-vector))))
  (or (run-hook-with-args-until-success 'neomoon-board-row-functions key (neomoon-board--row-at))
      (user-error "%s does nothing on this row" key)))

(defun neomoon-board-select (&optional event show)
  "Focus the row clicked (EVENT) or at point.
With SHOW, also bring the main region forward where it is a tab."
  (interactive (list last-nonmenu-event t))
  (when (mouse-event-p event) (posn-set-point (event-start event)))
  (let ((row (neomoon-board--row-at)))
    (when (plist-get row :target)
      (neomoon-focus-set (car (plist-get row :target)) (cdr (plist-get row :target)))
      (when show (neomoon-region-show 'main)))))

(defun neomoon-board-move (n)
  "Move N rows and focus the one reached."
  (interactive "p")
  (forward-line n)
  (neomoon-board-select))

(neomoon-defview board
  :reads (lambda (_) (append '(("tasks") ("queue") ("usage") ("trains") ("tracker") ("local-model") ("ui/focus") ("ui/shape") ("ui/peeks") ("role-colours") ("ui/shim/tasks"))
                             (mapcan (lambda (r) (mapcar (lambda (seg) (list (concat "session/" r) seg)) '(blocks agents todos session permissions usage))) neomoon-roles))) ; not stream
  :every 1 :nodes #'neomoon-board--nodes
  :draw #'neomoon-board--draw
  :keys (define-keymap "RET" #'neomoon-board-select "<mouse-1>" #'neomoon-board-select
                       "P" #'neomoon-board-pin "TAB" #'neomoon-board-peek
                       "c" #'neomoon-board-toggle-column
                       "n" (lambda () (interactive) (neomoon-board-move 1))
                       "p" (lambda () (interactive) (neomoon-board-move -1)) "g" #'neomoon-view-render))

(neomoon-api-define "board get" "The board's rows as cells joined by ' | ', at most MAX; REDRAW draws it again."
    ((max int :default 20) (redraw bool))
  (when redraw (dolist (b (neomoon-view-buffers)) (with-current-buffer b (neomoon-view-render))))
  (string-join (seq-take (split-string (neomoon-board-text) "\n" t) max) "\n"))

;;;; Queue
;; The tracker's own CLI on a queued row, and DONE TODAY.

(defvar neomoon-board-queue-runner #'neomoon-proc-run
  "Runs a command line: called with ARGV and a callback of (CODE OUTPUT).")

(defun neomoon-board--queue-tracker (args &optional done)
  "Run the tracker with ARGS; call DONE with its output when it succeeds.
A failure is reported where the user looks (P4).  A remote client has
the queue read only."
  (if (not (neomoon-can 'cli)) (user-error "The queue is read only on a remote client")
   (funcall neomoon-board-queue-runner (cons neomoon-board-queue-tracker args)
           (lambda (code out)
             (if (eql code 0) (when done (funcall done out))
               (display-warning 'neomoon-board-queue (format "tracker %s failed (%s): %s" (string-join args " ")
                                                  code (string-trim out))
                                :error))))))

(defun neomoon-board--queue-entry (id)
  "The queued entry ID of the document \"queue\", or nil."
  (seq-find (lambda (e) (equal (alist-get 'id e) id)) (neomoon-board-detail-queue)))

;; The brief

(defun neomoon-board-queue-brief-file (id)
  "The brief file of entry ID."
  (neomoon-root-file (format "briefs/%s.md" id)))

(defun neomoon-board--queue-write-brief (id shown)
  "Write the brief of entry ID from SHOWN, the JSON of `tracker show'."
  (let* ((entry (neomoon-board--queue-entry id))
         (body (condition-case nil
                   (alist-get 'body (json-parse-string shown :object-type 'alist :null-object nil))
                 (error nil)))
         (file (neomoon-board-queue-brief-file id)) (coding-system-for-write 'utf-8-unix))
    (neomoon-file-write file (format "task: %s\n\n# %s\n\nRepo: %s\n\n%s\n" id (alist-get 'title entry)
                                     (alist-get 'repo entry) (string-trim (if (stringp body) body ""))))))

(defun neomoon-board-queue-brief (id)
  "Open the brief of the queued entry ID.
A new one is made from the entry and named in its BRIEF property, with the
default agent type when the entry has none."
  (let ((file (neomoon-board-queue-brief-file id))
        (open (lambda () (pop-to-buffer (find-file-noselect (neomoon-board-queue-brief-file id))))))
    (if (file-exists-p file) (funcall open)
      (neomoon-board--queue-tracker
       (list "show" id)
       (lambda (shown)
         (neomoon-board--queue-write-brief id shown)
         (unless (alist-get 'agent (neomoon-board--queue-entry id))
           (neomoon-board--queue-tracker (list "set" id "AGENT" neomoon-board-queue-agent)))
         (neomoon-board--queue-tracker (list "set" id "BRIEF" file) (lambda (_) (funcall open))))))))

;; Keys on a queued row

(defun neomoon-board-queue-key (key row)
  "Take KEY on the queued ROW of the board; non-nil when taken."
  (let ((id (and (eq (plist-get row :kind) 'queued) (cdr (plist-get row :target))))
        (label (plist-get row :label)))
    (when id
      (pcase key
        ((or "M-k" "M-<up>") (neomoon-board--queue-tracker (list "move" id "up")) t)
        ((or "M-j" "M-<down>") (neomoon-board--queue-tracker (list "move" id "down")) t)
        ("S" (neomoon-board--queue-tracker (list "go" id)) (message "Go now: %s" label) t)
        ("B" (neomoon-board-queue-brief id) t)
        ("x" (when (y-or-n-p (format "Drop %s? " label))
               (neomoon-board--queue-tracker (list "state" id "drop")))
             t)))))

(defun neomoon-board--queue-keys (&rest _)
  "Bind the keys of a queued row on the board to `neomoon-board-row-key'."
  (dolist (key '("M-k" "M-<up>" "M-j" "M-<down>" "S" "B" "x"))
    (keymap-set (neomoon-view-keymap 'board) key #'neomoon-board-row-key)))

;; DONE TODAY

(defun neomoon-board--queue-closed (file)
  "The DONE and DROP entries of the Org FILE closed today or yesterday.
Each has id, title, repo, state and closed, the day as YYYY-MM-DD."
  (let ((days (list (format-time-string "%Y-%m-%d")
                    (format-time-string "%Y-%m-%d" (time-subtract nil 86400))))
        repo entries)
    (with-temp-buffer
      (insert (neomoon-source-text file))
      (goto-char (point-min))
      (while (re-search-forward
              "^\\(?:\\* +\\(.*\\)\\|\\*\\* \\(DONE\\|DROP\\) +\\(?:\\[#.\\] +\\)?\\(.*?\\)\\(?: +:[[:alnum:]_@:]+:\\)?\\)$"
              nil t)
        (if (match-string 1) (setq repo (match-string 1))
          (let ((state (match-string 2)) (title (match-string 3))
                (end (save-excursion (or (and (re-search-forward "^\\*" nil t) (match-beginning 0))
                                         (point-max)))))
            (when (and (save-excursion
                         (re-search-forward "^ *CLOSED: \\[\\([0-9-]+\\)" end t))
                       (member (match-string 1) days))
              (let ((day (match-string 1)))
                (when (save-excursion (re-search-forward "^ *:ID:[ \t]*\\(.*\\)$" end t))
                  (push `((id . ,(string-trim (match-string 1))) (title . ,title) (repo . ,repo)
                          (state . ,state) (closed . ,day))
                        entries))))))))
    (nreverse entries)))

(defun neomoon-board-queue-today ()
  "The entries of \"queue-done\" closed today."
  (let ((today (format-time-string "%Y-%m-%d")))
    (seq-filter (lambda (e) (equal (alist-get 'closed e) today)) (neomoon-get "queue-done"))))

(defun neomoon-board-queue-reopen (id)
  "Put the closed entry ID back to TODO."
  (neomoon-board--queue-tracker (list "state" id "todo") (lambda (_) (message "Reopened #%s" id))))

(defun neomoon-board--queue-nodes (_arg)
  "The heading, then a node per entry closed today."
  (let ((done (neomoon-board-queue-today)))
    (cons (cons "head" (list 'head (length done)))
          (mapcar (lambda (e) (cons (alist-get 'id e) (list 'entry e))) done))))

(defun neomoon-board--queue-draw (data _arg)
  "The line of the node DATA."
  (pcase data
    (`(head ,n) (propertize (format "DONE TODAY (%d)\n" n) 'face 'neomoon-title))
    (`(entry ,e)
     (let ((id (alist-get 'id e)))
       (concat (if (equal (alist-get 'state e) "DROP") (propertize "✗ " 'face 'neomoon-error) "✓ ")
               (format "#%s %s" id (alist-get 'title e))
               (propertize (format "  %s  " (or (alist-get 'repo e) "")) 'face 'neomoon-time)
               (neomoon-widget-button "Reopen" 'secondary (lambda () (neomoon-board-queue-reopen id)))
               "\n")))))

(defun neomoon-board--queue-id-at ()
  "The id of the closed entry at point; a `user-error' elsewhere."
  (let ((key (neomoon-view-key-at)))
    (if (or (null key) (equal key "head")) (user-error "Not on a closed entry") key)))

(defun neomoon-board-queue-reopen-at ()
  "Put the closed entry at point back to TODO."
  (interactive)
  (neomoon-board-queue-reopen (neomoon-board--queue-id-at)))

(defun neomoon-board-queue-visit ()
  "Visit the closed entry at point in the tracker file."
  (interactive)
  (neomoon-board-queue-visit-entry (neomoon-board--queue-id-at)))

(defun neomoon-board-queue-visit-entry (id)
  "Visit the entry ID in the tracker file."
  (let ()
    (pop-to-buffer (find-file-noselect (neomoon-root-file "context/tracker.org")))
    (widen)
    (goto-char (point-min))
    (if (re-search-forward (format "^ *:ID:[ \t]*%s[ \t]*$" (regexp-quote id)) nil t)
        (re-search-backward "^\\*\\* " nil t)
      (message "#%s is not in the tracker file" id))))

(neomoon-defview queue-done
  :reads '(("queue-done"))
  :nodes #'neomoon-board--queue-nodes
  :draw #'neomoon-board--queue-draw
  :keys (define-keymap "r" #'neomoon-board-queue-reopen-at "RET" #'neomoon-board-queue-visit "g" #'neomoon-view-render))

(defun neomoon-board-queue-done ()
  "Show DONE TODAY, the entries closed today, in the stage region."
  (interactive)
  (neomoon-region-pin 'stage 'queue-done))

(defun neomoon-board--queue-start ()
  "Read the closed entries and follow the tracker file."
  (neomoon-source-watch "queue-done"))

;;;; Next
;; The NEXT entries of every owner, one line each.

(defun neomoon-board--next-nodes (_arg)
  "A node per queued entry, or the empty note."
  (or (mapcar (lambda (e) (cons (alist-get 'id e) e)) (neomoon-board-detail-queue))
      (list (cons "empty" nil))))

(defun neomoon-board--next-owner (entry)
  "The role ENTRY waits for: the first word of its OWNER, else the manager."
  (or (car (split-string (or (alist-get 'owner entry) ""))) "manager"))

(defun neomoon-board--next-draw (entry _arg)
  "The line of ENTRY."
  (if (null entry) (propertize "Nothing waiting: no NEXT entries in the tracker.\n" 'face 'neomoon-time)
    (let ((set (delq nil (list (neomoon-agent-type-name (alist-get 'agent entry)) (alist-get 'model entry)))))
      (concat (propertize (format "#%-4s " (alist-get 'id entry)) 'face 'neomoon-time)
              (propertize (format "%-9s" (neomoon-board--next-owner entry)) 'face `(:foreground ,(neomoon-role-colour (neomoon-board--next-owner entry))))
              (if (alist-get 'go entry) (propertize "go " 'face 'neomoon-pending) "")
              (if set (concat (string-join set " ") " · ") "")
              (alist-get 'title entry) "\n"))))

(defun neomoon-board-next-key (key)
  "Give KEY to `neomoon-board-queue-key' for the entry at point."
  (interactive (list (key-description (this-command-keys-vector))))
  (let* ((id (neomoon-view-key-at)) (entry (and id (neomoon-board--queue-entry id))))
    (unless (and entry (neomoon-board-queue-key key (list :kind 'queued :target (cons "queue" id)
                                               :label (format "#%s %s" id (alist-get 'title entry)))))
      (user-error "%s does nothing here" key))))

(defun neomoon-board-next-visit ()
  "Visit the entry at point in the tracker file."
  (interactive)
  (neomoon-board-queue-visit-entry (or (neomoon-view-key-at) (user-error "Not on an entry"))))

(neomoon-defview next
  :reads '(("queue"))
  :nodes #'neomoon-board--next-nodes
  :draw #'neomoon-board--next-draw
  :keys (define-keymap "RET" #'neomoon-board-next-visit "g" #'neomoon-view-render
                       "M-k" #'neomoon-board-next-key "M-<up>" #'neomoon-board-next-key "M-j" #'neomoon-board-next-key
                       "M-<down>" #'neomoon-board-next-key "S" #'neomoon-board-next-key "B" #'neomoon-board-next-key
                       "x" #'neomoon-board-next-key))

(defun neomoon-board-next ()
  "Show Next in the stage region."
  (interactive)
  (neomoon-region-pin 'stage 'next))

;;;; Heavy
;; Stop a heavy job from its board row.

(defun neomoon-board--heavy-at ()
  "The heavy task record of the board row at point, or nil."
  (let ((key (neomoon-view-key-at)))
    (and key (string-prefix-p "task/" key)
         (seq-find (lambda (tk) (and (equal (alist-get 'id tk) (substring key 5))
                                     (member (alist-get 'kind tk) '("heavy" "build"))))
                   (neomoon-board-detail-tasks)))))

(defun neomoon-board-heavy-request-stop (id)
  "Write the stop request of the job ID, for the service to act on."
  (let ((file (neomoon-service-file (concat "heavy/stop/" (file-name-nondirectory id)))))
    (neomoon-file-write file "")))

(defun neomoon-board-heavy-stop ()
  "Stop the running heavy job of the board row at point, after a confirm."
  (interactive)
  (let ((job (or (neomoon-board--heavy-at) (user-error "Not on a heavy job"))))
    (unless (equal (alist-get 'state job) "running")
      (user-error "%s is not running" (alist-get 'title job)))
    (when (y-or-n-p (format "Stop %s (SIGTERM)? " (alist-get 'title job)))
      (neomoon-board-heavy-request-stop (alist-get 'id job))
      (message "Stop requested: %s" (alist-get 'title job)))))

(defun neomoon-board-heavy-key (key _row)
  "Take KEY on the board: x on a heavy job's row stops it; non-nil when taken."
  (and (equal key "x") (neomoon-board--heavy-at) (progn (neomoon-board-heavy-stop) t)))

;;;; Local model
;; One row for the local model, and its switch.

(defvar neomoon-board-local-model-stale 60 "Seconds after which a status no longer counts.")

(defun neomoon-board--local-model-apply (_symbol value operation _where)
  "Write or delete the off file as VALUE says (a variable watcher)."
  (unless (memq operation '(makunbound let unlet))
    (let ((off (neomoon-service-file "local-model/off")))
      (if value
          (when (file-exists-p off) (delete-file off))
        (neomoon-file-write off "")))))

(add-variable-watcher 'neomoon-board-local-model #'neomoon-board--local-model-apply)

(defun neomoon-board-local-model-rows ()
  "One row while the service reports the model, else nil."
  (when-let* ((s (neomoon-get "local-model"))
              ((< (- (float-time) (or (alist-get 'at s) 0)) neomoon-board-local-model-stale)))
    (let* ((up (eq (alist-get 'up s) t)) (caller (alist-get 'caller s)) (tps (alist-get 'tps s))
           (busy (or caller (eq (alist-get 'busy s) t))))
      (list (list :key "local-model" :depth 0 :kind 'local :label "local model" :type "" :model ""
                  :state (cond ((not up) "failed") (busy "running") (t "done"))
                  :latest (if (not up) "server down"
                            (string-join (delq nil (list (cond (caller (format "busy: %s" caller)) (busy "busy") (t "idle"))
                                                         (alist-get 'model s)
                                                         (and (numberp tps) (format "%.1f tok/s" tps))))
                                         " · ")))))))

;;;; Start
;; The board's region and its sources go on at start, not by core.

(defun neomoon-board--start ()
  "Show the board in the work region.
The documents the board reads are followed unless the transport relays them."
  (neomoon-region-default 'work (lambda () (neomoon-view-open 'board)))
  (dolist (name '("usage" "trains" "tracker"))
    (unless (neomoon-source-relayed-p name) (neomoon-source-watch name))))

(defun neomoon-board--heavy-keys (&rest _)
  "Bind x on the board to `neomoon-board-row-key', which the heavy app takes."
  (keymap-set (neomoon-view-keymap 'board) "x" #'neomoon-board-row-key))

;;;; Apps
;; One form per feature; :was is its id before the rename, :aliases its old variables.

(neomoon-app neomoon-board
  :offers (neomoon-board-row-functions neomoon-board-rows-functions)
  :sources (("usage" (lambda () (neomoon-service-file "usage-db/forecast.json")) neomoon-board--read-usage)
            ("trains" (lambda () (neomoon-service-file "manager/trains.json")) neomoon-board--read-trains))
  :aliases ((nm-board-context-window . neomoon-board-context-window)
            (nm-board-linger . neomoon-board-linger) (nm-board-peek-lines . neomoon-board-peek-lines)
            (nm-board-hidden-columns . neomoon-board-hidden-columns))
  :points ((neomoon-start-hook . neomoon-board--start)
           (neomoon-transcript-middle-functions . neomoon-board-middle)))
(neomoon-app neomoon-board-queue :was nm-queue
  :needs (cli "moves entries with the tracker CLI")
  :commands ((neomoon-board-queue-done "d" "view" stage))
  :sources (("queue-done" (lambda () (neomoon-root-file "context/tracker.org")) neomoon-board--queue-closed))
  :aliases ((nm-queue-tracker . neomoon-board-queue-tracker) (nm-queue-agent . neomoon-board-queue-agent))
  :points ((neomoon-board-row-functions . neomoon-board-queue-key)
           (neomoon-setup-hook . neomoon-board--queue-keys) (neomoon-start-hook . neomoon-board--queue-start)))
(neomoon-app neomoon-board-next :was nm-next
  :needs (cli "moves entries with the tracker CLI")
  :commands ((neomoon-board-next "n" "view" stage)))
(neomoon-app neomoon-board-heavy :was nm-heavy
  :needs (files "writes the heavy service's stop request")
  :points ((neomoon-board-row-functions . neomoon-board-heavy-key)
           (neomoon-setup-hook . neomoon-board--heavy-keys)))
(neomoon-app neomoon-board-local-model :was nm-local-model
  :needs (files "reads the local model's status and writes its off file")
  :sources (("local-model" (lambda () (neomoon-service-file "local-model/status.json")) neomoon-source-json))
  :aliases ((nm-local-model . neomoon-board-local-model))
  :points ((neomoon-board-rows-functions . neomoon-board-local-model-rows)))
(provide 'neomoon-board)
;;; neomoon-board.el ends here
