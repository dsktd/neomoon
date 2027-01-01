;;; neomoon-live.el --- The API door, live reload, the self-healing detectors, the profiler and the inspector -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; What changes the editor while it runs and watches it run (MISSION 2, 3):
;; the door of the API registry (`neomoon-rpc', the bus) and the entries about
;; Emacs itself; the live reload, which loads the changed files in dependency
;; order and redraws every view; the heal, which detects what goes wrong and
;; routes it as one deduplicated signal, with the guard patches that redefine
;; one function and can be undone; the CPU profiler its stall records use; and
;; the inspector, a raw view of the replica.  It depends on every other file,
;; and the patch check protects its names.  Terms: see neomoon.el.


;;;; Structure:

;; Customization, the API door, Live reload, the Profiler, Heal (the detectors,
;; the routing and the guard patches) and the Inspector.  Agents and the CLI
;; never splice Lisp into `emacsclient --eval': they send the constant form
;; (neomoon-rpc) with the call as arguments, or put the words in a request on
;; the bus, which `neomoon-api-serve' answers; the first words name an entry
;; (object verb), the rest are `key value' pairs checked against the registry
;; (core's) before a handler runs.  `neomoon-reload' loads what changed;
;; `neomoon-heal-report' counts a failure against its signature (kind, source,
;; message with numbers blanked) and routes the first one.


;;;; Configuration:

;; `neomoon-heal-slow-flush' (0.1) and `neomoon-heal-stale-window' (600) are the
;; heal's thresholds.  The points are `neomoon-reload-functions' (called with
;; the files loaded after a reload), `neomoon-heal-signal-functions' (called
;; with the record of a new signature) and `neomoon-heal-patch-check-functions'
;; (a module vetoes a guard patch).  `neomoon-heal-emit-function' and
;; `neomoon-heal-stall-send-function' carry the signal out.


;;;; Usage:

;; `neomoon-live-reload' (the API entry `live reload', leader r) loads the
;; changed files; `good apply' loads the good checkout on a stable slot.
;; `neomoon-state-inspect' shows the replica.  `neomoon-heal-list' lists the
;; signals, `neomoon-heal-patch-apply' and `-undo' a guard patch.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'profiler)
(require 'seq)
(require 'subr-x)
(require 'neomoon-core)
(require 'neomoon-link)
(require 'neomoon-view)

;;;; Customization

(defconst neomoon-heal-slow-flush 0.1 "Seconds a flush may take, without gc, before it is a signal.")

(defconst neomoon-heal-stale-window 600
  "Seconds after a load in which an undefined function is a stale definition.")


;;;; API door

;; Serves the registry over the bus and answers the one constant form the CLI evaluates, then the entries
;; about Emacs itself (variables, buffers, windows, jobs).

(defvar neomoon-api--sock nil "The server process of the slot's rpc socket.")

(defvar server-eval-args-left)

(defun neomoon-rpc ()
  "The only form the CLI evaluates: the call is in `server-eval-args-left'."
  (let ((argv (prog1 server-eval-args-left (setq server-eval-args-left nil))))
    (neomoon-api-call (if (and argv (seq-every-p #'stringp argv)) argv '("api" "list")))))

;;; The bus: requests of the rpc call for this slot's daemon

(defun neomoon-api--daemon ()
  "The name this daemon answers to on the bus: the slot's, or gnu for no slot."
  (pcase (neomoon-slot) ('nil "gnu") ("a" "neomacs") (slot slot)))

(defun neomoon-api--bus (&rest parts)
  "The file PARTS under the bus directory of the editor's rpc."
  (apply #'file-name-concat (neomoon-service-file "bus/editor/rpc") parts))

(defun neomoon-api--reply (line)
  "The reply envelope (ID . JSON) to the request LINE for this daemon, or nil."
  (let* ((m (condition-case nil (json-parse-string line :object-type 'plist :array-type 'list)
              (error nil)))
         (id (plist-get m :id)) (body (plist-get m :body)))
    (when (and m (equal (plist-get m :to) (neomoon-api--daemon)) (equal (plist-get m :topic) "rpc")
               (stringp id) (string-match-p "\\`[A-Za-z0-9-]+\\'" id)
               (< (- (float-time) (or (plist-get m :ts) 0)) (or (plist-get body :timeout) 25)))
      (let ((words (plist-get body :words)))
        (cons id (json-serialize
                  `((id . ,(concat id "-r")) (ts . ,(floor (float-time))) (from . ,(neomoon-api--daemon))
                    (to . ,(or (plist-get m :from) "")) (topic . "rpc") (kind . "result") (reply_to . ,id)
                    (body . ((reply . ,(neomoon-api-call
                                        (if (seq-every-p #'stringp words) words '("api" "list")))))))))))))

(defun neomoon-api--lines (acc s fn)
  "Append S to the string in cons ACC and call FN on each whole line it holds."
  (setcdr acc (concat (cdr acc) s))
  (while (string-match "\n" (cdr acc))
    (let ((line (substring (cdr acc) 0 (match-beginning 0))))
      (setcdr acc (substring (cdr acc) (match-end 0)))
      (condition-case err (funcall fn line)
        (error (display-warning 'neomoon-api (error-message-string err) :error))))))

(defun neomoon-api--listen (&rest _)
  "Serve the rpc socket unless it already is: a reload starts it too."
  (unless (or (process-live-p neomoon-api--sock) noninteractive (not (neomoon-can 'cli)))
    (let ((sock (neomoon-api--bus (format "%s.sock" (neomoon-api--daemon)))))
      (make-directory (file-name-directory sock) t)
      (ignore-errors (delete-file sock))
      (setq neomoon-api--sock
            (make-network-process :name "neomoon-api-sock" :family 'local :service sock :server t
                                  :noquery t :coding 'utf-8 :filter #'neomoon-api--sock-filter)))))

(defun neomoon-api--sock-filter (conn s)
  "Answer the request line of S on CONN with one reply line, then hang up."
  (neomoon-api--lines (or (process-get conn 'acc) (let ((c (list nil))) (process-put conn 'acc c) c)) s
                      (lambda (line)
                        (unwind-protect
                            (when-let* ((r (neomoon-api--reply line)))
                              (process-send-string conn (concat (cdr r) "\n")))
                          (delete-process conn)))))

(defun neomoon-api-serve ()
  "Serve the registry over the bus: a registry file and the socket."
  (neomoon-api-stop)
  (neomoon-api--listen)
  (let ((reg (neomoon-api--bus (format "registry-%s.json" (neomoon-api--daemon)))))
    (neomoon-file-write reg (json-serialize `((ts . ,(floor (float-time))) (pid . ,(emacs-pid))
                                              (daemon . ,(neomoon-api--daemon)) (slot . ,(or (neomoon-slot) ""))
                                              (entries . ,(vconcat (mapcar #'car neomoon-api-entries)))))))
  (add-hook 'kill-emacs-hook #'neomoon-api-stop))

(defun neomoon-api-stop ()
  "Stop serving: callers fall back to emacsclient."
  (ignore-errors (delete-file (neomoon-api--bus (format "registry-%s.json" (neomoon-api--daemon)))))
  (ignore-errors (delete-file (neomoon-api--bus (format "%s.sock" (neomoon-api--daemon)))))
  (when (process-live-p neomoon-api--sock) (delete-process neomoon-api--sock))
  (setq neomoon-api--sock nil))

;;; Entries about Emacs itself

(defconst neomoon-api--secret "secret\\|token\\|passw\\|credential\\|auth\\|kill-ring"
  "Variables never read.")

(defun neomoon-api--var (name)
  "The symbol NAME, a variable that may be read or set."
  (let ((sym (intern name)))
    (when (string-match-p neomoon-api--secret name) (neomoon-api-fail 'refused "%s is never read" name))
    (unless (boundp sym) (neomoon-api-fail 'invalid "%s is not a variable" name))
    sym))

(defun neomoon-api--buffer (name)
  "The live buffer NAME, or the current one when NAME is nil."
  (if name (or (get-buffer name) (neomoon-api-fail 'invalid "no buffer %s" name)) (current-buffer)))

(neomoon-api-define "variable get" "The value of the variable NAME (in BUFFER when given), printed and capped."
    ((name string :required t) (buffer string))
  (with-current-buffer (neomoon-api--buffer buffer) (symbol-value (neomoon-api--var name))))

(neomoon-api-define "variable set" "Set the variable NAME of the tree (nm- or neomoon- prefix) to VALUE, or RESET it."
    ((name string :required t) (value data) (reset bool))
  (let ((sym (neomoon-api--var name)))
    (unless (string-match-p "\\`\\(?:nm\\|neomoon\\)-" name) (neomoon-api-fail 'refused "only nm- and neomoon- variables are set"))
    (if reset (set-default sym (eval (car (get sym 'standard-value)) t)) (set-default sym value))
    (symbol-value sym)))

(neomoon-api-define "buffer get" "With NAME: its size, mode and CHARS characters from FROM; without: the buffers."
    ((name string) (chars int :default 300) (from int :default 1) (match string) (max int :default 40))
  (if (null name)
      (mapconcat (lambda (b) (format "%s  %s" (buffer-name b) (buffer-local-value 'major-mode b)))
                 (seq-take (buffer-list) max) "\n")
    (with-current-buffer (neomoon-api--buffer name)
      (let ((beg (if match (save-excursion (goto-char (point-min))
                                           (if (re-search-forward match nil t) (match-beginning 0) from))
                   from)))
        (format "%d chars, %s\n%s" (buffer-size) major-mode
                (buffer-substring-no-properties (min beg (point-max)) (min (+ beg chars) (point-max))))))))

(declare-function neomoon-region--main-window "neomoon-frame")

(neomoon-api-define "buffer open" "Open FILE beside the transcript (SIDE right or below), or in the window already showing it; at LINE."
    ((file string :required t) (side string :default "right") (line int))
  (unless (member side '("right" "below")) (neomoon-api-fail 'invalid "side is right or below"))
  (let* ((buf (find-file-noselect (expand-file-name file)))
         (win (or (get-buffer-window buf)
                  (split-window (or (neomoon-region--main-window) (neomoon-api-fail 'refused "no main window"))
                                nil (intern side)))))
    (set-window-buffer win buf)
    (when line (set-window-point win (with-current-buffer buf (save-excursion (goto-char (point-min))
                                                                              (forward-line (1- line)) (point)))))
    (format "%s %S" (buffer-name buf) (window-edges win))))

(neomoon-api-define "buffer props" "The text properties of buffer NAME from POS for CHARS characters."
    ((name string :required t) (pos int :default 1) (chars int :default 40))
  (with-current-buffer (neomoon-api--buffer name)
    (let (out (p (min pos (point-max))))
      (while (< p (min (+ pos chars) (point-max)))
        (let ((next (or (next-property-change p nil (point-max)) (point-max))))
          (push (list p next (text-properties-at p)) out)
          (setq p next)))
      (nreverse out))))

(neomoon-api-define "window get" "Every window of every frame: buffer, file and edges in columns and lines."
    ()
  (mapcan (lambda (f)
            (mapcar (lambda (w) (list (frame-parameter f 'name) (buffer-name (window-buffer w))
                                      (window-edges w)))
                    (window-list f 'no-minibuf)))
          (frame-list)))

(neomoon-api-define "face get" "The attributes a face sets."
    ((face string :required t))
  (let ((f (intern face)))
    (unless (facep f) (neomoon-api-fail 'invalid "no face %s" face))
    (face-all-attributes f (selected-frame))))

(neomoon-api-define "library check" "Is NAME a loaded feature, where is its library, what does it define."
    ((name string :required t))
  (let ((s (intern name)))
    (list :feature (featurep s) :library (locate-library name)
          :function (fboundp s) :variable (boundp s))))

(defun neomoon-live--heap (max)
  "Live objects by type after a collection; the MAX largest buffers."
  (list :gcs gcs-done :heap (garbage-collect)
        :buffers (seq-take (sort (mapcar (lambda (b) (list (buffer-name b) (buffer-size b)
                                                       (let ((u (buffer-local-value 'buffer-undo-list b))) (if (listp u) (length u) 0))))
                                         (buffer-list))
                                 (lambda (a b) (> (+ (nth 1 a) (* 50 (nth 2 a))) (+ (nth 1 b) (* 50 (nth 2 b))))))
                           max)))

(defun neomoon-live--symbols (max)
  "How many interned symbols are bare names, and MAX of them, evenly sampled."
  (let ((bare 0) (all 0) names)
    (mapatoms (lambda (s) (cl-incf all)
                (unless (or (boundp s) (fboundp s) (symbol-plist s) (keywordp s))
                  (cl-incf bare) (push s names))))
    (list :all all :bare bare
          :sample (let ((step (max 1 (/ bare (max 1 max)))))
                    (cl-loop for s in names for i from 0 when (zerop (% i step)) collect (symbol-name s))))))

(neomoon-api-define "daemon get" "Look at the daemon: ping (up, version, pid), probe (uptime, errors), stats, heap (live objects, big buffers)."
    ((view string :required t) (max int :default 20))
  (pcase view
    ("ping" (list :up t :version emacs-version :pid (emacs-pid)
                  :slot (neomoon-slot) :tree "emacs-next"))
    ("probe" (list :pid (emacs-pid) :uptime (round (float-time (time-since before-init-time)))
                   :messages (with-current-buffer "*Messages*"
                               (buffer-substring-no-properties
                                (max (point-min) (- (point-max) (* 30 max))) (point-max)))))
    ("stats" (list :gcs gc-elapsed :cons gc-cons-threshold :buffers (length (buffer-list))))
    ("heap" (neomoon-live--heap max))
    ("symbols" (neomoon-live--symbols max))
    (_ (neomoon-api-fail 'invalid "view is ping, probe, stats, heap or symbols"))))

(neomoon-api-define "load file" "Load a .el file of this tree, by name under its directory."
    ((path string :required t))
  (let ((file (expand-file-name path neomoon-dir)))
    (unless (string-prefix-p (expand-file-name neomoon-dir) file) (neomoon-api-fail 'refused "outside the tree"))
    (load file nil t) (format "loaded %s" file)))

(neomoon-api-define "mode set" "Turn the minor mode MODE on or off, in BUFFER or everywhere."
    ((mode symbol :required t) (state string :required t) (buffer string))
  (unless (and (fboundp mode) (string-match-p "\\`\\(?:nm\\|neomoon\\)-" (symbol-name mode)))
    (neomoon-api-fail 'invalid "%s is not a mode of the tree" mode))
  (with-current-buffer (neomoon-api--buffer buffer) (funcall mode (if (equal state "on") 1 -1)))
  (format "%s %s" mode state))

;;; Jobs: a batch Emacs or a command in the background, asked for later

(defvar neomoon-api--jobs (make-hash-table :test #'equal) "Job id to (PROCESS . BUFFER).")

(defun neomoon-api--job (id dir command)
  "Run COMMAND, a list, in DIR as the job ID, its output kept for a later ask."
  (let ((default-directory (file-name-as-directory (expand-file-name dir))) (buf (generate-new-buffer " *nm job*")))
    (unless (string-prefix-p (neomoon-root-file "") (expand-file-name dir))
      (neomoon-api-fail 'refused "%s is outside the workspace" dir))
    (puthash id (cons (make-process :name id :buffer buf :command command :noquery t
                                    :connection-type 'pipe)
                      buf)
             neomoon-api--jobs)
    id))

(defun neomoon-api--batch (dir args)
  "A batch Emacs in DIR with ARGS."
  (cons (expand-file-name invocation-name invocation-directory)
        (append '("-Q" "--batch" "-L" ".") (list "-L" (expand-file-name "container/emacs-next" dir)) args)))

(neomoon-api-define "compile result" "The run ID of compile start, ert run or compile check: running, or exit and tail."
    ((id string :required t))
  (let ((job (or (gethash id neomoon-api--jobs) (neomoon-api-fail 'invalid "no job %s" id))))
    (if (process-live-p (car job)) "running"
      (format "exit %d\n%s" (process-exit-status (car job))
              (with-current-buffer (cdr job)
                (buffer-substring-no-properties (max (point-min) (- (point-max) 1500)) (point-max)))))))

(neomoon-api-define "compile start" "Run COMMAND (words) in DIR in the background as the run ID."
    ((dir string :required t) (command string :required t) (id string :required t))
  (neomoon-api--job id dir (split-string-and-unquote command)))

(neomoon-api-define "compile check" "Byte-compile FILES (space separated, in one checkout) in a batch Emacs."
    ((files string :required t))
  (let ((fs (split-string files)))
    (neomoon-api--job (format "check-%d" (random 100000)) (file-name-directory (expand-file-name (car fs)))
                 (neomoon-api--batch (file-name-directory (expand-file-name (car fs)))
                                (append '("--eval" "(setq byte-compile-error-on-warn t)"
                                          "-f" "batch-byte-compile")
                                        fs)))))

(neomoon-api-define "ert run" "Run the ERT tests of FILE that SELECTOR picks, in a batch Emacs."
    ((file string :required t) (selector string :default "."))
  (let ((dir (locate-dominating-file (expand-file-name file) "container")))
    (neomoon-api--job (format "ert-%d" (random 100000)) (or dir default-directory)
                 (neomoon-api--batch (or dir default-directory)
                                (list "-L" (expand-file-name "tests/el-next" (or dir default-directory))
                                      "-l" (expand-file-name file)
                                      "--eval" (format "(ert-run-tests-batch-and-exit %S)" selector))))))


;;;; Live reload

;; One reload: the changed files in dependency order, then every view redrawn.

(defvar neomoon-reload--stamps (make-hash-table :test #'equal)
  "The modification time of each file of the tree when it was last loaded.")

(defvar neomoon-reload-functions nil "Functions that `neomoon-redraw' calls with the files just loaded.")
(add-hook 'neomoon-reload-functions #'neomoon-api--listen)

(defconst neomoon-reload--file-re "\\`\\(?:nm\\|neomoon\\)\\(?:-[^.]*\\)?\\.el\\'"
  "The files of the tree: the prefix and a dash, or the package file itself.")

(defun neomoon-reload-files ()
  "Every .el file of the tree, apps included, as absolute names.
A device has the tree as one flat directory, with no apps beside it."
  (let ((apps (expand-file-name "apps" neomoon-dir)))
    (append (directory-files neomoon-dir t neomoon-reload--file-re)
            (and (file-directory-p apps) (directory-files apps t neomoon-reload--file-re)))))

(defun neomoon-reload--mtime (file)
  "The modification time of FILE."
  (file-attribute-modification-time (file-attributes file)))

(defun neomoon-reload-snapshot ()
  "Take every file of the tree as loaded now."
  (dolist (f (neomoon-reload-files)) (puthash f (neomoon-reload--mtime f) neomoon-reload--stamps)))

(defun neomoon-reload-changed ()
  "The files whose modification time differs from the one last loaded."
  (seq-filter (lambda (f) (let ((was (gethash f neomoon-reload--stamps)))
                            (or (null was) (time-less-p was (neomoon-reload--mtime f)))))
              (neomoon-reload-files)))

(defun neomoon-reload--requires (file)
  "The features of this tree that FILE requires, as symbols."
  (let (found)
    (dolist (form (neomoon-source-forms file))
      (when (and (eq (car-safe form) 'require) (eq (car-safe (cadr form)) 'quote))
        (let ((name (symbol-name (cadr (cadr form)))))
          (when (string-match-p "\\`\\(?:nm\\|neomoon\\)\\(?:-\\|\\'\\)" name) (push (intern name) found)))))
    found))

(defun neomoon-reload-order (files)
  "FILES sorted so that a file comes after the files of FILES it requires."
  (let ((by (mapcar (lambda (f) (cons (intern (file-name-base f)) f)) files))
        done order)
    (cl-labels ((visit (cell trail)
                  (unless (or (memq (car cell) done) (memq (car cell) trail))
                    (dolist (dep (neomoon-reload--requires (cdr cell)))
                      (let ((d (assq dep by))) (when d (visit d (cons (car cell) trail)))))
                    (push (car cell) done)
                    (push (cdr cell) order))))
      (dolist (cell (sort (copy-sequence by) (lambda (a b) (string< (cdr a) (cdr b)))))
        (visit cell nil)))
    (nreverse order)))

(defun neomoon-redraw (&optional files)
  "After a load of FILES: set again what it reset, then draw every view."
  (run-hook-with-args 'neomoon-reload-functions files)
  (neomoon-view-redefine)
  (neomoon-view-flush))

(defun neomoon-reload (&optional files)
  "Load FILES, else the files that changed, in dependency order.
Mark every view dirty and draw those on screen.  The result is the
document ui/reload, and is returned."
  (let* ((todo (neomoon-reload-order (or files (neomoon-reload-changed))))
         (start (float-time)) loaded errors)
    (neomoon-ui-set "reload" `((state . "running") (files . ,todo)))
    (dolist (f todo)
      (condition-case err
          (progn (load f nil t t) (push (file-name-nondirectory f) loaded)
                 (puthash f (neomoon-reload--mtime f) neomoon-reload--stamps))
        (error (push (cons (file-name-nondirectory f) (error-message-string err))
                     errors)
               (display-warning 'neomoon-reload (format "%s: %s" f (error-message-string err))
                                :error))))
    (neomoon-redraw todo)
    (let ((result `((state . "done") (files . ,(nreverse loaded))
                    (errors . ,(nreverse errors))
                    (ms . ,(round (* 1000 (- (float-time) start)))))))
      (neomoon-ui-set "reload" result)
      result)))

(defun neomoon-live-reload ()
  "Load the files of the tree that changed and redraw the views."
  (interactive)
  (let ((r (neomoon-reload)))
    (message "nm: reloaded %d file(s), %d error(s)" (length (alist-get 'files r))
             (length (alist-get 'errors r)))))

(neomoon-api-define "live reload" "Load the files of the tree that changed, or FILES (space separated)."
    ((files string))
  (neomoon-reload (and files (mapcar (lambda (f) (expand-file-name f neomoon-dir)) (split-string files)))))

(defun neomoon-reload-stable-p ()
  "Non-nil when this slot runs the good checkout (a stable slot), not live code."
  (string-match-p "/editor/good/" (file-truename (file-name-as-directory neomoon-dir))))

(neomoon-api-define "good apply"
    "On a stable slot: load what changed in the good checkout, then the setup again; it fails when a file had an error."
    ()
  (unless (neomoon-reload-stable-p) (neomoon-api-fail 'refused "not a stable slot: live code goes through live reload"))
  (let ((result (neomoon-reload)))
    (if-let* ((errors (alist-get 'errors result))) (neomoon-api-fail 'failed "%s" errors) result)))

(neomoon-api-define "live result" "The last live reload as JSON: state, files, errors, ms, verify.
The session daemon's stage gate reads it.  There is no check apart from
the load, so verify is \"ok\" exactly when the load had no errors."
    ()
  (let ((r (neomoon-get "ui/reload")))
    (json-serialize
     `((state . ,(or (alist-get 'state r) "none")) (files . ,(vconcat (alist-get 'files r)))
       (errors . ,(vconcat (mapcar (lambda (e) (format "%s: %s" (car e) (cdr e))) (alist-get 'errors r))))
       (ms . ,(or (alist-get 'ms r) 0))
       (verify . ,(if (alist-get 'errors r) "errors" "ok"))))))


;;;; Profiler

;; The CPU profiler as an API entry pair, and the top stack a stall record names.

(defconst neomoon-profile-interval 10000000 "Nanoseconds between samples (10 ms).")

(defvar neomoon-profile--report nil "The last report: nil, `running' or its text.")

(defun neomoon-profile-running-p ()
  "Non-nil while the CPU profiler samples."
  (eq neomoon-profile--report 'running))

(defun neomoon-profile--name (fn)
  "FN from a profiler entry, as a short name."
  (if (symbolp fn) (symbol-name fn) (replace-regexp-in-string "[^[:print:]]" "?" (format "%.60S" fn))))

(defvar neomoon-profile--log nil "The samples so far: a table from stack to count.")

(defun neomoon-profile--drain ()
  "Move the samples since the last drain into `neomoon-profile--log'; return them.
Emacs hands the log over and starts an empty one."
  (let ((new (profiler-cpu-log)))
    (when new
      (maphash (lambda (stack n) (puthash stack (+ n (gethash stack neomoon-profile--log 0)) neomoon-profile--log))
               new))
    new))

(defun neomoon-profile-mark ()
  "Start counting for `neomoon-profile-top' from now."
  (when (neomoon-profile-running-p) (neomoon-profile--drain)))

(defun neomoon-profile-top (&optional depth)
  "The stack that ran most since the mark, DEPTH frames (default 6) of it.
Nil unless the profiler runs and sampled something."
  (when (neomoon-profile-running-p)
    (let (best (most 0))
      (when-let* ((new (neomoon-profile--drain)))
        (maphash (lambda (stack n) (when (> n most) (setq best stack most n))) new))
      (when best
        (format "%s (%d samples)"
                (mapconcat #'neomoon-profile--name (seq-take (delq nil (append best nil)) (or depth 6)) " < ")
                most)))))

(defun neomoon-profile--lines (nodes total depth max-depth floor)
  "Lines for the calltree NODES of at least FLOOR samples, down to MAX-DEPTH."
  (mapcan (lambda (node)
            (let ((count (profiler-calltree-count node)))
              (when (>= count floor)
                (cons (format "%s%5.1f%% %6d %s" (make-string depth ?\s)
                              (/ (* 100.0 count) total) count
                              (neomoon-profile--name (profiler-calltree-entry node)))
                      (and (< depth max-depth)
                           (neomoon-profile--lines (profiler-calltree-children node)
                                              total (1+ depth) max-depth floor))))))
          (sort (copy-sequence nodes)
                (lambda (a b) (> (profiler-calltree-count a) (profiler-calltree-count b))))))

(defun neomoon-profile--finish (seconds started)
  "Stop the profiler and keep its report as text."
  (neomoon-profile--drain)
  (setq neomoon-profile--report 'stopping)
  (profiler-cpu-stop)
  (setq neomoon-profile--report
        (condition-case err
            (let* ((log neomoon-profile--log)
                   (tree (profiler-calltree-children (profiler-calltree-build log)))
                   (leaves (profiler-calltree-children (profiler-calltree-build log :reverse t)))
                   (total (max 1 (apply #'+ (mapcar #'profiler-calltree-count tree))))
                   (floor (max 1 (round (* 0.01 total)))))
              (string-join
               (append (list (format "cpu profile: asked %d s, ran %.1f s, %d samples of 10 ms; since the start %d gcs taking %.2f s"
                                     seconds (float-time (time-since started)) total gcs-done gc-elapsed)
                             "call tree (share, samples):")
                       (seq-take (neomoon-profile--lines tree total 0 14 floor) 140)
                       (list "by function itself (callers below it):")
                       (seq-take (neomoon-profile--lines leaves total 0 1 floor) 60))
               "\n"))
          (error (format "profile failed: %s" (error-message-string err))))))

(defun neomoon-profile-start (seconds)
  "Sample the CPU for SECONDS, then keep the report."
  (when (or (neomoon-profile-running-p) (and (fboundp 'profiler-running-p) (profiler-running-p)))
    (neomoon-api-fail 'failed "a profile is running"))
  (profiler-cpu-start neomoon-profile-interval)
  (setq neomoon-profile--report 'running neomoon-profile--log (make-hash-table :test #'equal))
  (let ((started (current-time)))
    (neomoon-defer (lambda () (neomoon-profile--finish seconds started)) seconds 'neomoon-profile))
  (format "profiling for %d s" seconds))

(neomoon-api-define "profile start" "Profile the CPU in the background for SECONDS (every 10 ms); `profile report' has the answer."
    ((target enum :required t :choices ("cpu")) (seconds int :default 30 :max 300))
  (ignore target)
  (neomoon-profile-start seconds))

(neomoon-api-define "profile report" "The last profile: the call tree and the functions by their own time, in samples of 10 ms."
    ()
  (setq neomoon-api-result-max 16000)
  (pcase neomoon-profile--report
    ('nil "no profile yet")
    ((or 'running 'stopping) "still running")
    (text text)))


;;;; Heal

;; Detect what goes wrong and route it as one signal; a guard patch redefines one function and can be undone.

;; The stall clock

(defconst neomoon-heal-stall-period 1.0 "Seconds between the stall clock's ticks.")

(defconst neomoon-heal-stall-min 0.5 "Seconds of lateness that count as a stall.")

(defconst neomoon-heal-stall-long 2.0 "Seconds of lateness that alarm at once.")

(defvar neomoon-heal-stall-send-function #'neomoon-heal--send-mechanic
  "Called with the text of a stall alarm.")

(defvar neomoon-heal--stall-last nil "When the stall clock last ticked, or nil.")

(defvar neomoon-heal--asleep nil "Seconds the host had slept since its boot, at the last late tick.")

(defvar neomoon-heal--stall-gaps nil "Times of the stalls of the last minute.")

(defvar neomoon-heal--stall-alarmed 0 "When the last stall alarm went out.")

(defvar neomoon-heal-file nil "The error file, else the services' emacs/errors.jsonl.")

(defvar neomoon-heal-slot nil "The slot named in a record, from `neomoon-slot'.")

(defvar neomoon-heal-signal-functions nil "Functions called with the record of a new signature.")

(defvar neomoon-heal-emit-function #'neomoon-heal--emit
  "Called with a kind and a plist to put an event on the bus.")

(defvar neomoon-heal--seen (make-hash-table :test #'equal) "Signature to its record.")

(defvar neomoon-heal--busy nil "Non-nil while the watch itself runs.")

(defvar neomoon-heal--failures 0 "Failures of the watch itself.")

(defvar neomoon-heal--on nil "Non-nil while the detectors are installed.")

(defvar neomoon-heal-patch-check-functions nil
  "Called with each form of a patch and the target symbol.
A `user-error' refuses the patch.")

(defvar neomoon-heal--patches nil "The live patches, each (ID TARGET UNDO-FUNCTION), newest first.")

(defvar neomoon-heal--previous-error-function nil "The error function we replaced.")

(defvar neomoon-heal--last-load nil "When the reload last loaded a file, or nil.")

(defun neomoon-heal--file ()
  "Where records go."
  (or neomoon-heal-file (neomoon-service-file "emacs/errors.jsonl")))

(defun neomoon-heal--norm (text)
  "TEXT with numbers, addresses and object printouts blanked."
  (replace-regexp-in-string
   "#<[^>]*>\\|0x[0-9a-f]+\\|[0-9]+" "N" (replace-regexp-in-string "\n" " " text)))

(defun neomoon-heal-signature (kind source message)
  "The 8-character signature of KIND, SOURCE and MESSAGE."
  (substring (md5 (format "%s|%s|%s" kind source (neomoon-heal--norm message))) 0 8))

(defun neomoon-heal--emit (kind data)
  "Put the bus event KIND with DATA, a plist, on the log (never signals)."
  (ignore-errors
    (let ((proc (make-process :name "neomoon-heal-emit" :noquery t :connection-type 'pipe
                              :command (list "neomoond" "events" "emit" "-")
                              :stderr nil :buffer nil)))
      (process-send-string proc (json-serialize `(:src "editor" :kind ,kind
                                                  :key ,(or (plist-get data :id) "")
                                                  :data ,data)))
      (process-send-eof proc))))

(defun neomoon-heal--append (rec)
  "Append the record REC to the error file as one JSON line."
  (let ((file (neomoon-heal--file)))
    (make-directory (file-name-directory file) t)
    (let ((coding-system-for-write 'utf-8))
      (write-region (concat (json-serialize rec) "\n") nil file t 'silent)))) ; writes: append (a log)

(defun neomoon-heal--stale-files (message frames)
  "The files of this tree that FRAMES name, when MESSAGE is a stale definition."
  (when (string-match-p "void-function\\|wrong-number-of-arguments\\|Symbol.s function"
                        message)
    (delq nil (mapcar (lambda (f) (let* ((s (and (symbolp f) (fboundp f) (symbol-file f 'defun)))
                                         (el (and s (concat (file-name-sans-extension s) ".el"))))
                                    ;; a compiled copy has a link to its source beside it (neomoon-elc.el)
                                    (and el (setq el (or (file-symlink-p el) el)) (string-prefix-p neomoon-dir el) el)))
                      (cons (and (string-match "\\(nm-[^ )]+\\)" message)
                                 (intern (match-string 1 message)))
                            frames)))))

(defun neomoon-heal--route (sig rec message frames)
  "Hand the new signature SIG, record REC, to the hook, the bus and a reload."
  (run-hook-with-args 'neomoon-heal-signal-functions rec)
  (funcall neomoon-heal-emit-function "error.new"
           (list :id sig :kind (format "%s" (plist-get rec :kind))
                     :source (format "%s" (plist-get rec :source))))
  (let ((files (and neomoon-heal--last-load
                    (< (- (float-time) neomoon-heal--last-load) neomoon-heal-stale-window)
                    (neomoon-heal--stale-files message frames))))
    (when files (neomoon-reload (delete-dups files)))))

(defun neomoon-heal-where (sig)
  "Where the fault SIG is seen, a target as in `neomoon-report-where', or nil."
  (let ((where (plist-get (gethash sig neomoon-heal--seen) :where)))
    (if (functionp where) (funcall where) where)))

(defun neomoon-heal-report (kind source message &optional frames)
  "Count one occurrence of KIND at SOURCE with MESSAGE and FRAMES (symbols).
The first of a signature is routed; the record is returned."
  (unless neomoon-heal--busy
    (let ((neomoon-heal--busy t) sig rec)
      (condition-case err
          (progn
            (setq sig (neomoon-heal-signature kind source message)
                  rec (gethash sig neomoon-heal--seen))
            (let ((n (1+ (or (plist-get rec :count) 0))))
              (setq rec (list :id sig :kind kind :source source :message message
                              :count n :first (or (plist-get rec :first) (float-time))
                              :last (float-time) :frames (seq-take frames 8)
                              :where (or neomoon-report-where (plist-get rec :where))))
              (puthash sig rec neomoon-heal--seen)
              (when (or (= n 1) (and (> n 1) (= n (expt 10 (floor (log n 10))))))
                (neomoon-heal--append
                 `((ts . ,(format-time-string "%FT%T%z")) (kind . ,(format "%s" kind))
                   (source . ,(format "%s" source)) (message . ,message)
                   (count . ,n) (id . ,sig) (slot . ,(or neomoon-heal-slot ""))
                   (frames . ,(vconcat (mapcar (lambda (f) (format "%s" f))
                                               (seq-take frames 8)))))))
              (when (= n 1) (neomoon-heal--route sig rec message frames))
              rec))
        (error (when (>= (cl-incf neomoon-heal--failures) 3) (neomoon-heal-stop)
                       (message "neomoon-heal: off after 3 failures: %s" (error-message-string err)))
               nil)))))

;;; Stalls

(defun neomoon-heal--last-send (slot)
  "When the slot with id SLOT last logged an op of the user's, as a float, or nil."
  (when-let* ((time (neomoon-reload--mtime (neomoon-service-file (concat (neomoon-slot-service slot) "/ops.jsonl")))))
    (float-time time)))

(defun neomoon-heal--active-p ()
  "Non-nil when this daemon is the user's: the slot they sent from last.
With no send in any slot it is the one editor/use names, else the first.
A daemon that is no slot (`neomoon-slot' nil) counts as active."
  (let* ((slot (neomoon-slot))
         (slots (and slot (neomoon-slots)))
         (last 0) user)
    (dolist (s slots)
      (when-let* ((sent (neomoon-heal--last-send (alist-get 'id s))) ((> sent last)))
        (setq last sent user s)))
    (or (not (neomoon-slot-entry slot slots))
        (equal slot (alist-get
                     'id (or user
                             (neomoon-slot-entry (string-trim (or (ignore-errors
                                                                    (neomoon-source-text (neomoon-service-file "editor/use")))
                                                                  ""))
                                                 slots)
                             (car slots)))))))

(declare-function neomoon-region-strip-add "neomoon-frame")

(defun neomoon-heal--slot-tag ()
  "The slot's name for the strip.
Bold on the user's slot, dim on an idle one."
  (when-let* ((name (neomoon-slot-name)))
    (propertize (format " %s " (upcase name)) 'face (if (neomoon-heal--active-p) 'neomoon-bold 'neomoon-time)
                'help-echo (if (neomoon-heal--active-p) "The slot you use" "The idle slot"))))

(defun neomoon-heal--send-mechanic (text)
  "Hand TEXT to the mechanic as a repair request, in the background."
  (ignore-errors
    (let ((proc (make-process :name "neomoon-heal-stall" :noquery t :connection-type 'pipe
                              :command (list "python3" (neomoon-launcher-file "bin/claude-mechanic-request") "-")
                              :stderr nil :buffer nil)))
      (process-send-string proc text)
      (process-send-eof proc))))

(defun neomoon-heal--stall (now gap)
  "Note a stall of GAP seconds at NOW; ask the mechanic when it is serious."
  (setq neomoon-heal--stall-gaps
        (cons now (seq-filter (lambda (at) (> at (- now 60))) neomoon-heal--stall-gaps)))
  (let ((at (format-time-string "%FT%T%z" now))
        (slow (if neomoon-sched-slowest (apply #'format "%s %.1fs" neomoon-sched-slowest) "none"))
        (top (ignore-errors (neomoon-profile-top))))
    (ignore-errors
      (neomoon-heal--append `((ts . ,at) (kind . "stall") (source . "neomoon-heal-stall")
                         (message . ,(format "stall of %.1fs, slowest run: %s%s" gap slow (if top (concat ", top: " top) "")))
                         (slot . ,(or neomoon-heal-slot "")))))
    (when (and (or (>= gap neomoon-heal-stall-long) (>= (length neomoon-heal--stall-gaps) 3))
               (> (- now neomoon-heal--stall-alarmed) 600)
               (neomoon-heal--active-p))
      (setq neomoon-heal--stall-alarmed now)
      ;; no profile ran: sample the next minute, so a repeat comes with its stack
      (let ((prof (and (not top) (not (neomoon-profile-running-p)) (ignore-errors (neomoon-profile-start 60)))))
        (funcall neomoon-heal-stall-send-function
                 (format "stall: %.1fs at %s (%d in the last minute); slowest run: %s; top: %s%s; log %s"
                         gap at (length neomoon-heal--stall-gaps)
                         slow
                         (or top "none") (if prof ", profiler on for 60 s (profile report)" "")
                         (neomoon-heal--file)))))))

(defun neomoon-heal--asleep ()
  "Seconds the host has slept since its boot, or nil when that cannot be read.
Only the clock of the boot goes on in a sleep.  The kernel's count of suspends
missed the sleeps of 12-28 and 12-29."
  (ignore-errors
    (with-temp-buffer
      (and (eq 0 (call-process "python3" nil '(t nil) nil "-I" "-c"
                               "import time; print(time.clock_gettime(time.CLOCK_BOOTTIME) - time.monotonic())"))
           (string-to-number (buffer-string))))))

(defun neomoon-heal--suspended-p ()
  "Non-nil when the host slept since the last look: that gap is no stall."
  (let ((s (neomoon-heal--asleep)))
    (prog1 (and s neomoon-heal--asleep (> (- s neomoon-heal--asleep) 1))
      (setq neomoon-heal--asleep (or s neomoon-heal--asleep)))))

(defun neomoon-heal--tick ()
  "Measure how late this tick is, note a stall, and arm the next tick."
  (when neomoon-heal--on
    (let* ((now (float-time))
           (gap (- now (or neomoon-heal--stall-last now) neomoon-heal-stall-period)))
      (when (and (>= gap neomoon-heal-stall-min) (not (neomoon-heal--suspended-p)))
        (condition-case nil (neomoon-heal--stall now gap) (error nil)))
      (setq neomoon-heal--stall-last now neomoon-sched-slowest nil)
      (ignore-errors (neomoon-profile-mark))
      (neomoon-defer #'neomoon-heal--tick neomoon-heal-stall-period 'neomoon-heal-stall))))

;;; Detectors

(defun neomoon-heal--frames ()
  "The function symbols of the backtrace, innermost first."
  (let (out (i 0))
    (catch 'done
      (mapbacktrace (lambda (_e fn &rest _) (when (symbolp fn) (push fn out))
                      (when (> (cl-incf i) 30) (throw 'done nil)))))
    (nreverse out)))

(defun neomoon-heal-user-input-p (data context)
  "Non-nil when the error DATA of CONTEXT is the user's input, not a bug.
A quit is C-g; a read-only error or a stray input event from a command the
user ran (CONTEXT empty) is a refused edit.  So is a `user-error', a
`mark-inactive', an empty kill ring and evil's text object not around point.
The same errors of a timer or a process filter are real."
  (or (memq (car-safe data) '(quit minibuffer-quit))
      (and (member context '(nil ""))
           (or (memq (car-safe data) '(text-read-only buffer-read-only
                                        beginning-of-buffer end-of-buffer
                                        beginning-of-line end-of-line ; evil's
                                        user-error mark-inactive))
               (member (error-message-string data)
                       '("Kill ring is empty" "No surrounding delimiters found" "No quoted string found"))))
      (string-match-p "Non-character input-event" (error-message-string data))))

(defvar neomoon-heal-mend-functions nil
  "Called with DATA and CONTEXT of a command's error, until one is non-nil.
That one did what the command could not: the error is not reported or shown.")

(defun neomoon-heal--command-error (data context caller)
  "Report the error DATA of CONTEXT, then let the normal handler show it."
  (unless (run-hook-with-args-until-success 'neomoon-heal-mend-functions data context)
    (unless (neomoon-heal-user-input-p data context)
      ;; a closure's print changes with what it holds: by its place, or each error is a new one (12-24)
      (neomoon-heal-report 'error (if (and this-command (not (symbolp this-command)))
                                      (format "command of %s" (or (car-safe (ignore-errors (aref this-command 4))) "no name"))
                                    (or this-command context "command"))
                      (error-message-string data) (neomoon-heal--frames)))
    (funcall (or neomoon-heal--previous-error-function #'command-error-default-function)
             data context caller)))

(defun neomoon-heal--warning (type message &optional level &rest _)
  "Report a warning of TYPE at :error or worse, except the compiler's."
  (when (and (eq level :error) (not (memq (if (consp type) (car type) type)
                                          '(bytecomp comp))))
    (neomoon-heal-report 'warning type (format "%s" message) neomoon-report-frames)))

(defun neomoon-heal--flush (orig &rest args)
  "Run ORIG, the flush, and report it when it is slower than allowed.
One as long as a stall is noted as one, each time: the clock, which ticks once
a second, sees only the part of it after its tick was due.
A shorter one is judged by its own time: a collection falls into it by chance.
Its source is the slowest part of it, a view or a subscriber."
  (let ((start (float-time)) (gc gc-elapsed) part)
    (prog1 (let ((neomoon-sched-slowest nil)) (prog1 (apply orig args) (setq part neomoon-sched-slowest)))
      (when (> (or (cadr part) 0) (or (cadr neomoon-sched-slowest) 0)) (setq neomoon-sched-slowest part))
      (let* ((took (- (float-time) start)) (own (- took (- gc-elapsed gc))))
        (neomoon-sched-note "neomoon-state-flush" start)
        (cond ((>= took neomoon-heal-stall-min)
               (setq neomoon-heal--stall-last (float-time))   ; the clock does not count it again
               (neomoon-heal--stall neomoon-heal--stall-last took))
              ((> own neomoon-heal-slow-flush)
               (neomoon-heal-report 'slow-flush (or (car part) "neomoon-state-flush")
                               (format "a flush took %d ms without gc" (round (* 1000 own))))))))))

(defun neomoon-heal--resync (paths)
  "A shim link document in PATHS changed: report a new resync."
  (dolist (p paths)
    (when (string-prefix-p "ui/shim/" (car p))
      (let* ((why (neomoon-get (car p) 'why)) (n (or (neomoon-get (car p) 'resyncs) 0)))
        (when (and (stringp why) (string-prefix-p "resync" why) (> n 0))
          (neomoon-heal-report 'resync (car p) why))))))

(defvar neomoon-heal--sub nil "The subscription to the shim link documents.")

(defun neomoon-heal-start ()
  "Install the detectors."
  (unless neomoon-heal--on
    (setq neomoon-heal--on t neomoon-heal--failures 0
          neomoon-heal-slot (or neomoon-heal-slot (neomoon-slot))
          neomoon-heal--previous-error-function command-error-function
          command-error-function #'neomoon-heal--command-error)
    (advice-add 'display-warning :after #'neomoon-heal--warning)
    (advice-add 'neomoon-state-flush :around #'neomoon-heal--flush)
    (add-hook 'neomoon-report-functions #'neomoon-heal-report)
    (add-hook 'neomoon-reload-functions #'neomoon-heal--loaded)
    (setq neomoon-heal--sub (neomoon-subscribe nil #'neomoon-heal--resync)
          neomoon-heal--stall-last (float-time))
    (neomoon-heal--suspended-p)
    (neomoon-defer #'neomoon-heal--tick neomoon-heal-stall-period 'neomoon-heal-stall)
    (when (fboundp 'neomoon-region-strip-add) (neomoon-region-strip-add #'neomoon-heal--slot-tag))
    (neomoon-heal--emit "editor.start" (list :slot (or neomoon-heal-slot "")))))

(defun neomoon-heal-stop ()
  "Remove the detectors."
  (when neomoon-heal--on
    (setq neomoon-heal--on nil command-error-function
          (if (eq command-error-function #'neomoon-heal--command-error)
              neomoon-heal--previous-error-function command-error-function))
    (advice-remove 'display-warning #'neomoon-heal--warning)
    (advice-remove 'neomoon-state-flush #'neomoon-heal--flush)
    (remove-hook 'neomoon-report-functions #'neomoon-heal-report)
    (remove-hook 'neomoon-reload-functions #'neomoon-heal--loaded)
    (neomoon-sched-cancel 'neomoon-heal-stall)
    (when neomoon-heal--sub (neomoon-unsubscribe neomoon-heal--sub) (setq neomoon-heal--sub nil))))

(defun neomoon-heal--loaded (files)
  "Note that FILES were loaded now."
  (when files (setq neomoon-heal--last-load (float-time))))

(defun neomoon-heal-list (&optional limit)
  "The signatures seen, newest first, at most LIMIT of them, as plists."
  (seq-take (sort (hash-table-values neomoon-heal--seen)
                  (lambda (a b) (> (plist-get a :last) (plist-get b :last))))
            (or limit 20)))

;;; Guard patches

(defun neomoon-heal--patch-forms (file target)
  "The forms of the patch FILE, refused unless each defines or advises TARGET only."
  (let ((forms (neomoon-source-forms file)) (name (intern target)))
    (unless forms (user-error "Empty patch"))
    (dolist (form forms)
      (unless (pcase form
                (`(,(or 'defun 'cl-defun) ,(pred (eq name)) . ,_) t)
                (`(advice-add ',(pred (eq name)) . ,_) t))
        (user-error "A patch may only define or advise %s: %S" target (car-safe form)))
      (run-hook-with-args 'neomoon-heal-patch-check-functions form name))
    forms))

(defun neomoon-heal-patch-apply (id file target)
  "Load FILE as the live patch ID, which may only redefine TARGET."
  (when (assoc id neomoon-heal--patches) (user-error "Patch %s is live" id))
  (unless (string-match-p "\\`\\(?:nm\\|neomoon\\)-" target) (user-error "Not a function of the tree"))
  (neomoon-heal--patch-forms file target)
  (let* ((sym (intern target)) (old (and (fboundp sym) (symbol-function sym))))
    (load file nil t t)
    (push (list id target (lambda () (when old (fset sym old)))) neomoon-heal--patches)
    (neomoon-redraw)
    id))

(defun neomoon-heal-patch-undo (id)
  "Restore what the live patch ID replaced."
  (let ((p (or (assoc id neomoon-heal--patches) (user-error "No live patch %s" id))))
    (funcall (nth 2 p))
    (setq neomoon-heal--patches (delq p neomoon-heal--patches))
    (neomoon-redraw)
    id))

(defun neomoon-heal-patch-ids ()
  "The ids of the live patches, newest first."
  (mapcar #'car neomoon-heal--patches))

(defun neomoon-heal--refuse (thunk)
  "The value of THUNK; a refused patch is an API error."
  (condition-case err (funcall thunk)
    (user-error (neomoon-api-fail 'refused "%s" (cadr err)))
    (file-error (neomoon-api-fail 'invalid "%s" (error-message-string err)))))

(neomoon-api-define "errors list" "The recent signatures (id, kind, source, message, count), newest first."
    ((limit int :default 20 :max 200))
  (json-serialize
   (vconcat (mapcar (lambda (r) `((id . ,(plist-get r :id)) (kind . ,(format "%s" (plist-get r :kind)))
                                  (source . ,(format "%s" (plist-get r :source)))
                                  (message . ,(plist-get r :message)) (count . ,(plist-get r :count))))
                    (neomoon-heal-list limit)))))

(neomoon-api-define "errors triage" "Write the triage record of a live hotfix into the error watch's store."
    ((symptom string :required t) (observation string :required t)
     (state string :default "workaround") (patch string) (undo string)
     (cause string) (files json) (agent string :default "hotfix") (id string))
  (unless (member state '("workaround" "triaged")) (neomoon-api-fail 'invalid "state is workaround or triaged"))
  (with-temp-buffer
    (insert (json-serialize `((symptom . ,symptom) (observation . ,observation) (state . ,state)
                              (patch . ,(or patch "")) (undo . ,(or undo "")) (cause . ,(or cause ""))
                              (files . ,(vconcat files)) (agent . ,agent) (id . ,(or id "")))))
    (unless (zerop (call-process-region (point-min) (point-max) "python3" t t nil "-I"
                                        (neomoon-service-file "errwatch/watch.py") "hotfix"))
      (neomoon-api-fail 'failed "%s" (string-trim (buffer-string))))
    (json-serialize `((id . ,(string-trim (buffer-string)))))))

(neomoon-api-define "patch apply""Load the guard patch PATH as the live patch ID; it may only redefine TARGET."
    ((id string :required t) (path string :required t) (target string :required t))
  (neomoon-heal--emit "patch.apply" (list :id id :target target))
  (neomoon-heal--refuse (lambda () (neomoon-heal-patch-apply id path target))))

(neomoon-api-define "patch undo" "Restore what the live patch ID replaced."
    ((id string :required t))
  (neomoon-heal--emit "patch.rollback" (list :id id))
  (neomoon-heal--refuse (lambda () (neomoon-heal-patch-undo id))))

(neomoon-api-define "patch list" "The ids of the live patches, newest first, as JSON."
    ()
  (json-serialize (vconcat (neomoon-heal-patch-ids))))

;;;; Inspector

;; A raw view of the replica, the debugging tool of every step.

(defvar neomoon-inspect--open (make-hash-table :test #'equal)
  "Paths the user toggled, each t (opened) or `closed'.")

(defun neomoon-inspect--open-p (path)
  "Non-nil when the node at PATH shows its children."
  (let ((mark (gethash path neomoon-inspect--open)))
    (if mark (eq mark t) (= (length path) 1))))

(defun neomoon-inspect--scalar (v)
  "V as one short line of text."
  (let ((s (cond ((eq v t) "true") ((eq v :false) "false") ((null v) "null")
                 ((stringp v) (prin1-to-string v)) (t (format "%s" v)))))
    (replace-regexp-in-string "\n" "\\\\n" (truncate-string-to-width s 100 nil nil "…"))))

(defun neomoon-inspect--children (v)
  "The (SEG . VALUE) children of the container V, or nil for a scalar."
  (cond ((and (neomoon-state--obj-p v) (proper-list-p v)
              (seq-every-p (lambda (c) (and (consp c) (symbolp (car c)))) v))
         v)
        ((and (consp v) (not (eq v t)) (proper-list-p v)) (seq-map-indexed (lambda (x i) (cons i x)) v))))

(defun neomoon-inspect--lines (path)
  "The nodes (PATH . LINE) of the subtree at PATH, folded ones left out."
  (let* ((v (apply #'neomoon-get path)) (kids (neomoon-inspect--children v))
         (label (format "%s" (car (last path)))) (open (and kids (neomoon-inspect--open-p path))))
    (cons (cons path (concat (make-string (* 2 (1- (length path))) ?\s)
                             (cond ((not kids) (concat label ": " (neomoon-inspect--scalar v)))
                                   (open (concat "▾ " label))
                                   (t (format "▸ %s (%d)" label (length kids))))))
          (and open (mapcan (lambda (c) (neomoon-inspect--lines (append path (list (car c)))))
                            kids)))))

(neomoon-defview inspect
  :reads '(nil) :every 1
  :nodes (lambda (_) (mapcan (lambda (key) (neomoon-inspect--lines (list key))) (neomoon-state-keys)))
  :draw (lambda (line _) (concat line "\n"))
  :keys (define-keymap "TAB" #'neomoon-inspect-toggle "g" #'neomoon-view-render))

(defun neomoon-inspect-toggle ()
  "Fold or open the node at point."
  (interactive)
  (let ((path (neomoon-view-key-at)))
    (when path
      (puthash path (if (neomoon-inspect--open-p path) 'closed t) neomoon-inspect--open)
      (neomoon-view-render))))

(declare-function neomoon-region-pin "neomoon-frame")
(declare-function neomoon-region-show "neomoon-frame")
(declare-function neomoon-region-window "neomoon-frame")
;;;###autoload
(defun neomoon-state-inspect ()
  "Show the replica as a foldable tree in the stage region; again, put it away.
A shape without that region shows it as any buffer."
  (interactive)
  (if (and (equal (neomoon-get "ui/regions" 'stage) "inspect") (neomoon-region-window 'stage))
      (neomoon-region-pin 'stage nil)
    (neomoon-region-pin 'stage 'inspect)
    (if (neomoon-region-show 'stage) (select-window (neomoon-region-window 'stage))
      (pop-to-buffer (neomoon-view-open 'inspect)))))

(provide 'neomoon-live)
;;; neomoon-live.el ends here
