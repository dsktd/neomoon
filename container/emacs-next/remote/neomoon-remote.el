;;; neomoon-remote.el --- The remote client: the same editor over the gateway -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; A remote client (a laptop, a phone) IS the desktop's editor
;; (design/neomoon-next/PLAN.md, "The remote client"): `neomoon-remote' sets what
;; differs and calls `neomoon-start'.  The transport follows a session through
;; the gateway instead of the shim's sockets; the documents the desktop reads
;; from files arrive relayed; the device keeps its own files in
;; `neomoon-remote-dir'.  Every view, the regions, the tabs of the narrow shape
;; and the strip are core's.  The gateway serves the tree flat as one versioned
;; bundle (GET /client/bundle); `nm-boot' fetches, loads and starts it, and
;; INSTALL.md says how it gets onto a device.  Terms: see neomoon.el.


;;;; Structure:

;; link        the `remote' `neomoon-transport': one stream, `GET mux', or a long
;;             poll per document; requests are HTTP/1.0 on a process that trusts
;;             the pinned CA only, and the device key is a header
;; telemetry   the app that sends the device's own signals to the gateway
;; update      the app that asks for a newer bundle, loads it whole at start or
;;             into the running client, and offers the runtime (APK) update
;; client      `neomoon-remote': the root, the roles that run, the cache of the
;;             last state, taking the frame over from the old client


;;;; Configuration:

;; `neomoon-remote-link-url' and `neomoon-remote-link-ca-file' (the key is not a
;; setting: the settings page must never show it); `neomoon-remote-link-mux' (t),
;; `-wait' (25), `-op-wait' (20); `neomoon-remote-roles-every' (60);
;; `neomoon-remote-update-auto' (t), `-live' (on for a laptop), `-live-wait',
;; `-live-every'.  `neomoon-remote-link-push-functions' is the point the
;; gateway's pushes beside documents reach.  The `nm-remote-link-*' and
;; `nm-phone-link-*' variables and `nm-remote' are still there as aliases: the
;; device boot (nm-boot.el, renamed in a later step) sets and calls them.


;;;; Usage:

;; The device's boot calls `neomoon-remote' (by its old name `nm-remote');
;; `neomoon-stop' ends it.  `neomoon-remote-update' fetches the gateway's version
;; and runs it; the Update button at the top of Settings does the same.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'nsm)
(require 'gnutls)
(require 'url-parse)
(require 'url-util)
(require 'subr-x)
(require 'neomoon)
(require 'neomoon-core)
(require 'neomoon-link)
(require 'neomoon-live)
(require 'nm-boot)

;;;; Customization

(defgroup neomoon-remote nil
  "The remote client: the gateway link, its roles and its updates."
  :group 'neomoon
  :prefix "neomoon-remote-")

;; The names before the renames (nm-phone-link-*, then nm-remote-link-*): a
;; client that updates in place has them set, and the boot sets them.  An alias
;; made while the new name is unbound hands its value over.
(defvaralias 'nm-phone-link-url 'neomoon-remote-link-url)
(defvaralias 'nm-phone-link-key 'neomoon-remote-link-key)
(defvaralias 'nm-phone-link-ca-file 'neomoon-remote-link-ca-file)
(defvaralias 'nm-remote-link-url 'neomoon-remote-link-url)
(defvaralias 'nm-remote-link-key 'neomoon-remote-link-key)
(defvaralias 'nm-remote-link-ca-file 'neomoon-remote-link-ca-file)

(defcustom neomoon-remote-dir (locate-user-emacs-file "nm-remote/")
  "Where a remote client keeps its files; never the old client's directory."
  :type 'directory :group 'neomoon-remote)

(defcustom neomoon-remote-roles-every 60
  "Seconds between two asks of the gateway for the roles that run."
  :type 'number :group 'neomoon-remote)

(defcustom neomoon-remote-link-url nil
  "The gateway's base URL, ending in /neomoon-gateway/."
  :type '(choice (const nil) string) :group 'neomoon-remote)

(defcustom neomoon-remote-link-ca-file nil
  "The proxy's root certificate, the only one trusted."
  :type '(choice (const nil) file) :group 'neomoon-remote)

(defcustom neomoon-remote-link-wait 25 "Seconds the gateway holds a poll."
  :type 'integer :group 'neomoon-remote)

(defcustom neomoon-remote-link-op-wait 20 "Seconds an op may take."
  :type 'integer :group 'neomoon-remote)

(defcustom neomoon-remote-link-mux t
  "Non-nil follows every document through one channel, `GET mux'.
The gateway then pushes the documents, the roles that run, the bundle's
version and the acks of ops down one connection, and the client posts its
subscriptions, ops and telemetry to `mux/up'.  A gateway without it, or nil
here, leaves the per-document long polls."
  :type 'boolean :group 'neomoon-remote)

(defcustom neomoon-remote-link-mux-idle 45
  "Seconds without a line before the channel is dropped.
The gateway pings every 15."
  :type 'integer :group 'neomoon-remote)

(defcustom neomoon-remote-update-auto t
  "Non-nil installs a newer version found at start; nil only says so."
  :type 'boolean :group 'neomoon-remote)

(defcustom neomoon-remote-update-live t
  "Non-nil loads a newer version into the running client by itself.
On by default for a laptop; the phone turns it off: a held request costs power."
  :type 'boolean :group 'neomoon-remote)

(defcustom neomoon-remote-update-live-wait 25
  "Seconds the gateway may hold a version check that finds nothing new."
  :type 'number :group 'neomoon-remote)

(defcustom neomoon-remote-update-live-every 60
  "Seconds before the next version check after one failed."
  :type 'number :group 'neomoon-remote)

(defvar neomoon-remote-link-key nil
  "This device's key, printed once by `neom device add'.
Not a setting: the settings page must never show it.")


;;;; The link

(defvar neomoon-remote-link-request-function #'neomoon-remote-link--http
  "Called with (METHOD PATH BODY SECONDS CALLBACK); CALLBACK gets (CODE . TEXT).
CODE is nil when the request failed, and TEXT is then the reason.")

(defvar neomoon-remote-link--cells (make-hash-table :test #'eq)
  "For each open connection, (STOPPED . GENERATION) of its current poll.")
(defvar neomoon-remote-link--nsm nil "A scratch NSM settings file, made once.")

;;; HTTP

(defun neomoon-remote-link--strict (thunk)
  "Call THUNK trusting the pinned CA only, with no prompt and no saved exception."
  (unless (and neomoon-remote-link--nsm (file-exists-p neomoon-remote-link--nsm))
    (setq neomoon-remote-link--nsm (make-temp-file "nm-nsm")))
  (let ((gnutls-trustfiles (and neomoon-remote-link-ca-file
                                (list (expand-file-name neomoon-remote-link-ca-file))))
        (gnutls-verify-error t) (network-security-level 'high)
        (nsm-noninteractive t) (nsm-settings-file neomoon-remote-link--nsm)
        (nsm-permanent-host-settings nil) (nsm-temporary-host-settings nil))
    (funcall thunk)))

(defun neomoon-remote-link--done (proc reply)
  "Finish PROC once: close it and hand REPLY, (CODE . TEXT), to its callback."
  (unless (process-get proc 'done)
    (process-put proc 'done t)
    (neomoon-sched-cancel (list 'neomoon-remote-link proc))
    (set-process-sentinel proc #'ignore)
    (delete-process proc)
    (funcall (process-get proc 'callback) reply)))

(defun neomoon-remote-link--parse (proc)
  "The reply PROC got: (CODE . BODY and HEADER as a cons), or (nil . REASON)."
  (let ((text (apply #'concat (nreverse (process-get proc 'chunks)))))
    (if (string-match "\\`HTTP/[0-9.]+ \\([0-9]+\\)[^\n]*\n\\(?:.*\n\\)*?\r?\n" text)
        (let ((head (match-string 0 text)) (code (string-to-number (match-string 1 text))))
          (cons code (cons (decode-coding-string (substring text (match-end 0)) 'utf-8-unix)
                           head)))
      (cons nil (if (process-get proc 'sent) "the gateway closed the connection"
                  "cannot connect to the gateway (network, or pair again if the CA changed)")))))

(defun neomoon-remote-link--step (proc &optional _event)
  "The sentinel of PROC: when open check the peer and send, when closed parse."
  (cond ((process-get proc 'done))
        ((eq (process-status proc) 'open)
         (unless (process-get proc 'sent)
           (if (not (or (not (process-get proc 'tls))
                        (neomoon-remote-link--strict
                         (lambda () (nsm-verify-connection proc (process-get proc 'host)
                                                           (process-get proc 'port))))))
               (neomoon-remote-link--done
                proc (cons nil "TLS check failed: the certificate does not match the pinned CA; pair again"))
             (process-put proc 'sent t)
             (process-send-string proc (process-get proc 'request)))))
        ((not (process-live-p proc))
         (neomoon-remote-link--done proc (neomoon-remote-link--parse proc)))))

(defun neomoon-remote-link--chunks (p s)
  "The filter of a request: keep S, what P got, for `neomoon-remote-link--parse'."
  (process-put p 'chunks (cons s (process-get p 'chunks))))

(defun neomoon-remote-link--connect (method path body filter callback)
  "Open a request METHOD PATH (and BODY) to the gateway; return its process.
FILTER takes the bytes the process receives, CALLBACK the final reply."
  (let* ((u (url-generic-parse-url neomoon-remote-link-url)) (host (url-host u))
         (tls (equal (url-type u) "https"))
         (head (format "%s %s%s HTTP/1.0\r\nHost: %s\r\nX-Neomoon-Key: %s\r\n%s\r\n"
                       method (file-name-as-directory (url-filename u)) path host
                       neomoon-remote-link-key
                       (if body (format "Content-Length: %d\r\n" (length body)) "")))
         (proc (neomoon-remote-link--strict
                (lambda ()
                  (make-network-process
                   :name "neomoon-remote-link" :host host :service (url-port u)
                   :nowait t :noquery t :coding 'binary
                   :filter filter
                   :sentinel #'neomoon-remote-link--step
                   :tls-parameters
                   (and tls (cons 'gnutls-x509pki
                                  (gnutls-boot-parameters
                                   :type 'gnutls-x509pki :hostname (puny-encode-domain host)))))))))
    (process-put proc 'host host)
    (process-put proc 'port (url-port u))
    (process-put proc 'tls tls)
    (process-put proc 'callback callback)
    (process-put proc 'request (concat (encode-coding-string head 'utf-8) body))
    proc))

(defun neomoon-remote-link--timeout (proc seconds)
  "Fail PROC's request when SECONDS pass without it finishing (or being re-armed)."
  ;; a named job is queued once: drop the old one, or a stream's first
  ;; deadline would stand and end it however lively it is
  (neomoon-sched-cancel (list 'neomoon-remote-link proc))
  (neomoon-defer (lambda () (neomoon-remote-link--done
                        proc (cons nil (if (process-get proc 'sent) "the gateway did not answer in time"
                                         "cannot connect to the gateway (TLS or network)"))))
            seconds (list 'neomoon-remote-link proc)))

(defun neomoon-remote-link--http (method path body seconds callback &optional progress)
  "Send METHOD PATH (and BODY) to the gateway.
SECONDS and CALLBACK are as for `neomoon-remote-link-request-function'.
PROGRESS, if given, is called with the bytes received so far on each chunk.
A connect that signals (no network at start) is a failed reply, later:
CALLBACK is always called, or the caller's state would wait for ever."
  (let ((got 0))
    (condition-case err
        (neomoon-remote-link--timeout
         (neomoon-remote-link--connect
          method path body
          (if progress
              (lambda (p s)
                (neomoon-remote-link--chunks p s)
                (funcall progress (setq got (+ got (length s)))))
            #'neomoon-remote-link--chunks)
          callback)
         seconds)
      (error (let ((why (format "cannot connect to the gateway: %s" (error-message-string err))))
               (neomoon-defer (lambda () (funcall callback (cons nil why)))))))))

;;; A stream

(defvar neomoon-remote-link-mux-retry 600
  "Seconds after a gateway without a channel before the client asks again.
A wake or a network change asks at once.")

(defvar neomoon-remote-link-stream-function #'neomoon-remote-link--stream
  "Called with (PATH ON-LINE ON-END): GET PATH and keep the connection.
ON-LINE gets each line of a 200 body, ON-END (CODE WHY) the end: CODE is the
HTTP status when there was an answer, else nil.  It returns a function that
closes the stream without calling ON-END.")

(defvar neomoon-remote-link--batch nil
  "Non-nil while a chunk's lines are handed on; `fed' once one awaits a flush.")

(defun neomoon-remote-link--stream-lines (p s)
  "Hand ON-LINE of P each whole line in what it has so far plus S.
A chunk without a newline is only kept: a long line is joined once."
  (if (not (string-search "\n" s))
      (process-put p 'buf (cons s (process-get p 'buf)))
    (let ((parts (split-string (apply #'concat (nreverse (cons s (process-get p 'buf))))
                               "\n")))
      (process-put p 'buf (list (car (last parts))))
      (let ((neomoon-remote-link--batch t))
        (dolist (l (butlast parts))
          (unless (string-empty-p l)
            (funcall (process-get p 'on-line) (decode-coding-string l 'utf-8))))
        (when (eq neomoon-remote-link--batch 'fed) (neomoon-state-flush))))))

(defun neomoon-remote-link--stream-filter (p s)
  "The filter of a stream: read the status line once, then lines of a 200."
  (if (process-get p 'code)
      (when (eql (process-get p 'code) 200) (neomoon-remote-link--stream-lines p s))
    (let* ((acc (concat (process-get p 'head) s))
           (code (and (string-match "\\`HTTP/[0-9.]+ \\([0-9]+\\)" acc)
                      (string-to-number (match-string 1 acc))))
           (end (string-match "\r?\n\r?\n" acc))
           (from (and end (match-end 0))))
      (if (null end) (process-put p 'head acc)
        (process-put p 'code (or code 0))
        (process-put p 'head nil)
        (when (eql code 200) (neomoon-remote-link--stream-lines p (substring acc from))))))
  (when (and (not (process-get p 'done)) (eql (process-get p 'code) 200))
    (neomoon-remote-link--timeout p neomoon-remote-link-mux-idle)))

(defun neomoon-remote-link--stream (path on-line on-end)
  "The default `neomoon-remote-link-stream-function': a GET kept open."
  (let (proc)
    (setq proc (neomoon-remote-link--connect
                "GET" path nil #'neomoon-remote-link--stream-filter
                (lambda (reply)
                  (let ((code (process-get proc 'code)))
                    (funcall on-end (and code (> code 0) code)
                             (cond ((null code) (cdr reply))
                                   ((eql code 200) "the gateway closed the channel")
                                   (t (format "the gateway answered %s" code))))))))
    (process-put proc 'on-line on-line)
    (neomoon-remote-link--timeout proc 20)
    (lambda ()
      (unless (process-get proc 'done)
        (process-put proc 'done t)
        (neomoon-sched-cancel (list 'neomoon-remote-link proc))
        (set-process-sentinel proc #'ignore)
        (delete-process proc)))))

;;; The one channel
;;
;; With `neomoon-remote-link-mux' every connection the shim opens is a subscription
;; on one stream instead of a poll of its own.  The gateway's first line is
;; its hello with the id of the channel; what the client says goes to
;; `mux/up?s=ID' in batches.  A subscription carries the cursor the replica
;; holds, so a channel that ends is a resume for each document: the shim's own
;; backoff (1 to 30 s) opens every connection again and the first one opens the
;; stream.  A gateway that answers 400 or 404, or says nothing in 15 s (a proxy
;; that holds the stream back), is followed per document as before.

(cl-defstruct (neomoon-remote-link--chan (:constructor neomoon-remote-link--chan-make))
  closer sid subs acks queue)

(defvar neomoon-remote-link--chan nil "The open channel, or nil.")
(defvar neomoon-remote-link--muxed (make-hash-table :test #'eq)
  "The connections that are subscriptions of the channel.")
(defvar neomoon-remote-link--mux-off nil "When the gateway turned out to have no channel, or nil.")
(defvar neomoon-remote-link--roles :none "The roles the gateway last pushed.")
(defvar neomoon-remote-link-push-functions nil
  "Called with (TYPE VALUE) for what the gateway pushes beside documents.
TYPE is \"roles\" (a list of names), \"bundle\" (the version), \"upgrade\" or
\"check\" (nil).")

(defun neomoon-remote-link-mux-p ()
  "Non-nil while the channel is up."
  (and neomoon-remote-link--chan (neomoon-remote-link--chan-sid neomoon-remote-link--chan) t))

(defun neomoon-remote-link--mux-usable-p ()
  "Non-nil when connections should subscribe on the channel."
  (and neomoon-remote-link-mux
       (or (null neomoon-remote-link--mux-off)
           (> (- (float-time) neomoon-remote-link--mux-off) neomoon-remote-link-mux-retry))))

(defun neomoon-remote-link--mux-flush ()
  "Post the queued frames in one request."
  (let ((chan neomoon-remote-link--chan))
    (when (and chan (neomoon-remote-link--chan-sid chan) (neomoon-remote-link--chan-queue chan))
      (let ((frames (nreverse (neomoon-remote-link--chan-queue chan))))
        (setf (neomoon-remote-link--chan-queue chan) nil)
        (neomoon-remote-link--request
         "POST" (format "mux/up?s=%s" (neomoon-remote-link--chan-sid chan))
         (json-serialize `((frames . ,(vconcat frames)))) neomoon-remote-link-op-wait
         (lambda (reply)
           (unless (eql (car reply) 200)
             (neomoon-remote-link--mux-ended
              chan nil (if (car reply) (format "the gateway answered %s to the channel" (car reply))
                         (cdr reply))))))))))

(defun neomoon-remote-link--mux-queue (frame)
  "Say FRAME to the gateway with the others of this moment."
  (when neomoon-remote-link--chan
    (push frame (neomoon-remote-link--chan-queue neomoon-remote-link--chan))
    (when (neomoon-remote-link--chan-sid neomoon-remote-link--chan)
      (neomoon-defer #'neomoon-remote-link--mux-flush 0.02 'neomoon-remote-link-mux-flush))))

(defconst neomoon-remote-link--doc-re
  "\\`{\"doc\":\"\\([^\"]+\\)\",\"epoch\":\"[^\"]*\",\"seq\":[0-9]+,\"line\":"
  "The head of a document's frame; the owner's line is the rest but the last brace.")

(defun neomoon-remote-link--mux-line (chan line)
  "Take LINE, one frame of the gateway, for CHAN."
  (if (string-match neomoon-remote-link--doc-re line)
      (let ((conn (gethash (match-string 1 line) (neomoon-remote-link--chan-subs chan)))
            (from (match-end 0)))
        (when conn
          (let ((owner (substring line from (1- (length line)))))
            (cond ((not neomoon-remote-link--batch) (neomoon-shim-feed conn (concat owner "\n")))
                  ((neomoon-shim--conn-off conn))
                  ;; the chunk's end flushes once for all its frames
                  (t (neomoon-shim-line conn owner) (setq neomoon-remote-link--batch 'fed))))))
    (let* ((msg (condition-case nil (neomoon-state-decode line) (error nil)))
           (type (and (consp msg) (alist-get 'type msg))))
      (pcase type
        ("hello" (setf (neomoon-remote-link--chan-sid chan) (alist-get 'sid msg))
         (neomoon-sched-cancel 'neomoon-remote-link-mux-hello)
         (neomoon-remote-link--mux-flush))
        ("ack" (let ((conn (gethash (alist-get 'id msg) (neomoon-remote-link--chan-acks chan))))
                 (remhash (alist-get 'id msg) (neomoon-remote-link--chan-acks chan))
                 (when conn (neomoon-shim-feed conn (concat line "\n")))))
        ("lost" (let ((conn (gethash (alist-get 'doc msg) (neomoon-remote-link--chan-subs chan))))
                  (when conn
                    (let ((why (or (alist-get 'why msg) "the owner closed")))
                      ;; a document with no owner is its own state; the link is fine
                      (if (eq (alist-get 'absent msg) t)
                          (neomoon-shim-absent conn why)
                        (neomoon-shim-lost conn why))))))
        ("roles" (setq neomoon-remote-link--roles (alist-get 'roles msg))
         (run-hook-with-args 'neomoon-remote-link-push-functions "roles" neomoon-remote-link--roles))
        ((or "bundle" "upgrade" "check")
         (run-hook-with-args 'neomoon-remote-link-push-functions type (alist-get 'version msg)))))))

(defun neomoon-remote-link--mux-ended (chan code why)
  "CHAN is over: CODE its HTTP status or nil, WHY the reason.
A gateway without a channel (or one that holds it back) sends the
connections to their per-document polls; any other end is a loss for each,
which the shim answers with its backoff and a resume."
  (when (eq chan neomoon-remote-link--chan)
    (setq neomoon-remote-link--chan nil)
    (neomoon-sched-cancel 'neomoon-remote-link-mux-hello)
    (neomoon-sched-cancel 'neomoon-remote-link-mux-flush)
    (when (neomoon-remote-link--chan-closer chan) (funcall (neomoon-remote-link--chan-closer chan)))
    (let ((conns (hash-table-keys neomoon-remote-link--muxed))
          (none (or (memq code '(400 404 405 501)) (eq code 'silent))))
      (when none (setq neomoon-remote-link--mux-off (float-time)))
      (dolist (conn conns)
        (neomoon-shim-lost conn (cond (none "no channel on the gateway: following each document")
                                 ((memq code '(401 403)) (neomoon-remote-link--reason code ""))
                                 (t (or why "the channel to the gateway closed"))))))))

(defun neomoon-remote-link--mux-ensure ()
  "Open the channel unless it is open."
  (unless neomoon-remote-link--chan
    (let ((chan (neomoon-remote-link--chan-make :subs (make-hash-table :test #'equal)
                                          :acks (make-hash-table :test #'equal))))
      (setq neomoon-remote-link--chan chan)
      (neomoon-defer (lambda () (neomoon-remote-link--mux-ended chan 'silent "no hello"))
                15 'neomoon-remote-link-mux-hello)
      (condition-case err
          (setf (neomoon-remote-link--chan-closer chan)
                (funcall neomoon-remote-link-stream-function "mux?caps=mux&v=1"
                         (lambda (line) (when (eq chan neomoon-remote-link--chan)
                                          (neomoon-remote-link--mux-line chan line)))
                         (lambda (code why) (neomoon-remote-link--mux-ended chan code why))))
        (error (let ((why (error-message-string err)))
                 (neomoon-defer (lambda () (neomoon-remote-link--mux-ended chan nil why)))))))))

(defun neomoon-remote-link--mux-reset ()
  "Drop the channel without a word, and forget that the gateway had none."
  (setq neomoon-remote-link--mux-off nil)
  (when-let* ((chan neomoon-remote-link--chan))
    (setq neomoon-remote-link--chan nil)
    (neomoon-sched-cancel 'neomoon-remote-link-mux-hello)
    (neomoon-sched-cancel 'neomoon-remote-link-mux-flush)
    (when (neomoon-remote-link--chan-closer chan) (funcall (neomoon-remote-link--chan-closer chan)))))

(defun neomoon-remote-link--mux-forget (conn)
  "CONN no longer follows: leave its document and its ops' acks."
  (when (gethash conn neomoon-remote-link--muxed)
    (remhash conn neomoon-remote-link--muxed)
    (when-let* ((chan neomoon-remote-link--chan))
      (maphash (lambda (doc c)
                 (when (eq c conn)
                   (remhash doc (neomoon-remote-link--chan-subs chan))
                   (neomoon-remote-link--mux-queue `((k . "unsub") (doc . ,doc)))))
               (neomoon-remote-link--chan-subs chan))
      (maphash (lambda (id c) (when (eq c conn) (remhash id (neomoon-remote-link--chan-acks chan))))
               (neomoon-remote-link--chan-acks chan)))))

(defun neomoon-remote-link--mux-send (conn op)
  "Say OP of CONN on the channel: hello and snapshot subscribe, an op is posted."
  (when-let* ((chan neomoon-remote-link--chan))
    (let ((name (alist-get 'op op)) (doc (neomoon-shim-key conn)))
      (if (member name '("hello" "snapshot"))
          (let ((since (and (equal name "hello") (alist-get 'since op)))
                (window (alist-get 'window op)))
            (puthash doc conn (neomoon-remote-link--chan-subs chan))
            (neomoon-remote-link--mux-queue
             `((k . "sub") (doc . ,doc) (kinds . ,(string-join (neomoon-shim-kinds) ","))
               (schema . ,neomoon-shim-schema) ,@(and since `((since . ,since)))
               ,@(and window `((window . ,window))))))
        (puthash (alist-get 'id op) conn (neomoon-remote-link--chan-acks chan))
        (neomoon-remote-link--mux-queue
         `((k . "op") (body . ((role . ,(neomoon-shim--conn-role conn)) ,@op))))))))

(defun neomoon-remote-link-act (action)
  "Send ACTION, an alist the gateway's /act takes, on the channel or by POST."
  (if (neomoon-remote-link-mux-p)
      (neomoon-remote-link--mux-queue `((k . "act") (body . ,action)))
    (neomoon-remote-link--request "POST" "act" (json-serialize action) 20 #'ignore)))

;;; Upload

(defun neomoon-remote-upload--reply (reply)
  "The (OK . PATH-OR-REASON) of REPLY, (CODE . TEXT) of POST /upload."
  (let* ((code (car reply)) (text (if (consp (cdr reply)) (cadr reply) (cdr reply)))
         (doc (and (eql code 200) (ignore-errors (json-parse-string text :object-type 'alist)))))
    (cond ((null code) (cons nil (format "cannot reach the gateway: %s" text)))
          ((eql code 413) (cons nil "the file is over the gateway's size cap"))
          ((and doc (stringp (alist-get 'path doc))) (cons t (alist-get 'path doc)))
          ((eql code 200) (cons nil "the gateway's answer names no path"))
          (t (cons nil (format "the gateway answered %s %s" code
                               (string-trim (substring text 0 (min 80 (length text))))))))))

(defun neomoon-remote-upload (file callback)
  "Upload FILE to the gateway as raw bytes; call CALLBACK with (OK . PATH).
PATH is the saved file at the gateway, or the reason when OK is nil."
  (let ((name (url-hexify-string (file-name-nondirectory (directory-file-name file)))) body)
    (condition-case err
        (setq body (string-to-unibyte
                    (let ((coding-system-for-read 'no-conversion)) (neomoon-source-text file))))
      (error (funcall callback (cons nil (error-message-string err)))))
    (when body
      (neomoon-remote-link--request
       "POST" (concat "upload?name=" name) body 120
       (lambda (reply) (funcall callback (neomoon-remote-upload--reply reply)))))))

;;; Waking up

(defvar neomoon-remote-link--signals nil "The D-Bus registrations of `neomoon-remote-link-watch-network'.")

(defun neomoon-remote-link-nudge (&rest _)
  "Open every link again now (the laptop woke, or the network changed).
Several signals in a second make one retry.  The channel is dropped first:
after a sleep it cannot be told from a live one."
  (neomoon-defer (lambda () (neomoon-remote-link--mux-reset)
              (dolist (role (neomoon-shim-roles))
                (neomoon-shim-retry role)))
            1 'neomoon-remote-link-nudge))

(defvar neomoon-remote-link-away-nudge 30
  "Seconds away after which a return to Emacs on Android opens the links again.
In the background the system lets the phone sleep and the channel goes quiet.")

(defvar neomoon-remote-link--away nil "When Emacs on Android lost the focus, or nil.")

(defun neomoon-remote-link--focus ()
  "Note when no frame has the focus; on a return after
`neomoon-remote-link-away-nudge' seconds away, nudge the links."
  (let ((focused (seq-some (lambda (f) (eq (frame-focus-state f) t)) (frame-list))))
    (cond ((not focused) (setq neomoon-remote-link--away (or neomoon-remote-link--away (float-time))))
          (neomoon-remote-link--away
           (when (> (- (float-time) neomoon-remote-link--away) neomoon-remote-link-away-nudge)
             (neomoon-remote-link-nudge))
           (setq neomoon-remote-link--away nil)))))

(defun neomoon-remote-link-watch-network ()
  "Retry at once on resume from sleep and on a network change.
Nothing is polled: the system bus calls `neomoon-remote-link-nudge'
(D-Bus); on Android, which has none, a return to the app does (the phone's)."
  (when (and (null neomoon-remote-link--signals) (fboundp 'dbus-register-signal)
             (not (eq system-type 'android)))
    (ignore-errors
      (push (dbus-register-signal :system "org.freedesktop.login1"
                                  "/org/freedesktop/login1"
                                  "org.freedesktop.login1.Manager" "PrepareForSleep"
                                  (lambda (going) (unless going (neomoon-remote-link-nudge))))
            neomoon-remote-link--signals)
      (push (dbus-register-signal :system "org.freedesktop.NetworkManager"
                                  "/org/freedesktop/NetworkManager"
                                  "org.freedesktop.NetworkManager" "StateChanged"
                                  (lambda (state) (when (>= state 50) (neomoon-remote-link-nudge))))
            neomoon-remote-link--signals))))

;;; The transport

(defun neomoon-remote-link--live-p (conn gen)
  "Non-nil while the poll numbered GEN is the current one of CONN."
  (let ((cell (gethash conn neomoon-remote-link--cells)))
    (and cell (not (car cell)) (= gen (cdr cell)))))

(defun neomoon-remote-link--reason (code text)
  "Why the gateway's answer CODE with TEXT ends a poll."
  (pcase code
    ((or 401 403) "the gateway refuses this device key; pair again")
    ((or 404 503) "the owner does not answer (it is down)")
    (_ (format "the gateway answered %s %s" code (string-trim (substring text 0 (min 80 (length text))))))))

(defun neomoon-remote-link--request (method path body seconds callback)
  "Call the request function; a request that cannot even start fails CALLBACK.
Without this a network that is down when a poll is renewed would signal
inside the previous poll's callback and end the loop for good."
  (if (and (equal method "GET") (equal path "roles") (listp neomoon-remote-link--roles)
           (neomoon-remote-link-mux-p))
      ;; the channel already pushes the roles: no request of their own
      (funcall callback (cons 200 (cons (json-serialize `((roles . ,(vconcat neomoon-remote-link--roles))))
                                        "")))
    (condition-case err
        (funcall neomoon-remote-link-request-function method path body seconds callback)
      (error (funcall callback (cons nil (error-message-string err)))))))

(defun neomoon-remote-link--poll (conn gen since &optional window)
  "Ask for the lines after SINCE (nil: a snapshot, of WINDOW turns if given).
GEN says which poll this is."
  (neomoon-remote-link--request "GET"
           (format "state/%s?wait=%d%s&kinds=%s&schema=%d%s" (neomoon-shim-key conn)
                   neomoon-remote-link-wait (if since (concat "&since=" since) "")
                   (string-join (neomoon-shim-kinds) ",") neomoon-shim-schema
                   (if window (format "&window=%d" window) ""))
           nil (+ neomoon-remote-link-wait 15)
           (lambda (reply)
             (when (neomoon-remote-link--live-p conn gen)
               (neomoon-remote-link--polled conn gen reply)))))

(defun neomoon-remote-link--polled (conn gen reply)
  "Take REPLY of the poll GEN of CONN: feed it and ask again, or give up."
  (let ((code (car reply)) (text (if (consp (cdr reply)) (cadr reply) (cdr reply))))
    (cond ((null code) (neomoon-shim-lost conn text))
          ((memq code '(200 204 502))
           (when (= code 200) (neomoon-shim-feed conn text))
           (cond ((= code 502) (neomoon-shim-lost conn "the owner reported an error"))
                 ((neomoon-remote-link--live-p conn gen)
                  (let ((meta (neomoon-state-meta (neomoon-shim-key conn))))
                    (neomoon-remote-link--poll
                     conn gen (and (plist-get meta :seq)
                                   (format "%s-%d" (plist-get meta :epoch) (plist-get meta :seq))))))))
          ((= code 404) (neomoon-shim-absent conn "the gateway has no such document (yet)"))
          (t (neomoon-shim-lost conn (neomoon-remote-link--reason code text))))))

(defun neomoon-remote-link--ack (conn id ok error)
  "Hand the shim the ack of op ID, as the owner would write it."
  (neomoon-shim-feed conn (concat (json-serialize `((type . "ack") (id . ,id) (ok . ,(or ok :false))
                                                 ,@(and error `((error . ,error)))))
                             "\n")))

(defun neomoon-remote-link--post (conn op)
  "POST OP for CONN's role; its ack, or a reason, goes to the shim."
  (let ((id (alist-get 'id op)))
    (neomoon-remote-link--request "POST" "op"
             (json-serialize (cons (cons 'role (neomoon-shim--conn-role conn)) op))
             neomoon-remote-link-op-wait
             (lambda (reply)
               (let* ((code (car reply)) (text (if (consp (cdr reply)) (cadr reply) (cdr reply)))
                      (ack (and code (ignore-errors (neomoon-state-decode text)))))
                 (cond ((null code) (neomoon-shim-lost conn text))
                       ((equal (alist-get 'type ack) "ack") (neomoon-shim-feed conn (concat text "\n")))
                       ((>= code 500) (neomoon-remote-link--ack conn id nil "disconnected"))
                       (t (neomoon-remote-link--ack conn id nil (neomoon-remote-link--reason code text)))))))))

(defconst neomoon-remote-link--acts '("say" "recreate" "live")
  "The ops that are gateway actions: the gateway answers each, once per id.")

(defun neomoon-remote-link--act (conn op)
  "Send OP of CONN as the gateway action it names, under the op's id.
A `say' is compose, a device's own way to a role (its Talk right, the role's
stream): a session socket keeps its input off (design/session-shim, decision
5), so a `say' sent as an op is refused there with `input disabled'.  The
gateway's answer, `done', is the op's ack."
  (let* ((id (alist-get 'id op)) (name (alist-get 'op op))
         (act `((id . ,id) (ts . ,(floor (float-time)))
                ,@(if (equal name "say")
                      `((kind . "compose")
                        (args . ((role . ,(neomoon-shim--conn-role conn)) (text . ,(alist-get 'text op)))))
                    `((kind . ,name) (args . ,(and (alist-get 'action op) `((action . ,(alist-get 'action op))))))))))
    (if-let* (((gethash conn neomoon-remote-link--muxed)) (chan neomoon-remote-link--chan))
        (progn (puthash id conn (neomoon-remote-link--chan-acks chan))
               (neomoon-remote-link--mux-queue `((k . "act") (body . ,act))))
      (neomoon-remote-link--request
       "POST" "act" (json-serialize act) neomoon-remote-link-op-wait
       (lambda (reply)
         (let* ((code (car reply)) (text (if (consp (cdr reply)) (cadr reply) (cdr reply)))
                (res (and code (ignore-errors (neomoon-state-decode text)))))
           (cond ((or (null code) (>= code 500)) (neomoon-remote-link--ack conn id nil "disconnected"))
                 ((eq (alist-get 'ok res) t) (neomoon-remote-link--ack conn id t nil))
                 (t (neomoon-remote-link--ack conn id nil (or (alist-get 'error res)
                                                         (neomoon-remote-link--reason code text)))))))))))

(defun neomoon-remote-link--send (conn op)
  "The shim's SEND: restart the poll for `hello' and `snapshot', a `say' is
a gateway action (`neomoon-remote-link--acts'), else POST OP."
  (let ((cell (gethash conn neomoon-remote-link--cells)) (name (alist-get 'op op)))
    (when cell
      (cond ((member name neomoon-remote-link--acts) (neomoon-remote-link--act conn op))
            ((gethash conn neomoon-remote-link--muxed) (neomoon-remote-link--mux-send conn op))
            ((member name '("hello" "snapshot"))
             (neomoon-remote-link--poll conn (cl-incf (cdr cell))
                                  (and (equal name "hello") (alist-get 'since op))
                                  (alist-get 'window op)))
            (t (neomoon-remote-link--post conn op))))))

(defun neomoon-remote-link--open (conn)
  "The shim's OPEN: a cell for CONN, and the function that stops it."
  (let ((cell (cons nil 0)))
    (puthash conn cell neomoon-remote-link--cells)
    (neomoon-remote-link-watch-network)
    (when (neomoon-remote-link--mux-usable-p)
      (puthash conn t neomoon-remote-link--muxed)
      (neomoon-remote-link--mux-ensure))
    (lambda ()
      (setcar cell t)
      (remhash conn neomoon-remote-link--cells)
      (neomoon-remote-link--mux-forget conn))))

(defun neomoon-remote-link--get (role what id callback)
  "FETCH of the remote transport: the gateway's GET WHAT (result or turn).
CALLBACK gets the answer's line, or nil."
  (neomoon-remote-link--request "GET" (format "%s?role=%s&id=%s" what (url-hexify-string role) (url-hexify-string id)) nil 30
           (lambda (reply)
             (funcall callback (and (eql (car reply) 200) (if (consp (cdr reply)) (cadr reply) (cdr reply)))))))

(neomoon-transport-register 'remote #'neomoon-remote-link--open #'neomoon-remote-link--send #'neomoon-remote-link--get)


;;;; Telemetry

(defvar neomoon-remote-telemetry--n 0 "Entries sent in this run, for their ids.")

(defun neomoon-remote-telemetry--type (kind)
  "The gateway's entry type for the signal KIND."
  (pcase kind ('error "error") ('slow-flush "hitch") (_ "warning")))

(defun neomoon-remote-telemetry-send (type text &optional sig)
  "Send one telemetry entry of TYPE with TEXT, and SIG for a signature."
  (when (and neomoon-remote-link-url neomoon-remote-link-key)
    (neomoon-remote-link-act
     `((id . ,(format "nmr-%x-%d" (floor (float-time)) (cl-incf neomoon-remote-telemetry--n)))
       (ts . ,(floor (float-time))) (kind . "telemetry")
       (args . ((type . ,type) (text . ,text) ,@(and sig `((sig . ,sig)))))))))

(defun neomoon-remote-telemetry--signal (rec)
  "Send the new signature REC, a record of `neomoon-heal'."
  (unless (let ((m (or (plist-get rec :message) "")))
            (or (string-suffix-p ": Quit" m) (string-suffix-p "Beginning of buffer" m)
                (string-suffix-p "End of buffer" m) (string-suffix-p "Beginning of line" m)
                (string-suffix-p "End of line" m) (string-match-p "Non-character input-event" m)))
    (neomoon-remote-telemetry-send (neomoon-remote-telemetry--type (plist-get rec :kind))
                          (format "neomoon-remote %s at %s: %s" (plist-get rec :kind)
                                  (plist-get rec :source) (plist-get rec :message))
                          (plist-get rec :id))))

(defvar nm-boot-version)
(defvar nm-apk-version-code)

(defun neomoon-remote-telemetry-status ()
  "Send this device's status snapshot: what runs and which version."
  (neomoon-remote-telemetry-send
   "status" (json-encode
             `((time . ,(format-time-string "%FT%TZ" nil t)) (emacs . ,emacs-version)
               (system . ,system-configuration)
               (android . ,(bound-and-true-p nm-apk-version-code))
               (live . ,(bound-and-true-p nm-boot-version)) (connected . t)
               (uptime . ,(emacs-uptime)) (frame . ,(format "%sx%s" (frame-width) (frame-height)))
               (screen . ,(neomoon-remote-telemetry--screen))))))

(defun neomoon-remote-telemetry--screen ()
  "The frame and its display: pixels, characters, the character cell, DPI and
the fold posture.  Emacs has no fold sensor: the posture is read from the
display's shape (near square: unfolded), so it says `aspect' as its source."
  (let* ((geo (or (ignore-errors (frame-monitor-attribute 'geometry))
                  (list 0 0 (display-pixel-width) (display-pixel-height))))
         (mm (or (ignore-errors (frame-monitor-attribute 'mm-size))
                 (list (display-mm-width) (display-mm-height))))
         (w (nth 2 geo)) (h (nth 3 geo)) (ratio (/ (float (max w h)) (max 1 (min w h)))))
    `((frame_px . [,(frame-pixel-width) ,(frame-pixel-height)])
      (frame_chars . [,(frame-width) ,(frame-height)])
      (char_px . [,(frame-char-width) ,(frame-char-height)])
      (display_px . [,w ,h])
      (display_mm . ,(and (car mm) (vconcat mm)))
      (dpi . ,(and (car mm) (> (car mm) 0) (round (/ (* w 25.4) (car mm)))))
      (posture . ,(cond ((not (eq system-type 'android)) "desktop")
                        ((< ratio 1.4) "unfolded") (t "folded")))
      (posture_source . "aspect"))))

(defun neomoon-remote-telemetry-started ()
  "Say that the client started, and how it is."
  (neomoon-remote-telemetry-send "startup" (format "neomoon-remote %s started on Emacs %s (%s)"
                                          (bound-and-true-p nm-boot-version)
                                          emacs-version system-type))
  (neomoon-remote-telemetry-status)
  ;; the link's push hook is not a core point: added here, once
  (add-hook 'neomoon-remote-link-push-functions #'neomoon-remote-telemetry--pushed))

(defun neomoon-remote-telemetry--pushed (type _value)
  "Answer the gateway's remote_check (a push of TYPE \"check\") with a status."
  (when (equal type "check") (neomoon-remote-telemetry-status)))

(neomoon-app remote-telemetry
  :points ((neomoon-heal-signal-functions . neomoon-remote-telemetry--signal)
           (neomoon-start-hook . neomoon-remote-telemetry-started)))


;;;; Speed test
;;
;; `neomoon-remote-speedtest' measures the link this device uses now: five
;; pings, a download and an upload through the gateway's /speed, then the
;; result is shown in *neomoon speedtest* and filed at /speed/log.  Which
;; link it measures is the one `neomoon-remote-link-url' names.

(defvar neomoon-remote-speedtest-labels '("lan" "iroh-lan" "iroh-5g" "vpn-5g")
  "The names a speed test may be filed under.")

(defun neomoon-remote-speedtest--say (text)
  "Show TEXT in the echo area, on the settings page and in *neomoon speedtest*."
  (message "speedtest: %s" text)
  (neomoon-ui-set "speed" `((text . ,text)))
  (with-current-buffer (get-buffer-create "*neomoon speedtest*")
    (goto-char (point-max))
    (insert text "\n")))

(defun neomoon-remote-speedtest--call (method path body done &optional progress)
  "Send METHOD PATH (and BODY); DONE gets the seconds taken and an error or nil.
The seconds count from the first byte received when PROGRESS is given."
  (let ((start (float-time)) first)
    (apply neomoon-remote-link-request-function method path body 120
           (lambda (reply)
             (funcall done (- (float-time) (or first start))
                      (and (not (eql (car reply) 200))
                           (neomoon-remote-link--reason (car reply) (format "%s" (cdr reply))))))
           (and progress
                (list (lambda (got) (unless first (setq first (float-time)))
                        (funcall progress got)))))))

(defun neomoon-remote-speedtest--mbps (bytes secs)
  "Megabits a second for BYTES moved in SECS."
  (/ (* 8.0 bytes) (max secs 1e-6) 1e6))

(defun neomoon-remote-speedtest--finish (label bytes res)
  "Show the alist RES of a test of LABEL and file it at the gateway."
  (let* ((u (url-generic-parse-url neomoon-remote-link-url))
         (rec `((label . ,label) (link . ,(format "%s:%s" (url-host u) (url-port u)))
                (bytes . ,bytes) ,@res)))
    (neomoon-remote-speedtest--say
     (format "%s: %s ms, down %s Mbps, up %s Mbps%s" label
             (if-let* ((v (alist-get 'latency_ms res))) (format "%.0f" v) "-")
             (if-let* ((v (alist-get 'down_mbps res))) (format "%.1f" v) "-")
             (if-let* ((v (alist-get 'up_mbps res))) (format "%.1f" v) "-")
             (if-let* ((e (append (alist-get 'errors res) nil)))
                 (concat "; " (string-join e "; ")) "")))
    (funcall neomoon-remote-link-request-function "POST" "speed/log"
             (encode-coding-string
              (json-serialize (mapcar (lambda (c) (cons (car c) (or (cdr c) :null))) rec)) 'utf-8)
             20
             (lambda (r) (unless (eql (car r) 200)
                           (neomoon-remote-speedtest--say "not filed at the gateway"))))))

;;;###autoload
(defun neomoon-remote-speedtest (label mb)
  "Measure this device's link to the gateway, labelled LABEL, with MB megabytes.
It does five pings, then a download and an upload of MB, and files the
result at the gateway (speed.jsonl of its directory)."
  (interactive (list (completing-read "Link: " neomoon-remote-speedtest-labels nil nil)
                     (read-number "Megabytes: " 50)))
  (let* ((bytes (* mb 1000000)) (pings nil) (res nil) (errs nil))
    (cl-labels
        ((fail (what err) (push (format "%s: %s" what err) errs))
         (ping (n)
           (neomoon-remote-speedtest--call
            "GET" "speed?bytes=0" nil
            (lambda (secs err)
              (if err (fail "ping" err) (push (* 1000 secs) pings))
              (if (and (not err) (< n 5)) (ping (1+ n)) (down)))))
         (down ()
           (let ((last -1))
             (neomoon-remote-speedtest--call
              "GET" (format "speed?bytes=%d" bytes) nil
              (lambda (secs err)
                (if err (fail "down" err)
                  (push (cons 'down_mbps (neomoon-remote-speedtest--mbps bytes secs)) res))
                (neomoon-remote-speedtest--say "uploading")
                (up))
              (lambda (got)
                (let ((pct (/ (* 100 got) (max bytes 1))))
                  (when (>= pct (+ last 10))
                    (setq last pct)
                    (message "speedtest: downloading %d%%" pct)))))))
         (up ()
           (neomoon-remote-speedtest--call
            "POST" "speed" (make-string bytes ?x)
            (lambda (secs err)
              (if err (fail "up" err)
                (push (cons 'up_mbps (neomoon-remote-speedtest--mbps bytes secs)) res))
              (neomoon-remote-speedtest--finish
               label bytes
               `((latency_ms . ,(and pings (nth (/ (length pings) 2) (sort (copy-sequence pings) #'<))))
                 (down_mbps . ,(alist-get 'down_mbps res)) (up_mbps . ,(alist-get 'up_mbps res))
                 (errors . ,(vconcat (nreverse errs)))))))))
      (neomoon-remote-speedtest--say (format "%s: pinging, then %d MB down and up" label mb))
      (neomoon-defer (lambda () (ping 1))))))

;; The phone has no M-x to spare: one tap on the settings page tests the link in use with
;; 10 MB, filed under the link's host (the iroh log says which path it took).
(defun neomoon-remote-speedtest-tap ()
  "Measure the link in use with 10 MB, labelled by its host."
  (interactive)
  (neomoon-remote-speedtest (or (url-host (url-generic-parse-url neomoon-remote-link-url)) "link") 10))

(defun neomoon-remote-speedtest--head ()
  "The settings page's speed test: the button and the last result."
  (concat (neomoon-widget-button "Speed test" 'secondary #'neomoon-remote-speedtest-tap)
          "  " (or (neomoon-get "ui/speed" 'text) "") "\n"))

(setf (alist-get "speed" neomoon-settings-heads nil nil #'equal) #'neomoon-remote-speedtest--head)

;;;; Update

(defun neomoon-remote-update--set (state &rest more)
  "Make STATE and the pairs MORE the document ui/update; the failure stays."
  (neomoon-ui-set "update" `((state . ,state) ,@more
                        ,@(and (not (assq 'failed more))
                               `((failed . ,(neomoon-get "ui/update" 'failed)))))))

(defun neomoon-remote-update--get (path then &optional fail progress)
  "Call THEN with the bytes of PATH at the gateway; a failure is the state.
With FAIL, a failure calls it with the message instead.  With PROGRESS,
the request function is given it as a sixth argument (bytes so far)."
  (apply neomoon-remote-link-request-function "GET" path nil (nm-boot-wait path)
           (lambda (reply)
             (let ((code (car reply))
                   (text (if (consp (cdr reply)) (cadr reply) (cdr reply))))
               (condition-case err
                   (if (eql code 200) (funcall then (encode-coding-string text 'utf-8 t))
                     (error "%s" (if code (format "the gateway answered %s %s" code
                                                  (string-trim (truncate-string-to-width text 80)))
                                   text)))
                 (error (if fail (funcall fail (error-message-string err))
                          (neomoon-remote-update--set "failed" (cons 'text (error-message-string err))))))))
           (and progress (list progress))))

(defun neomoon-remote-update--apply (text bytes)
  "Stage the version of the manifest TEXT with the fetched BYTES and run it."
  (let* ((version (nm-boot-stage text bytes)) (runs (nm-boot-switch version)))
    (neomoon-redraw)
    (neomoon-reload-snapshot)
    (if (not (equal runs version))
        (neomoon-remote-update--set "failed" (cons 'failed (cdr (nm-boot-failed))))
      (nm-boot-promote)
      (neomoon-remote-update--set "updated" '(failed)))))

;;; Runtime update
;;
;; The phone app (the Neomoon APK) ships `nm-apk', whose version code its
;; build wrote.  The gateway serves the newest APK the host built with a
;; manifest (`client/apk/manifest': version_code, sha256, size, url); a
;; higher code is a runtime update, drawn beside the bundle's version.  Its
;; Update button fetches the APK, checks the hash and opens it through an
;; intent, so the system's installer asks to install it.  The state is ui/apk.

(require 'nm-apk nil t)
(defvar nm-apk-version-code nil
  "The running APK's version code; nil when Emacs is not the Neomoon APK.")
(declare-function android-browse-url "androidfns.c" (url &optional send))

(defun neomoon-remote-update--apk-set (state &rest more)
  "Make STATE and the pairs MORE the document ui/apk."
  (neomoon-ui-set "apk" `((state . ,state) ,@more)))

(defun neomoon-remote-update--apk-manifest (bytes)
  "The APK manifest in BYTES as an alist, or an error."
  (let ((m (json-parse-string (decode-coding-string bytes 'utf-8) :object-type 'alist)))
    (unless (and (natnump (alist-get 'version_code m)) (stringp (alist-get 'sha256 m))
                 (stringp (alist-get 'url m)))
      (error "the gateway's APK manifest is incomplete"))
    m))

(defun neomoon-remote-update-apk-check (&optional then)
  "Ask the gateway for its APK's version code when this Emacs is the APK.
Then call THEN with no arguments, whatever the answer."
  (if (not nm-apk-version-code)
      (when then (funcall then))
    (funcall neomoon-remote-link-request-function "GET" "client/apk/manifest" nil 30
             (lambda (reply)
               (condition-case nil
                   (let ((m (and (eql (car reply) 200)
                                 (neomoon-remote-update--apk-manifest
                                  (encode-coding-string
                                   (if (consp (cdr reply)) (cadr reply) (cdr reply)) 'utf-8 t)))))
                     (if (and m (> (alist-get 'version_code m) nm-apk-version-code))
                         (neomoon-remote-update--apk-set "available" (cons 'manifest m))
                       (neomoon-remote-update--apk-set "current")))
                 ;; no APK served, or an unreadable manifest: nothing to offer
                 (error (neomoon-remote-update--apk-set "current")))
               (when then (funcall then))))))

(defun neomoon-remote-update--apk-open (m bytes)
  "Check BYTES against the manifest M, save them and open the installer."
  (unless (equal (secure-hash 'sha256 bytes) (alist-get 'sha256 m))
    (error "the APK does not match the gateway's manifest"))
  (let ((file (locate-user-emacs-file "nm-remote/neomoon.apk")))
    (neomoon-file-write file bytes nil 'no-conversion)
    (android-browse-url (concat "file://" (expand-file-name file)))
    (neomoon-remote-update--apk-set "installing" (cons 'manifest m))))

(defun neomoon-remote-update--apk-fail (m text)
  "Make the runtime update of manifest M failed with TEXT."
  (neomoon-remote-update--apk-set "failed" (cons 'manifest m) (cons 'text text)))

(defun neomoon-remote-update-apk-install (m)
  "Fetch the gateway's APK of manifest M and hand it to the installer."
  (neomoon-remote-update--set "runtime")
  (neomoon-remote-update--apk-set "fetching" (cons 'manifest m))
  (let ((nm-boot--limit 600)
        (t0 (float-time)) (last 0))     ; tens of MB, maybe over a relay
    (neomoon-remote-update--get
     (alist-get 'url m)
     (lambda (bytes)
       (condition-case err (neomoon-remote-update--apk-open m bytes)
         (error (neomoon-remote-update--apk-fail m (error-message-string err)))))
     (lambda (text) (neomoon-remote-update--apk-fail m text))
     (lambda (got)                      ; at most one redraw a second
       (when (>= (- (float-time) last) 1)
         (setq last (float-time))
         (neomoon-remote-update--apk-set
          "fetching" (cons 'manifest m) (cons 'received got)
          (cons 'seconds (round (- last t0)))))))))

(defun neomoon-remote-update--apk-fetching (doc)
  "The words of the fetch in DOC: bytes of the size, percent, seconds."
  (let ((got (alist-get 'received doc))
        (size (alist-get 'size (alist-get 'manifest doc))))
    (concat "  fetching the runtime"
            (when got
              (format " %d%s MB%s, %d s" (/ got 1000000)
                      (if (natnump size) (format " of %d" (/ size 1000000)) "")
                      (if (and (natnump size) (> size 0))
                          (format " (%d%%)" (min 100 (/ (* 100 got) size))) "")
                      (or (alist-get 'seconds doc) 0))))))

(defun neomoon-remote-update--apk-head ()
  "The runtime update's line on the settings page, or nil.
A head of its own, so each change of ui/apk (the fetch's progress) redraws it."
  (let* ((doc (neomoon-get "ui/apk")) (state (alist-get 'state doc)))
    (pcase state
      ("available" (concat "  " (propertize "runtime update available" 'face 'neomoon-pending)))
      ("fetching" (neomoon-remote-update--apk-fetching doc))
      ("installing" "  the installer has the runtime; tap Update to open it again")
      ("failed" (concat "  runtime update failed: " (alist-get 'text doc))))))

(defun neomoon-remote-update-check (&optional install)
  "Ask the gateway for its version and say what it is in ui/update.
With INSTALL a newer one is fetched and loaded; when INSTALL is `auto',
not the version that failed last.  The APK's version is asked first; with
INSTALL t a newer one is fetched and installed instead of the bundle."
  (neomoon-remote-update--set "checking")
  (neomoon-remote-update-apk-check
   (lambda ()
     (let ((m (alist-get 'manifest (neomoon-get "ui/apk"))))
       (if (and (eq install t) m (equal (neomoon-get "ui/apk" 'state) "available"))
           (neomoon-remote-update-apk-install m)
         (neomoon-remote-update--check-bundle install))))))

(defun neomoon-remote-update--check-bundle (install)
  "Ask for the bundle's version; INSTALL as in `neomoon-remote-update-check'."
  (neomoon-remote-update--get
   "client/bundle/manifest"
   (lambda (bytes)
     (let* ((manifest (nm-boot-manifest bytes)) (version (car manifest))
            (missing (nm-boot-missing manifest)))
       (cond ((equal version nm-boot-version) (neomoon-remote-update--set "current"))
             ((or (not install)
                  (and (eq install 'auto) (equal version (car (nm-boot-failed)))))
              (neomoon-remote-update--set "available" (cons 'gateway version)
                                    (cons 'files (length missing))))
             (t (neomoon-remote-update--set "updating" (cons 'gateway version))
                (if (null missing) (neomoon-remote-update--apply bytes nil)
                  (neomoon-remote-update--get
                   (concat "client/bundle?files=" (string-join missing ","))
                   (lambda (files) (neomoon-remote-update--apply bytes files))))))))))

(defun neomoon-remote-update--busy ()
  "What the update is doing now as words, or nil when it is idle."
  (cond ((equal (neomoon-get "ui/apk" 'state) "fetching")
         (string-trim (neomoon-remote-update--apk-fetching (neomoon-get "ui/apk"))))
        ((equal (neomoon-get "ui/update" 'state) "checking") "asking the gateway")
        ((equal (neomoon-get "ui/update" 'state) "updating")
         (format "loading version %s" (neomoon-get "ui/update" 'gateway)))))

(defun neomoon-remote-update ()
  "Install the gateway's runtime or bundle when newer than the one running.
A tap while an update runs says what it is doing."
  (interactive)
  (let ((busy (neomoon-remote-update--busy)))
    (if busy (message "Update: already %s" busy)
      (neomoon-remote-update-check t))))

(defun neomoon-remote-update-head ()
  "The top of the settings page: the version, the update's state, the buttons."
  (let* ((doc (neomoon-get "ui/update")) (state (alist-get 'state doc))
         (failed (alist-get 'failed doc)))
    (concat
     (propertize (format "Neomoon %s" (or nm-boot-version "(not started by nm-boot)"))
                 'face 'neomoon-title)
     "  "
     (pcase state
       ("checking" "asking the gateway")
       ("current" "up to date")
       ("available" (format "version %s is there (%d files differ)"
                            (alist-get 'gateway doc) (alist-get 'files doc)))
       ("updating" (format "loading version %s" (alist-get 'gateway doc)))
       ("updated" "updated")
       ("runtime" "")
       ("failed" (or (alist-get 'text doc) "the update failed"))
       (_ "not checked"))
     "\n"
     (and failed (propertize (concat failed "\n") 'face 'neomoon-pending))
     (neomoon-widget-button "Update" 'primary #'neomoon-remote-update)
     (and nm-boot-leave-hook
          (concat "  " (neomoon-widget-button "Use the old client" 'secondary #'nm-boot-leave
                                         :confirm t)))
     "\n")))

;;; Which tree

(defun neomoon-remote-tree-refresh ()
  "Read the device's tree (stable or dev) from the gateway into ui/tree."
  (neomoon-remote-update--get
   "client/bundle/tree"
   (lambda (bytes)
     (neomoon-ui-set "tree" (json-parse-string bytes :object-type 'alist :null-object nil)))
   (lambda (msg) (neomoon-ui-set "tree" `((tree . "unknown") (text . ,msg))))))

(defun neomoon-remote-tree-set (tree)
  "Ask the gateway to serve this device TREE (\"stable\" or \"dev\"), then update."
  (funcall neomoon-remote-link-request-function "POST" "client/bundle/tree"
           (encode-coding-string (json-serialize `((tree . ,tree))) 'utf-8) 20
           (lambda (r)
             (if (not (eql (car r) 200))
                 (neomoon-ui-set "tree" `((tree . "unknown") (text . "the gateway refused the tree")))
               (neomoon-ui-set "tree" `((tree . ,tree)))
               (neomoon-remote-update-check t)))))

(defun neomoon-remote-tree-head ()
  "The settings page's Stable and Dev buttons, the running tree marked."
  (let ((now (neomoon-get "ui/tree" 'tree)))
    (concat
     (propertize "Elisp tree" 'face 'neomoon-title) "  "
     (neomoon-widget-button "Stable" (if (equal now "stable") 'primary 'secondary)
                            (lambda () (neomoon-remote-tree-set "stable")))
     "  "
     (neomoon-widget-button "Dev" (if (equal now "dev") 'primary 'secondary)
                            (lambda () (neomoon-remote-tree-set "dev")))
     (and (equal now "unknown") (concat "  " (or (neomoon-get "ui/tree" 'text) "")))
     "\n")))

(setf (alist-get "tree" neomoon-settings-heads nil nil #'equal) #'neomoon-remote-tree-head)

;;; How this device reaches the host

(defun neomoon-remote-path-refresh ()
  "Ask the gateway how this device reaches the host into ui/path.
The answer is its path (direct, relay or lan), address and round-trip time."
  (neomoon-remote-update--get
   "client/path"
   (lambda (bytes)
     (neomoon-ui-set "path" (json-parse-string bytes :object-type 'alist :null-object nil)))
   (lambda (msg) (neomoon-ui-set "path" `((path . "unknown") (text . ,msg))))))

(defun neomoon-remote-path-head ()
  "The settings page's connection path, with its own Refresh button."
  (let* ((path (neomoon-get "ui/path" 'path))
         (addr (replace-regexp-in-string
                "\\`\\(?:ip\\|relay\\):\\(?:https?://\\)?\\|[/.]*\\'" ""
                (or (neomoon-get "ui/path" 'addr) "")))
         (rtt (neomoon-get "ui/path" 'rtt_ms)))
    (concat
     (propertize "Path:" 'face 'neomoon-title) " "
     (cond ((null path) "not asked")
           ((equal path "unknown") (or (neomoon-get "ui/path" 'text) "unknown"))
           (t (string-join (delq nil (list (string-join (delq nil (list path (and (> (length addr) 0) addr))) " ")
                                           (and rtt (format "%d ms" rtt))))
                           " · ")))
     "  " (neomoon-widget-button "Refresh" 'secondary #'neomoon-remote-path-refresh)
     "\n")))

(setf (alist-get "path" neomoon-settings-heads nil nil #'equal) #'neomoon-remote-path-head)

(setf (alist-get "apk" neomoon-settings-heads nil nil #'equal) #'neomoon-remote-update--apk-head)
(setf (alist-get "update" neomoon-settings-heads nil nil #'equal) #'neomoon-remote-update-head)

(defun neomoon-remote-update-start ()
  "Show a failure kept from an earlier run and ask the gateway once.
Only on the remote transport: this file is loaded on a device whatever it runs."
  (when (eq neomoon-transport 'remote)
    (neomoon-remote-update--set "start" (cons 'failed (cdr (nm-boot-failed))))
    (neomoon-remote-tree-refresh)
    (neomoon-remote-path-refresh)
    (neomoon-remote-update-check (and neomoon-remote-update-auto 'auto))
    (neomoon-remote-update-live-start)))

;;; Live update
;;
;; While the client runs it asks the gateway for its version (a few bytes,
;; `GET client/bundle/version', which holds the answer up to
;; `neomoon-remote-update-live-wait' seconds while nothing differs) and, when it
;; is not the running one or an upgrade command waits, fetches the new bundle
;; in the background and has `nm-boot-live' load the changed files.
;;
;; A version that drops a file of the running one (a rename does) cannot be
;; loaded into it: the old definitions and hooks stay, and the new file's would
;; double them.  Such a version is not loaded live: the client restarts, and
;; `nm-boot' starts the version the gateway serves, whole.

(defvar neomoon-remote-update-restart-function #'neomoon-remote-update--restart
  "Called with no arguments when an update needs a new Emacs.")

(defun neomoon-remote-update--restart ()
  "Restart Emacs; where it cannot, say that the update waits for one."
  (if (fboundp 'restart-emacs) (restart-emacs)
    (neomoon-remote-update--set "failed" (cons 'text "restart Emacs to finish the update"))))

(defun neomoon-remote-update--dropped (manifest)
  "The files of the running version that the version of MANIFEST no longer has."
  (when-let* ((old (and nm-boot-version
                        (nm-boot--read (nm-boot--file "versions" nm-boot-version "manifest")))))
    (seq-difference (mapcar #'cadr (cdr (nm-boot-manifest old))) (mapcar #'cadr (cdr manifest)))))

(defun neomoon-remote-update--restart-for (manifest dropped)
  "Say that the version of MANIFEST, which drops DROPPED, needs a restart; restart."
  (funcall nm-boot-report-function "upgrade"
           (format "live update to %s needs a restart: %s dropped"
                   (car manifest) (string-join dropped ", ")))
  (funcall neomoon-remote-update-restart-function))

(defun neomoon-remote-update--live-answer (lines)
  "Act on the gateway's LINES: its version, then `upgrade' when one is asked for."
  (when (or (not (equal (car lines) nm-boot-version)) (member "upgrade" lines))
    (neomoon-remote-update--get
     "client/bundle/manifest"
     (lambda (bytes)
       (let* ((manifest (nm-boot-manifest bytes)) (missing (nm-boot-missing manifest))
              (dropped (neomoon-remote-update--dropped manifest)))
         (cond ((equal (car manifest) nm-boot-version))
               (dropped (neomoon-remote-update--restart-for manifest dropped))
               ((null missing) (nm-boot-live bytes nil))
               (t (neomoon-remote-update--get
                   (concat "client/bundle?files=" (string-join missing ","))
                   (lambda (files) (nm-boot-live bytes files))))))))))

;; The jump into the neomoon- names.  A laptop that runs the tree before them
;; asks nm-boot-live to load this file beside the old ones, whose hooks and
;; definitions stay; it cannot know the rule above.  The old features still
;; there are the sign: restart, once the load is over.  Goes with the nm- aliases.
(when (featurep 'nm-remote-link)
  (neomoon-defer (lambda () (funcall neomoon-remote-update-restart-function))
            2 'neomoon-remote-restart))

(defun neomoon-remote-update--pushed (type version)
  "Act on what the link's one channel pushes: a bundle VERSION, or an upgrade."
  (when (and neomoon-remote-update-live nm-boot-version (member type '("bundle" "upgrade")))
    (neomoon-remote-update--live-answer
     (if (equal type "upgrade") (list nm-boot-version "upgrade") (list version)))))

(defun neomoon-remote-update-live-poll ()
  "Ask the gateway for its version once and ask again later while live is on.
While the link's channel is up the gateway pushes versions, so nothing is asked."
  (when (and neomoon-remote-update-live nm-boot-version)
    (if (neomoon-remote-link-mux-p)
        (neomoon-defer #'neomoon-remote-update-live-poll neomoon-remote-update-live-every 'neomoon-remote-update-live)
      (funcall neomoon-remote-link-request-function
               "GET" (format "client/bundle/version?wait=%d&have=%s"
                             neomoon-remote-update-live-wait nm-boot-version)
               nil (+ 15 neomoon-remote-update-live-wait)
               (lambda (reply)
                 (let ((ok (eql (car reply) 200)))
                   (when ok
                     (condition-case err
                         (neomoon-remote-update--live-answer
                          (split-string (if (consp (cdr reply)) (cadr reply) (cdr reply)) "\n" t))
                       (error (message "neomoon-remote-update: %s" (error-message-string err)))))
                   (neomoon-defer #'neomoon-remote-update-live-poll
                             (if ok 1 neomoon-remote-update-live-every) 'neomoon-remote-update-live)))))))

(defun neomoon-remote-update-live-stop (&rest _)
  "Stop checking; runs at `neomoon-stop-hook'."
  (neomoon-sched-cancel 'neomoon-remote-update-live)
  (remove-hook 'neomoon-remote-link-push-functions #'neomoon-remote-update--pushed)
  (remove-hook 'neomoon-stop-hook #'neomoon-remote-update-live-stop))

(defun neomoon-remote-update-live-start ()
  "Begin the live checks when `neomoon-remote-update-live' is on."
  (when neomoon-remote-update-live
    (add-hook 'neomoon-remote-link-push-functions #'neomoon-remote-update--pushed)
    (add-hook 'neomoon-stop-hook #'neomoon-remote-update-live-stop)
    (neomoon-defer #'neomoon-remote-update-live-poll neomoon-remote-update-live-every 'neomoon-remote-update-live)))

(neomoon-app remote-update :points ((neomoon-start-hook . neomoon-remote-update-start)))


;;;; The client

;;; Taking the frame over from the old client
;;
;; Android's Emacs has one frame, so beside the old client (`claude-remote*',
;; `claude-phone*') the new one shares its windows.  The old client re-lays
;; the frame on every resize and window change, and two layouts make
;; duplicate windows.  `neomoon-remote' therefore saves the window configuration,
;; takes the old re-layout functions off their hooks and cancels every job of
;; the old client's scheduler; `neomoon-stop' puts the hooks and windows back
;; and calls `claude-remote-home', which arms its jobs again.  Both trees name
;; their scheduler `neomoon-sched', and the new one, loaded last, has its own
;; table: the old jobs are only in `neomoon-sched--timers', where the new
;; `neomoon-sched-cancel' does not look (12-13: the old home redrew the frame
;; every 5 s and the transcript never showed).
;; Only what is present is touched, so a device without the old client does
;; nothing here.  A second `neomoon-remote' keeps the first save.

(defconst neomoon-remote--old-hooks
  '((window-size-change-functions
     claude-transcript--resized neomoon-layout--size-change neomoon-dock--update)
    (window-configuration-change-hook
     neomoon-layout--changed claude-remote--close-pills)
    (window-buffer-change-functions neomoon-dock--update)
    (neomoon-stage-shown-hook claude-remote-home-soon)
    (claude-remote-connected-hook claude-remote-home-draw))
  "The old client's hooks that lay the frame out: (HOOK FUNCTION...).")

(defvar neomoon-sched--timers)

(defvar neomoon-remote--saved nil
  "The old client's state while neomoon-remote has the frame: nil or a plist.
:config is the window configuration, :hooks the (HOOK . FUNCTION) removed.")

(defun neomoon-remote--suspend ()
  "Save the frame's windows and silence the old client's layout."
  (unless neomoon-remote--saved
    (let (removed)
      (pcase-dolist (`(,hook . ,functions) neomoon-remote--old-hooks)
        (dolist (function functions)
          (when (and (boundp hook) (memq function (symbol-value hook)))
            (remove-hook hook function)
            (push (cons hook function) removed))))
      (when (boundp 'neomoon-sched--timers)
        (maphash (lambda (_ timer) (when (timerp timer) (cancel-timer timer))) neomoon-sched--timers)
        (clrhash neomoon-sched--timers))
      (setq neomoon-remote--saved
            (list :config (current-window-configuration) :hooks removed))
      (delete-other-windows)
      (add-hook 'neomoon-stop-hook #'neomoon-remote--resume))))

(defun neomoon-remote--resume (&rest _)
  "Give the frame back to the old client; runs at `neomoon-stop-hook'."
  (when-let* ((saved neomoon-remote--saved))
    (setq neomoon-remote--saved nil)
    (remove-hook 'neomoon-stop-hook #'neomoon-remote--resume)
    (pcase-dolist (`(,hook . ,function) (plist-get saved :hooks))
      (add-hook hook function))
    (set-window-configuration (plist-get saved :config))
    (when (fboundp 'claude-remote-home) (claude-remote-home))))

;;; The roles that run
;;
;; The desktop is told its roles (`NM_ROLES').  A remote client asks the
;; gateway (`GET /roles': the roles whose session owner answers) at start and
;; every `neomoon-remote-roles-every' seconds, and follows session/<role> for those
;; only, the manager always: no polling of dead roles.

;;; Starting offline
;;
;; The last state of every followed document is kept in `neomoon-remote-dir'
;; (cache/), written when the editor is idle.  It is loaded before the
;; first answer can come, with :stale in its meta: a gateway that does not
;; answer leaves the views drawn from it, the strip says so beside the
;; link's own "link down", and the pending messages wait in ui/ops (neomoon-op)
;; until the link is live.  The first snapshot replaces the document and
;; its meta, which ends the stale mark.

(defvar neomoon-remote--cached nil "The keys whose last state is kept on the device.")

(defun neomoon-remote--cache-file (key)
  "The file that keeps the last state of the document KEY."
  (expand-file-name (format "cache/%s.eld" (string-replace "/" "-" key))
                    neomoon-remote-dir))

(defun neomoon-remote--cache (keys)
  "Load the kept state of KEYS, marked stale, and keep it from now on."
  (dolist (key keys)
    (unless (member key neomoon-remote--cached)
      (push key neomoon-remote--cached)
      (neomoon-state-persist key (neomoon-remote--cache-file key) t '(:stale t))))
  (neomoon-state-flush))

(defun neomoon-remote-stale-p (key)
  "Non-nil while the document KEY is the kept state, not the owner's."
  (plist-get (neomoon-state-meta key) :stale))

(defun neomoon-remote--stale-strip ()
  "The strip's piece for the documents drawn from the kept state."
  (when-let* ((keys (seq-filter #'neomoon-remote-stale-p (reverse neomoon-remote--cached))))
    (propertize (format " stale, from the last start: %s " (string-join keys ", "))
                'face 'neomoon-pending)))

(defvar neomoon-board-roles)
(defvar neomoon-inbox-manager)

(defun neomoon-remote--roles-sync (found)
  "Follow exactly the manager and FOUND, a list of role names."
  (let ((want (seq-uniq (cons "manager" (seq-filter #'stringp found)))))
    (dolist (role (seq-difference neomoon-roles want #'equal))
      (neomoon-shim-disconnect role))
    (dolist (role (seq-difference want neomoon-roles #'equal))
      (neomoon-remote--cache (list (concat "session/" role)))
      (neomoon-shim-connect role))
    (setq neomoon-roles (append (seq-intersection neomoon-roles want #'equal)
                           (seq-difference want neomoon-roles #'equal))
          neomoon-board-roles neomoon-roles)))

(defun neomoon-remote--roles-ask ()
  "Ask the gateway for the roles that run, follow them and ask again later."
  (neomoon-remote-link--request
   "GET" "roles" nil 15
   (lambda (reply)
     (when-let* (((eq (car reply) 200))
                 (text (if (consp (cdr reply)) (cadr reply) (cdr reply)))
                 (doc (ignore-errors (json-parse-string text :object-type 'alist))))
       (neomoon-remote--roles-sync (append (alist-get 'roles doc) nil)))
     (neomoon-defer #'neomoon-remote--roles-ask neomoon-remote-roles-every 'neomoon-remote-roles))))

(defun neomoon-remote--roles-stop (&rest _)
  "Stop asking for roles; runs at `neomoon-stop-hook'."
  (neomoon-sched-cancel 'neomoon-remote-roles)
  (remove-hook 'neomoon-stop-hook #'neomoon-remote--roles-stop))

;;;###autoload
;; The desktop gets Evil from its init (`neomoon-evil'); a laptop client has no
;; such init, so the gateway serves evil and goto-chg (`clientDeps') and the
;; client turns Evil on itself, then rebinds the SPC leader for Evil's states.
(defvar evil-want-keybinding)
(defvar evil-want-integration)
(defvar evil-undo-system)
(defvar evil-want-C-u-scroll)
(declare-function evil-mode "evil-core")

(defun neomoon-remote--evil ()
  "Turn Evil on as the desktop has it when the bundle brought it; else nil."
  (when (locate-library "evil")
    (setq evil-want-keybinding nil
          evil-want-integration t
          evil-undo-system 'undo-redo
          evil-want-C-u-scroll t)
    (require 'evil)
    (evil-mode 1)
    (neomoon-keys-bind)
    t))

;;; The host's buttons
;;
;; The old phone's Recreate and Live on Status, as a head of the settings
;; page: gateway actions the host takes from a device that is not read-only.
;; Each is an op (`neomoon-op-send') of the first role's link, shown at its
;; button: pending, or refused with the gateway's message.

(defun neomoon-remote--host-button (label op action face &rest keys)
  "The button LABEL of FACE that sends the gateway action OP with ACTION."
  (let ((role (or (car neomoon-roles) "manager")))
    (apply #'neomoon-widget-op-button (concat "host " label) label face
           (lambda () (neomoon-op-send role `((op . ,op) ,@(and action `((action . ,action)))
                                              (place . ,(concat "host " label)))))
           keys)))

(defun neomoon-remote--host-head ()
  "The settings head of the host's actions."
  (concat (propertize "Host" 'face 'neomoon-title) "\n  "
          (neomoon-remote--host-button "Recreate" "recreate" nil 'danger
                                       :confirm 'hold :help "Recreate the containers on the staged image")
          " " (neomoon-remote--host-button "Live on" "live" "on" 'secondary)
          " " (neomoon-remote--host-button "Live off" "live" "off" 'secondary)
          " " (neomoon-widget-button "Speed test" 'secondary
                                    (lambda () (call-interactively #'neomoon-remote-speedtest))
                                    :help "Measure the link to the gateway: ping, down, up")
          "\n"))

(defun neomoon-remote--apps ()
  "The apps a remote client adds to the desktop's (`neomoon-apps-index').
This file's own apps, the device's telemetry and the update, belong to the
transport, so every remote has them.  Touch, the notification link and the
push endpoint (neomoon-phone.el) are the phone's shape: Android only."
  (seq-uniq (append '(neomoon-remote)
                    (and (eq system-type 'android) '(neomoon-phone))
                    neomoon-apps)))

(defconst neomoon-remote-font "JetBrains Mono-11" "The desktop's font.")

(defun neomoon-remote--chrome ()
  "Give this Emacs the desktop's font when it is installed."
  (when (and (display-graphic-p) (not (eq system-type 'android))
             (member (car (split-string neomoon-remote-font "-")) (font-family-list)))
    (setf (alist-get 'font default-frame-alist) neomoon-remote-font)
    (set-frame-font neomoon-remote-font nil t)))

(defun neomoon-remote ()
  "Start Neomoon here as a remote client of the gateway.
It follows `neomoon-roles' (the manager when none is named) through
`neomoon-remote-link-url' with `neomoon-remote-link-key';
`neomoon-stop' ends it.
Beside the old client it takes the frame over first and `neomoon-stop'
gives it back.  Safe to run again."
  (interactive)
  (unless (and neomoon-remote-link-url neomoon-remote-link-key)
    (user-error "Set `neomoon-remote-link-url' and `neomoon-remote-link-key' first"))
  (neomoon-remote--suspend)
  ;; started from init.el: without this Emacs draws its splash over the layout once init is done (12-13, the phone)
  (setq inhibit-startup-screen t)
  (neomoon-remote--chrome)
  ;; The fallback until the desktop's look (document "look", `neomoon-devices-look') arrives,
  ;; and for good when it never does: the facelift's base faces (`neomoon-desk') over
  ;; modus-vivendi (loaded when no theme is), as on the desktop.  Cosmetic: a
  ;; theme that will not load must not stop the client.
  (condition-case err
      (progn (unless (or custom-enabled-themes (eq system-type 'android))
               (load-theme 'modus-vivendi t))
             (enable-theme 'neomoon-desk))
    (error (message "neomoon-remote: no theme: %s" (error-message-string err))))
  (setq neomoon-root (directory-file-name (expand-file-name neomoon-remote-dir))
        neomoon-roles (or neomoon-roles '("manager"))
        neomoon-inbox-manager (car neomoon-roles)
        neomoon-heal-emit-function #'ignore
        neomoon-apps (neomoon-remote--apps))
  (unless (eq system-type 'android) (neomoon-remote--evil))
  (neomoon-start 'remote)
  ;; before any answer can come: the links answer later, from their callbacks
  (neomoon-remote--cache (append (mapcar (lambda (r) (concat "session/" r)) neomoon-roles)
                            (neomoon-source-relayed-docs)))
  (neomoon-region-strip-add #'neomoon-remote--stale-strip)
  (setf (alist-get "host" neomoon-settings-heads nil nil #'equal) #'neomoon-remote--host-head)
  (add-hook 'neomoon-stop-hook #'neomoon-remote--roles-stop)
  (neomoon-remote--roles-ask))

;; The boot (nm-boot.el, renamed in a later step) starts the client by this name.
(defalias 'nm-remote #'neomoon-remote)

(provide 'neomoon-remote)
;;; neomoon-remote.el ends here
