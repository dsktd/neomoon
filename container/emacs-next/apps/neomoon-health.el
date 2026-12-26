;;; neomoon-health.el --- The self-healing UI: doctor, patch check and warnings -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience, maint
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; The editor's side of the loop of MISSION: detect, route, triage, fix,
;; verify, land, reload, confirm.  The doctor runs the health checks and shows
;; the answer as a stage scene (never on a timer, P9; a run that fails or does
;; not answer is the scene's first line, P4).  The patch check is the last check
;; before `neomoon-heal' loads a guard patch.  Warnings of
;; *Warnings* go away once resolved.  Terms: see neomoon.el.


;;;; Structure:

;; One `neomoon-app' form each, so each switches off alone; :was names the id it
;; had (`nm-doctor', `nm-warnings'), which `neomoon-apps-disabled' still takes.
;; The doctor draws on the stage (`neomoon-stage'), the patch check and the
;; warnings on `neomoon-heal'.


;;;; Configuration:

;; `neomoon-health-doctor-command' and `-doctor-timeout'.  The old names still work.


;;;; Usage:

;; `neomoon-health-doctor' (D) runs the checks and shows them in the stage
;; region.
;; The API entries `doctor get', `doctor probe' and `errors resolve' are for the
;; manager.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'neomoon-live)
(require 'neomoon)
(require 'neomoon-core)
(require 'neomoon-frame)
(require 'neomoon-stage)
(require 'neomoon-view)
(require 'neomoon-link)


;;;; Customization

;; The group is under `nm' until neomoon.el brings the `neomoon' group (step 20).
(defgroup neomoon-health nil
  "The doctor and the warnings that go away."
  :group 'neomoon
  :prefix "neomoon-health-")

(defcustom neomoon-health-doctor-command '("neomoon-doctor" "json") "The command that runs the checks."
  :type '(repeat string) :group 'neomoon-health)
(defcustom neomoon-health-doctor-timeout 60 "Seconds the checks may take."
  :type 'number :group 'neomoon-health)
(defvar neomoon-health-doctor-runner #'neomoon-proc-run
  "Runs a command line: called with ARGV, a callback of (CODE OUTPUT), a limit.")


;;;; The doctor
;; The checks as the scene `doctor' of the stage, and the daemon's probe.

(defvar neomoon-health--doctor-data nil "The last answer of the checks, an alist.")
(defvar neomoon-health--doctor-problem nil "Why the last run gave no answer, or nil.")
(defvar neomoon-health--doctor-running nil "Non-nil while the checks run.")
(defvar neomoon-roles)

(defun neomoon-health-doctor-probe ()
  "What the daemon says about itself, an alist for `json-encode'."
  (let ((errors (neomoon-heal-list 50)))
    `((pid . ,(emacs-pid)) (version . ,emacs-version) (tree . "emacs-next")
      (slot . ,(or (neomoon-slot) ""))
      (uptime_s . ,(floor (float-time (time-since before-init-time))))
      (frames . ,(length (frame-list))) (buffers . ,(length (buffer-list))) (regions_unset . ,(vconcat (neomoon-region-unset)))
      (roles . ,(vconcat (bound-and-true-p neomoon-roles)))
      (wisps_overflow . ,(or (bound-and-true-p neomoon-presence--overflow) 0))
      (errors . ,(length errors))
      (last_error . ,(truncate-string-to-width
                      (format "%s" (or (plist-get (car errors) :message) "")) 200)))))

(defun neomoon-health--doctor-status (c) "The status of the check C." (or (alist-get 'status c) "unknown"))

(defun neomoon-health--doctor-counts (checks)
  "The counts of CHECKS, as \"N ok · N warn · N fail · N unknown\"."
  (mapconcat (lambda (s) (format "%d %s" (cl-count s checks :key #'neomoon-health--doctor-status :test #'equal) s))
             '("ok" "warn" "fail" "unknown") " · "))

(defun neomoon-health--doctor-bad (checks)
  "The CHECKS that are not ok: failed first, then warnings, then unknown."
  (cl-loop for s in '("fail" "warn" "unknown")
           append (seq-filter (lambda (c) (equal (neomoon-health--doctor-status c) s)) checks)))

(defun neomoon-health--doctor-row (check)
  "The nodes of CHECK: its row and, when it has one, its hint."
  (let-alist check
    `(((type . "row") (id . ,(format "%s" .id))
       (children ((type . "text") (text . "●")
                  (face . ,(pcase .status ("fail" "err") ("warn" "warn") (_ "dim"))))
                 ((type . "text") (face . "accent") (text . ,(format "%s %s" (or .area "") (or .name .id))))
                 ((type . "text") (text . ,(or .summary "")))))
      ,@(and (stringp .hint) (not (string-empty-p .hint))
             `(((type . "text") (face . "dim") (text . ,(concat "    " .hint))))))))

(defun neomoon-health-doctor-scene ()
  "The root of the doctor scene, from the last answer."
  (let ((checks (alist-get 'checks neomoon-health--doctor-data)))
    `((type . "col")
      (children
       ((type . "text") (id . "head")
        (face . ,(cond (neomoon-health--doctor-problem "err") (neomoon-health--doctor-running "now") (t "title")))
        (text . ,(cond (neomoon-health--doctor-problem neomoon-health--doctor-problem)
                       ((null neomoon-health--doctor-data) "running the checks...")
                       (t (format "%s · seen from %s%s" (neomoon-health--doctor-counts checks)
                                  (or (alist-get 'where neomoon-health--doctor-data) "?")
                                  (if neomoon-health--doctor-running " · running again..." ""))))))
       ,@(mapcan #'neomoon-health--doctor-row (neomoon-health--doctor-bad checks))))))

(defun neomoon-health--doctor-show ()
  "Make the scene `doctor' what the last answer says."
  (neomoon-stage-show "doctor" "doctor" "Doctor" (neomoon-health-doctor-scene) "system"))

(defun neomoon-health--doctor-done (code out)
  "Take the answer OUT of the checks, which ended with CODE, and draw it.
The command exits 1 when a check fails, so only its output decides."
  (setq neomoon-health--doctor-running nil)
  (condition-case err
      (let ((data (json-parse-string out :object-type 'alist :array-type 'list
                                     :null-object nil :false-object nil)))
        (unless (alist-get 'checks data) (error "no checks in the answer"))
        (setq neomoon-health--doctor-data data neomoon-health--doctor-problem nil))
    (error (setq neomoon-health--doctor-problem
                 (format "the checks did not run (%s): %s" code
                         (if (string-empty-p (string-trim out)) (error-message-string err)
                           (car (split-string (string-trim out) "\n")))))))
  (neomoon-health--doctor-show))

(defun neomoon-health--doctor-served ()
  "The last answer as the relayed document \"doctor\" carries it, or nil."
  (when-let* ((checks (alist-get 'checks (neomoon-get "doctor"))))
    `((where . ,(neomoon-get "doctor" 'info 'state 'where)) (checks . ,(mapcar #'cdr checks)))))

(defun neomoon-health-doctor-refresh ()
  "Run the checks in the background; the scene is drawn when they answer.
A remote client has no checks of its own: it shows the served document."
  (interactive)
  (if (neomoon-source-relayed-p "doctor")
      (progn (setq neomoon-health--doctor-data (neomoon-health--doctor-served) neomoon-health--doctor-problem nil)
             (neomoon-health--doctor-show))
    (neomoon-health--doctor-run)))

(defun neomoon-health--doctor-run ()
  "Run the checks here."
  (unless neomoon-health--doctor-running
    (setq neomoon-health--doctor-running t)
    (neomoon-health--doctor-show)
    (let ((process-environment
           (cons (concat "NEOMOON_DOCTOR_PROBE=" (json-encode (neomoon-health-doctor-probe))) process-environment)))
      (funcall neomoon-health-doctor-runner neomoon-health-doctor-command #'neomoon-health--doctor-done neomoon-health-doctor-timeout))))

(neomoon-api-define "doctor probe" "The daemon's own facts as JSON: pid, uptime, roles followed, errors."
    ()
  (json-encode (neomoon-health-doctor-probe)))

(neomoon-api-define "doctor get" "The last run of the checks: counts, then a line per check not ok; REFRESH runs them."
    ((refresh bool))
  (when (or refresh (and (null neomoon-health--doctor-data) (null neomoon-health--doctor-problem))) (neomoon-health-doctor-refresh))
  (cond (neomoon-health--doctor-problem neomoon-health--doctor-problem)
        ((null neomoon-health--doctor-data) "running the checks: ask again")
        (t (let ((checks (alist-get 'checks neomoon-health--doctor-data)))
             (string-join
              (cons (concat (neomoon-health--doctor-counts checks) (if neomoon-health--doctor-running " (running again)" ""))
                    (mapcar (lambda (c) (let-alist c (format "%s %s: %s%s" .status .id (or .summary "")
                                                             (if (and (stringp .hint) (not (string-empty-p .hint)))
                                                                 (concat " -> " .hint) ""))))
                            (neomoon-health--doctor-bad checks)))
              "\n")))))


;;;; The patch check
;; What a patch body may call.

(defconst neomoon-health--patch-safe
  '(null not consp listp atom stringp numberp integerp natnump zerop symbolp keywordp booleanp
    vectorp sequencep characterp hash-table-p markerp bufferp buffer-live-p windowp window-live-p
    framep frame-live-p fboundp boundp string-empty-p
    car cdr car-safe cdr-safe caar cadr cdar cddr nth nthcdr elt aref gethash assq memq member
    length safe-length
    eq eql equal = /= < > <= >= string= string-equal string< string-prefix-p string-suffix-p
    concat substring upcase downcase format number-to-string string-to-number
    + - * / 1+ 1- abs mod min max list cons
    current-buffer buffer-name buffer-file-name get-buffer buffer-substring-no-properties
    point point-min point-max selected-window window-buffer ignore identity)
  "Functions a patch may call, and `funcall' or `apply' by a quoted name.")

(defconst neomoon-health--patch-limited '((plist-get . 2) (alist-get . 3) (assoc . 2))
  "Functions a patch may call with at most this many arguments.
More would be a function.")
(defconst neomoon-health--patch-plain '(if when unless progn prog1 and or ignore-errors)
  "Forms whose arguments are all plain expressions.")
(defconst neomoon-health--patch-how '(:around :before :after :override :after-until :after-while
                            :before-until :before-while :filter-args :filter-return)
  "The HOW of an `advice-add' a patch may use.")

(defconst neomoon-health--patch-protected
  '("neomoon-health-patch" "neomoon-health--patch" "neomoon-heal-" "neomoon-live" "neomoon-reload" "neomoon-redraw" "neomoon-rpc" "neomoon-api" "neomoon-settings"
    "neomoon-inbox-approve" "neomoon-inbox--approve" "neomoon-state" "neomoon-transport" "neomoon-root"
    "neomoon-shim" "neomoon-sched" "neomoon-report" "neomoon-op")
  "Name prefixes of the functions a patch may not replace.")

(defun neomoon-health--patch-var (sym)
  "SYM, when a patch may bind it: a plain name that is not a global variable."
  (unless (and (symbolp sym) sym (not (eq sym t)) (not (keywordp sym)) (not (special-variable-p sym)))
    (user-error "A live patch may not bind %S" sym))
  sym)

(defun neomoon-health--patch-names (args)
  "The local variables of the lambda list ARGS (&optional and &rest left out)."
  (unless (and (proper-list-p args) (seq-every-p #'symbolp args))
    (user-error "The argument list must hold plain names: %S" args))
  (mapcar #'neomoon-health--patch-var (seq-remove (lambda (a) (string-prefix-p "&" (symbol-name a))) args)))

(defun neomoon-health--patch-pattern (pat)
  "The variables the `pcase' pattern PAT binds.
PAT may be `_', a name, a literal, quoted or (pred ALLOWED)."
  (cond ((eq pat '_) nil)
        ((and (symbolp pat) pat (not (eq pat t)) (not (keywordp pat))) (list (neomoon-health--patch-var pat)))
        ((or (memq pat '(nil t)) (keywordp pat) (stringp pat) (numberp pat)) nil)
        ((and (eq (car-safe pat) 'quote) (proper-list-p pat) (= (length pat) 2)) nil)
        ((and (eq (car-safe pat) 'pred) (proper-list-p pat) (= (length pat) 2)
              (memq (cadr pat) neomoon-health--patch-safe))
         nil)
        (t (user-error "A pcase pattern may only be _, a name, a literal, quoted or (pred ALLOWED): %S" pat))))

(defun neomoon-health--patch-allowed (sym target)
  (or (memq sym neomoon-health--patch-safe) (eq sym target)))

(defun neomoon-health--patch-walk (form env target orig)
  "Refuse FORM unless it is an expression of what the allowlist names.
ENV holds the local variables in scope, TARGET the patched function, ORIG the
argument of an :around advice that holds the advised function."
  (cond
   ((atom form) nil)
   ((not (proper-list-p form)) (user-error "Not a proper list: %S" form))
   (t
    (let ((head (car form)) (args (cdr form)))
      (cl-flet ((body (fs &optional (e env)) (dolist (f fs) (neomoon-health--patch-walk f e target orig))))
        (cond
         ((not (symbolp head)) (user-error "A call must name a function: %S" head))
         ((eq head 'quote) (unless (= (length args) 1) (user-error "Bad quote: %S" form)))
         ((eq head 'function)
          (unless (and (= (length args) 1) (symbolp (car args)) (neomoon-health--patch-allowed (car args) target))
            (user-error "#' may only name an allowed function, not %S" (car args))))
         ((memq head neomoon-health--patch-plain) (body args))
         ((eq head 'cond)
          (dolist (clause args)
            (unless (and (consp clause) (proper-list-p clause)) (user-error "Bad cond clause: %S" clause))
            (body clause)))
         ((memq head '(let let*))
          (unless (and (consp args) (proper-list-p (car args))) (user-error "Bad %s: %S" head form))
          (let ((inner env))
            (dolist (b (car args))
              (when (consp b)
                (unless (and (proper-list-p b) (<= (length b) 2)) (user-error "Bad binding: %S" b))
                (body (cdr b) (if (eq head 'let*) inner env)))
              (push (neomoon-health--patch-var (if (consp b) (car b) b)) inner))
            (body (cdr args) inner)))
         ((eq head 'setq)
          (unless (cl-evenp (length args)) (user-error "Odd setq: %S" form))
          (cl-loop for (var val) on args by #'cddr
                   do (unless (and (symbolp var) (memq var env))
                        (user-error "A live patch may only setq a local variable, not %S" var))
                   (body (list val))))
         ((eq head 'condition-case)
          (let ((var (car args)))
            (when var (neomoon-health--patch-var var))
            (body (list (cadr args)))
            (dolist (h (cddr args))
              (unless (and (consp h) (proper-list-p h)
                           (or (symbolp (car h)) (and (proper-list-p (car h)) (seq-every-p #'symbolp (car h)))))
                (user-error "Bad handler: %S" h))
              (body (cdr h) (if var (cons var env) env)))))
         ((eq head 'pcase)
          (body (list (car args)))
          (dolist (clause (cdr args))
            (unless (and (consp clause) (proper-list-p clause)) (user-error "Bad pcase clause: %S" clause))
            (body (cdr clause) (append (neomoon-health--patch-pattern (car clause)) env))))
         ((memq head '(funcall apply))
          (let ((fn (car args)))
            (unless (or (and orig (eq fn orig) (memq fn env))
                        (and (memq (car-safe fn) '(quote function)) (proper-list-p fn) (= (length fn) 2)
                             (neomoon-health--patch-allowed (cadr fn) target)))
              (user-error "funcall and apply may only call the advised function or a quoted allowed name, not %S" fn)))
          (body (cdr args)))
         ((eq head 'message)
          (unless (stringp (car args)) (user-error "message needs a literal format: %S" form))
          (body (cdr args)))
         ((assq head neomoon-health--patch-limited)
          (when (> (length args) (cdr (assq head neomoon-health--patch-limited)))
            (user-error "%s takes at most %d arguments in a live patch" head
                        (cdr (assq head neomoon-health--patch-limited))))
          (body args))
         ((neomoon-health--patch-allowed head target) (body args))
         (t (user-error "A live patch may not call %S (not on the allowlist)" head))))))))

(defun neomoon-health--patch-body (forms env target orig)
  "Walk the body FORMS of a function.
A docstring and an (interactive [STRING]) may lead it."
  (when (and (stringp (car forms)) (cdr forms)) (setq forms (cdr forms)))
  (when (eq (car-safe (car forms)) 'interactive)
    (unless (and (proper-list-p (car forms)) (<= (length (car forms)) 2)
                 (or (null (cdar forms)) (stringp (cadar forms))))
      (user-error "interactive may only take a string: %S" (car forms)))
    (setq forms (cdr forms)))
  (dolist (f forms) (neomoon-health--patch-walk f env target orig)))

(defun neomoon-health-patch-check (form target)
  "Refuse patch FORM unless it only redefines or advises TARGET.
It must stay within the allowlist.
A defun, a cl-defun or an `advice-add' whose advice is a lambda or an allowed
function; a protected function is never replaced."
  (when (seq-some (lambda (p) (string-prefix-p p (symbol-name target))) neomoon-health--patch-protected)
    (user-error "Not a function a live patch may replace: %s" target))
  (pcase form
    (`(,(or 'defun 'cl-defun) ,(and name (guard (not (eq name target)))) . ,_)
     (user-error "The patch may only redefine %s, not %S" target name))
    (`(advice-add ',(and sym (guard (not (eq sym target)))) . ,_)
     (user-error "The patch may only advise %s, not %S" target sym))
    (`(,(or 'defun 'cl-defun) ,_ ,args . ,body)
     (neomoon-health--patch-body body
                       (if (eq (car form) 'defun) (neomoon-health--patch-names args)
                         ;; cl-defun: a name, or (NAME DEFAULT) with the default walked
                         (mapcar (lambda (a)
                                   (if (consp a)
                                       (progn (unless (<= 1 (length a) 2) (user-error "Bad argument: %S" a))
                                              (neomoon-health--patch-walk (cadr a) nil target nil)
                                              (neomoon-health--patch-var (car a)))
                                     (and (not (string-prefix-p "&" (symbol-name a))) (neomoon-health--patch-var a))))
                                 args))
                       target nil))
    (`(advice-add ',_ ,how ,fn)
     (unless (memq how neomoon-health--patch-how) (user-error "Not an advice HOW: %S" how))
     (let ((f (if (memq (car-safe fn) '(function quote)) (cadr fn) fn)))
       (cond ((and (symbolp f) f (memq f neomoon-health--patch-safe)) nil)
             ((and (eq (car-safe f) 'lambda) (proper-list-p f) (cdr f))
              (let ((vars (neomoon-health--patch-names (cadr f))))
                (neomoon-health--patch-body (cddr f) vars target (and (eq how :around) (car vars)))))
             (t (user-error "The advice must be a lambda or an allowed function, not %S" fn)))))
    (_ (user-error "A patch holds only a defun or cl-defun of %s or an advice-add on it" target))))

(add-hook 'neomoon-heal-patch-check-functions #'neomoon-health-patch-check)


;;;; Dev log
;; The last reloads as the document ui/devlog (newest first), and on a dev slot a small
;; view of it in the right half of the foot, beside the compose box, while it is switched on
;; (`neomoon-health-devlog-toggle', C-c n L; off at start, for the session only).

(declare-function neomoon-region-window "neomoon-frame")
(defvar neomoon-region-shape)

(defvar neomoon-health--devlog-on nil "Non-nil while the dev log is switched on.")

(defconst neomoon-health-devlog-keep 20 "Reloads the document ui/devlog keeps.")


(defun neomoon-health--devlog-commit ()
  "The tree's newest commit, \"HASH SUBJECT\", or nil."
  (when-let* (((executable-find "git")) (root (locate-dominating-file neomoon-dir ".git")))
    (with-temp-buffer
      (when (zerop (let ((default-directory root))
                     (call-process "git" nil '(t nil) nil "log" "-1" "--format=%h %s")))
        (string-trim (buffer-string))))))

(defun neomoon-health-devlog-note (result)
  "Put the reload RESULT, its time and commit, first in ui/devlog.
Returns RESULT: it is the filter of `neomoon-reload''s value."
  (when (and (listp result) (alist-get 'files result))
    (let ((entry `((time . ,(format-time-string "%H:%M")) (files . ,(alist-get 'files result))
                   (errors . ,(mapcar (lambda (e) (format "%s: %s" (car e) (cdr e))) (alist-get 'errors result)))
                   (ms . ,(alist-get 'ms result)) (commit . ,(neomoon-health--devlog-commit)))))
      (neomoon-ui-set "devlog" `((entries . ,(seq-take (cons entry (neomoon-get "ui/devlog" 'entries))
                                                        neomoon-health-devlog-keep)))))
    (neomoon-health-devlog-place))
  result)

(advice-add 'neomoon-reload :filter-return #'neomoon-health-devlog-note)

(defun neomoon-health--devlog-nodes (_)
  "One node per reload, newest first, keyed by its place."
  (let ((i -1)) (mapcar (lambda (e) (cons (cl-incf i) e)) (neomoon-get "ui/devlog" 'entries))))

(defun neomoon-health--devlog-draw (e _)
  "The lines of reload E: when, its files and time, its commit, its errors."
  (let ((files (alist-get 'files e)))
    (concat (format "%s reload %d file%s %d ms: %s\n" (alist-get 'time e) (length files)
                    (if (= (length files) 1) "" "s") (alist-get 'ms e) (string-join files ", "))
            (when-let* ((c (alist-get 'commit e))) (propertize (concat "      " c "\n") 'face 'shadow))
            (mapconcat (lambda (m) (propertize (concat "      " m "\n") 'face 'warning)) (alist-get 'errors e) ""))))

(neomoon-defview devlog
  :reads '(("ui/devlog")) :anchor 0
  :nodes #'neomoon-health--devlog-nodes :draw #'neomoon-health--devlog-draw)

(defun neomoon-health--devlog-window ()
  "The window of the dev log, or nil."
  (cl-find-if (lambda (w) (window-parameter w 'neomoon-devlog)) (window-list nil 'no-minibuf)))

(defun neomoon-health-devlog-place ()
  "Show the dev log at the frame's bottom, or take it away.
Shown when switched on, on a dev slot, in a shape that is not narrow.
Idempotent."
  (let ((log (neomoon-health--devlog-window)))
    (if (not (and neomoon-health--devlog-on (neomoon-slot-live-p) (not (eq neomoon-region-shape 'narrow))))
        (when log (let ((ignore-window-parameters t)) (delete-window log)))
      (unless log
        (let ((buf (neomoon-view-open 'devlog)))
          (when (display-buffer-in-side-window
                 buf '((side . bottom) (slot . 10) (window-height . 6) (dedicated . side)
                       (window-parameters (neomoon-devlog . t) (no-other-window . t) (no-delete-other-windows . t)
                                          (mode-line-format . none))))
            (with-current-buffer buf (setq header-line-format nil truncate-lines t))))))))

;;;###autoload
(defun neomoon-health-devlog-toggle ()
  "Open the dev log at the frame's bottom, or close it.  Live code only."
  (interactive)
  (unless (neomoon-slot-live-p) (user-error "The dev log is for a slot with live code"))
  (setq neomoon-health--devlog-on (not neomoon-health--devlog-on))
  (neomoon-health-devlog-place))

(defun neomoon-health--devlog-resized (_frame) "Place the dev log again after a size change." (neomoon-health-devlog-place))

(add-hook 'window-size-change-functions #'neomoon-health--devlog-resized)
(add-to-list 'window-persistent-parameters '(neomoon-devlog . writable))


;;;; Warnings
;; Entries of *Warnings* tagged with their signature, gone once resolved.

(defconst neomoon-health-warnings-keep (* 30 86400) "Seconds a resolved signature stays in the document.")
(defvar neomoon-health--warnings-sub nil "The subscription to the document \"resolved\".")

(defun neomoon-health-warnings-file ()
  "The file this desktop writes and `session docs' serves as \"resolved\"."
  (neomoon-service-file "warnings/resolved.json"))

(defun neomoon-health--warnings-tag (orig type message &rest args)
  "Run ORIG, `display-warning', and tag what it inserted with the signature."
  (let* ((buf (get-buffer "*Warnings*"))
         (start (if buf (with-current-buffer buf (point-max)) 1)))
    (prog1 (apply orig type message args)
      (when-let* ((buf (get-buffer "*Warnings*"))
                  ((not (memq (if (consp type) (car type) type) '(bytecomp comp)))))
        (with-current-buffer buf
          (when (< start (point-max))
            (let ((inhibit-read-only t))
              (put-text-property start (point-max) 'neomoon-health-warning
                                 (cons (neomoon-heal-signature 'warning type (format "%s" message))
                                       (float-time))))))))))

(defun neomoon-health--warnings-resolved-p (tag)
  "Non-nil when TAG, (SIG . TIME), names a signature resolved after TIME."
  (let ((at (alist-get 'at (alist-get (intern (car tag)) (neomoon-get "resolved" 'sigs)))))
    (and (numberp at) (<= (cdr tag) at))))

(defun neomoon-health--warning-spans ()
  "The tagged spans of the current buffer as a list of (FROM TO TAG)."
  (let ((pos (point-min)) spans)
    (while (< pos (point-max))
      (let ((tag (get-text-property pos 'neomoon-health-warning))
            (next (next-single-property-change pos 'neomoon-health-warning nil (point-max))))
        (when tag (push (list pos next tag) spans))
        (setq pos next)))
    spans))

(defun neomoon-health-warning-at (sig)
  "(BUFFER . POS) of the newest entry of *Warnings* tagged SIG, or nil."
  (when-let* ((buf (get-buffer "*Warnings*")))
    (with-current-buffer buf
      (when-let* ((best (car (sort (cl-remove sig (neomoon-health--warning-spans) :key (lambda (s) (car (nth 2 s))) :test-not #'equal)
                                   (lambda (a b) (> (cdr (nth 2 a)) (cdr (nth 2 b))))))))
        (cons buf (car best))))))

(defvar neomoon-health--repairs nil "What is being repaired: each (SIG ROLE . SINCE).")
(defconst neomoon-health-repair-max 3600 "Seconds a repair nobody ended is believed.")

(defun neomoon-health-repair-of (role)
  "The signature of the fault ROLE repairs now, or nil."
  (car (seq-find (pcase-lambda (`(,_ ,who . ,since)) (and (equal who role) (< (- (float-time) since) neomoon-health-repair-max)))
                 neomoon-health--repairs)))

(defun neomoon-health--warning-work (_id _brief sig)
  "The work target for the fault SIG: where it is seen, else its warning."
  (when sig
    (let ((where (neomoon-heal-where sig)))
      (if (and where (get-buffer-window (car where) t)) where (neomoon-health-warning-at sig)))))
(add-hook 'neomoon-presence-work-functions #'neomoon-health--warning-work) ; at load: a reload registers it

(defvar neomoon-health-warning-cleared-functions nil
  "Functions called with a signature whose *Warnings* entry was just removed.
A repair that ended gives the role that made it too.")

(defun neomoon-health--repairs-end ()
  "End the repairs whose fault is resolved."
  (pcase-dolist (`(,sig ,role . ,since) (copy-sequence neomoon-health--repairs))
    (when (neomoon-health--warnings-resolved-p (cons sig (floor since)))
      (setq neomoon-health--repairs (assoc-delete-all sig neomoon-health--repairs))
      (run-hook-with-args 'neomoon-health-warning-cleared-functions sig role))))

(defun neomoon-health-warnings-clear ()
  "Remove the entries of *Warnings* whose signature is resolved.
Each leaves one pulse where it was, and its signature goes to
`neomoon-health-warning-cleared-functions'.  The repairs of resolved ones end."
  (neomoon-health--repairs-end)
  (when-let* ((buf (get-buffer "*Warnings*")))
    (with-current-buffer buf
      (let* ((inhibit-read-only t) (win (get-buffer-window buf t))
             (spans (cl-remove-if-not (lambda (s) (neomoon-health--warnings-resolved-p (nth 2 s))) (neomoon-health--warning-spans)))
             (rects (and win (mapcar (lambda (s) (neomoon-fx--box win (car s) (cadr s) 'node)) spans))))
        (pcase-dolist (`(,from ,to ,_) spans) (delete-region from to))
        (cl-loop for r in rects for i from 0 when (consp r)
                 do (neomoon-fx-mark (list 'neomoon-health-clear i) 'pulse r (neomoon-fx-rgb 'done) :duration 0.9 :restart t))
        (when (and spans (string-blank-p (buffer-string)))
          (dolist (w (get-buffer-window-list buf nil t)) (quit-window nil w)))
        (dolist (s spans) (run-hook-with-args 'neomoon-health-warning-cleared-functions (car (nth 2 s))))))))

(defun neomoon-health--warnings-start ()
  "Tag the warnings and follow the document."
  (when neomoon-health--warnings-sub (neomoon-unsubscribe neomoon-health--warnings-sub))
  (advice-add 'display-warning :around #'neomoon-health--warnings-tag)
  (setq neomoon-health--warnings-sub (neomoon-subscribe '("resolved") (lambda (_) (neomoon-health-warnings-clear)))))

(defun neomoon-health-warnings-resolve (sigs &optional now)
  "Write SIGS, a list of signatures, as resolved at NOW, and drop the old ones."
  (let* ((file (neomoon-health-warnings-file)) (now (floor (or now (float-time))))
         (old (alist-get 'sigs (and (file-exists-p file) (ignore-errors (neomoon-source-json file)))))
         (table (cl-remove-if (lambda (e) (or (member (symbol-name (car e)) sigs)
                                              (< (or (alist-get 'at (cdr e)) 0) (- now neomoon-health-warnings-keep))))
                              old)))
    (dolist (sig sigs) (push (cons (intern sig) `((at . ,now))) table))
    (neomoon-file-write file (json-serialize `((sigs . ,table))))))

(neomoon-api-define "errors repair" "Say that ROLE starts to repair the fault SIG (an id of `errors list'): its wisp works where the fault is seen, until `errors resolve'."
    ((sig string :required t) (role string :default "mechanic"))
  (unless (string-match-p "\\`[0-9a-f]\\{8\\}\\'" sig) (neomoon-api-fail 'invalid "sig: an 8-hex signature, as `errors list' gives it"))
  (setq neomoon-health--repairs (cons (cons sig (cons role (float-time))) (seq-remove (lambda (r) (or (equal (car r) sig) (equal (cadr r) role))) neomoon-health--repairs)))
  (when (fboundp 'neomoon-presence-wisp-refresh) (neomoon-presence-wisp-refresh))
  (if (neomoon-health--warning-work nil nil sig) "its place is on screen" "its place is not on screen"))

(neomoon-api-define "errors resolve" "Mark signatures (ids of `errors list' or of a device's log, space or comma separated) resolved: their *Warnings* entries leave the desktop's and every remote client's buffer."
    ((sig string :required t))
  (unless (neomoon-can 'files) (neomoon-api-fail 'refused "only the desktop writes the resolved signatures"))
  (let ((sigs (split-string sig "[ ,]+" t)))
    (unless (and sigs (cl-every (lambda (s) (string-match-p "\\`[0-9a-f]\\{8\\}\\'" s)) sigs))
      (neomoon-api-fail 'invalid "sig: 8-hex signatures, as `errors list' gives them"))
    (neomoon-health-warnings-resolve sigs)
    (json-serialize `((resolved . ,(vconcat sigs))))))


;;;; User functions
;; The commands.

(defun neomoon-health-doctor ()
  "Run the health checks and show them in the stage region."
  (interactive)
  (neomoon-health-doctor-refresh)
  (neomoon-stage-display "doctor"))

;;;; Network

;; The service netwatch looks at the network every 10 s and says in one line what is wrong with it.  Nothing
;; shows while all is well.

(defun neomoon-health--network-read (dir)
  "The document \"network\" of the directory DIR: what is wrong and since when.
Nil when nothing is."
  (let* ((file (expand-file-name "state.json" dir))
         (state (and (file-readable-p file) (ignore-errors (neomoon-source-json file)))) (text (alist-get 'text state)))
    (and (stringp text) (not (string-empty-p text)) `((text . ,text) (since . ,(alist-get 'since state))))))

(defun neomoon-health-network-strip ()
  "The strip's piece while something is wrong with the network."
  (when-let* ((text (neomoon-get "network" 'text)))
    (let ((since (neomoon-get "network" 'since)))
      (propertize (format " %s%s " text (if (numberp since) (format-time-string " (since %H:%M)" since) "")) 'face 'neomoon-pending))))

(defun neomoon-health--network-start ()
  "Show the network's trouble first in the strip."
  (neomoon-region-strip-add #'neomoon-health-network-strip -50))


;;;; Apps
;; One form per switchable feature; :was is its id before the rename.

(neomoon-app neomoon-health-doctor :was nm-doctor
  :commands ((neomoon-health-doctor "D" "tools" stage)))
(neomoon-app neomoon-health-network
  :needs (files "reads what the network watch says")
  :sources (("network" (lambda () (neomoon-service-file "netwatch")) neomoon-health--network-read))
  :points ((neomoon-start-hook . neomoon-health--network-start)))
(neomoon-app neomoon-health-devlog
  :commands ((neomoon-health-devlog-toggle "L" "tools" foot)))
(neomoon-app neomoon-health-warnings :was nm-warnings
  :points ((neomoon-start-hook . neomoon-health--warnings-start)))

;; The variables before the rename: a host's init and its kept settings name them.
(dolist (old '((nm-doctor-command . neomoon-health-doctor-command)
               (nm-doctor-timeout . neomoon-health-doctor-timeout)))
  (defvaralias (car old) (cdr old)))

(provide 'neomoon-health)
;;; neomoon-health.el ends here
