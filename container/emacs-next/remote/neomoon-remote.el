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
;;             last state


;;;; Configuration:

;; `neomoon-remote-link-url' and `neomoon-remote-link-ca-file' (the key is not a
;; setting: the settings page must never show it); `neomoon-remote-link-mux' (t),
;; `-wait' (25), `-op-wait' (20); `neomoon-remote-roles-every' (60);
;; `neomoon-remote-update-auto' (t), `-live' (on for a laptop), `-live-wait',
;; `-live-every'.  `neomoon-remote-link-push-functions' is the point the
;; gateway's pushes beside documents reach.


;;;; Usage:

;; The device's boot calls `neomoon-remote';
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
(require 'browse-url)
(require 'filenotify)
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

(defconst neomoon-remote-dir (locate-user-emacs-file "nm-remote/")
  "Where a remote client keeps its files.")

(defconst neomoon-remote-roles-every 60
  "Seconds between two asks of the gateway for the roles that run.")

(defvar neomoon-remote-link-url nil
  "The gateway's base URL, ending in /neomoon-gateway/.")

(defvar neomoon-remote-link-ca-file nil
  "The proxy's root certificate, the only one trusted.")

(defconst neomoon-remote-link-wait 25 "Seconds the gateway holds a poll.")

(defconst neomoon-remote-link-op-wait 20 "Seconds an op may take.")

(defconst neomoon-remote-link-mux t
  "Non-nil follows every document through one channel, `GET mux'.
The gateway then pushes the documents, the roles that run, the bundle's
version and the acks of ops down one connection, and the client posts its
subscriptions, ops and telemetry to `mux/up'.  A gateway without it, or nil
here, leaves the per-document long polls.")

(defconst neomoon-remote-link-mux-idle 45
  "Seconds without a line before the channel is dropped.
The gateway pings every 15.")

(defconst neomoon-remote-update-auto t
  "Non-nil installs a newer version found at start; nil only says so.")

(defvar neomoon-remote-update-live t
  "Non-nil loads a newer version into the running client by itself.
On by default for a laptop; the phone turns it off: a held request costs power.")

(defconst neomoon-remote-update-live-wait 25
  "Seconds the gateway may hold a version check that finds nothing new.")

(defconst neomoon-remote-update-live-every 60
  "Seconds before the next version check after one failed.")

(defvar neomoon-remote-link-key nil
  "This device's key, printed once by `neom device add'.
Not a setting: the settings page must never show it.")


;;;; The link

(defvar neomoon-remote-link-request-function #'neomoon-remote-link--http
  "Called with (METHOD PATH BODY SECONDS CALLBACK); CALLBACK gets (CODE . TEXT).
CODE is nil when the request failed, and TEXT is then the reason.")

(defvar neomoon-remote-link--cells (make-hash-table :test #'eq)
  "For each open connection, (STOPPED . GENERATION) of its current poll.")

;; A link is a peer: home's (`neomoon-remote-link--home', the gateway of
;; `neomoon-remote-link-url') or a side link's, one host of its own.  Each
;; has its channel and what that channel pushed.
(cl-defstruct (neomoon-remote-peer (:constructor neomoon-remote-peer--make))
  host                                  ; nil: home
  url key                               ; a side link's; home's are the variables
  chan (muxed (make-hash-table :test #'eq)) mux-off roles
  say (wait 1))                         ; a side link's state words, and its next ask's

(defvar neomoon-remote-link--home (neomoon-remote-peer--make) "The link to home.")
(defvar neomoon-remote-link--current nil "The peer of the request being made; nil is home.")
(defvar neomoon-remote-link--sides nil
  "The side links, (HOST . PEER): a host beside home, followed directly.")
(defvar neomoon-remote-link--via (make-hash-table :test #'eq)
  "The peer each connection was opened on; one that is not here is home's.")

(defun neomoon-remote-link--of (conn)
  "The peer CONN follows its document through."
  (gethash conn neomoon-remote-link--via neomoon-remote-link--home))

(defun neomoon-remote-link--peers ()
  "Every link, home first."
  (cons neomoon-remote-link--home (mapcar #'cdr neomoon-remote-link--sides)))

(defun neomoon-remote-link--of-role (role)
  "The peer ROLE is followed through: the side link of its host, else home.
ROLE may be nil.  A paired host is always asked directly: there is no
switching to home's word when its link fails."
  (or (when-let* ((role) (host (neomoon-role-host role)))
        (alist-get host neomoon-remote-link--sides nil nil #'equal))
      neomoon-remote-link--home))

(defun neomoon-remote-link--role (conn)
  "The role of CONN as its link's gateway names it: plain on a side link."
  (let ((role (neomoon-shim--conn-role conn)))
    (if (neomoon-remote-peer-host (neomoon-remote-link--of conn)) (neomoon-role-key role) role)))

(defun neomoon-remote-link--doc (conn)
  "The document of CONN as its link's gateway names it."
  (if (and (neomoon-remote-peer-host (neomoon-remote-link--of conn)) (not (neomoon-shim--conn-doc conn)))
      (concat "session/" (neomoon-remote-link--role conn))
    (neomoon-shim-key conn)))

(defun neomoon-remote-link--job (name peer)
  "The name of PEER's queued job NAME: one of its own for a side link."
  (if (neomoon-remote-peer-host peer) (list name (neomoon-remote-peer-host peer)) name))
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
  (let* ((peer (or neomoon-remote-link--current neomoon-remote-link--home))
         (side (neomoon-remote-peer-host peer))
         (u (url-generic-parse-url (if side (neomoon-remote-peer-url peer) neomoon-remote-link-url)))
         (host (url-host u))
         (tls (equal (url-type u) "https"))
         (head (format "%s %s%s HTTP/1.0\r\nHost: %s\r\nX-Neomoon-Key: %s\r\n%s\r\n"
                       method (file-name-as-directory (url-filename u)) path host
                       (if side (neomoon-remote-peer-key peer) neomoon-remote-link-key)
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

(defvar neomoon-remote-link-push-functions nil
  "Called with (TYPE VALUE) for what home's gateway pushes beside documents.
TYPE is \"roles\" (a list of names), \"bundle\" (the version), \"upgrade\" or
\"check\" (nil).")

(defun neomoon-remote-link-mux-p (&optional peer)
  "Non-nil while the channel of PEER (default home) is up."
  (let ((chan (neomoon-remote-peer-chan (or peer neomoon-remote-link--home))))
    (and chan (neomoon-remote-link--chan-sid chan) t)))

(defun neomoon-remote-link--mux-usable-p (peer)
  "Non-nil when connections of PEER should subscribe on its channel."
  (and neomoon-remote-link-mux
       (or (null (neomoon-remote-peer-mux-off peer))
           (> (- (float-time) (neomoon-remote-peer-mux-off peer)) neomoon-remote-link-mux-retry))))

(defun neomoon-remote-link--mux-flush (&optional peer)
  "Post the queued frames of PEER (default home) in one request."
  (let* ((peer (or peer neomoon-remote-link--home))
         (chan (neomoon-remote-peer-chan peer)))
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
                         (cdr reply))
              peer)))
         peer)))))

(defun neomoon-remote-link--mux-queue (frame &optional peer)
  "Say FRAME to PEER's gateway (default home) with the others of this moment."
  (let* ((peer (or peer neomoon-remote-link--home))
         (chan (neomoon-remote-peer-chan peer)))
    (when chan
      (push frame (neomoon-remote-link--chan-queue chan))
      (when (neomoon-remote-link--chan-sid chan)
        (neomoon-defer (lambda () (neomoon-remote-link--mux-flush peer)) 0.02
                       (neomoon-remote-link--job 'neomoon-remote-link-mux-flush peer))))))

(defconst neomoon-remote-link--doc-re
  "\\`{\"doc\":\"\\([^\"]+\\)\",\"epoch\":\"[^\"]*\",\"seq\":[0-9]+,\"line\":"
  "The head of a document's frame; the owner's line is the rest but the last brace.")

(defun neomoon-remote-link--mux-line (chan line &optional peer)
  "Take LINE, one frame of the gateway, for CHAN of PEER (default home)."
  (let ((peer (or peer neomoon-remote-link--home)))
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
           (neomoon-sched-cancel (neomoon-remote-link--job 'neomoon-remote-link-mux-hello peer))
           (neomoon-remote-link--mux-flush peer))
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
          ("roles" (setf (neomoon-remote-peer-roles peer) line)
           ;; only home's pushes are the device's business
           (unless (neomoon-remote-peer-host peer)
             (run-hook-with-args 'neomoon-remote-link-push-functions "roles" (alist-get 'roles msg))))
          ((or "bundle" "upgrade" "check")
           (unless (neomoon-remote-peer-host peer)
             (run-hook-with-args 'neomoon-remote-link-push-functions type (alist-get 'version msg)))))))))

(defun neomoon-remote-link--mux-ended (chan code why &optional peer)
  "CHAN of PEER (default home) is over: CODE its HTTP status or nil, WHY why.
A gateway without a channel (or one that holds it back) sends the
connections to their per-document polls; any other end is a loss for each,
which the shim answers with its backoff and a resume."
  (let ((peer (or peer neomoon-remote-link--home)))
    (when (eq chan (neomoon-remote-peer-chan peer))
      (setf (neomoon-remote-peer-chan peer) nil)
      (neomoon-sched-cancel (neomoon-remote-link--job 'neomoon-remote-link-mux-hello peer))
      (neomoon-sched-cancel (neomoon-remote-link--job 'neomoon-remote-link-mux-flush peer))
      (when (neomoon-remote-link--chan-closer chan) (funcall (neomoon-remote-link--chan-closer chan)))
      (let ((conns (hash-table-keys (neomoon-remote-peer-muxed peer)))
            (none (or (memq code '(400 404 405 501)) (eq code 'silent))))
        (when none (setf (neomoon-remote-peer-mux-off peer) (float-time)))
        (dolist (conn conns)
          (neomoon-shim-lost conn (cond (none "no channel on the gateway: following each document")
                                   ((memq code '(401 403)) (neomoon-remote-link--reason code ""))
                                   (t (or why "the channel to the gateway closed")))))))))

(defun neomoon-remote-link--mux-ensure (peer)
  "Open the channel of PEER unless it is open."
  (unless (neomoon-remote-peer-chan peer)
    (let ((chan (neomoon-remote-link--chan-make :subs (make-hash-table :test #'equal)
                                          :acks (make-hash-table :test #'equal))))
      (setf (neomoon-remote-peer-chan peer) chan)
      (neomoon-defer (lambda () (neomoon-remote-link--mux-ended chan 'silent "no hello" peer))
                15 (neomoon-remote-link--job 'neomoon-remote-link-mux-hello peer))
      (condition-case err
          (setf (neomoon-remote-link--chan-closer chan)
                (let ((neomoon-remote-link--current peer))
                  (funcall neomoon-remote-link-stream-function "mux?caps=mux&v=1"
                           (lambda (line) (when (eq chan (neomoon-remote-peer-chan peer))
                                            (neomoon-remote-link--mux-line chan line peer)))
                           (lambda (code why) (neomoon-remote-link--mux-ended chan code why peer)))))
        (error (let ((why (error-message-string err)))
                 (neomoon-defer (lambda () (neomoon-remote-link--mux-ended chan nil why peer)))))))))

(defun neomoon-remote-link--mux-reset (&optional peer)
  "Drop PEER's channel (default home) silently; forget its gateway had none."
  (let ((peer (or peer neomoon-remote-link--home)))
    (setf (neomoon-remote-peer-mux-off peer) nil)
    (when-let* ((chan (neomoon-remote-peer-chan peer)))
      (setf (neomoon-remote-peer-chan peer) nil)
      (neomoon-sched-cancel (neomoon-remote-link--job 'neomoon-remote-link-mux-hello peer))
      (neomoon-sched-cancel (neomoon-remote-link--job 'neomoon-remote-link-mux-flush peer))
      (when (neomoon-remote-link--chan-closer chan) (funcall (neomoon-remote-link--chan-closer chan))))))

(defun neomoon-remote-link--mux-forget (conn)
  "CONN no longer follows: leave its document and its ops' acks."
  (let ((peer (neomoon-remote-link--of conn)))
    (when (gethash conn (neomoon-remote-peer-muxed peer))
      (remhash conn (neomoon-remote-peer-muxed peer))
      (when-let* ((chan (neomoon-remote-peer-chan peer)))
        (maphash (lambda (doc c)
                   (when (eq c conn)
                     (remhash doc (neomoon-remote-link--chan-subs chan))
                     (neomoon-remote-link--mux-queue `((k . "unsub") (doc . ,doc)) peer)))
                 (neomoon-remote-link--chan-subs chan))
        (maphash (lambda (id c) (when (eq c conn) (remhash id (neomoon-remote-link--chan-acks chan))))
                 (neomoon-remote-link--chan-acks chan))))))

(defun neomoon-remote-link--mux-send (conn op)
  "Say OP of CONN on its link's channel: hello and snapshot subscribe, else post."
  (let ((peer (neomoon-remote-link--of conn)))
    (when-let* ((chan (neomoon-remote-peer-chan peer)))
      (let ((name (alist-get 'op op)) (doc (neomoon-remote-link--doc conn)))
        (if (member name '("hello" "snapshot"))
            (let ((since (and (equal name "hello") (alist-get 'since op)))
                  (window (alist-get 'window op)))
              (puthash doc conn (neomoon-remote-link--chan-subs chan))
              (neomoon-remote-link--mux-queue
               `((k . "sub") (doc . ,doc) (kinds . ,(string-join (neomoon-shim-kinds) ","))
                 (schema . ,neomoon-shim-schema) ,@(and since `((since . ,since)))
                 ,@(and window `((window . ,window))))
               peer))
          (puthash (alist-get 'id op) conn (neomoon-remote-link--chan-acks chan))
          (neomoon-remote-link--mux-queue
           `((k . "op") (body . ((role . ,(neomoon-remote-link--role conn)) ,@op))) peer))))))

(defun neomoon-remote-link-act (action &optional callback)
  "Send ACTION, an alist the gateway's /act takes, on the channel or by POST.
With CALLBACK, by POST, whose answer carries the action's reply (the
channel's ack has none): CALLBACK gets the reply text, nil if it failed."
  (if (and (not callback) (neomoon-remote-link-mux-p))
      (neomoon-remote-link--mux-queue `((k . "act") (body . ,action)))
    (neomoon-remote-link--request
     "POST" "act" (json-serialize action) 20
     (if (not callback) #'ignore
       (lambda (reply)
         (let ((text (if (consp (cdr reply)) (cadr reply) (cdr reply))))
           (funcall callback (and (eql (car reply) 200)
                                  (alist-get 'reply (ignore-errors (json-parse-string text :object-type 'alist)))))))))))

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

(defun neomoon-remote-upload (file callback &optional role)
  "Upload FILE to the gateway as raw bytes; call CALLBACK with (OK . PATH).
PATH is the saved file at the gateway, or the reason when OK is nil.  The
gateway is that of ROLE's link, so the path is one ROLE can read; home's
without ROLE."
  (let ((name (url-hexify-string (file-name-nondirectory (directory-file-name file)))) body)
    (condition-case err
        (setq body (string-to-unibyte
                    (let ((coding-system-for-read 'no-conversion)) (neomoon-source-text file))))
      (error (funcall callback (cons nil (error-message-string err)))))
    (when body
      (neomoon-remote-link--request
       "POST" (concat "upload?name=" name) body 120
       (lambda (reply) (funcall callback (neomoon-remote-upload--reply reply)))
       (neomoon-remote-link--of-role role)))))

;;; Waking up

(defvar neomoon-remote-link--signals nil "The D-Bus registrations of `neomoon-remote-link-watch-network'.")

(defun neomoon-remote-link-nudge (&rest _)
  "Open every link again now (the laptop woke, or the network changed).
Several signals in a second make one retry.  The channel is dropped first:
after a sleep it cannot be told from a live one."
  (neomoon-defer (lambda () (mapc #'neomoon-remote-link--mux-reset (neomoon-remote-link--peers))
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

(defun neomoon-remote-link--request (method path body seconds callback &optional peer)
  "Call the request function on PEER's link (default home).
A request that cannot even start fails CALLBACK.
Without this a network that is down when a poll is renewed would signal
inside the previous poll's callback and end the loop for good."
  (let ((neomoon-remote-link--current (or peer neomoon-remote-link--home)))
    (if (and (equal method "GET") (equal path "roles")
             (stringp (neomoon-remote-peer-roles neomoon-remote-link--current))
             (neomoon-remote-link-mux-p neomoon-remote-link--current))
        ;; the channel already pushes the roles: no request of their own
        (funcall callback (cons 200 (cons (neomoon-remote-peer-roles neomoon-remote-link--current) "")))
      (condition-case err
          (funcall neomoon-remote-link-request-function method path body seconds callback)
        (error (funcall callback (cons nil (error-message-string err))))))))

(defun neomoon-remote-link--poll (conn gen since &optional window)
  "Ask for the lines after SINCE (nil: a snapshot, of WINDOW turns if given).
GEN says which poll this is."
  (neomoon-remote-link--request "GET"
           (format "state/%s?wait=%d%s&kinds=%s&schema=%d%s" (neomoon-remote-link--doc conn)
                   neomoon-remote-link-wait (if since (concat "&since=" since) "")
                   (string-join (neomoon-shim-kinds) ",") neomoon-shim-schema
                   (if window (format "&window=%d" window) ""))
           nil (+ neomoon-remote-link-wait 15)
           (lambda (reply)
             (when (neomoon-remote-link--live-p conn gen)
               (neomoon-remote-link--polled conn gen reply)))
           (neomoon-remote-link--of conn)))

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
             (json-serialize (cons (cons 'role (neomoon-remote-link--role conn)) op))
             neomoon-remote-link-op-wait
             (lambda (reply)
               (let* ((code (car reply)) (text (if (consp (cdr reply)) (cadr reply) (cdr reply)))
                      (ack (and code (ignore-errors (neomoon-state-decode text)))))
                 (cond ((null code) (neomoon-shim-lost conn text))
                       ((equal (alist-get 'type ack) "ack") (neomoon-shim-feed conn (concat text "\n")))
                       ((>= code 500) (neomoon-remote-link--ack conn id nil "disconnected"))
                       (t (neomoon-remote-link--ack conn id nil (neomoon-remote-link--reason code text))))))
             (neomoon-remote-link--of conn))))

(defconst neomoon-remote-link--acts '("say" "recreate")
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
                        (args . ((role . ,(neomoon-remote-link--role conn)) (text . ,(alist-get 'text op))
                                 ,@(and (alist-get 'spoken op) '((spoken . "true"))))))
                    `((kind . ,name) (args . nil))))))
    (if-let* ((peer (neomoon-remote-link--of conn))
              ((gethash conn (neomoon-remote-peer-muxed peer)))
              (chan (neomoon-remote-peer-chan peer)))
        (progn (puthash id conn (neomoon-remote-link--chan-acks chan))
               (neomoon-remote-link--mux-queue `((k . "act") (body . ,act)) peer))
      (neomoon-remote-link--request
       "POST" "act" (json-serialize act) neomoon-remote-link-op-wait
       (lambda (reply)
         (let* ((code (car reply)) (text (if (consp (cdr reply)) (cadr reply) (cdr reply)))
                (res (and code (ignore-errors (neomoon-state-decode text)))))
           (cond ((or (null code) (>= code 500)) (neomoon-remote-link--ack conn id nil "disconnected"))
                 ((eq (alist-get 'ok res) t) (neomoon-remote-link--ack conn id t nil))
                 (t (neomoon-remote-link--ack conn id nil (or (alist-get 'error res)
                                                         (neomoon-remote-link--reason code text)))))))
       (neomoon-remote-link--of conn)))))

(defun neomoon-remote-link--send (conn op)
  "The shim's SEND: restart the poll for `hello' and `snapshot', a `say' is
a gateway action (`neomoon-remote-link--acts'), else POST OP."
  (let ((cell (gethash conn neomoon-remote-link--cells)) (name (alist-get 'op op)))
    (when cell
      (cond ((member name neomoon-remote-link--acts) (neomoon-remote-link--act conn op))
            ((gethash conn (neomoon-remote-peer-muxed (neomoon-remote-link--of conn)))
             (neomoon-remote-link--mux-send conn op))
            ((member name '("hello" "snapshot"))
             (neomoon-remote-link--poll conn (cl-incf (cdr cell))
                                  (and (equal name "hello") (alist-get 'since op))
                                  (alist-get 'window op)))
            (t (neomoon-remote-link--post conn op))))))

(defun neomoon-remote-link--open (conn)
  "The shim's OPEN: a cell for CONN, and the function that stops it."
  (let ((cell (cons nil 0))
        (peer (neomoon-remote-link--of-role (neomoon-shim--conn-role conn))))
    (puthash conn cell neomoon-remote-link--cells)
    (puthash conn peer neomoon-remote-link--via)
    (neomoon-remote-link-watch-network)
    (when (neomoon-remote-link--mux-usable-p peer)
      (puthash conn t (neomoon-remote-peer-muxed peer))
      (neomoon-remote-link--mux-ensure peer))
    (lambda ()
      (setcar cell t)
      (remhash conn neomoon-remote-link--cells)
      (neomoon-remote-link--mux-forget conn)
      (remhash conn neomoon-remote-link--via))))

(defun neomoon-remote-link--ask (role what id seconds callback)
  "GET WHAT of ID at ROLE's gateway, within SECONDS; CALLBACK gets the reply."
  (let ((peer (neomoon-remote-link--of-role role)))
    (neomoon-remote-link--request "GET" (format "%s?role=%s&id=%s" what
                                                (url-hexify-string (if (neomoon-remote-peer-host peer) (neomoon-role-key role) role))
                                                (url-hexify-string id))
                                  nil seconds callback peer)))

(defun neomoon-remote-link--get (role what id callback)
  "FETCH of the remote transport: the gateway's GET WHAT (result or turn).
CALLBACK gets the answer's line, or nil."
  (neomoon-remote-link--ask role what id 30
           (lambda (reply)
             (funcall callback (and (eql (car reply) 200) (if (consp (cdr reply)) (cadr reply) (cdr reply)))))))

(neomoon-transport-register 'remote #'neomoon-remote-link--open #'neomoon-remote-link--send #'neomoon-remote-link--get)

;;; Pictures
;;
;; A picture in a reply is a file of the host: it is fetched once and kept.

(defvar neomoon-transcript-picture-function)

(defconst neomoon-remote-pictures-keep 100 "The most pictures kept on the device.")

(defun neomoon-remote--picture-keep (file reply)
  "Write the picture of REPLY to FILE and return FILE, or nil if it is not whole.
The newest `neomoon-remote-pictures-keep' stay."
  (when-let* (((eql (car reply) 200)) ((consp (cdr reply)))
              (bytes (encode-coding-string (cadr reply) 'utf-8 t)) (case-fold-search t)
              ((string-match "^content-length: *\\([0-9]+\\)" (cddr reply)))
              ((= (length bytes) (string-to-number (match-string 1 (cddr reply))))))
    (with-demoted-errors "Picture not kept: %S"
      (neomoon-file-write file bytes #o600 'no-conversion)
      (dolist (old (nthcdr neomoon-remote-pictures-keep
                           (sort (directory-files-and-attributes (file-name-directory file) t "\\`[0-9a-f]+\\.[a-z]+\\'")
                                 (lambda (a b) (time-less-p (file-attribute-modification-time (cdr b))
                                                            (file-attribute-modification-time (cdr a)))))))
        (delete-file (car old)))
      file)))

(defun neomoon-remote-picture (role block target ext done)
  "The file of the picture TARGET, an EXT, in BLOCK of ROLE, when it is held.
Else it is fetched and DONE called with the file or nil
\(`neomoon-transcript-picture-function').  The gateway gets no path: it finds
the target in the turn by its hash."
  (let ((file (expand-file-name (format "pictures/%s.%s" (secure-hash 'sha256 (encode-coding-string (format "%s %s %s" role (alist-get 'id block) target) 'utf-8)) ext)
                                neomoon-remote-dir)))
    (if (file-exists-p file) file
      (neomoon-defer (lambda ()
                       (neomoon-remote-link--ask role "picture" (format "%s.%s" (alist-get 'turn block) (secure-hash 'sha256 (encode-coding-string target 'utf-8))) 120
                                                 (lambda (reply) (funcall done (neomoon-remote--picture-keep file reply)))))
                     0 (list 'neomoon-remote-picture file))
      nil)))

(setq neomoon-transcript-picture-function #'neomoon-remote-picture)


;;;; Telemetry

(defvar neomoon-remote-telemetry--n 0 "Entries sent in this run, for their ids.")

(defun neomoon-remote-telemetry--type (kind)
  "The gateway's entry type for the signal KIND.
A resync is the link catching up after a sleep: a note, no warning."
  (pcase kind ('error "error") ('slow-flush "hitch") ('resync "messages") (_ "warning")))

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
                          (format "neomoon-remote %s at %s: %s%s" (plist-get rec :kind)
                                  (plist-get rec :source) (plist-get rec :message)
                                  (if-let* ((in (plist-get rec :frames))) (format " [in %s]" (mapconcat #'symbol-name in " < ")) ""))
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
;; Update button fetches the APK, checks the hash and has the app replace itself
;; with it (NeomoonInstall.java, which has the messages in ~/neomoon-install/);
;; an APK without that class opens it in Android's installer.  The state is ui/apk.
;; The question names the running code, and a gateway that kept that build adds
;; a `delta' (url, size): ranges to copy from the installed APK and the bytes
;; between them (apkdelta.go).  A delta that fails for any reason is reported
;; and the whole APK is fetched instead.
;; An APK of another app id (the manifest's app_id, another host's app) is
;; never offered: each host's app is updated by its own gateway only.

(require 'nm-apk nil t)
(defvar nm-apk-version-code nil
  "The running APK's version code; nil when Emacs is not the Neomoon APK.")
(defvar nm-apk-app-id nil
  "The running APK's app id, as its build wrote it into `nm-apk'.
nil in an APK built before it, which takes any manifest.")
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

(defun neomoon-remote-update--apk-other (m)
  "The app id of manifest M when it names an app other than this one, or nil.
A manifest without one, or an APK that does not know its own, matches."
  (let ((id (alist-get 'app_id m)))
    (and (stringp id) (stringp nm-apk-app-id) (not (equal id nm-apk-app-id)) id)))

(defun neomoon-remote-update-apk-check (&optional then)
  "Ask the gateway for its APK's version code when this Emacs is the APK.
An APK of another app id is not offered (state other-app).
Then call THEN with no arguments, whatever the answer."
  (if (not nm-apk-version-code)
      (when then (funcall then))
    (funcall neomoon-remote-link-request-function "GET"
             (format "client/apk/manifest?from=%d" nm-apk-version-code) nil 30
             (lambda (reply)
               (condition-case nil
                   (let ((m (and (eql (car reply) 200)
                                 (neomoon-remote-update--apk-manifest
                                  (encode-coding-string
                                   (if (consp (cdr reply)) (cadr reply) (cdr reply)) 'utf-8 t)))))
                     (cond ((and m (neomoon-remote-update--apk-other m))
                            (neomoon-remote-update--apk-set
                             "other-app" (cons 'app_id (neomoon-remote-update--apk-other m))))
                           ((and m (> (alist-get 'version_code m) nm-apk-version-code))
                            (neomoon-remote-update--apk-set "available" (cons 'manifest m)))
                           (t (neomoon-remote-update--apk-set "current"))))
                 ;; no APK served, or an unreadable manifest: nothing to offer
                 (error (neomoon-remote-update--apk-set "current")))
               (when then (funcall then))))))

(defvar neomoon-remote-update-install-dir "~/neomoon-install/"
  "Where Emacs and an APK that installs its own update leave messages.")
(defvar neomoon-remote-update--install-watch nil
  "The `file-notify' descriptor of `neomoon-remote-update-install-dir'.")

(defun neomoon-remote-update--apk-said (m)
  "Show what the APK says of installing manifest M."
  (let ((file (expand-file-name "is" neomoon-remote-update-install-dir)))
    (when (file-exists-p file)
      (let ((msg (neomoon-state-decode (neomoon-source-text file))))
        (delete-file file)
        (if (equal (alist-get 'is msg) "failed")
            (neomoon-remote-update--apk-fail m (alist-get 'text msg))
          (neomoon-remote-update--apk-set "asking" (cons 'manifest m)))))))

(defun neomoon-remote-update--apk-self-install (m)
  "Have the app replace itself with the saved APK of manifest M."
  (when neomoon-remote-update--install-watch
    (file-notify-rm-watch neomoon-remote-update--install-watch))
  (setq neomoon-remote-update--install-watch
        (file-notify-add-watch (expand-file-name neomoon-remote-update-install-dir) '(change)
                               (lambda (_) (neomoon-remote-update--apk-said m))))
  (neomoon-remote-update--apk-set "replacing" (cons 'manifest m))
  (neomoon-file-write (expand-file-name "do" neomoon-remote-update-install-dir) ""))

(defun neomoon-remote-update--apk-open (m bytes)
  "Check BYTES against the manifest M, save them and install them."
  (unless (equal (secure-hash 'sha256 bytes) (alist-get 'sha256 m))
    (error "the APK does not match the gateway's manifest"))
  (let ((file (locate-user-emacs-file "nm-remote/neomoon.apk")))
    (neomoon-file-write file bytes nil 'no-conversion)
    (if (file-exists-p (expand-file-name "ready" neomoon-remote-update-install-dir))
        (neomoon-remote-update--apk-self-install m)
      (android-browse-url (concat "file://" (expand-file-name file)))
      (neomoon-remote-update--apk-set "installing" (cons 'manifest m)))))

(defun neomoon-remote-update--apk-fail (m text)
  "Make the runtime update of manifest M failed with TEXT."
  (neomoon-remote-update--apk-set "failed" (cons 'manifest m) (cons 'text text)))

(defvar neomoon-remote-update--apk-maps "/proc/self/maps"
  "The file that names what this process has mapped, its own APK among it.")

(defun neomoon-remote-update--apk-self ()
  "The bytes of the APK this app runs from, else of the last one fetched, or nil."
  (let ((maps (or (nm-boot--read neomoon-remote-update--apk-maps) "")))
    (or (and (stringp nm-apk-app-id)
             (string-match (concat "/[^ \n]*/" (regexp-quote nm-apk-app-id)
                                   "-[^/ \n]*/base\\.apk")
                           maps)
             (nm-boot--read (match-string 0 maps)))
        (nm-boot--read (locate-user-emacs-file "nm-remote/neomoon.apk")))))

(defun neomoon-remote-update--apk-rebuild (delta old)
  "The APK that the bytes DELTA make of the bytes OLD."
  (let* ((at (1+ (string-search "\n" delta)))
         (ops (alist-get 'ops (json-parse-string (substring delta 0 at)
                                                 :object-type 'alist :array-type 'list))))
    (mapconcat (lambda (op)
                 (pcase-exhaustive op
                   (`(,n) (setq at (+ at n)) (substring delta (- at n) at))
                   (`(,from ,n) (substring old from (+ from n)))))
               ops "")))

(defun neomoon-remote-update--apk-fetch (m url size then fail)
  "Fetch URL of manifest M, SIZE bytes, with its progress in ui/apk.
Call THEN with the bytes, or FAIL with the message."
  (neomoon-remote-update--apk-set "fetching" (cons 'manifest m) (cons 'size size))
  (let ((nm-boot--limit 600)
        (t0 (float-time)) (last 0))     ; tens of MB, maybe over a relay
    (neomoon-remote-update--get
     url then fail
     (lambda (got)                      ; at most one redraw a second
       (when (>= (- (float-time) last) 1)
         (setq last (float-time))
         (neomoon-remote-update--apk-set
          "fetching" (cons 'manifest m) (cons 'size size) (cons 'received got)
          (cons 'seconds (round (- last t0)))))))))

(defun neomoon-remote-update-apk-install (m)
  "Fetch the gateway's APK of manifest M and install it.
With a delta in M and the old APK at hand only the difference is fetched."
  (neomoon-remote-update--set "runtime")
  (let* ((delta (alist-get 'delta m)) (old (and delta (neomoon-remote-update--apk-self)))
         (fail (lambda (text) (neomoon-remote-update--apk-fail m text)))
         (open (lambda (bytes)
                 (condition-case err (neomoon-remote-update--apk-open m bytes)
                   (error (funcall fail (error-message-string err))))))
         (whole (lambda ()
                  (neomoon-remote-update--apk-fetch
                   m (alist-get 'url m) (alist-get 'size m) open fail)))
         (miss (lambda (text)
                 (neomoon-remote-telemetry-send
                  "error" (concat "APK delta: " text "; fetching the whole APK"))
                 (funcall whole))))
    (if (not old) (funcall whole)
      (neomoon-remote-update--apk-fetch
       m (alist-get 'url delta) (alist-get 'size delta)
       (lambda (bytes)
         (let ((apk (condition-case err (neomoon-remote-update--apk-rebuild bytes old)
                      (error (error-message-string err)))))
           (cond ((equal (secure-hash 'sha256 apk) (alist-get 'sha256 m)) (funcall open apk))
                 ((multibyte-string-p apk) (funcall miss apk))
                 (t (funcall miss "the rebuilt file has another hash")))))
       miss))))

(defun neomoon-remote-update--apk-fetching (doc)
  "The words of the fetch in DOC: bytes of the size, percent, seconds."
  (let ((got (alist-get 'received doc))
        (size (alist-get 'size doc)))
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
      ("replacing" "  installing; Neomoon closes, then tap its notification")
      ("asking" "  Android asks whether to install it")
      ("installing" "  the installer has the runtime; tap Update to open it again")
      ("other-app" (format "  the gateway's runtime is another app's (%s), not offered"
                           (alist-get 'app_id doc)))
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

;;; The services this device may reach

(declare-function neomoon-boot-forwards "nm-boot")
(declare-function neomoon-boot-tunnel-forwards-sync "nm-boot")
(defvar neomoon-boot-tunnel-forwards-hook)
(defvar neomoon-boot-tunnel-link)

(defun neomoon-remote-forwards-refresh ()
  "Read the client's forwards into ui/forwards: ((NAME PORT URL)...)."
  (neomoon-ui-set "forwards"
                  (mapcar (lambda (f) (list (car f) (plist-get (cdr f) :port) (plist-get (cdr f) :url)))
                          (neomoon-boot-forwards))))

(defun neomoon-remote-forward-open (name)
  "Open the service NAME, one of this device's forwards, in the browser."
  (interactive (list (completing-read "Forward: " (mapcar #'car (neomoon-boot-forwards)) nil t)))
  (let ((url (plist-get (cdr (assoc name (neomoon-boot-forwards))) :url)))
    (if url (browse-url url)
      (nm-boot--fail "" (format "no forward %s: the iroh client serves none by that name" name)))))

;; A device link, https://<link host>/d/<name> or neomoon://d/<name>, opens the forward of that
;; name on this device.  The gateway names the link host; none known, no handler.

(defun neomoon-remote-device-link-name (url)
  "The service name of the device link URL, or nil when URL is none.
Exactly `<link prefix><name>' with an optional slash, or `neomoon://d/<name>':
no other host, port, userinfo, query, fragment or path, and a name of the
service grammar."
  (let ((case-fold-search nil)
        (name-re "\\([a-z0-9][a-z0-9_-]\\{0,31\\}\\)/?\\'"))
    (when (and (stringp url)
               (or (and (stringp neomoon-boot-tunnel-link)
                        (string-match (concat "\\`" (regexp-quote neomoon-boot-tunnel-link) name-re) url))
                   (string-match (concat "\\`neomoon://d/" name-re) url)))
      (match-string 1 url))))

(defun neomoon-remote-device-link-open (url &rest _)
  "Open the device link URL: the browser on the forward it names.
The forwards are asked of the gateway once when it is not among them."
  (let* ((name (neomoon-remote-device-link-name url))
         (fwd (lambda () (plist-get (cdr (assoc name (neomoon-boot-forwards))) :url)))
         (target (and name (or (funcall fwd)
                               (progn (neomoon-boot-tunnel-forwards-sync) (funcall fwd))))))
    (cond (target (let ((browse-url-handlers nil)) (browse-url target)))
          (name (nm-boot--fail "" (format "%s is not forwarded to this device; grant it on the desktop: neom device forward add <device> %s" name name)))
          (t (let ((browse-url-handlers nil)) (browse-url url))))))

(defun neomoon-remote-device-link-handlers ()
  "Install the device link handlers while a link prefix is known, else remove them."
  (let ((rx (list (and neomoon-boot-tunnel-link
                       (concat "\\`" (regexp-quote neomoon-boot-tunnel-link) "[^/]"))
                  (and neomoon-boot-tunnel-link "\\`neomoon://d/"))))
    (setq browse-url-handlers
          (seq-remove (lambda (h) (eq (cdr-safe h) #'neomoon-remote-device-link-open)) browse-url-handlers))
    (dolist (r (delq nil rx))
      (push (cons r #'neomoon-remote-device-link-open) browse-url-handlers))))

;; A link of the host itself, http://<service>.localhost:<port>/<path> (a page in a reply), leads
;; nowhere on another device: it opens through this device's forward of that name.

(defun neomoon-remote-local-link-open (url &rest _)
  "Open URL, a link to a service of the host, through this device's forward of it.
A URL of no forwarded service, or on the forward's own port, opens as it is."
  (let ((browse-url-handlers nil))
    (if (not (string-match "\\`http://\\([a-z0-9_-]+\\)\\.localhost:\\([0-9]+\\)/?" url))
        (browse-url url)
      (let* ((name (match-string 1 url))
             (port (string-to-number (match-string 2 url)))
             (path (concat "/" (substring url (match-end 0))))
             (forward (cdr (assoc name (neomoon-boot-forwards)))))
        (browse-url (if (and forward (/= port (plist-get forward :port)))
                        (concat (plist-get forward :url) "&to=" path)
                      url))))))

(setf (alist-get "\\`http://[a-z0-9_-]+\\.localhost:[0-9]+" browse-url-handlers nil nil #'equal)
      #'neomoon-remote-local-link-open)

(declare-function neomoon-devices-link "neomoon-devices" (service))

(defun neomoon-remote-forwards-head ()
  "The settings page's Forwards: service, port and Open button; nil when none."
  (when-let* ((all (neomoon-get "ui/forwards")))
    (concat (propertize "Forwards" 'face 'neomoon-title)
            (unless neomoon-boot-tunnel-link "  device links: off") "\n"
            (mapconcat (lambda (f)
                         (format "  %-16s %s  %s %s" (nth 0 f) (nth 1 f)
                                 (neomoon-widget-button "Open" 'secondary
                                                        (lambda () (neomoon-remote-forward-open (nth 0 f))))
                                 (neomoon-widget-button "Link" 'secondary
                                                        (lambda () (neomoon-devices-link (nth 0 f))))))
                       all "\n")
            "\n")))

(setf (alist-get "forwards" neomoon-settings-heads nil nil #'equal) #'neomoon-remote-forwards-head)
(add-hook 'neomoon-boot-tunnel-forwards-hook #'neomoon-remote-forwards-refresh)
(add-hook 'neomoon-boot-tunnel-forwards-hook #'neomoon-remote-device-link-handlers)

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
    (ignore-errors (neomoon-remote-forwards-refresh))
    (neomoon-remote-device-link-handlers)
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

(neomoon-app remote-update :commands ((neomoon-remote-forward-open "W" "tools"))
  :points ((neomoon-start-hook . neomoon-remote-update-start)))

;;;; The client

;;; The roles that run
;;
;; The desktop is told its roles (`NM_ROLES').  A remote client asks the
;; gateway (`GET /roles': the roles whose session owner answers) at start and
;; every `neomoon-remote-roles-every' seconds, and follows session/<role> for those
;; only, the manager always: no polling of dead roles.  The roles of the user's
;; other hosts come with them, as the document ui/hosts of the desktop's app
;; neomoon-hosts, and are followed as HOST:ROLE through the same gateway.

;;; Starting offline
;;
;; The last state of every followed document is kept in `neomoon-remote-dir'
;; (cache/), written when the editor is idle.  It is loaded before the
;; first answer can come, with :stale in its meta: a gateway that does not
;; answer leaves the views drawn from it, the strip says "disconnected" beside the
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
  "The strip's piece while any document is drawn from the kept state: one
word (the user, 12-20).  A session of another host says it on its own tab.
The narrow shape has no room for it beside the word of `neomoon-link-strip'."
  (when (and (not (and (eq neomoon-region-shape 'narrow) (neomoon-link-down (neomoon-focus-role))))
             (seq-some #'neomoon-remote-stale-p (seq-remove #'neomoon-role-host neomoon-remote--cached)))
    (propertize " disconnected " 'face 'neomoon-pending)))

(defun neomoon-remote--roles-sync (found)
  "Follow exactly FOUND, a list of role names, and keep it for an offline start."
  (let ((want (seq-uniq (seq-filter #'stringp found))))
    (dolist (role (seq-difference neomoon-roles want #'equal))
      (neomoon-shim-disconnect role))
    (dolist (role (seq-difference want neomoon-roles #'equal))
      (neomoon-remote--cache (list (concat "session/" role)))
      (neomoon-shim-connect role))
    (setq neomoon-roles (append (seq-intersection neomoon-roles want #'equal)
                           (seq-difference want neomoon-roles #'equal)))
    (neomoon-ui-set "roles" neomoon-roles)))

(declare-function neomoon-hosts-follow "neomoon-hosts" ())
(declare-function neomoon-hosts-rename "neomoon-hosts" (ids))

(defun neomoon-remote--hosts-merge (home held)
  "HOME, what home says of the other hosts, with each side host as HELD has it.
Home's word of such a host is not used; the user can write to each."
  (if (null neomoon-remote-link--sides) home
    (let* ((names (mapcar #'car neomoon-remote-link--sides))
           (side-p (lambda (entry) (member (symbol-name (car entry)) names))))
      `((self . ,(or (alist-get 'self home) (alist-get 'self held)))
        (hosts ,@(seq-remove side-p (alist-get 'hosts home))
               ,@(seq-filter side-p (alist-get 'hosts held)))
        (words ,@(seq-remove (lambda (h) (member h names)) (alist-get 'words home)) ,@names)
        (ids ,@(seq-remove side-p (alist-get 'ids home)))))))

(defun neomoon-remote--hosts-apply (doc)
  "Make DOC ui/hosts and follow its roles.
A role that is gone takes its transcript with it, the kept one too."
  (neomoon-ui-set "hosts" doc)
  (let ((roles (neomoon-role-others)))
    (dolist (role (seq-difference (seq-filter #'neomoon-role-host (neomoon-shim-roles)) roles))
      (neomoon-shim-forget role))
    (neomoon-state-flush)
    (when roles
      (neomoon-remote--cache (mapcar (lambda (r) (concat "session/" r)) roles))
      (neomoon-hosts-follow))))

(defun neomoon-remote--hosts-sync (doc)
  "Make DOC, what the gateway says of the other hosts, ui/hosts; follow them.
nil when there are none, or the gateway knows of none.  A host with another
name keeps its drafts and waiting messages.  The side links' hosts stay as
their own gateways have them."
  ;; a side link's host is named by its pairing, not by home's renames
  (let* ((was (neomoon-get "ui/hosts" 'ids))
         (sides (delq nil (mapcar (lambda (s) (alist-get (intern (car s)) was)) neomoon-remote-link--sides))))
    (neomoon-hosts-rename (seq-remove (lambda (c) (member (cdr c) sides)) (alist-get 'ids doc))))
  (neomoon-remote--hosts-apply (neomoon-remote--hosts-merge doc (neomoon-get "ui/hosts"))))

;;; Side links
;;
;; A host paired beside home (nm-boot, "Side links") is followed over its own
;; tunnel: its roles come from its own `GET /roles' and everything about them
;; goes to its gateway, as plain ROLE.  Home being off changes nothing for it,
;; nor it for home.  Its updates, telemetry and push stay home's alone.

(declare-function neomoon-boot-sides "nm-boot")
(declare-function neomoon-boot-sides-start "nm-boot")
(declare-function neomoon-boot-side-remove "nm-boot")
(defvar neomoon-boot-sides-hook)

(defun neomoon-remote--links-show ()
  "Draw the side links into ui/links: ((HOST STATE)...)."
  (when (or neomoon-remote-link--sides (neomoon-get "ui/links")) ; none, ever: no document
    (neomoon-ui-set "links"
                    (mapcar (lambda (s) (list (car s) (or (neomoon-remote-peer-say (cdr s)) "connecting")))
                            neomoon-remote-link--sides))))

(defun neomoon-remote--side-roles (host keys)
  "Make KEYS, what HOST's gateway runs, HOST's roles in ui/hosts.
What was known of a role (its name and colour) stays."
  (let* ((doc (neomoon-get "ui/hosts"))
         (held (alist-get (intern host) (alist-get 'hosts doc)))
         (roles (cl-loop for key in keys
                         when (and (stringp key) (string-match-p "\\`[a-z0-9_-]+\\'" key))
                         collect (or (seq-find (lambda (r) (equal (alist-get 'key r) key)) held)
                                     `((key . ,key)))))
         (next `((self . ,(alist-get 'self doc))
                 (hosts ,@(assq-delete-all (intern host) (copy-sequence (alist-get 'hosts doc)))
                        ,(cons (intern host) roles))
                 (words ,@(alist-get 'words doc))
                 (ids ,@(alist-get 'ids doc)))))
    (neomoon-remote--hosts-apply (neomoon-remote--hosts-merge next next))))

(defun neomoon-remote--side-ask (host)
  "Ask HOST's own gateway for its roles, and again later.
One that does not answer is asked after 1, 2, 4 ... seconds, at most as
often as home is."
  (when-let* ((peer (alist-get host neomoon-remote-link--sides nil nil #'equal)))
    (neomoon-remote-link--request
     "GET" "roles" nil 15
     (lambda (reply)
       ;; removed or paired again meanwhile: the answer is another link's
       (when (eq peer (alist-get host neomoon-remote-link--sides nil nil #'equal))
         (let* ((text (if (consp (cdr reply)) (cadr reply) (cdr reply)))
                (doc (and (eql (car reply) 200) (ignore-errors (neomoon-state-decode text))))
                (wait (if doc neomoon-remote-roles-every (neomoon-remote-peer-wait peer))))
           (setf (neomoon-remote-peer-say peer)
                 (if doc "connected"
                   (format "not connected: %s" (if (car reply) (neomoon-remote-link--reason (car reply) (or text "")) text)))
                 (neomoon-remote-peer-wait peer) (if doc 1 (min neomoon-remote-roles-every (* 2 wait))))
           (neomoon-remote--links-show)
           (when doc (neomoon-remote--side-roles host (alist-get 'roles doc)))
           (neomoon-defer (lambda () (neomoon-remote--side-ask host)) wait
                          (list 'neomoon-remote-side-roles host)))))
     peer)))

(defun neomoon-remote--side-stop (host peer)
  "Stop what goes over PEER, HOST's side link: its ask, its channel, its roles."
  (neomoon-sched-cancel (list 'neomoon-remote-side-roles host))
  (when (neomoon-remote-peer-host peer) (neomoon-remote-link--mux-reset peer))
  (dolist (role (neomoon-shim-roles))
    (when (equal (neomoon-role-host role) host)
      (neomoon-shim-disconnect role))))

(defun neomoon-remote--side-drop (host peer)
  "HOST's side link PEER is gone: its roles go; home's word of it counts again."
  (neomoon-remote--side-stop host peer)
  (setq neomoon-remote-link--sides (assoc-delete-all host neomoon-remote-link--sides))
  (let ((doc (neomoon-get "ui/hosts")))
    (neomoon-remote--hosts-apply
     `((self . ,(alist-get 'self doc))
       (hosts ,@(assq-delete-all (intern host) (copy-sequence (alist-get 'hosts doc))))
       (words ,@(remove host (alist-get 'words doc)))
       (ids ,@(alist-get 'ids doc))))))

(defun neomoon-remote-sides-sync ()
  "Follow exactly the side links this device has (`neomoon-boot-sides')."
  (let ((now (and (fboundp 'neomoon-boot-sides) (neomoon-boot-sides))) new)
    (pcase-dolist (`(,host . ,peer) (copy-sequence neomoon-remote-link--sides))
      (unless (assoc host now) (neomoon-remote--side-drop host peer)))
    (pcase-dolist (`(,host . ,conf) now)
      (let ((peer (alist-get host neomoon-remote-link--sides nil nil #'equal))
            (url (plist-get conf :url)) (key (plist-get conf :key)))
        (unless (and peer (equal url (neomoon-remote-peer-url peer)) (equal key (neomoon-remote-peer-key peer)))
          ;; what follows HOST leaves home's link, or the older one of its own
          (neomoon-remote--side-stop host (or peer neomoon-remote-link--home))
          (setf (alist-get host neomoon-remote-link--sides nil nil #'equal)
                (neomoon-remote-peer--make :host host :url url :key key))
          (push host new))))
    (neomoon-remote--links-show)
    (when new
      (neomoon-remote--hosts-apply (neomoon-remote--hosts-merge (neomoon-get "ui/hosts") (neomoon-get "ui/hosts")))
      (mapc #'neomoon-remote--side-ask new))))

(defun neomoon-remote-link-remove (host)
  "Unpair HOST, a host paired beside home: its tunnel, its keys and its roles go."
  (interactive (list (completing-read "Remove the link to: " (mapcar #'car neomoon-remote-link--sides) nil t)))
  (when (yes-or-no-p (format "Remove the link to %s? " host))
    (neomoon-boot-side-remove host)
    (message "Removed the link to %s" host)))

(defun neomoon-remote-links-head ()
  "The settings page's other hosts, each with its state and Remove; nil when none."
  (when-let* ((all (neomoon-get "ui/links")))
    (concat (propertize "Other hosts" 'face 'neomoon-title) "\n"
            (mapconcat (lambda (l)
                         (let ((host (nth 0 l)))
                           (format "  %-16s %s  %s" host (nth 1 l)
                                   (neomoon-widget-button "Remove" 'secondary
                                                          (lambda () (neomoon-remote-link-remove host))))))
                       all "\n")
            "\n")))

(setf (alist-get "links" neomoon-settings-heads nil nil #'equal) #'neomoon-remote-links-head)

(defun neomoon-remote--roles-ask ()
  "Ask the gateway for the roles that run, follow them and ask again later.
Those of the other hosts come beside them, as `hosts'."
  (neomoon-remote-link--request
   "GET" "roles" nil 15
   (lambda (reply)
     (when-let* (((eq (car reply) 200))
                 (text (if (consp (cdr reply)) (cadr reply) (cdr reply)))
                 (doc (ignore-errors (neomoon-state-decode text))))
       (neomoon-remote--roles-sync (alist-get 'roles doc))
       (neomoon-remote--hosts-sync (alist-get 'hosts doc)))
     (neomoon-defer #'neomoon-remote--roles-ask neomoon-remote-roles-every 'neomoon-remote-roles))))

(defun neomoon-remote--roles-stop (&rest _)
  "Stop asking for roles; runs at `neomoon-stop-hook'."
  (neomoon-sched-cancel 'neomoon-remote-roles)
  (pcase-dolist (`(,host . ,peer) neomoon-remote-link--sides)
    (neomoon-remote--side-stop host peer))
  (setq neomoon-remote-link--sides nil)
  (remove-hook 'neomoon-boot-sides-hook #'neomoon-remote-sides-sync)
  (mapc #'neomoon-shim-disconnect (neomoon-role-others))
  (remove-hook 'neomoon-stop-hook #'neomoon-remote--roles-stop))

;;; The host's actions
;;
;; Recreate is a gateway action the host takes from a device that is not
;; read-only: an op (`neomoon-op-send') of the first role's link, refused
;; with the gateway's message in the op record (ui/ops).

(defun neomoon-remote-recreate ()
  "Recreate the host's containers on the staged image."
  (interactive)
  (when (yes-or-no-p "Recreate the containers on the staged image? ")
    (neomoon-op-send (or (car neomoon-roles) (user-error "No role followed yet"))
                     '((op . "recreate") (place . "host recreate")))
    (message "recreate: sent to the host")))

(neomoon-app remote-host :commands ((neomoon-remote-recreate "R" "tools")))

(defun neomoon-remote--apps ()
  "The apps a remote client adds to the desktop's (`neomoon-apps-index').
This file's own apps, the device's telemetry and the update, belong to the
transport, so every remote has them.  Touch, the notification link and the
push endpoint (neomoon-phone.el) and the voice (neomoon-voice.el) are the
phone's shape: Android only."
  (seq-uniq (append '(neomoon-remote)
                    (and (eq system-type 'android) '(neomoon-phone neomoon-voice))
                    neomoon-apps)))

;; A phone writes in the foot: its buttons and tabs are on that box.  Set as this file loads, not at
;; the start: an update loads the files into the running client and starts nothing, and the chat then
;; had a box too, beside the foot's (the user, 12-25).
(defvar neomoon-embed-on)
(setq neomoon-embed-on nil)

(defun neomoon-remote ()
  "Start Neomoon here as a remote client of the gateway.
It follows the roles the gateway names (`neomoon-roles') through
`neomoon-remote-link-url' with `neomoon-remote-link-key';
`neomoon-stop' ends it.
Safe to run again."
  (interactive)
  (unless (and neomoon-remote-link-url neomoon-remote-link-key)
    (user-error "Set `neomoon-remote-link-url' and `neomoon-remote-link-key' first"))
  ;; started from init.el: without this Emacs draws its splash over the layout once init is done (12-13, the phone)
  (setq inhibit-startup-screen t)
  (setq neomoon-root (directory-file-name (expand-file-name neomoon-remote-dir))
        neomoon-heal-emit-function #'ignore
        neomoon-apps (neomoon-remote--apps))
  ;; the roles of the last answer, so an offline start follows them until the gateway names its own
  (neomoon-remote--cache '("ui/roles" "ui/hosts"))
  (unless neomoon-roles (setq neomoon-roles (seq-filter #'stringp (neomoon-get "ui/roles"))))
  (neomoon-start 'remote)
  ;; before any answer can come: the links answer later, from their callbacks
  (neomoon-remote--cache (append (mapcar (lambda (r) (concat "session/" r)) neomoon-roles)
                            (neomoon-source-relayed-docs)))
  ;; the side links before the hosts are followed, so each role goes its own way from the start;
  ;; their clients are not waited for, and home answering or not is no matter to them
  (add-hook 'neomoon-boot-sides-hook #'neomoon-remote-sides-sync)
  (when (fboundp 'neomoon-boot-sides-start) (neomoon-boot-sides-start))
  (neomoon-remote-sides-sync)
  (neomoon-remote--hosts-sync (neomoon-get "ui/hosts"))
  (neomoon-region-strip-add #'neomoon-remote--stale-strip)
  (add-hook 'neomoon-stop-hook #'neomoon-remote--roles-stop)
  (neomoon-remote--roles-ask))

(provide 'neomoon-remote)
;;; neomoon-remote.el ends here
