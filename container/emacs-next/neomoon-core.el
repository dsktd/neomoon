;;; neomoon-core.el --- The replica, sources, paths, timers and the API registry -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; What every other file stands on and nothing else is needed for: the one
;; replica of the documents the owners publish (P1), the files that are read
;; into it as sources, the paths everything hangs off, the only timers (P9),
;; bounded external commands (P4), the registry of typed calls (the entries of
;; the API, defined by the module each acts on), and `neomoon-report', where a
;; failure goes to be noticed (P3).  Terms: see neomoon.el.


;;;; Structure:

;; Customization, Logging, Paths, Scheduling, Processes, Replica, Sources,
;; Roles and the API registry, in that order, each using only what comes
;; before it.  The link (`neomoon-link') writes the replica; a source is the
;; only reader of a file; `neomoon-sched' makes every timer there is, and
;; bin/neomoon-next-check fails the gate on a timer or a file read anywhere
;; else.


;;;; Configuration:

;; `neomoon-proc-timeout' (30): seconds an external command may run.
;; `neomoon-root' comes from $NEOMOON_ROOT, else ~/claude: every path the editor
;; derives hangs off it (P6).  `neomoon-state-flush-hook' runs after every flush
;; of the replica; `neomoon-report-functions' is called for every failure
;; reported; `neomoon-source-start-hook', `neomoon-source-stop-hook' and
;; `neomoon-source-relay-functions' are where the link takes over the documents
;; the transport relays.


;;;; Usage:

;; Read a document with `neomoon-get' and listen with `neomoon-subscribe'; define
;; a file source with `neomoon-source-define'; run something later with
;; `neomoon-idle' or `neomoon-defer'; define an API entry with
;; `neomoon-api-define'; report a failure with `neomoon-report'.

;;; Code:

(require 'cl-lib)
(require 'color)
(require 'filenotify)
(require 'json)
(require 'seq)
(require 'subr-x)


;;;; Customization

;; Every defcustom of the package is under this group, in a group of its unit; Settings lists them.

(defgroup neomoon nil "A toolbox for a workspace with AI." :group 'applications :prefix "neomoon-")

(defcustom neomoon-proc-timeout 30 "Seconds a command may run."
  :type 'number :group 'neomoon)


;;;; Logging

;; A failure reported here reaches whoever listens (the heal) and is never dropped.

(defvar neomoon-report-functions nil
  "Functions called with (KIND SOURCE MESSAGE FRAMES) for every failure reported.
The self-healing loop records it here, once per signature (P3).")

(defvar neomoon-report-where nil
  "Where what is reported is seen: a target of `neomoon-presence-work-functions'
or a function that returns one.")

(defun neomoon-report (kind source message &optional frames)
  "Report a failure of KIND (a symbol) from SOURCE.
MESSAGE says it and FRAMES are those of its stack, when there are any.
Nothing is lost silently (P4): the functions of `neomoon-report-functions'
see it."
  (run-hook-with-args 'neomoon-report-functions kind source message frames))

(defvar neomoon-report-frames nil
  "While `neomoon-guard' warns: the functions the error was raised in.")

(defun neomoon-guard (source what fn &optional told)
  "Call FN; an error is SOURCE's warning that WHAT failed, unless it says TOLD.
The warning has `neomoon-report-frames'.  The error's text, or nil."
  (let (frames)
    (condition-case err
        (handler-bind ((error (lambda (_) (mapbacktrace (lambda (_e f &rest _) (when (and (symbolp f) (not (special-form-p f))) (push f frames)))))))
          (funcall fn) nil)
      (error (let ((neomoon-report-frames (cdr (nreverse frames))) (text (error-message-string err)))
               (unless (equal text told) (display-warning source (format "%s failed: %s" what text) :error))
               text)))))


;;;; Paths

;; Every path the editor derives hangs off `neomoon-root' (P6: nothing personal is spelled out).

(defvar neomoon-root (directory-file-name
                      (expand-file-name (or (getenv "NEOMOON_ROOT") "~/claude")))
  "The workspace root, without a trailing slash.")

(defconst neomoon-dir (or (bound-and-true-p neomoon-elc-tree)   ; a compiled copy loads from elsewhere
                          (file-name-directory (or load-file-name buffer-file-name default-directory)))
  "The directory of this tree's sources (the reload and the apps index).")

(defun neomoon-root-file (rel)
  "REL, a relative name, under `neomoon-root'."
  (expand-file-name rel neomoon-root))

;;; The editor's slots (container/editor-slots.json, plus the added ones)

(defun neomoon-slot ()
  "This daemon's slot id (\"a\", \"b\", an added slot's name), or nil for no slot.
$NEOMOON_SLOT, else \"a\" for a hand-made slot a run setting $NEOMOON_NEXT."
  (or (getenv "NEOMOON_SLOT") (and (getenv "NEOMOON_NEXT") "a")))

(defun neomoon-slot-service (slot)
  "The service directory of the slot with id SLOT; nil reads as the first."
  (if (member slot '(nil "a")) "claude-neomacs" (concat "claude-neomacs-" slot)))

(defun neomoon-slots--read (file)
  "The list of records in the JSON FILE, nil when it is missing or does not read."
  (and (file-readable-p file)
       (ignore-errors (neomoon-source-cached file 'slots (lambda (text) (seq-filter #'proper-list-p ; anyone writes it
          (json-parse-string text :object-type 'alist :array-type 'list :null-object nil)))))))

(defun neomoon-slot-words (slot)
  "The words that name SLOT, an alist of `neomoon-slots'."
  (append (mapcar (lambda (key) (alist-get key slot)) '(name id bus)) (alist-get 'aliases slot) nil)) ; a copy: `mapcan' joins it

(defun neomoon-slots ()
  "The editor's slots, alists of name, id, bus, aliases and code, in order.
The shipped table beside this tree, then the added ones of
`editor/slots.json'.  Every container can write that file, so only an added
slot's name and code count."
  (let* ((slots (copy-sequence (neomoon-slots--read (expand-file-name "../editor-slots.json" neomoon-dir))))
         (taken (append '("gnu" "all" "live" "editor" "emacs" "none" "active" "good" "log" "servers" "use")
                        (mapcan #'neomoon-slot-words slots))))
    (dolist (entry (and slots (neomoon-slots--read (neomoon-service-file "editor/slots.json"))) slots)
      (let ((name (alist-get 'name entry))
            (code (or (alist-get 'code entry) "live"))
            (case-fold-search nil))
        (when (and (stringp name) (string-match-p "\\`[a-z]\\(?:[a-z0-9-]\\{0,22\\}[a-z0-9]\\)?\\'" name)
                   (member code '("live" "promoted")) (not (member name taken)))
          (push name taken)
          (setq slots (append slots (list `((name . ,name) (id . ,name) (bus . ,name) (code . ,code))))))))))

(defun neomoon-slot-entry (word &optional slots)
  "The slot of SLOTS (default: all) that WORD names, or nil."
  (seq-find (lambda (s) (member word (neomoon-slot-words s))) (or slots (neomoon-slots))))

(defun neomoon-slot-name ()
  "This slot's name in the table, for people, or nil when it is no slot."
  (when-let* ((slot (neomoon-slot)))
    (or (alist-get 'name (neomoon-slot-entry slot)) slot)))

(defun neomoon-slot-live-p ()
  "Non-nil when this slot takes live code, and has no file `stable'."
  (when-let* ((slot (neomoon-slot)))
    (and (equal (alist-get 'code (neomoon-slot-entry slot)) "live")
         (not (file-exists-p (neomoon-service-file (concat (neomoon-slot-service slot) "/stable")))))))

(defun neomoon-service-file (rel)
  "REL under the services' directory, `.services' of `neomoon-root'."
  (neomoon-root-file (concat ".services/" rel)))

(defun neomoon-launcher-file (rel)
  "REL in the launcher's read-only mount.
The mount is $NEOMOON_LAUNCHER, else /opt/neomoon-launcher."
  (expand-file-name rel (or (getenv "NEOMOON_LAUNCHER") "/opt/neomoon-launcher")))

(defun neomoon-shim-socket (role)
  "The shim socket of ROLE's session owner; of another host's, the unit's."
  (neomoon-service-file (if (neomoon-role-host role) "remote-run/sock" (format "%s/stream/shim.sock" role))))

(defun neomoon-sessions-socket (role)
  "The socket on which ROLE's owner serves the list of its past sessions."
  (neomoon-service-file (format "%s/stream/sessions.sock" role)))

(defun neomoon-ui-file (name)
  "This slot's file that keeps the UI document NAME (ops, draft) across a restart.
It is in `editor/SLOT/ui/' of the services' directory (no slot reads as \"a\"),
and only this slot writes it."
  (let ((dir (neomoon-service-file (format "editor/%s/ui/" (or (neomoon-slot) "a")))))
    (unless (file-directory-p dir) (neomoon-ui--seed dir))
    (expand-file-name (concat name ".eld") dir)))

(defun neomoon-ui--seed (dir)
  "Begin DIR, a slot's ui directory, with what the slots once shared.
That is `emacs/next/' but for the read marks, which stay shared, and the
settings this slot (else the first) had of its own.  DIR appears whole or
not at all, and once it exists the old files are not read again.  An added
slot takes no `ops.eld': it is new, and would send what was left unsent."
  (let ((old (neomoon-service-file "emacs/next/"))
        (parent (file-name-directory (directory-file-name dir))))
    (make-directory parent t)
    (let ((tmp (file-name-as-directory (make-temp-file (expand-file-name "ui." parent) t))))
      (dolist (file (and (file-directory-p old) (directory-files old t "\\.eld\\'")))
        (unless (member (file-name-nondirectory file)
                        (cons "read.eld" (unless (member (neomoon-slot) '(nil "a" "b")) '("ops.eld"))))
          (copy-file file (expand-file-name (file-name-nondirectory file) tmp))))
      (when (file-directory-p (concat old "stage-closed"))
        (copy-directory (concat old "stage-closed") (concat tmp "stage-closed")))
      (when-let* ((own (seq-find #'file-exists-p
                                 (mapcar (lambda (slot)
                                           (neomoon-service-file (concat (neomoon-slot-service slot) "/settings.eld")))
                                         (list (neomoon-slot) "a")))))
        (copy-file own (concat tmp "settings.eld") t))
      (rename-file tmp (directory-file-name dir)))))


;;;; Scheduling

;; Two entries and nothing periodic (P9): a job runs when the editor is idle or after a delay.
;; A job with a NAME is queued once; one that signals is reported, never dropped (P4).

(defconst neomoon-sched-idle-delay 0.2 "Seconds of idleness before `neomoon-idle' jobs run.")

(defvar neomoon-sched--pending (make-hash-table :test #'equal)
  "The timer of every named job that has not run yet, by name.")

(defvar neomoon-sched-slowest nil "The slowest job since it was cleared: (NAME SECS).")

(defun neomoon-sched-note (name start)
  "Keep the run of NAME since START in `neomoon-sched-slowest' if it is slowest.
A run ends after what ran inside it: it must be clearly slower to win."
  (let ((took (- (float-time) start)))
    (when (> took (* 1.25 (or (cadr neomoon-sched-slowest) 0)))
      (setq neomoon-sched-slowest (list (format "%s" name) took)))))

(defvar neomoon-sched--failed (make-hash-table :test #'equal)
  "The error text of each named job whose last run failed, by name.")

(defun neomoon-sched--run (name fn)
  "Run FN, the job NAME, now; report an error once per text, not lose it.
The slowest run is kept in `neomoon-sched-slowest' for the stall alarm."
  (when name (remhash name neomoon-sched--pending))
  (let ((start (float-time)))
    (let ((text (neomoon-guard 'neomoon-sched (format "job %S" name) fn (gethash name neomoon-sched--failed))))
      (if text (puthash name text neomoon-sched--failed) (remhash name neomoon-sched--failed)))
    (neomoon-sched-note (or name "an unnamed job") start)))

(defun neomoon-sched--arm (name fn make)
  "Start the timer MAKE builds for FN unless NAME is already queued."
  (unless (and name (gethash name neomoon-sched--pending))
    (let ((timer (funcall make (lambda () (neomoon-sched--run name fn)))))
      (when name (puthash name timer neomoon-sched--pending))
      timer)))

(defun neomoon-idle (fn &optional name)
  "Call FN once, when the editor has been idle for `neomoon-sched-idle-delay'.
A NAME keeps one job of that name queued."
  (neomoon-sched--arm name fn
                 (lambda (job)
                   (run-with-idle-timer neomoon-sched-idle-delay nil job))))

(defun neomoon-defer (fn &optional secs name)
  "Call FN once, SECS seconds from now (at once without SECS).
A NAME keeps one job of that name queued."
  (neomoon-sched--arm name fn
                 (lambda (job) (run-at-time (or secs 0) nil job))))

(defun neomoon-sched-cancel (name)
  "Drop the queued job NAME, if there is one."
  (let ((timer (gethash name neomoon-sched--pending)))
    (when timer (cancel-timer timer) (remhash name neomoon-sched--pending))))


;;;; Processes

;; Every command the editor runs has a time limit (P4); the callback gets (CODE OUTPUT),
;; CODE the exit status, or `timeout' or `failed'.

(defun neomoon-proc-run (argv callback &optional timeout)
  "Run ARGV and call CALLBACK with (CODE OUTPUT) when it ends.
It is killed after TIMEOUT seconds (default `neomoon-proc-timeout')."
  (let* ((buf (generate-new-buffer " *neomoon-proc*"))
         (name (list 'neomoon-proc buf)) done
         (finish (lambda (code)
                   (unless done
                     (setq done t)
                     (neomoon-sched-cancel name)
                     (let ((out (with-current-buffer buf (buffer-string))))
                       (kill-buffer buf)
                       (funcall callback code out)))))
         (proc (condition-case nil
                   (make-process :name "neomoon-proc" :buffer buf :command argv :noquery t
                                 :connection-type 'pipe
                                 :sentinel (lambda (p _)
                                             (unless (process-live-p p)
                                               (funcall finish (process-exit-status p)))))
                 (error nil))))
    (if (not proc) (funcall finish 'failed)
      (neomoon-defer (lambda () (when (process-live-p proc) (delete-process proc) (funcall finish 'timeout)))
                (or timeout neomoon-proc-timeout) name))
    proc))

(defun neomoon-proc-sync (argv &optional timeout)
  "Run ARGV and wait at most TIMEOUT seconds (default 5); (CODE . OUTPUT)."
  (let* ((buf (generate-new-buffer " *neomoon-proc*"))
         (end (+ (float-time) (or timeout 5)))
         (proc (condition-case nil
                   (make-process :name "neomoon-proc" :buffer buf :command argv :noquery t
                                 :connection-type 'pipe :sentinel #'ignore)
                 (error nil))))
    (while (and proc (process-live-p proc) (< (float-time) end))
      (accept-process-output proc 0.05))
    (while (and proc (not (process-live-p proc)) (accept-process-output proc 0.02)))
    (let ((code (cond ((null proc) 'failed)
                      ((process-live-p proc) (delete-process proc) 'timeout)
                      (t (process-exit-status proc)))))
      (prog1 (cons code (with-current-buffer buf (buffer-string))) (kill-buffer buf)))))


;;;; Replica

;; One replica of what the owners publish (P1): documents by key, changed only by deltas.
;; A path is (KEY SEG...); a change marks it dirty and each subscriber is called once per flush (P9).

(define-error 'neomoon-state-bad "A delta does not fit the document")

(defvar neomoon-state--docs (make-hash-table :test #'equal)
  "Every document as (DOC . META), by key; META is a plist the writer owns.")

(defvar neomoon-state--dirty nil "The changed paths since the last flush, newest first.")

(defvar neomoon-state--subs nil "The subscriptions, each (PREFIX . FUNCTION).")

(defvar neomoon-state--trail nil "While a delta applies: the converted keys so far.")

(defvar neomoon-state-flush-hook nil
  "Functions run once at the end of every `neomoon-state-flush'.
They run after the subscribers.  The render core draws the dirty, visible
views here: one draw per flush (P9).")

(defun neomoon-state--obj-p (node)
  "Non-nil when NODE is a decoded JSON object (an alist with symbol keys)."
  (and (consp node) (consp (car node)) (symbolp (car (car node)))))

(defun neomoon-state--index-p (seg)
  "Non-nil when the pointer segment SEG is an array index."
  (string-match-p "\\`[0-9]+\\'" seg))

(defun neomoon-state--key (node seg)
  "The key of the pointer segment SEG in NODE: a symbol or an integer."
  (cond ((not (listp node)) (signal 'neomoon-state-bad (list seg)))
        ((or (neomoon-state--obj-p node) (and (null node) (not (neomoon-state--index-p seg))))
         (intern seg))
        ((neomoon-state--index-p seg) (string-to-number seg))
        (t (signal 'neomoon-state-bad (list seg)))))

(defun neomoon-state--get (node key)
  "The child of NODE at KEY, or nil."
  (if (integerp key) (nth key node) (alist-get key node)))

(defun neomoon-state--put (node key value)
  "NODE with KEY set to VALUE, as a new node."
  (cond ((integerp key)
         (unless (< key (length node)) (signal 'neomoon-state-bad (list key)))
         (append (seq-take node key) (list value) (nthcdr (1+ key) node)))
        ((assq key node)
         (mapcar (lambda (c) (if (eq (car c) key) (cons key value) c)) node))
        (t (append node (list (cons key value))))))

(defun neomoon-state--drop (node key)
  "NODE without KEY, as a new node."
  (cond ((not (integerp key)) (seq-remove (lambda (c) (eq (car c) key)) node))
        ((< key (length node)) (append (seq-take node key) (nthcdr (1+ key) node)))
        (t (signal 'neomoon-state-bad (list key)))))

(defun neomoon-state-decode (text)
  "The JSON TEXT as Lisp: objects are alists, arrays lists, null is nil."
  (json-parse-string text :object-type 'alist :array-type 'list
                     :null-object nil :false-object :false))

(defconst neomoon-state-ops
  (list (cons 'set (lambda (node key _old value) (neomoon-state--put node key value)))
        (cons 'append (lambda (node key old value)
                        (unless (and (stringp old) (stringp value))
                          (signal 'neomoon-state-bad '(append)))
                        (neomoon-state--put node key (concat old value))))
        (cons 'add (lambda (node key old value)
                     (unless (listp old) (signal 'neomoon-state-bad '(add)))
                     (neomoon-state--put node key (append old (list value)))))
        (cons 'remove (lambda (node key _old _value) (neomoon-state--drop node key))))
  "The delta ops, each with the function of (NODE KEY OLD VALUE) that applies it.
The one table: `neomoon-state--walk' applies through it, and the client's hello
lists the delta kinds it handles from it (`neomoon-shim-kinds').")

(defun neomoon-state--walk (node segs op value)
  "NODE with the delta OP of VALUE applied at the pointer segments SEGS."
  (let* ((key (neomoon-state--key node (car segs)))
         (old (neomoon-state--get node key)))
    (push key neomoon-state--trail)
    (if (cdr segs)
        (neomoon-state--put node key (neomoon-state--walk old (cdr segs) op value))
      (funcall (or (alist-get op neomoon-state-ops) (signal 'neomoon-state-bad (list op)))
               node key old value))))

(defun neomoon-state--mark (path)
  "Note that PATH changed."
  (unless (member path neomoon-state--dirty) (push path neomoon-state--dirty)))

(defun neomoon-state--related-p (a b)
  "Non-nil when the path A is a prefix of B or B of A."
  (while (and a b (equal (car a) (car b))) (setq a (cdr a) b (cdr b)))
  (or (null a) (null b)))

(defun neomoon-state-load (key doc &optional meta)
  "Make DOC the whole document KEY, with the plist META kept beside it.
A DOC equal to the one held (a source read again, unchanged) changes
nothing: the held one stays, so views that compare documents by `eq' skip
it.  The same object given again was changed in place and is marked."
  (let ((old (gethash key neomoon-state--docs)))
    (unless (and old (not (eq doc (car old))) (equal doc (car old)) (equal meta (cdr old)))
      (puthash key (cons doc meta) neomoon-state--docs)
      (neomoon-state--mark (list key)))))

(defun neomoon-ui-set (name value)
  "Make VALUE the UI document \"ui/NAME\" (focus, pins, folds, shape: P1).
UI state is state, so views read it like any other document."
  (neomoon-state-load (concat "ui/" name) value)
  (neomoon-state-flush))

(defun neomoon-file-write (file text &optional mode coding)
  "Make TEXT the whole content of FILE; the one writer of files (P1).
Written to a FILE.*.tmp of its own (both slots write), then renamed; an error
leaves FILE as it was.  Makes the parent directory.  MODE (say #o600) is the
file's, and makes new directories 0700.  CODING is utf-8-unix unless given."
  (let ((tmp (concat (make-temp-name (concat file ".")) ".tmp")) (coding-system-for-write (or coding 'utf-8-unix)))
    (with-file-modes (if mode #o700 (default-file-modes))
      (make-directory (file-name-directory file) t))
    (condition-case e
        (progn (with-file-modes (or mode (default-file-modes)) (write-region text nil tmp nil 'silent))
               (rename-file tmp file t))
      (error (ignore-errors (delete-file tmp)) (signal (car e) (cdr e))))
    file))

(defun neomoon-state--save (key file)
  "Write the document KEY to FILE whole; documents may hold transcripts: 0600."
  (let ((print-length nil) (print-level nil))
    (neomoon-file-write file (prin1-to-string (neomoon-get key)) #o600)))

(defun neomoon-state-persist (key file &optional lazy meta)
  "Load the document KEY from FILE when it exists, then keep FILE equal to it.
Every change is written at its flush; with LAZY, once the editor is idle,
which suits a draft but not an unsent message.  A loaded document gets
the plist META.  A file that cannot be read is reported (P4) and left
alone until the document changes."
  (when (file-readable-p file)
    (condition-case err
        (neomoon-state-load key (with-temp-buffer (insert-file-contents file)
                                             (read (current-buffer)))
                       meta)
      (error (display-warning 'neomoon-state (format "%s unreadable: %s" file
                                                (error-message-string err))
                              :error))))
  (neomoon-subscribe (list key)
                (lambda (_) (if lazy (neomoon-idle (lambda () (neomoon-state--save key file))
                                              (list 'neomoon-save key))
                              (neomoon-state--save key file)))))

(defun neomoon-state-drop (key)
  "Forget the document KEY."
  (remhash key neomoon-state--docs)
  (neomoon-state--mark (list key)))

(defun neomoon-state-meta (key)
  "The plist the writer keeps with the document KEY."
  (cdr (gethash key neomoon-state--docs)))

(defun neomoon-state-set-meta (key meta)
  "Replace the plist kept with the document KEY by META."
  (let ((cell (gethash key neomoon-state--docs)))
    (when cell (setcdr cell meta))))

(defun neomoon-state-apply (key op segs value)
  "Apply a delta to the document KEY and mark its path.
OP is `set', `append', `add' or `remove'; SEGS are the segments of the
JSON pointer as strings.  A delta that does not fit signals `neomoon-state-bad'
and changes nothing."
  (let* ((cell (or (gethash key neomoon-state--docs) (signal 'neomoon-state-bad (list key))))
         (neomoon-state--trail nil)
         (doc (cond (segs (neomoon-state--walk (car cell) segs op value))
                    ((eq op 'set) value)
                    (t (signal 'neomoon-state-bad (list op))))))
    (setcar cell doc)
    (neomoon-state--mark
     (cons key (reverse (if (eq op 'remove) (cdr neomoon-state--trail)
                          neomoon-state--trail))))))

(defun neomoon-get (key &rest segs)
  "The value at the path (KEY . SEGS), or nil."
  (let ((node (car (gethash key neomoon-state--docs))))
    (dolist (seg segs node)
      (setq node (and (listp node) (if (integerp seg) (nth seg node)
                                     (alist-get seg node)))))))

(defun neomoon-state-keys ()
  "The keys of every document held, sorted."
  (sort (hash-table-keys neomoon-state--docs) #'string<))

(defun neomoon-subscribe (prefix fn)
  "Call FN with the changed paths under PREFIX, once per flush.
PREFIX is a path (KEY SEG...); the result goes to `neomoon-unsubscribe'."
  (car (push (cons prefix fn) neomoon-state--subs)))

(defun neomoon-unsubscribe (sub)
  "Remove the subscription SUB."
  (setq neomoon-state--subs (remq sub neomoon-state--subs)))

(defun neomoon-state-flush ()
  "Tell every subscriber the paths that changed since the last flush.
A failing subscriber is reported and the others still run."
  (let ((dirty (nreverse neomoon-state--dirty)))
    (setq neomoon-state--dirty nil)
    (dolist (sub (reverse neomoon-state--subs))
      (let ((hit (seq-filter (lambda (p) (neomoon-state--related-p (car sub) p)) dirty)) (start (float-time)))
        (when hit
          (neomoon-guard 'neomoon-state (format "subscriber of %S" (car sub)) (lambda () (funcall (cdr sub) hit)))
          (neomoon-sched-note (cons 'subscriber (or (car sub) (list (if (symbolp (cdr sub)) (cdr sub) 'anonymous)))) start)))))
  (run-hook-wrapped 'neomoon-state-flush-hook
                    (lambda (fn) (let ((start (float-time))) (funcall fn) (neomoon-sched-note fn start) nil))))


;;;; Sources

;; The only reader of a file (P1): a name, a path and a reader; the result is the document of
;; that name, read at start and again when a file notification says the path changed.

(defvar neomoon-source--defs nil "The sources, each (NAME PATH-FUNCTION READER), newest first.")

(defconst neomoon-source-docs
  '(("tasks" :what "task records" :from "session docs (docs service)" :relay t :docs t)
    ("inbox" :what "unfinished reviews, open permission requests" :from "session docs" :relay t :docs t)
    ("queue" :what "the tracker's NEXT entries" :from "session docs" :relay t :docs t)
    ("tracker" :what "every tracker entry with an id, for the trains' items" :from "session docs" :relay t :docs t)
    ("questions" :what "what waits for an answer" :from "session docs (ask/pending)" :relay t :docs t)
    ("doctor" :what "the doctor's last answer" :from "session docs" :relay t)
    ("look" :what "the desktop's theme, faces and font" :from "app neomoon-devices-look" :relay t)
    ("read" :what "the desktop's transcript read markers" :from "session docs (ui/read file)" :relay t)
    ("resolved" :what "signatures of warnings that are handled" :from "app neomoon-health-warnings" :relay t :docs t)
    ("stage" :what "the stage's scenes and topics" :from "neomoon-stage, mirrored" :relay t)
    ("roles" :what "the roles' display names, as the registry has them" :from "role registry (gateway)" :relay t)
    ("role-colours" :what "the roles' own colours, as the registry has them" :from "role registry (session docs)" :relay t :docs t)
    ("usage" :what "the plan's use" :from "usage-db forecast")
    ("trains" :what "the restart schedule: trains, plan, gates" :from "manager/trains.json"))
  "Every document this client holds besides the sessions': what it is, who
produces it, and how it is followed.  A `:relay t' one is followed through a
transport that relays (a remote); `bin/neomoon-next-check' holds the names
equal to the gateway's `docRe' (one `(\"name\" ... :relay t)' per line).  A
`:docs t' one is followed through the link on the desktop too, from the
socket of `session docs'.  The others are files, read by their source.")

(defvar neomoon-source-relay-functions nil
  "Functions of no arguments: non-nil when the transport relays documents.
The link adds one; with none only the `:docs' documents are followed.")

(defvar neomoon-source-start-hook nil
  "Run by `neomoon-source-start' before the watches.
The link follows the documents of `neomoon-source-relayed-docs' here.")

(defvar neomoon-source-stop-hook nil
  "Run by `neomoon-source-stop' before the watches go.
The link lets the followed documents go here.")

(defun neomoon-source-relayed-docs ()
  "The documents followed through the link instead of read from files:
the `:relay' ones where the transport relays, else the `:docs' ones."
  (let ((relay (run-hook-with-args-until-success 'neomoon-source-relay-functions)))
    (cl-loop for (name . props) in neomoon-source-docs
             when (if relay (plist-get props :relay)
                    (plist-get props :docs))
             collect name)))

(defun neomoon-source-relayed-p (name)
  "Non-nil when the document NAME comes through the link, not from a file."
  (member name (neomoon-source-relayed-docs)))

(defvar neomoon-source--watches nil "The watch descriptors, each (NAME . DESCRIPTOR).")

(defun neomoon-source-define (name path reader)
  "Define the source NAME.
PATH returns its file or directory; READER turns that into the document."
  (setf (alist-get name neomoon-source--defs nil nil #'equal) (list path reader)))

(defvar neomoon-source--seen (make-hash-table :test #'equal)
  "What was read of a file at its stamp: (FILE . KIND) -> (STAMP . VALUE).")

(defun neomoon-source--stamp (file)
  "FILE's modification time and size, or nil when it is gone."
  (when-let* ((a (file-attributes file)))
    (list (file-attribute-modification-time a) (file-attribute-size a))))

(defun neomoon-source--unchanged (file kind)
  "What KIND made of FILE when it had the stamp it has now, as (VALUE), else nil."
  (let ((seen (gethash (cons file kind) neomoon-source--seen)))
    (and seen (equal (car seen) (neomoon-source--stamp file)) (list (cdr seen)))))

(defun neomoon-source--keep (file kind value)
  "Remember VALUE as what KIND made of FILE at its stamp; return VALUE."
  (puthash (cons file kind) (cons (neomoon-source--stamp file) value) neomoon-source--seen)
  value)

(defun neomoon-source-cached (file kind fn)
  "What FN makes of FILE's text, read again only when FILE changed.
KIND names the use."
  (car (or (neomoon-source--unchanged file kind)
           (list (neomoon-source--keep file kind (funcall fn (with-temp-buffer (insert-file-contents file) (buffer-string))))))))

(defun neomoon-source-json (file)
  "The JSON FILE as the replica holds it, read again only when it changed.
A directory of records (the tasks) is then a stat per file, not a parse."
  (neomoon-source-cached file 'json #'neomoon-state-decode))

(defun neomoon-source-text (file)
  "The text of FILE, for an app that shows or edits a file it does not watch."
  (with-temp-buffer (insert-file-contents file) (buffer-string)))

(defvar read-eval)

(defun neomoon-source-forms (file)
  "The top-level forms of the Lisp FILE, read as data and never evaluated.
The reload reads requires and the patch check reads definitions with it."
  (with-temp-buffer
    (insert-file-contents file)
    (let ((read-eval nil) forms)
      (condition-case nil
          (while t (push (read (current-buffer)) forms))
        (end-of-file nil))
      (nreverse forms))))

(defun neomoon-source-read (name)
  "Read the source NAME into its document.
A path that does not exist gives an empty one."
  (pcase-let ((`(,path ,reader) (alist-get name neomoon-source--defs nil nil #'equal)))
    (let ((path (funcall path)))
      ;; any change in the directory calls this: a file source that did not change is not read
      ;; while the replica holds what was read at this stamp (a reset replica reads again)
      (unless (and (file-regular-p path)
                   (let ((seen (neomoon-source--unchanged path name))) (and seen (eq (car seen) (neomoon-get name)))))
        (condition-case err
            (progn (neomoon-state-load name (and (file-exists-p path) (funcall reader path)))
                   (when (file-regular-p path) (neomoon-source--keep path name (neomoon-get name))))
          (error (display-warning 'neomoon-source (format "%s: %s" name (error-message-string err)))))))
    (neomoon-state-flush)))

(defun neomoon-source-watch (name)
  "Read the source NAME, then watch its directory, in place of an old watch.
An app calls it for a source it defined after the start, or whose directory
appeared since (a mount added later)."
  (let ((old (assoc name neomoon-source--watches)))
    (when old
      (file-notify-rm-watch (cdr old))
      (setq neomoon-source--watches (delq old neomoon-source--watches))))
  (neomoon-source-read name)
  (let* ((path (funcall (car (alist-get name neomoon-source--defs nil nil #'equal))))
         (dir (if (file-directory-p path) path (file-name-directory path))))
    (when (file-directory-p dir)
      (push (cons name (file-notify-add-watch
                        dir '(change) (lambda (_) (neomoon-defer (lambda () (neomoon-source-read name)) 0.05 (concat "source " name)))))
            neomoon-source--watches))))

(defun neomoon-source-start ()
  "Read every source, then watch each one's directory for changes.
A document of `neomoon-source-docs' that is relayed is followed by the link
instead, where the transport relays: it joins at `neomoon-source-start-hook'."
  (neomoon-source-stop)
  (clrhash neomoon-source--seen)
  (run-hooks 'neomoon-source-start-hook)
  (pcase-dolist (`(,name . ,_) (reverse neomoon-source--defs))
    (unless (neomoon-source-relayed-p name) (neomoon-source-watch name))))

(defun neomoon-source-stop ()
  "Drop every watch and the link of every relayed document."
  (run-hooks 'neomoon-source-stop-hook)
  (pcase-dolist (`(,_ . ,watch) neomoon-source--watches) (file-notify-rm-watch watch))
  (setq neomoon-source--watches nil))


;;;; Roles

;; The role registry's display names.  Its colours are the document
;; "role-colours" of `session docs', fitted by `neomoon-role-colour'.

(neomoon-source-define "roles" #'neomoon-source--roles-file #'neomoon-source--roles)

(defun neomoon-source--roles-file ()
  "The role registry: $ROLES_FILE (the merged copy), else the launcher's."
  (let ((f (getenv "ROLES_FILE")))
    (if (and f (file-readable-p f)) f (neomoon-launcher-file "container/roles.json"))))

(defun neomoon-source--roles (file)
  "The display names in the registry FILE as ((KEY . NAME)...).
The manager's name is the host's agent.json when it has one."
  (let* ((names (cl-loop for (key . role) in (neomoon-source-json file)
                         for name = (alist-get 'name role)
                         when (and (stringp name) (not (string-empty-p name)))
                         collect (cons key name)))
         (agent (neomoon-service-file "identities/agent.json"))
         (mine (and (file-readable-p agent)
                    (alist-get 'name (neomoon-source-json agent)))))
    (if (and (stringp mine) (not (string-empty-p mine)))
        (cons (cons 'manager mine) names)
      names)))

;; A role of another host is HOST:ROLE (docs/session-shim.md); the document "ui/hosts" is {self: this host's name
;; there, hosts: {HOST: [{key, name, colour}...]}, words: [HOST...], those the user can write to from here}.

(defun neomoon-role-host (role)
  "The host of ROLE when it is one of another host, HOST:ROLE; else nil."
  (and-let* ((i (string-search ":" role))) (substring role 0 i)))

(defun neomoon-role-key (role)
  "The key of ROLE on its own host."
  (if-let* ((host (neomoon-role-host role))) (substring role (1+ (length host))) role))

(defun neomoon-role-info (role)
  "What the host of ROLE, one of another host, says of it; else nil."
  (and-let* ((host (neomoon-role-host role)) (key (neomoon-role-key role)))
    (seq-find (lambda (r) (equal (alist-get 'key r) key)) (neomoon-get "ui/hosts" 'hosts (intern host)))))

(defun neomoon-role-order (roles)
  "ROLES in the order every host has: by the host's name, a host's as given.
Until another host has said what this one is called, its own come first."
  (let ((self (or (neomoon-get "ui/hosts" 'self) "")))
    (seq-sort-by (lambda (r) (or (neomoon-role-host r) self)) #'string< roles)))

(defun neomoon-role-name (role)
  "The display name of ROLE (a key) in the roles document, else the key with
a capital."
  (let ((name (if (neomoon-role-host role) (alist-get 'name (neomoon-role-info role)) (neomoon-get "roles" (intern role)))))
    (if (and (stringp name) (not (string-empty-p name))) name (capitalize (neomoon-role-key role)))))


;;;; Focus

;; Which role, and which of its rows, the workspace follows: the document
;; "ui/focus", {role, id?, pinned?}.

(defvar neomoon-roles)

(defun neomoon-focus ()
  "The focus document: an alist of role, id and pinned, or nil."
  (neomoon-get "ui/focus"))

(defun neomoon-focus-role ()
  "The role in focus, else the first role, else the manager."
  (or (neomoon-get "ui/focus" 'role) (car neomoon-roles) "manager"))

(defun neomoon-focus-set (role &optional id)
  "Focus ROLE, or its row ID, unless the focus is pinned."
  (if (neomoon-get "ui/focus" 'pinned) (message "The focus is pinned (P unpins)")
    (neomoon-ui-set "focus" `((role . ,role) ,@(and id `((id . ,id)))))))

;;;; API registry

;; An entry is defined by `neomoon-api-define' in the module it acts on (P2); the door that
;; serves it (`neomoon-rpc', the bus) is `neomoon-live'.  A call is cut off after
;; `neomoon-api-timeout' seconds and its answer is capped; the reply is "ok\nBODY" or "err CODE\nMESSAGE".

(defvar neomoon-api-timeout 5 "Seconds a handler may run.")

(defvar neomoon-api-result-max 4000 "Characters of an answer that are returned.")

(defvar neomoon-api-entries nil "Alist of (NAME . plist), the registry.")

(define-error 'neomoon-api-error "API error")

(defun neomoon-api-register (name doc args handler)
  "Register NAME with DOC, ARGS (KEY TYPE . PROPS) and HANDLER.
TYPE is string, int, bool, symbol, enum, data or json; PROPS are
:required, :default, :choices and :max."
  (setf (alist-get name neomoon-api-entries nil nil #'equal)
        (list :doc doc :args args :handler handler)))

(defmacro neomoon-api-define (name doc args &rest body)
  "Define the entry NAME with DOC; BODY runs with each of ARGS bound."
  (declare (indent 3))
  `(neomoon-api-register ,name ,doc ',args (lambda ,(mapcar #'car args) ,@body)))

(defun neomoon-api-fail (code fmt &rest args)
  "Signal an API error CODE with the message FMT and ARGS."
  (signal 'neomoon-api-error (list code (apply #'format fmt args))))

(defun neomoon-api--coerce (key type props text)
  "TEXT as the value of TYPE for the argument KEY."
  (pcase type
    ('string text)
    ('int (unless (string-match-p "\\`-?[0-9]+\\'" text)
            (neomoon-api-fail 'invalid "%s: not an integer: %s" key text))
          (let ((n (string-to-number text)) (max (plist-get props :max)))
            (when (and max (> n max)) (neomoon-api-fail 'invalid "%s: at most %d" key max))
            n))
    ('bool (cond ((member text '("yes" "true" "t" "1" "on")) t)
                 ((member text '("no" "false" "nil" "0" "off")) nil)
                 (t (neomoon-api-fail 'invalid "%s: yes or no, not %s" key text))))
    ('symbol (unless (string-match-p "\\`[a-z][a-z0-9-]*\\'" text)
               (neomoon-api-fail 'invalid "%s: not a plain symbol: %s" key text))
             (intern text))
    ('enum (unless (member text (plist-get props :choices))
             (neomoon-api-fail 'invalid "%s: one of %s, not %s" key
                          (string-join (plist-get props :choices) " ") text))
           text)
    ('data (let ((form (condition-case nil (let ((read-circle nil)) (car (read-from-string text)))
                         (error (neomoon-api-fail 'invalid "%s: not readable data" key)))))
             (unless (neomoon-api--plain-p form) (neomoon-api-fail 'invalid "%s: data only" key))
             form))
    ('json (condition-case nil
               (json-parse-string text :object-type 'alist :array-type 'list
                                  :null-object nil :false-object :false)
             (error (neomoon-api-fail 'invalid "%s: not JSON" key))))
    (_ (error "Bad argument type %S" type))))

(defun neomoon-api--plain-p (x)
  "Non-nil when X is data: strings, numbers, symbols and lists of them."
  (cond ((or (stringp x) (numberp x) (symbolp x)) t)
        ((vectorp x) (seq-every-p #'neomoon-api--plain-p x))
        ((proper-list-p x) (seq-every-p #'neomoon-api--plain-p x))
        ((consp x) (and (neomoon-api--plain-p (car x)) (neomoon-api--plain-p (cdr x))))))

(defun neomoon-api--bind (entry words)
  "The handler arguments of ENTRY from the `key value' list WORDS."
  (let ((spec (plist-get entry :args)) given)
    (when (cl-oddp (length words))
      (neomoon-api-fail 'invalid "arguments come as key value pairs, last is %s" (car (last words))))
    (while words
      (let ((arg (assoc (intern (car words)) spec)))
        (unless arg (neomoon-api-fail 'invalid "unknown key %s" (car words)))
        (when (assq (car arg) given) (neomoon-api-fail 'invalid "key %s twice" (car words)))
        (push (cons (car arg) (neomoon-api--coerce (car arg) (cadr arg) (cddr arg) (cadr words)))
              given)
        (setq words (cddr words))))
    (mapcar (lambda (arg)
              (let ((hit (assq (car arg) given)))
                (cond (hit (cdr hit))
                      ((plist-get (cddr arg) :required) (neomoon-api-fail 'invalid "missing %s" (car arg)))
                      (t (plist-get (cddr arg) :default)))))
            spec)))

(defun neomoon-api--cap (value)
  "VALUE as a string of at most `neomoon-api-result-max' characters."
  (let* ((text (if (stringp value) (if (multibyte-string-p value) (substring-no-properties value) (decode-coding-string value 'utf-8))
                 (let ((print-length 60) (print-level 5)) (prin1-to-string value))))
         (n (length text)))
    (if (> n neomoon-api-result-max)
        (format "%s\n[cut: %d more characters]" (substring text 0 neomoon-api-result-max)
                (- n neomoon-api-result-max))
      text)))

(defun neomoon-api-call (argv)
  "Run the call ARGV, a list of strings; return the reply string."
  (condition-case err
      (let* ((neomoon-api-result-max neomoon-api-result-max)
             (hit (seq-some (lambda (n)
                              (when (>= (length argv) n)
                                (let ((e (assoc (string-join (take n argv) " ") neomoon-api-entries)))
                                  (and e (list e (nthcdr n argv))))))
                            '(2 1)))
             (_ (unless hit (neomoon-api-fail 'unknown "no entry %s (api list)"
                                         (string-join (seq-take argv 2) " "))))
             (args (neomoon-api--bind (cdar hit) (cadr hit)))
             (gone (list 'timeout))
             (value (with-timeout (neomoon-api-timeout gone)
                      (apply (plist-get (cdar hit) :handler) args))))
        (when (eq value gone) (neomoon-api-fail 'timeout "%s took more than %d s" (caar hit) neomoon-api-timeout))
        (concat "ok\n" (neomoon-api--cap value)))
    (neomoon-api-error (format "err %s\n%s" (cadr err) (nth 2 err)))
    (user-error (format "err refused\n%s" (cadr err)))
    (error (format "err failed\n%s" (error-message-string err)))))

(defun neomoon-api--schema (entry)
  "ENTRY, (NAME . PLIST), as an object for `api schema'."
  `((name . ,(car entry)) (doc . ,(plist-get (cdr entry) :doc))
    (args . ,(vconcat (mapcar (lambda (a)
                                (let ((p (cddr a)))
                                  `((key . ,(symbol-name (car a))) (type . ,(symbol-name (cadr a)))
                                    ,@(and (plist-get p :required) '((required . t)))
                                    ,@(and (plist-member p :default) `((default . ,(plist-get p :default))))
                                    ,@(and (plist-get p :max) `((max . ,(plist-get p :max))))
                                    ,@(and (plist-get p :choices)
                                           `((choices . ,(vconcat (plist-get p :choices))))))))
                              (plist-get (cdr entry) :args))))))

(neomoon-api-define "api list" "List the entries, or only those of the object named by OBJECT."
    ((object string))
  (mapconcat (lambda (e) (format "%s  %s" (car e) (car (split-string (plist-get (cdr e) :doc) "\n"))))
             (seq-filter (lambda (e) (or (null object) (string-prefix-p (concat object " ") (car e))))
                         (sort (copy-sequence neomoon-api-entries) (lambda (a b) (string< (car a) (car b)))))
             "\n"))

(neomoon-api-define "api schema" "The entries as JSON for generated clients: name, doc and args."
    ((object string))
  (setq neomoon-api-result-max 400000)
  (json-serialize (vconcat (mapcar #'neomoon-api--schema
                                   (seq-filter (lambda (e) (or (null object) (string-prefix-p (concat object " ") (car e))))
                                               (sort (copy-sequence neomoon-api-entries)
                                                     (lambda (a b) (string< (car a) (car b)))))))))

(provide 'neomoon-core)
;;; neomoon-core.el ends here
