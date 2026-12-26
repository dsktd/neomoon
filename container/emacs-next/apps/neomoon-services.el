;;; neomoon-services.el --- The host's services in the editor: update, sign-in, tools, terminal -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; What the host does for the editor, shown and reached from it, each as one
;; view of the stage or one row of the tools group: how far an update is, the
;; roles' Claude sign-ins, the newest report and the service list,
;; and the host terminal's screen with a proposal the user runs.  All four read
;; the host's own files or ask its services, so none is available on a remote
;; client.  Terms: see neomoon.el.


;;;; Structure:

;; Four apps, one `neomoon-app' form each, so each switches off alone; :was names
;; the id it had (`nm-update', `nm-signin', `nm-toolbox', `nm-term'), which
;; `neomoon-apps-disabled' still takes.  Each says in :needs what it needs of the
;; transport.
;;
;; update   the records of .services/update as the document "update"; the view
;;          draws the times they carry, not ages, so it has no clock (P9)
;; signin   the roles' status files as the document "signin", and the socket of
;;          each one's sign-in service (container/services/signin); the code
;;          goes to the service and nowhere else.  A role with no sign-in, as
;;          on a new machine, opens the view by itself, once
;; toolbox  the source "reports", and `claude-services list'
;; term     the mirror of the host terminals (docs/host-term.md): read only,
;;          binds no RET (P4); a proposal is one request file in the spool


;;;; Configuration:

;; `neomoon-services-term-mirror' (a read-only mount, $NEOMOON_TERM_MIRROR),
;; `-term-lines' (60), `-signin-socket' and `-update-zone' (a host's own init).


;;;; Usage:

;; `neomoon-services-update' (u), `neomoon-services-signin' (S) and
;; `neomoon-services-term' (h) show their view in the stage region; the keys of
;; a view are in its docstring.  `neomoon-services-toolbox-report' (M) and
;; `-toolbox-services' (e) are rows of the tools group.  The API entries `term read' and `term propose' are what an agent
;; uses; a one-line nu or sh block of a reply gets a Run on host button.

;;; Code:

(require 'seq)
(require 'subr-x)
(require 'neomoon-live)
(require 'neomoon)
(require 'neomoon-view)
(require 'neomoon-core)
(require 'neomoon-frame)
(require 'neomoon-link)


;;;; Customization

;; The group is under `nm' until neomoon.el brings the `neomoon' group (step 20).
(defgroup neomoon-services nil
  "The host's update, sign-in, tools and terminal in the editor."
  :group 'neomoon
  :prefix "neomoon-services-")

(defcustom neomoon-services-term-mirror
  (expand-file-name (or (getenv "NEOMOON_TERM_MIRROR") "~/.local/state/neomoon-term/mirror"))
  "The mirror of the host terminals, a read-only mount of the host's directory."
  :type 'directory :group 'neomoon-services)

(defcustom neomoon-services-term-lines 60 "How many of the screen's last lines the view shows."
  :type 'integer :group 'neomoon-services)

;; For a host's own init, not settings.
(defvar neomoon-services-update-zone nil "The time zone the times are shown in; nil is local.")
(defvar neomoon-services-signin-socket nil "The socket of the signin service, else the role's in signin/ of the services.")


;;;; Update
;; The build, the roll and each role's image, read from the host's records.

(defun neomoon-services--update-words (file)
  "The words of the one-line state FILE, or nil when it is missing."
  (and (file-readable-p file) (split-string (string-trim (neomoon-source-text file)) " " t)))

(defun neomoon-services--update-json (file)
  "The JSON FILE, or nil when it is missing or does not parse."
  (and (file-readable-p file) (condition-case nil (neomoon-source-json file) (error nil))))

(defun neomoon-services--update-read (dir)
  "The document \"update\" of the directory DIR."
  (let ((stage (neomoon-services--update-words (expand-file-name "stage-state" dir)))
        (roll (neomoon-services--update-words (expand-file-name "state" dir)))
        (staged (neomoon-services--update-json (expand-file-name "staged.json" dir)))
        (held (alist-get 'roles (neomoon-services--update-json (expand-file-name "held.json" dir))))
        (restarting (neomoon-services--update-json (expand-file-name "restarting.json" dir)))
        (waiting (neomoon-services--update-json (expand-file-name "waiting.json" dir)))
        (images (neomoon-services--update-json (expand-file-name "images.json" dir))))
    `(,@(and stage `((stage (word . ,(nth 0 stage)) (at . ,(string-to-number (or (nth 1 stage) "0")))
                            (detail . ,(nth 2 stage)))))
      ,@(and roll `((roll (word . ,(nth 0 roll)) (at . ,(string-to-number (or (nth 1 roll) "0")))
                          (role . ,(nth 2 roll)) (outcome . ,(nth 3 roll)))))
      ,@(and held `((held . ,(mapcar (lambda (h) (cons (alist-get 'role h) (alist-get 'work h))) held))))
      ,@(and waiting `((waiting . ,(mapcar (lambda (w) (alist-get 'role w)) waiting))))
      ,@(and staged `((staged (rev . ,(alist-get 'rev staged)) (built . ,(alist-get 'built staged)))))
      ,@(and restarting `((restarting (at . ,(alist-get 'at restarting)) (roles . ,(append (alist-get 'roles restarting) nil)))))
      (roles . ,(mapcar (lambda (r) (let ((now (alist-get 'current (cdr r))))
                                      `((role . ,(symbol-name (car r))) (rev . ,(alist-get 'rev now))
                                        (time . ,(alist-get 'time now)))))
                        images)))))

(defun neomoon-services--update-time (epoch)
  "EPOCH as month-day hour:minute, or a dash."
  (if (and (numberp epoch) (> epoch 0)) (format-time-string "%m-%d %H:%M" epoch neomoon-services-update-zone) "–"))

(defun neomoon-services--update-short (rev)
  "The first seven characters of REV, or a dash."
  (if (and (stringp rev) (not (string-empty-p rev))) (substring rev 0 (min 7 (length rev))) "–"))

(defun neomoon-services--update-stage-line (doc)
  "The build of DOC as (TEXT . FACE)."
  (let* ((stage (alist-get 'stage doc)) (staged (alist-get 'staged doc))
         (at (neomoon-services--update-time (alist-get 'at stage))) (detail (alist-get 'detail stage)))
    (pcase (alist-get 'word stage)
      ("building" (cons (format "Building the image%s · since %s"
                                (if (and detail (not (equal detail "0/0"))) (format " · step %s" detail) "")
                                at)
                        'neomoon-pending))
      ("failed" (cons (format "The build failed %s: see update/stage.log" at) 'neomoon-error))
      ((guard (alist-get 'held doc))
       (cons (format "New image, once quiet for 5 minutes: %s"
                     (mapconcat (lambda (h) (format "%s (%s)" (car h) (cdr h))) (alist-get 'held doc) ", "))
             'neomoon-pending))
      ((guard staged)
       (cons (format "An image is staged · built %s · rev %s · the next recreate takes it"
                     (neomoon-services--update-time (alist-get 'built staged)) (neomoon-services--update-short (alist-get 'rev staged)))
             'neomoon-pending))
      ("ready" (cons (format "The image is built · %s" at) nil))
      (_ (cons "No build is recorded" 'neomoon-time)))))

(defun neomoon-services--update-roll-line (doc)
  "The last roll of DOC as (TEXT . FACE)."
  (let* ((roll (alist-get 'roll doc)) (at (neomoon-services--update-time (alist-get 'at roll)))
         (role (alist-get 'role roll))
         (note (pcase (alist-get 'outcome roll)
                 ("rolled-back" (format " · %s went back to its previous image" role))
                 ("stopped" (format " · stopped at %s, a repair is asked for" role))
                 ("gave-up" (format " · %s is down, the automatic repair gave up" role))
                 ((or 'nil "untouched") "")
                 (_ (format " · %s failed its health gate: see update/failed-%s.log" role role)))))
    (pcase (alist-get 'word roll)
      ("running" (cons (format "The containers are being recreated · since %s" at) 'neomoon-pending))
      ("failed" (cons (format "The last recreate failed %s%s" at note) 'neomoon-error))
      ("done" (cons (format "Last recreated %s%s" at note) (and (not (string-empty-p note)) 'neomoon-error)))
      (_ (cons "No recreate is recorded" 'neomoon-time)))))

(defun neomoon-services--update-nodes (_arg)
  "The lines of the view: the build, the roll, the roles, how to recreate."
  (let ((doc (neomoon-get "update")))
    `(("stage" . ,(neomoon-services--update-stage-line doc))
      ("roll" . ,(neomoon-services--update-roll-line doc))
      ,@(mapcar (lambda (r) (cons (concat "role/" (alist-get 'role r))
                                  (cons (format "  %-10s rev %s · since %s" (alist-get 'role r)
                                                (neomoon-services--update-short (alist-get 'rev r))
                                                (neomoon-services--update-time (alist-get 'time r)))
                                        nil)))
                (alist-get 'roles doc))
      ,@(and (alist-get 'waiting doc)
             '(("waiting" . ("The stable editor keeps running; for its update, on the host: neom container restart editor-stable" . neomoon-pending))))
      ("how" . ("Recreate on the current image: on the host, neom container restart" . neomoon-time)))))

(defun neomoon-services--update-draw (data _arg)
  "The line DATA, (TEXT . FACE)."
  (concat (propertize (car data) 'face (cdr data)) "\n"))

(neomoon-defview update
  :reads '(("update"))
  :nodes #'neomoon-services--update-nodes
  :draw #'neomoon-services--update-draw
  :keys (define-keymap "g" #'neomoon-services-update-refresh))

(defun neomoon-services-update-refresh ()
  "Read the update records again and draw the view."
  (interactive)
  (neomoon-source-watch "update")
  (when (derived-mode-p 'neomoon-view-mode) (neomoon-view-render)))

(defun neomoon-services--restart-coming (doc)
  "The container restart DOC says is on its way, (TEXT . NOW), or nil.
NOW is non-nil when it is seconds away.  What nothing took up for half an
hour is no news."
  (let* ((stage (alist-get 'stage doc)) (word (alist-get 'word stage)) (at (alist-get 'at stage 0)) (detail (alist-get 'detail stage))
         (roll (alist-get 'roll doc)) (rolled (alist-get 'at roll 0)) (held (alist-get 'held doc))
         (going (alist-get 'restarting doc)) (roles (alist-get 'roles going))
         (me (concat "editor-" (or (getenv "NEOMOON_SLOT") "a")))
         (here (seq-find (lambda (r) (equal (alist-get 'role r) me)) (alist-get 'roles doc)))
         (waits (member me (alist-get 'waiting doc)))
         (fresh (lambda (since secs) (< (- (float-time) since) secs))))
    (cond
     ((and roles (funcall fresh (alist-get 'at going 0) 120))
      (cons (concat "Restarting now: " (mapconcat (lambda (r) (if (equal r me) "this editor" r)) roles ", ")) t))
     ((and (equal (alist-get 'word roll) "running") (funcall fresh rolled 1800))
      (cons (concat "Containers are restarting" (and (< (or (alist-get 'time here) 0) rolled) (not waits) ", this editor may be next")) t))
     ((and (equal word "building") (funcall fresh at 1800))
      (list (concat "Containers restart once the update is built" (and detail (not (equal detail "0/0")) (format " (step %s)" detail)))))
     ((and (equal word "ready") (> at rolled) (funcall fresh at 1800)) (cons "Containers restart in a moment" t))
     (held (list (format "Restart waits until %s %s quiet" (mapconcat #'car held ", ") (if (cdr held) "are" "is"))))
     (waits (list "Update waits for your restart")))))

(defun neomoon-services-restart-strip ()
  "The strip's piece while a container restart is on its way.
Filled when it is seconds away; a click opens the Update view."
  (pcase-let ((`(,text . ,now) (neomoon-services--restart-coming (neomoon-get "update"))))
    (and text (neomoon-region-tap (format " %s " text) #'neomoon-services-update (if now 'neomoon-button-primary 'neomoon-pending)))))

(defun neomoon-services-update-start ()
  "Read the update records, follow them and say in the strip when a restart comes."
  (neomoon-region-strip-add #'neomoon-services-restart-strip -40)
  (neomoon-source-watch "update"))


;;;; Sign-in
;; A role's `claude auth login', through the socket of its sign-in service.

(defconst neomoon-services-signin-url-regexp "\\`https://\\(?:claude\\.ai\\|[a-z.]*anthropic\\.com\\)/[!-~]+\\'"
  "The only addresses the page is opened at.")
(defvar neomoon-services--signin-nonce nil "The nonce of the login this daemon started.")

(defvar neomoon-services--signin-role "manager" "The role the view signs in.")
(defvar neomoon-services--signin-told nil "The roles without a sign-in the view opened for.")

(defconst neomoon-services-signin-old 7200 "Seconds after which a status is of a role that no longer runs.")

(defun neomoon-services--signin-socket ()
  "The socket of the role's sign-in service."
  (or neomoon-services-signin-socket
      (neomoon-service-file (if (equal neomoon-services--signin-role "manager") "signin/sock"
                              (concat "signin/sock-" neomoon-services--signin-role)))))

(defun neomoon-services--signin-read (dir)
  "The document \"signin\" of DIR: each role's status, the manager's first."
  (let (roles)
    (dolist (name (and (file-directory-p dir) (directory-files dir nil "\\`status\\(?:-[a-z0-9-]+\\)?\\.json\\'")))
      (let ((doc (neomoon-services--update-json (expand-file-name name dir))))
        (when (< (- (float-time) (or (alist-get 'checked doc) 0)) neomoon-services-signin-old)
          (push `((role . ,(if (equal name "status.json") "manager" (substring name 7 -5))) ,@doc) roles))))
    (sort roles (lambda (a b) (let ((a (alist-get 'role a)) (b (alist-get 'role b)))
                                (and (not (equal b "manager")) (or (equal a "manager") (string< a b))))))))

(defun neomoon-services--signin-missing ()
  "The roles that have no sign-in."
  (mapcar (lambda (r) (alist-get 'role r))
          (seq-filter (lambda (r) (eq (alist-get 'signed_in r) :false)) (neomoon-get "signin"))))

(defun neomoon-services--signin-offer (&rest _)
  "Open the view for a role that has no sign-in, once until it has one."
  (let* ((missing (neomoon-services--signin-missing)) (new (seq-difference missing neomoon-services--signin-told)))
    (setq neomoon-services--signin-told missing)
    (when (and new (not (member (alist-get 'state (neomoon-get "ui/signin")) '("starting" "open" "checking"))))
      (neomoon-services--signin-choose (car new))
      (neomoon-region-pin 'stage 'signin))))

(defun neomoon-services--signin-choose (role)
  "Make ROLE the one the view signs in."
  (unless (equal role neomoon-services--signin-role)
    (setq neomoon-services--signin-role role neomoon-services--signin-nonce nil)
    (neomoon-ui-set "signin" nil)))

(defvar neomoon-services--signin-sub nil "The subscription that offers a first sign-in.")

(defun neomoon-services-signin-watch ()
  "Read and follow the roles' sign-ins."
  (when neomoon-services--signin-sub (neomoon-unsubscribe neomoon-services--signin-sub))
  (setq neomoon-services--signin-sub (neomoon-subscribe '("signin") #'neomoon-services--signin-offer))
  (neomoon-source-watch "signin")
  (neomoon-services--signin-offer))

(defun neomoon-services--signin-failed (text) `((state . "failed") (message . ,text)))

(defun neomoon-services-signin-request (op callback &optional code)
  "Ask the service OP (start get code cancel), with CODE for code.
CALLBACK gets the reply, an alist, once it answers or fails.  A start
replaces any running login and keeps its nonce; code and cancel carry it."
  (let* ((out "") done
         (finish (lambda (reply) (unless done (setq done t) (funcall callback reply))))
         (req `((op . ,op) ,@(and (equal op "start") '((restart . t)))
                ,@(and (member op '("code" "cancel")) `((nonce . ,(or neomoon-services--signin-nonce ""))))
                ,@(and code `((code . ,code))))))
    (condition-case err
        (let ((proc (make-network-process
                     :name "neomoon-services-signin" :family 'local :service (neomoon-services--signin-socket)
                     :coding 'utf-8 :noquery t
                     :filter (lambda (p s)
                               (setq out (concat out s))
                               (when (string-search "\n" out)
                                 (let ((reply (ignore-errors (neomoon-state-decode out))))
                                   (when-let* ((nonce (alist-get 'nonce reply))) (setq neomoon-services--signin-nonce nonce))
                                   (funcall finish (or (assq-delete-all 'nonce reply)
                                                       (neomoon-services--signin-failed "the signin service gave no answer"))))
                                 (delete-process p)))
                     :sentinel (lambda (_ _)
                                 (funcall finish (neomoon-services--signin-failed "the signin service closed the connection"))))))
          (process-send-string proc (concat (json-serialize req) "\n"))
          (neomoon-defer (lambda () (when (process-live-p proc) (delete-process proc))
                      (funcall finish (neomoon-services--signin-failed "the signin service gave no answer")))
                    5))
      (file-error (funcall finish (neomoon-services--signin-failed
                                   (format "the signin service is not running (%s)"
                                           (error-message-string err))))))))

(defun neomoon-services--signin-ask (op &optional code)
  "Ask OP (with CODE), keep the reply in \"ui/signin\", poll while it runs.
A reply for a role the view has left since is dropped."
  (let ((role neomoon-services--signin-role))
    (neomoon-services-signin-request
     op
     (lambda (reply)
       (when (equal role neomoon-services--signin-role)
         (neomoon-ui-set "signin" reply)
         (when (member (alist-get 'state reply) '("starting" "open" "checking"))
           (neomoon-defer (lambda () (when (get-buffer "*nm:signin*") (neomoon-services--signin-ask "get"))) 2 "signin poll"))))
     code)))

(defun neomoon-services--signin-until (status)
  "What STATUS, a role's, says of its sign-in, as (TEXT . FACE)."
  (let ((expires (alist-get 'expires status)))
    (cond ((eq (alist-get 'signed_in status) :false) '("not signed in" . neomoon-error))
          ((numberp expires) (cons (format-time-string "signed in until %a %d %b %H:%M" expires) 'neomoon-time))
          (t '("expiry unknown" . neomoon-time)))))

(defun neomoon-services--signin-rows ()
  "A line per role: its sign-in, and a button for one the view is not at."
  (mapcar (lambda (r)
            (let* ((role (alist-get 'role r)) (until (neomoon-services--signin-until r)) (here (equal role neomoon-services--signin-role)))
              `(,(concat "role/" role)
                . (,(concat (propertize (format "%-10s " role) 'face (if here 'bold 'default))
                            (propertize (car until) 'face (cdr until))
                            (if here "" (concat "  " (neomoon-widget-button "Sign in" 'secondary (lambda () (neomoon-services-signin role))))))
                   . nil))))
          (neomoon-get "signin")))

(defun neomoon-services--signin-nodes (_arg)
  "The lines of the view: the roles, the state, what to do, the keys that fit."
  (let* ((r (neomoon-get "ui/signin")) (state (or (alist-get 'state r) "idle"))
         (msg (alist-get 'message r)) (err (alist-get 'error r))
         (url (alist-get 'url r)) (url (and (stringp url) (string-match-p neomoon-services-signin-url-regexp url) url)))
    `(("title" . (,(concat "Sign in to Claude: " neomoon-services--signin-role) . bold))
      ,@(neomoon-services--signin-rows)
      ("state" . (,(pcase state
                     ("idle" (format "s signs the %s in with your Claude subscription." neomoon-services--signin-role))
                     ("starting" "Starting the sign-in…")
                     ("open" (if url "o opens the sign-in page; approve, then c types the code it shows (p pastes it)."
                               "Waiting for the sign-in page…"))
                     ("checking" "Checking the code…")
                     ("ok" "Signed in.")
                     (_ "The sign-in failed: s starts again."))
                  . nil))
      ,@(pcase state
          ((or "idle" "failed") `(("do" . (,(neomoon-widget-button "Sign in" 'primary #'neomoon-services-signin-start) . nil))))
          ((and "open" (guard url))
           `(("do" . (,(concat (neomoon-widget-button "Open the page" 'primary #'neomoon-services-signin-open-page) " "
                               (neomoon-widget-button "Type the code" 'secondary #'neomoon-services-signin-code))
                      . nil)))))
      ,@(and (stringp msg) (not (string-empty-p msg)) `(("msg" . (,(string-trim msg) . neomoon-time))))
      ,@(and (stringp err) `(("err" . (,err . neomoon-error))))
      ,@(and (member state '("starting" "open" "checking")) '(("cancel" . ("k cancels." . neomoon-time)))))))

(defun neomoon-services--signin-draw (data _arg)
  "The line DATA, (TEXT . FACE); a text with no FACE has its own."
  (concat (if (cdr data) (propertize (car data) 'face (cdr data)) (car data)) "\n"))

(defun neomoon-services--signin-send (code)
  "Send CODE to the service when it is not empty."
  (let ((code (string-trim (or code ""))))
    (when (string-empty-p code) (user-error "No code"))
    (neomoon-services--signin-ask "code" code)))

(defun neomoon-services-signin-open-page ()
  "Open the sign-in page in the browser."
  (interactive)
  (let ((url (neomoon-get "ui/signin" 'url)))
    (if (and (stringp url) (string-match-p neomoon-services-signin-url-regexp url)) (browse-url url)
      (user-error "No sign-in page yet"))))

(defun neomoon-services-signin-code ()
  "Type the code the sign-in page gave; it is not shown."
  (interactive)
  (neomoon-services--signin-send (neomoon-read-secret "Code from the sign-in page: ")))

(defun neomoon-services-signin-paste ()
  "Send the code in the clipboard."
  (interactive)
  (neomoon-services--signin-send (gui-get-selection 'CLIPBOARD 'STRING)))

(defun neomoon-services-signin-start () "Start a sign-in." (interactive) (neomoon-services--signin-ask "start"))

(defun neomoon-services-signin-cancel () "Cancel the running sign-in." (interactive) (neomoon-services--signin-ask "cancel"))

(neomoon-defview signin
  :reads '(("ui/signin") ("signin"))
  :nodes #'neomoon-services--signin-nodes
  :draw #'neomoon-services--signin-draw
  :keys (define-keymap "s" #'neomoon-services-signin-start "k" #'neomoon-services-signin-cancel "o" #'neomoon-services-signin-open-page
          "c" #'neomoon-services-signin-code "p" #'neomoon-services-signin-paste))


;;;; Toolbox
;; The newest report, and the service list.

(defun neomoon-services--toolbox-report-dir () "The Mechanic's reports." (neomoon-service-file "mechanic/reports/"))

(defun neomoon-services--toolbox-reports (dir) "The report names in DIR, oldest first."
  (directory-files dir nil "\\.md\\'"))

(defun neomoon-services--toolbox-visit (doc dir what)
  "Visit the last file named in the document DOC, in DIR; else say no WHAT."
  (let ((name (car (last (neomoon-get doc)))))
    (if name (find-file-other-window (expand-file-name name (funcall dir)))
      (user-error "No %s" what))))

(defun neomoon-services--toolbox-show (code out)
  "Show OUT of `claude-services list', or why it failed by CODE."
  (with-current-buffer (get-buffer-create "*nm:services*")
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert (if (eql code 0) out (format "claude-services list: %s\n%s" code out))))
    (special-mode)
    (display-buffer (current-buffer))))

(defun neomoon-services-toolbox-start ()
  "Read and watch the reports."
  (neomoon-source-watch "reports"))


;;;; Host terminal
;; The mirror of the host terminals as documents, the view and the proposal.

(defconst neomoon-services-term-keep 400 "Lines of a screen kept in its document.")
(defconst neomoon-services-term-max-text 400 "The host refuses a longer proposal.")
(defconst neomoon-services-term-max-why 120 "The host cuts a longer reason.")
(defconst neomoon-services-term-asked-max 90 "Seconds after which an `asked' proposal is late.")
(defconst neomoon-services-term-languages '("nu" "nushell" "sh" "bash")
  "The fence languages whose one-line block gets Run on host.")
(defconst neomoon-services-term-not-shared
  "host terminal not shared: the containers mount its mirror from the next home-manager switch and neom container restart"
  "What is shown and answered while the mirror is not mounted.")

(defun neomoon-services--term-spool ()
  "The spool whose requests/ the host terminal reads."
  (or (getenv "NEOMOON_TERM_SPOOL") (neomoon-service-file "host-term")))

(defun neomoon-services--term-index (dir)
  "The document \"host/term\" of the mirror DIR: the terminals open in it."
  `((shared . t)
    (names . ,(seq-filter (lambda (n) (file-regular-p (expand-file-name (concat n "/state.json") dir)))
                          (directory-files dir nil "\\`[A-Za-z0-9][A-Za-z0-9_-]*\\'")))))

(defun neomoon-services--term-one (dir)
  "The document of the terminal whose mirror is DIR, or nil when it is gone."
  (let ((state (expand-file-name "state.json" dir)) (screen (expand-file-name "screen.txt" dir)))
    (when (file-regular-p state)
      (let ((doc (neomoon-source-json state)))
        `((name . ,(file-name-nondirectory (directory-file-name dir)))
          ,@doc
          ,@(and (not (eq (alist-get 'private doc) t)) (file-regular-p screen)
                 `((screen . ,(string-join (last (split-string (string-trim-right (neomoon-source-text screen)) "\n")
                                                 neomoon-services-term-keep)
                                           "\n")))))))))

(defun neomoon-services--term-key (name) "The document key of terminal NAME." (concat "host/term/" name))

(defun neomoon-services--term-follow ()
  "Read and watch the document of every terminal the index names.
One that closed is read once more, which empties its document."
  (dolist (key (neomoon-state-keys))
    (when (and (string-prefix-p "host/term/" key) (neomoon-get key)
               (not (member (substring key 10) (neomoon-get "host/term" 'names))))
      (neomoon-source-read key)))
  (dolist (name (neomoon-get "host/term" 'names))
    (neomoon-source-define (neomoon-services--term-key name) (lambda () (expand-file-name name neomoon-services-term-mirror))
                      #'neomoon-services--term-one)
    (neomoon-source-watch (neomoon-services--term-key name))))

(defun neomoon-services-term-refresh ()
  "Read the mirror again and watch it: also after it was mounted or a start."
  (interactive)
  (neomoon-source-watch "host/term")
  (neomoon-services--term-follow))

(defvar neomoon-services--term-sub nil "The subscription that follows the index.")

(defun neomoon-services-term-start ()
  "Read the mirror and follow the terminals that open and close in it."
  (when neomoon-services--term-sub (neomoon-unsubscribe neomoon-services--term-sub))
  (setq neomoon-services--term-sub (neomoon-subscribe '("host/term")
                                   (lambda (_) (neomoon-defer #'neomoon-services--term-follow 0 "term follow"))))
  (neomoon-services-term-refresh))

(defun neomoon-services--term-doc (name)
  "The document of terminal NAME (nil: the first open); a `user-error' says
why there is none."
  (unless (neomoon-get "host/term" 'shared) (user-error "%s" neomoon-services-term-not-shared))
  (let ((name (or name (car (neomoon-get "host/term" 'names)))))
    (or (and name (neomoon-get (neomoon-services--term-key name)))
        (user-error "No host terminal%s is open: on the host, neomoon-term run"
                    (if name (format " named %s" name) "")))))

(defun neomoon-services--term-tail (doc lines)
  "The last LINES lines of the screen of DOC."
  (string-join (last (split-string (or (alist-get 'screen doc) "") "\n") lines) "\n"))

(defun neomoon-services--term-nodes (name)
  "The nodes of terminal NAME: what is missing, or head, proposal and screen."
  (let* ((name (or name "main")) (doc (neomoon-get (neomoon-services--term-key name)))
         (pending (alist-get 'pending doc)))
    (cond ((not (neomoon-get "host/term" 'shared)) `((missing . ,neomoon-services-term-not-shared)))
          ((null doc)
           `((missing . ,(format "No host terminal named %s is open: on the host, neomoon-term run" name))))
          (t `((head . ,(list name (alist-get 'seq doc) (eq (alist-get 'private doc) t)
                              (alist-get 'exit_code doc) (alist-get 'last_proposal doc)))
               (proposal . ,(and pending (list (alist-get 'state pending) (alist-get 'why pending)
                                               (alist-get 'text pending))))
               (screen . ,(neomoon-services--term-tail doc neomoon-services-term-lines)))))))

(defun neomoon-services--term-draw (data _name)
  "The text of the node DATA."
  (pcase data
    ((pred stringp) (concat (propertize data 'face 'neomoon-code) "\n"))
    (`(,(and (pred stringp) name) ,seq ,private ,exit ,last)
     (concat (propertize (format "host terminal %s" name) 'face 'neomoon-bold)
             (propertize (format "  read only  seq %s  exit %s%s\n" (or seq "?") (or exit "unknown")
                                 (if last (format "  last proposal %s" last) ""))
                         'face 'neomoon-time)
             (if private (propertize "private: the mirror is paused\n" 'face 'neomoon-error) "")))
    (`(,state ,why ,text)
     (concat (propertize (format "proposal (%s)" state) 'face 'neomoon-status-run)
             (if (string-empty-p (or why "")) "" (concat ": " why)) "\n  "
             (propertize text 'face 'neomoon-code) "\n"
             (propertize "Press RET in the host terminal to run it; nothing runs from here.\n"
                         'face 'neomoon-time)))
    (_ (propertize "no pending proposal\n" 'face 'neomoon-time))))

(neomoon-defview term
  :reads (lambda (name) (list (list "host/term") (list (neomoon-services--term-key (or name "main")))))
  :nodes #'neomoon-services--term-nodes
  :draw #'neomoon-services--term-draw
  :keys (define-keymap "g" #'neomoon-services-term-redraw)
  :args (lambda () (neomoon-get "host/term" 'names)))

(defun neomoon-services-term-redraw ()
  "Read the mirror again and draw the view."
  (interactive)
  (neomoon-services-term-refresh)
  (neomoon-view-render))

(defun neomoon-services-term-read (&optional name lines)
  "The state of host terminal NAME and the last LINES (40) of its screen.
The exit code is that of the last command the shell marked (OSC 133)."
  (neomoon-services-term-refresh)
  (let* ((doc (neomoon-services--term-doc name)) (pending (alist-get 'pending doc)) (lines (or lines 40))
         (private (eq (alist-get 'private doc) t)))
    (concat (format "terminal %s  seq %s  exit %s  last proposal %s\n" (alist-get 'name doc)
                    (or (alist-get 'seq doc) "?") (or (alist-get 'exit_code doc) "unknown")
                    (or (alist-get 'last_proposal doc) "none"))
            (cond (private "private: the mirror is paused, the screen is not shown\n")
                  (pending (format "pending proposal (%s): %s\n" (alist-get 'state pending)
                                   (alist-get 'text pending)))
                  (t "no pending proposal\n"))
            (if private "" (format "--- screen, last %d lines\n%s\n" lines (neomoon-services--term-tail doc lines))))))

(defun neomoon-services-term-propose (text &optional why name)
  "Ask host terminal NAME to pre-type TEXT at its prompt, for the reason WHY.
Only the user's RET there runs it.  The host's limits are checked here
first, so a refusal has a reason: one line, 400 characters, one pending
proposal.  Return a line that says what to expect; a `user-error' refuses."
  (neomoon-services-term-refresh)
  (let* ((text (string-trim (or text "")))
         (why (truncate-string-to-width (string-trim (or why "")) neomoon-services-term-max-why))
         (dir (expand-file-name "requests" (neomoon-services--term-spool)))
         (doc (and (neomoon-get "host/term" 'shared) (neomoon-services--term-doc name)))
         (pending (alist-get 'pending doc)))
    (cond ((string-empty-p text) (user-error "Nothing to propose"))
          ((string-match-p "[\n\r]" text)
           (user-error "A proposal is one line: join the commands with ; yourself"))
          ((> (length text) neomoon-services-term-max-text)
           (user-error "A proposal is at most %d characters, this has %d" neomoon-services-term-max-text (length text)))
          (pending (user-error "A proposal is already pending in the host terminal (%s): %s"
                               (alist-get 'state pending) (alist-get 'text pending)))
          ((not (file-directory-p dir))
           (user-error "No host terminal has run here: on the host, neomoon-term run")))
    (let ((id (format "%d-%06x" (floor (float-time)) (random #xffffff))))
      (neomoon-file-write (expand-file-name (concat "term-" id ".json") dir)
                          (json-serialize `((term . ,(or name "")) (text . ,text) (why . ,why)))))
    (if doc "proposed: it appears at the host terminal's prompt when idle (dropped after 60 s); \
the user presses RET there. Read the outcome with term read."
      (concat "proposed blind, dropped after 60 s unless a terminal is open and idle; "
              neomoon-services-term-not-shared))))

(neomoon-api-define "term read" "The host terminal (neomoon-term): state line (seq, exit code of the last command, the last proposal's outcome), the pending proposal and the last LINES lines of its screen. Read only."
    ((name string) (lines int :default 40 :max 400))
  (setq neomoon-api-result-max 40000)
  (neomoon-services-term-read name lines))

(neomoon-api-define "term propose" "Pre-type TEXT (one line, 400 characters) at the host terminal's prompt with the reason WHY; nothing runs until the user presses RET there. Then read the outcome with term read."
    ((text string :required t) (why string) (name string) (asked int))
  (when (and asked (> (- (float-time) asked) neomoon-services-term-asked-max))
    (neomoon-api-fail 'refused "asked %d s ago: too late to appear in the terminal, ask again"
                 (- (float-time) asked)))
  (neomoon-services-term-propose text why name))

(defun neomoon-services--term-fence (draw lang body)
  "The fence LANG with BODY as DRAW gives it, else with Run on host.
The button is for one line: the host would join the lines of a longer block."
  (or (and draw (funcall draw lang body))
      (let ((line (string-trim body)))
        (and (member (downcase lang) neomoon-services-term-languages)
             (not (string-empty-p line)) (not (string-match-p "[\n\r]" line))
             (<= (length line) neomoon-services-term-max-text)
             (concat (propertize body 'face 'neomoon-code) "\n"
                     (neomoon-widget-button
                      "Run on host" 'secondary
                      (lambda ()
                        (message "%s" (condition-case err (neomoon-services-term-propose line "Run on host button")
                                        (user-error (concat "Not proposed: " (cadr err))))))))))))

(defun neomoon-services-term-hook-fence (&rest _)
  "Put Run on host around the fence function, once; a reload sets it anew."
  (remove-function neomoon-md-fence-function #'neomoon-services--term-fence)
  (add-function :around neomoon-md-fence-function #'neomoon-services--term-fence))


;;;; User functions
;; The commands.

(defun neomoon-services-update ()
  "Show how far the update is, in the stage region."
  (interactive)
  (neomoon-region-pin 'stage 'update))

(defun neomoon-services-signin (&optional role)
  "Sign ROLE in to Claude: show the view and start one.
Without ROLE one that has no sign-in, else the manager's is renewed."
  (interactive)
  (neomoon-services--signin-choose (or role (car (neomoon-services--signin-missing)) "manager"))
  (neomoon-region-pin 'stage 'signin)
  (neomoon-region-show 'stage)   ; it may be hidden, and then nothing seemed to happen
  (message "Signing in the %s%s" neomoon-services--signin-role
           (if (member neomoon-services--signin-role (neomoon-services--signin-missing)) "" ", which is signed in already"))
  (neomoon-services-signin-start))

(defun neomoon-services-toolbox-report ()
  "Open the Mechanic's newest report."
  (interactive)
  (neomoon-services--toolbox-visit "reports" #'neomoon-services--toolbox-report-dir "report"))

(defun neomoon-services-toolbox-services ()
  "List the container's services."
  (interactive)
  (neomoon-proc-run '("claude-services" "list") #'neomoon-services--toolbox-show))

(defun neomoon-services-term (&optional name)
  "Show the host terminal NAME (default main), read only, in the stage region."
  (interactive)
  (neomoon-services-term-refresh)
  (neomoon-region-pin 'stage 'term (or name (car (neomoon-get "host/term" 'names)) "main")))


;;;; Apps
;; One form per switchable feature; :was is its id before the rename.

(neomoon-app neomoon-services-update :was nm-update
  :needs (files "reads the host's update records")
  :commands ((neomoon-services-update "u" "tools" stage))
  :sources (("update" (lambda () (neomoon-service-file "update")) neomoon-services--update-read))
  :points ((neomoon-start-hook . neomoon-services-update-start)))
(neomoon-app neomoon-services-signin :was nm-signin
  :needs (files "talks to the signin service's socket")
  :commands ((neomoon-services-signin "S" "tools" stage))
  :sources (("signin" (lambda () (neomoon-service-file "signin")) neomoon-services--signin-read))
  :points ((neomoon-start-hook . neomoon-services-signin-watch)))
(neomoon-app neomoon-services-toolbox :was nm-toolbox
  :needs (files "opens the newest report")
  :commands ((neomoon-services-toolbox-report "M" "tools")
             (neomoon-services-toolbox-services "e" "tools"))
  :sources (("reports" neomoon-services--toolbox-report-dir neomoon-services--toolbox-reports))
  :points ((neomoon-start-hook . neomoon-services-toolbox-start)))
(neomoon-app neomoon-services-term :was nm-term
  :needs (files "reads the host terminal's mirror")
  :commands ((neomoon-services-term "h" "view" stage))
  :sources (("host/term" (lambda () neomoon-services-term-mirror) neomoon-services--term-index))
  :points ((neomoon-start-hook . neomoon-services-term-start)
           (neomoon-setup-hook . neomoon-services-term-hook-fence)))

;; The variables before the rename: a host's init and its kept settings name them.
(dolist (old '((nm-term-mirror . neomoon-services-term-mirror)
               (nm-term-lines . neomoon-services-term-lines)))
  (defvaralias (car old) (cdr old)))

(provide 'neomoon-services)
;;; neomoon-services.el ends here
