;;; nm-boot.el --- A remote client's boot: fetch, verify, load, roll back -*- lexical-binding: t -*-

;; What a device's init.el loads (design/neomoon-next/PLAN.md, "Update that
;; cannot half-load").  It needs Emacs only and nothing of the tree, so it
;; can start a device that holds no file of it yet.
;;
;; The gateway serves the client as one bundle per version: a manifest
;; ("neomoon-bundle 1 VERSION", then a "SHA256 NAME LENGTH" line per file in
;; load order, the order written at build time by `neomoon-reload-order') and the
;; files, framed.  A version lives in versions/VERSION/ under `nm-boot-dir',
;; whole: `nm-boot-stage' builds it from the files fetched and the files the
;; current version already has, and checks every one against the manifest
;; before the directory gets its name.  `nm-boot-switch' loads the whole set
;; in manifest order, never the changed files alone.  A load that fails
;; loads the good version (the last one that started cleanly) whole again,
;; so what runs is never a mix of two, and says so: in the file `failed',
;; which the settings page shows, and as telemetry to the gateway (P3, P4).
;;
;; `nm-boot' is the start: the current version, else a first fetch.  The
;; gateway is reached with the device key over HTTPS with the pinned CA (a
;; phone, a laptop on the VPN) or over the iroh tunnel, where the connection
;; is the login (docs/iroh-tunnel.md).  On the Neomoon APK the tunnel's
;; client is the APK's own (`neomoon-boot-tunnel-start'), paired with
;; `neomoon-boot-tunnel-pair', and the block's key is the device's own
;; secret that only that local client checks.  `nm-boot-install'
;; writes the block into init.el, first in the file.  The update itself, once the client runs, is `neomoon-remote-update'.

;;; Code:

(require 'subr-x)
(require 'seq)
(require 'json)
(require 'url)
(require 'url-util)
(require 'url-http)
(require 'gnutls)
(require 'nsm)

(defvar nm-boot-conf nil
  "This device's link, a plist the init.el block sets.
:url is the gateway's base URL, :key the device key (none over the
tunnel), :pin the SHA-256 of the proxy's root certificate, :device
the device's name and :code a pairing code not traded in yet.")
(defvar nm-boot-dir (locate-user-emacs-file "nm-remote/")
  "Where the versions, the CA and the pointers current, good and failed live.")
(defvar nm-boot-version nil "The version whose files are loaded, or nil.")
(defvar nm-boot-started nil "Non-nil once a version was loaded and started.")
(defvar nm-boot-get-function #'nm-boot--http
  "Called with (PATH HEADERS INSECURE DATA); the body's bytes, or an error.")
(defvar nm-boot-report-function #'nm-boot--send
  "Called with (TYPE TEXT) to file one telemetry entry at the gateway.")

(defvar url-http-response-status)
(defvar neomoon-remote-link-url)
(defvar neomoon-remote-link-key)
(defvar neomoon-remote-link-ca-file)
(declare-function neomoon-remote "neomoon-remote")
(declare-function neomoon-stop "neomoon")

(defconst nm-boot-block
  ";; -*- lexical-binding: t; -*-
;; nm-boot begin: Neomoon's remote client.  Delete this block to remove it.
\(setq nm-boot-conf '%S)
\(let* ((file (locate-user-emacs-file \"nm-remote/nm-boot.el\"))
       (ca (locate-user-emacs-file \"nm-remote/ca.pem\"))
       (url (plist-get nm-boot-conf :url)) (key (plist-get nm-boot-conf :key)))
  (condition-case err
      (progn
        (unless (or (file-exists-p file)
                    (locate-library \"nm-boot\")
                    (not (or (string-prefix-p \"http:\" url) (file-exists-p ca))))
          (make-directory (file-name-directory file) t)
          (require 'url)
          (require 'gnutls)
          (let ((gnutls-trustfiles (list ca)) (gnutls-verify-error t)
                (url-request-extra-headers (and key (string-prefix-p \"https:\" url) (list (cons \"X-Neomoon-Key\" key)))))
            (url-copy-file (concat url \"client/boot.el\") file)))
        (load (if (file-exists-p file) file \"nm-boot\") nil t)
        (nm-boot))
    (error (message \"nm-boot: %%s\" (error-message-string err)))))
;; nm-boot end
"
  "The init.el block; its %S is `nm-boot-conf'.
The gateway writes the same text for a tunnel device (bundle.go), and
tests/contract/nm-boot-block.txt holds the two equal.")

;;; Files

(defun nm-boot--file (&rest parts)
  "The file PARTS, joined, under `nm-boot-dir'."
  (expand-file-name (string-join parts "/") nm-boot-dir))

(defun nm-boot--read (file)
  "The bytes of FILE, or nil when it cannot be read."
  (when (file-readable-p file)
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert-file-contents-literally file)
      (buffer-string))))

(defun nm-boot--write (file bytes)
  "Make BYTES the content of FILE."
  (make-directory (file-name-directory file) t)
  (let ((coding-system-for-write 'binary)) (write-region bytes nil file nil 'silent)))

(defun nm-boot-pointer (name)
  "The version the pointer NAME (current, good) names, when it is held."
  (let ((v (car (split-string (or (nm-boot--read (nm-boot--file name)) "") "\n"))))
    (and (string-match-p "\\`[0-9a-f]\\{12\\}\\'" v)
         (file-readable-p (nm-boot--file "versions" v "manifest")) v)))

(defun nm-boot-failed ()
  "The last failure as (VERSION . TEXT), or nil; VERSION may be empty."
  (when-let* ((text (nm-boot--read (nm-boot--file "failed")))
              (lines (split-string (decode-coding-string text 'utf-8) "\n")))
    (cons (car lines) (string-join (cdr lines) "\n"))))

;;; The manifest and the frames

(defconst nm-boot--line
  "\\([0-9a-f]\\{64\\}\\) \\([A-Za-z0-9_-][A-Za-z0-9._-]*\\.el\\) \\([0-9]+\\)\n"
  "A file's line in a manifest and before its body in the bundle.")

(defun nm-boot-manifest (text)
  "TEXT, a bundle's manifest, as (VERSION (SHA NAME LENGTH)...).
An error when it is none or does not match the version it names."
  (unless (string-match "\\`neomoon-bundle 1 \\([0-9a-f]\\{12\\}\\)\n" text)
    (error "The gateway sent no bundle manifest"))
  (let* ((version (match-string 1 text)) (start (match-end 0)) (pos start) entries)
    (while (eq pos (string-match nm-boot--line text pos))
      (push (list (match-string 1 text) (match-string 2 text)
                  (string-to-number (match-string 3 text)))
            entries)
      (setq pos (match-end 0)))
    (unless (and entries (= pos (length text))
                 (string-prefix-p version (secure-hash 'sha256 (substring text start))))
      (error "The manifest does not match its version %s" version))
    (cons version (nreverse entries))))

(defun nm-boot-frames (bytes)
  "The files framed in BYTES as (NAME SHA . BODY), each checked against its hash."
  (let ((pos 0) out)
    (while (eq pos (string-match nm-boot--line bytes pos))
      (let* ((sum (match-string 1 bytes)) (name (match-string 2 bytes))
             (start (match-end 0))
             (end (+ start (string-to-number (match-string 3 bytes))))
             (body (and (<= end (length bytes)) (substring bytes start end))))
        (unless (equal sum (and body (secure-hash 'sha256 body)))
          (error "%s does not match its hash" name))
        (push (cons name (cons sum body)) out)
        (setq pos (1+ end))))
    out))

(defun nm-boot--held (sum name)
  "The bytes of the current version's file NAME when their hash is SUM."
  (when-let* ((current (nm-boot-pointer "current"))
              (body (nm-boot--read (nm-boot--file "versions" current name))))
    (and (equal sum (secure-hash 'sha256 body)) body)))

(defun nm-boot-missing (manifest)
  "The names of MANIFEST's files the current version does not hold."
  (delq nil (mapcar (lambda (e) (unless (nm-boot--held (car e) (nth 1 e)) (nth 1 e)))
                    (cdr manifest))))

(defun nm-boot-stage (text bytes)
  "Write the version of the manifest TEXT and return its name.
BYTES are the framed files fetched for it, or nil; every other file
comes from the current version.  Each file is checked against the
manifest, and the directory gets its name only when all are there."
  (let* ((manifest (nm-boot-manifest text)) (version (car manifest))
         (dir (nm-boot--file "versions" version)) (tmp (concat dir ".tmp"))
         (frames (and bytes (nm-boot-frames bytes))))
    (delete-directory tmp t)
    (pcase-dolist (`(,sum ,name ,_) (cdr manifest))
      (let ((frame (cdr (assoc name frames))))
        (nm-boot--write (expand-file-name name tmp)
                        (or (and (equal sum (car frame)) (cdr frame))
                            (nm-boot--held sum name)
                            (error "%s of version %s was not fetched" name version)))))
    (nm-boot--write (expand-file-name "manifest" tmp) text)
    (unless (equal version (nm-boot-pointer "current"))
      (delete-directory dir t)
      (rename-file tmp dir))
    (delete-directory tmp t)
    version))

;;; Loading a version

(defun nm-boot-load (version)
  "Load every file of VERSION, in its manifest's order."
  (let* ((dir (nm-boot--file "versions" version))
         (manifest (nm-boot-manifest (or (nm-boot--read (expand-file-name "manifest" dir))
                                         (error "Version %s is not held" version))))
         (all (nm-boot--file "versions")))
    (setq load-path (cons dir (seq-remove (lambda (d) (string-prefix-p all (expand-file-name d)))
                                          load-path)))
    (pcase-dolist (`(,_ ,name ,_) (cdr manifest))
      (unless (string-match-p "\\`\\(evil\\|goto-chg\\)" name) ; libraries: load-path only
        (load (expand-file-name name dir) nil t t)))
    (setq nm-boot-version version)))

(defun nm-boot--launch ()
  "Start the client that is loaded on this device's link."
  (let ((url (plist-get nm-boot-conf :url)))
    (setq neomoon-remote-link-url url
          neomoon-remote-link-key (or (plist-get nm-boot-conf :key) "tunnel")
          neomoon-remote-link-ca-file (and (string-prefix-p "https:" url) (nm-boot--file "ca.pem")))
    (neomoon-remote)))

(defvar nm-boot--trace nil "The backtrace of the last error `nm-boot--try' caught.")

(defun nm-boot--try (version start)
  "Load VERSION whole and, with START, start it.  Nil or the error's text.
The error and its backtrace are left in `nm-boot--trace'."
  (setq nm-boot--trace nil)
  (condition-case err
      (handler-bind ((error (lambda (e)
                              (unless nm-boot--trace
                                (setq nm-boot--trace
                                      (concat (format "%S\n" e)
                                              (with-output-to-string (backtrace))))))))
        (nm-boot-load version)
        (when start (nm-boot--launch))
        (nm-boot--write (nm-boot--file "current") version)
        nil)
    (error (error-message-string err))))

(defun nm-boot--fail (version text)
  "Say that VERSION failed with TEXT: the file `failed', a message, telemetry."
  (nm-boot--write (nm-boot--file "failed")
                  (encode-coding-string (concat version "\n" text) 'utf-8))
  (message "nm-boot: %s" text)
  (ignore-errors
    (funcall nm-boot-report-function "error"
             (concat "nm-boot: " text (and nm-boot--trace (concat "\n" nm-boot--trace))))))

(defun nm-boot-switch (version &optional start)
  "Run VERSION: load it whole and, with START, start the client.
When that fails the good version is loaded whole again (and started
with START) and the failure is said.  The version that runs after
it, or nil when none does."
  (let ((why (nm-boot--try version start)) (good (nm-boot-pointer "good")))
    (cond ((null why) version)
          ((and good (not (equal good version)) (null (nm-boot--try good start)))
           (nm-boot--fail version (format "version %s failed (%s); version %s runs again"
                                          version why good))
           good)
          (t (nm-boot--fail version (format "version %s failed (%s); no good version to go back to"
                                            version why))
             nil))))

;;; Loading a version into the running client

(declare-function neomoon-redraw "neomoon-live")
(declare-function neomoon-reload-snapshot "neomoon-live")

(defun nm-boot--library-p (name)
  "Non-nil when the bundle file NAME is a library, only put on the load-path."
  (string-match-p "\\`\\(evil\\|goto-chg\\)" name))

(defun nm-boot-live (text bytes)
  "Stage the version of manifest TEXT (BYTES: its fetched files), load it live.
Only the files that differ from the running version are loaded, in the
new manifest's order, with no restart; then `neomoon-redraw' does what
follows a load.  The result is reported as telemetry.  A load
that fails is reported, the files it changed are loaded again from the
running version and the new version is never made current: the next
start takes the good one.  The new version's name, or nil."
  (let* ((old nm-boot-version) (new (nm-boot-stage text bytes))
         (was (and old (cdr (nm-boot-manifest
                             (or (nm-boot--read (nm-boot--file "versions" old "manifest")) "")))))
         (changed (seq-filter (lambda (e) (and (not (nm-boot--library-p (nth 1 e)))
                                               (not (member (list (car e) (nth 1 e))
                                                            (mapcar #'butlast was)))))
                              (cdr (nm-boot-manifest text))))
         (names (mapcar (lambda (e) (nth 1 e)) changed))
         (why (progn (setq nm-boot--trace nil)
                     (nm-boot--live-load new names))))
    (cond ((null why)
           (nm-boot--write (nm-boot--file "current") new)
           (setq nm-boot-version new)
           (nm-boot-promote)
           (ignore-errors (neomoon-redraw names) (neomoon-reload-snapshot))
           (nm-boot--live-say (format "live update %s→%s: %d files, no errors" old new (length names)))
           new)
          (t (when old (nm-boot--live-load old names) (ignore-errors (neomoon-redraw names)))
             (nm-boot--live-say (format "live update %s→%s: %d files, error: %s; stays on %s"
                                        old new (length names) why old)
                                "error")
             nil))))

(defun nm-boot--live-load (version names)
  "Load NAMES of VERSION in order, with its directory first on the load-path.
Nil, or the text of the error that stopped it."
  (let ((dir (nm-boot--file "versions" version)))
    (when (file-directory-p dir)
      (setq load-path (cons dir (remove dir load-path)))
      (condition-case err
          (handler-bind ((error (lambda (e)
                                  (unless nm-boot--trace
                                    (setq nm-boot--trace
                                          (concat (format "%S\n" e)
                                                  (with-output-to-string (backtrace))))))))
            (dolist (name names) (load (expand-file-name name dir) nil t t))
            nil)
        (error (error-message-string err))))))

(defun nm-boot--live-say (text &optional type)
  "Message TEXT and file it as telemetry of TYPE (upgrade)."
  (message "nm-boot: %s" text)
  (ignore-errors
    (funcall nm-boot-report-function (or type "upgrade")
             (concat text (and nm-boot--trace (concat "\n" nm-boot--trace))))))

(defun nm-boot-promote ()
  "The current version started cleanly: make it the good one.
Its nm-boot.el becomes the file init.el loads, the other versions
are deleted, and a failure of an earlier version is forgotten."
  (let ((version (nm-boot-pointer "current")) (all (nm-boot--file "versions")))
    (unless (equal version (nm-boot-pointer "good"))
      (nm-boot--write (nm-boot--file "good") version)
      (delete-file (nm-boot--file "failed")))
    (copy-file (nm-boot--file "versions" version "nm-boot.el") (nm-boot--file "nm-boot.el") t)
    (dolist (d (directory-files all nil "\\`[0-9a-f]"))
      (unless (equal d version) (delete-directory (expand-file-name d all) t)))))

;;; The gateway, before the client is loaded

(defun nm-boot--request (path headers insecure data fn)
  "Call FN with the URL of PATH at the gateway, set up for one request.
HEADERS, INSECURE and DATA are as for `nm-boot--http'."
  (let* ((key (plist-get nm-boot-conf :key))
         (gnutls-trustfiles (and (not insecure) (list (nm-boot--file "ca.pem"))))
         (gnutls-verify-error (not insecure))
         (network-security-level (if insecure 'low 'high))
         (nsm-noninteractive (not insecure)) (nsm-settings-file (make-temp-file "nm-nsm"))
         (nsm-permanent-host-settings nil) (nsm-temporary-host-settings nil)
         (url-http-attempt-keepalives nil)
         (url-request-method (if data "POST" "GET")) (url-request-data data)
         (url-request-extra-headers
          (append headers (and key `(("X-Neomoon-Key" . ,key)))
                  (and data '(("Content-Type" . "application/json"))))))
    (funcall fn (concat (plist-get nm-boot-conf :url) path))))

(defvar nm-boot-quick 5
  "Seconds the manifest may take when a start only asks whether there is news.")
(defvar nm-boot--limit nil "When non-nil, the seconds any answer may take.")

(defun nm-boot-wait (path)
  "Seconds the answer to PATH may take: ten minutes for the bundle's files."
  (cond (nm-boot--limit)
        ((string-match-p "\\`client/bundle\\(\\?\\|\\'\\)" path) 600)
        (t 60)))

(defun nm-boot--http (path &optional headers insecure data)
  "The body of PATH at the gateway, as bytes; POST when DATA.
Only the pinned CA is trusted; INSECURE trusts any, for the pin's check.
The whole answer has a minute, the files ten: an iroh relay is slow."
  (let ((buf (condition-case err
                 (nm-boot--request path headers insecure data
                                   (lambda (url)
                                     (url-retrieve-synchronously
                                      url t t (nm-boot-wait path))))
               (error (error "Cannot reach the gateway: %s" (error-message-string err))))))
    (unless buf (error "Cannot reach the gateway (down, offline or not the pinned certificate)"))
    (with-current-buffer buf
      (unwind-protect
          (progn
            (goto-char (point-min))
            (re-search-forward "\r?\n\r?\n" nil t)
            (unless (eql url-http-response-status 200)
              (error "The gateway answered %s: %s" url-http-response-status
                     (string-trim (buffer-substring (point) (min (point-max) (+ (point) 200))))))
            (buffer-substring (point) (point-max)))
        (when-let* ((p (get-buffer-process buf)))
          (set-process-query-on-exit-flag p nil)
          (delete-process p))
        (kill-buffer buf)))))

(defun nm-boot--send (type text)
  "File a telemetry entry of TYPE with TEXT at the gateway, without waiting."
  (nm-boot--request
   "act" nil nil
   (encode-coding-string
    (json-serialize
     `((id . ,(format "nmb-%x-%d" (floor (float-time)) (random 100000)))
       (ts . ,(floor (float-time))) (kind . "telemetry")
       (args . ((type . ,type) (text . ,text)))))
    'utf-8)
   (lambda (url)
     (url-retrieve url (lambda (&rest _) (kill-buffer (current-buffer))) nil t t))))

(defun nm-boot--pin (pem)
  "The SHA-256 of the certificate PEM, as the pairing gives it."
  (ignore-errors
    (secure-hash 'sha256 (base64-decode-string
                          (replace-regexp-in-string "-----[^-]+-----\\|\n\\|\r" "" pem)))))

(defun nm-boot--prepare ()
  "Hold the pinned CA (HTTPS only) and trade a pairing code for the key."
  (let ((ca (nm-boot--file "ca.pem")) (pin (plist-get nm-boot-conf :pin))
        (code (plist-get nm-boot-conf :code)))
    (when (and (string-prefix-p "https:" (plist-get nm-boot-conf :url))
               (not (equal pin (nm-boot--pin (or (nm-boot--read ca) "")))))
      (let ((pem (funcall nm-boot-get-function "ca.crt"
                          (and code `(("X-Neomoon-Pair" . ,(car (split-string code "\\.")))))
                          t)))
        (unless (equal pin (nm-boot--pin pem))
          (error "The gateway's certificate is not the pinned one: pair again"))
        (nm-boot--write ca pem)))
    (when code
      (let ((reply (json-parse-string
                    (decode-coding-string
                     (funcall nm-boot-get-function "pair" nil nil
                              (json-serialize `((code . ,code))))
                     'utf-8)
                    :object-type 'alist)))
        (nm-boot-install (list :url (plist-get nm-boot-conf :url) :key (alist-get 'key reply)
                               :pin pin :device (plist-get nm-boot-conf :device)))))))

(defun nm-boot-fetch (&optional quick)
  "Fetch the gateway's version, blocking, and stage it; its name.
With QUICK the manifest has only `nm-boot-quick' seconds."
  (let* ((text (let ((nm-boot--limit (and quick nm-boot-quick)))
                 (funcall nm-boot-get-function "client/bundle/manifest")))
         (missing (nm-boot-missing (nm-boot-manifest text))))
    (nm-boot-stage text (and missing
                             (funcall nm-boot-get-function
                                      (if (nm-boot-pointer "current")
                                          (concat "client/bundle?files=" (string-join missing ","))
                                        "client/bundle"))))))

;;; init.el

(defun nm-boot--init (&optional block)
  "Take this client's block out of init.el and, with BLOCK, put that in.
It goes first in the file."
  (let ((init (or user-init-file (locate-user-emacs-file "init.el"))))
    (with-temp-buffer
      (when (file-exists-p init) (insert-file-contents init))
      (when (re-search-forward "^;; nm-boot begin" nil t)
        (delete-region (match-beginning 0)
                       (if (re-search-forward "^;; nm-boot end\n?" nil t) (point) (point-max))))
      (when block
        (goto-char (point-min))
        ;; the block opens with the cookie, which counts only as the file's first line: the file's own stays
        (if (looking-at ".*-\\*-.*\n")
            (progn (goto-char (match-end 0))
                   (insert (substring block (1+ (string-search "\n" block)))))
          (insert block)))
      (let ((coding-system-for-write 'utf-8-unix)) (write-region nil nil init nil 'silent)))))

(defun nm-boot-install (conf)
  "Make CONF this device's link and write the block with it into init.el."
  (setq nm-boot-conf conf)
  (nm-boot--init (format nm-boot-block conf)))

(defun nm-boot-adopt (url key device ca-file)
  "Install with a link kept from before: URL, KEY, DEVICE and CA-FILE.
The APK's default.el calls it for a device paired earlier; the certificate in
CA-FILE becomes the pinned one."
  (let ((pem (or (nm-boot--read ca-file) (error "No certificate in %s" ca-file))))
    (nm-boot--write (nm-boot--file "ca.pem") pem)
    (nm-boot-install (list :url url :key key :pin (nm-boot--pin pem) :device device))))

(defun nm-boot-uninstall ()
  "Take the block out of init.el."
  (nm-boot--init))

;;; The iroh tunnel of the APK

(defvar neomoon-boot-tunnel-program '("neomoon-iroh" "libneomoon-iroh.so")
  "The iroh client's names, tried in order on `exec-path'.
The APK ships libneomoon-iroh.so; a laptop has neomoon-iroh from the flake.")
(defvar neomoon-boot-tunnel-port 18443
  "The first local port a tunnel set up over iroh tries.
Another app on the device may hold it: `neomoon-boot-tunnel--settle'.")
(defvar neomoon-boot-tunnel--process nil "The running iroh client, or nil.")
(defvar neomoon-boot-tunnel--quick 0 "The client's exits in a row that came within a minute of its start.")
(defvar neomoon-boot-tunnel-forwards nil
  "The services the running client was started with, in port order, or nil.")
(defvar neomoon-boot-tunnel-link nil
  "The gateway's device link prefix, \"https://<host>/d/\", or nil (none, or an older gateway).")
(defvar neomoon-boot-tunnel-forwards-hook nil "Run with no arguments when the client's forwards changed.")
(declare-function neomoon-defer "neomoon-core")

(defun neomoon-boot-tunnel-program ()
  "The first of `neomoon-boot-tunnel-program' that is here, as a path, or nil."
  (seq-some #'executable-find (ensure-list neomoon-boot-tunnel-program)))

(defun neomoon-boot-tunnel-dir ()
  "The iroh client's directory: its key (`secret') and the host's `host-ticket'."
  (file-name-as-directory (nm-boot--file "iroh")))

(defun neomoon-boot-tunnel--local-port ()
  "The port of this device's own tunnel, or nil when it has none.
It has one when the block has a key and names the local end."
  (let ((url (or (plist-get nm-boot-conf :url) "")))
    (and (plist-get nm-boot-conf :key)
         (string-match "\\`http://127\\.0\\.0\\.1:\\([0-9]+\\)/" url)
         (string-to-number (match-string 1 url)))))

(defun neomoon-boot-tunnel--url (port)
  "The gateway's base URL at the local PORT."
  (format "http://127.0.0.1:%d/" port))

(defun neomoon-boot-tunnel--free-p (port)
  "Non-nil when nothing listens on PORT or on the forwards' ports after it."
  (seq-every-p (lambda (p)
                 (ignore-errors
                   (delete-process (make-network-process :name "nm-boot-port" :server t :noquery t
                                                         :family 'ipv4 :host "127.0.0.1" :service p))
                   t))
               (number-sequence port (+ port (length neomoon-boot-tunnel-forwards)))))

(defun neomoon-boot-tunnel--settle (port)
  "The port the client is to listen on: PORT, or a free one when it is taken.
A second app on the same phone, paired with another host, has the same
first port.  A new port goes into the block, so it stays this device's;
each try is 100 on, clear of the other app's forwards.  A client of our
own that was just stopped may hold PORT a moment longer: wait for it."
  (let ((deadline (+ (float-time) 2)) (free (neomoon-boot-tunnel--free-p port)))
    (while (and (not free) (< (float-time) deadline))
      (sleep-for 0.1)
      (setq free (neomoon-boot-tunnel--free-p port)))
    (if-let* (((not free))
              (new (seq-find #'neomoon-boot-tunnel--free-p
                             (number-sequence neomoon-boot-tunnel-port (+ neomoon-boot-tunnel-port 1900) 100)))
              (url (neomoon-boot-tunnel--url new)))
        (progn
          (message "nm-boot: port %d is taken, the iroh tunnel moves to %d" port new)
          (nm-boot-install (plist-put (copy-sequence nm-boot-conf) :url url))
          ;; a remote that runs already connects to the new end from its next try on
          (when (bound-and-true-p neomoon-remote-link-url) (setq neomoon-remote-link-url url))
          new)
      port)))

(defvar neomoon-boot-tunnel--sides (make-hash-table :test #'equal)
  "For each side link's name, (PROCESS . QUICK): its client and its exits in a row.")

(defun neomoon-boot-tunnel--proc (name)
  "The client of the side link NAME, or of home when NAME is nil."
  (if name (car (gethash name neomoon-boot-tunnel--sides)) neomoon-boot-tunnel--process))

(defun neomoon-boot-tunnel--set-proc (name proc)
  "Keep PROC as the client of the side link NAME (nil: home)."
  (if name
      (puthash name (cons proc (or (cdr (gethash name neomoon-boot-tunnel--sides)) 0))
               neomoon-boot-tunnel--sides)
    (setq neomoon-boot-tunnel--process proc)))

(defun neomoon-boot-tunnel--stop (&optional name)
  "Stop the client of NAME (nil: home), without its sentinel starting it again."
  (when-let* ((old (neomoon-boot-tunnel--proc name)))
    (neomoon-boot-tunnel--set-proc name nil)
    (delete-process old)))

(defun neomoon-boot-tunnel--said (text)
  "TEXT, what the client said: from its error on, else all of it, trimmed.
Rust's hint at a backtrace is left out; a panic says where on one line
and what on the next.  A panic the client caught comes before its error."
  (let ((text (replace-regexp-in-string "^note: run with `RUST_BACKTRACE.*\n?" "" text)))
    (string-trim (if (string-match "^Error: " text) (substring text (match-beginning 0)) text))))

(defun neomoon-boot-tunnel--output (proc text)
  "Keep TEXT, what the client PROC said; note when it listens.
A side link's client says it of its host, which its roles' tabs show too;
home's also goes to the file `failed' and the gateway."
  (when (string-match-p "^listening " text) (process-put proc 'listening t))
  ;; the client's own line about a connection it could not make (the host refusing this node
  ;; is one): said once per run, not the probes of other local programs
  (when (and (not (process-get proc 'said))
             (string-match "^neomoon-iroh: \\(.*\\)$" text)
             (not (string-match-p "without the tunnel's key" (match-string 1 text))))
    (process-put proc 'said t)
    (if-let* ((name (process-get proc 'link)))
        (message "nm-boot: the iroh client of %s: %s" name (match-string 1 text))
      (nm-boot--fail "" (format "the iroh client: %s" (match-string 1 text)))))
  (when (buffer-live-p (process-buffer proc))
    (with-current-buffer (process-buffer proc)
      (goto-char (point-max))
      (insert text)
      (when (> (buffer-size) 65536) (delete-region (point-min) (- (point-max) 32768))))))

;; A forward is one more local port of the same client, `<port>=<service>' after the gateway's.  The
;; gateway names the services this device may reach; one that has no such answer (an older
;; gateway: 404) leaves the client as it always was.

(defun neomoon-boot-tunnel--forward-args (port)
  "The client's forward arguments: PORT+1, +2, ... as `<port>=<name>'."
  (let ((next port))
    (mapcar (lambda (name) (format "%d=%s" (setq next (1+ next)) name)) neomoon-boot-tunnel-forwards)))

(defun neomoon-boot-forwards ()
  "The forwards the client serves, from its forwards.json, in port order, or nil.
Each is (NAME :port N :url URL)."
  (let ((text (nm-boot--read (expand-file-name "forwards.json" (neomoon-boot-tunnel-dir)))))
    (when (and text (not (string-empty-p text)))
      (ignore-errors
        (let ((all (json-parse-string text :object-type 'alist)))
          (sort (mapcar (lambda (e) (list (symbol-name (car e)) :port (alist-get 'port (cdr e))
                                          :url (alist-get 'url (cdr e))))
                        all)
                (lambda (a b) (< (plist-get (cdr a) :port) (plist-get (cdr b) :port)))))))))

(defun neomoon-boot-tunnel-forwards-sync ()
  "Ask the gateway for this device's forwards; restart the client on a change.
An answer that is no list (an older gateway, no link) changes nothing and
says one line.  Non-nil when the client was restarted."
  (interactive)
  (ignore-errors
    (when (neomoon-boot-tunnel--local-port)
      (let* ((nm-boot--limit 5)
             (answer (condition-case err
                         (json-parse-string (funcall nm-boot-get-function "client/forwards")
                                            :object-type 'alist)
                       (error (message "nm-boot: no service forwards (%s)" (error-message-string err)) nil)))
             (got (alist-get 'forwards answer))
             (link (if (null answer) neomoon-boot-tunnel-link
                     (let ((l (alist-get 'link answer)))
                       (and (stringp l) (string-match-p "\\`https://[a-z0-9.-]+/d/\\'" l) l))))
             (names (if (null answer) neomoon-boot-tunnel-forwards
                      (seq-filter (lambda (n) (and (stringp n) (string-match-p "\\`[a-z0-9][a-z0-9_-]\\{0,31\\}\\'" n)))
                                  (append got nil))))
             (link-changed (not (equal link neomoon-boot-tunnel-link))))
        (setq neomoon-boot-tunnel-link link)
        (if (equal names neomoon-boot-tunnel-forwards)
            (when link-changed (run-hooks 'neomoon-boot-tunnel-forwards-hook))
          (setq neomoon-boot-tunnel-forwards names)
          (neomoon-boot-tunnel--stop)
          (neomoon-boot-tunnel-start)
          (run-hooks 'neomoon-boot-tunnel-forwards-hook)
          t)))))

(defun neomoon-boot-tunnel--spawn (name dir port key forwards)
  "Run the client in DIR for the link NAME (nil: home) on PORT and FORWARDS.
It asks KEY of every local connection; the process."
  (let* ((default-directory dir)
         (process-environment (cons (concat "NEOMOON_TUNNEL_KEY=" key) process-environment))
         (proc (make-process
                :name (if name (format "neomoon-iroh-%s" name) "neomoon-iroh")
                :buffer (get-buffer-create (if name (format " *neomoon-iroh %s*" name) " *neomoon-iroh*"))
                :command (append (list (neomoon-boot-tunnel-program) "connect" (number-to-string port))
                                 forwards)
                :connection-type 'pipe :noquery t
                :filter #'neomoon-boot-tunnel--output
                :sentinel #'neomoon-boot-tunnel--exited)))
    (process-put proc 'link name)
    (process-put proc 'started (float-time))
    (neomoon-boot-tunnel--set-proc name proc)
    proc))

(defun neomoon-boot-tunnel-start ()
  "Start the APK's iroh client unless it runs or this device has no tunnel.
It is started with the block's key, which it asks of every local
connection, and waited for until it listens, five seconds at most.
When another program has its port it gets another, kept in the block.
Non-nil when it runs."
  (let ((port (neomoon-boot-tunnel--local-port)))
    (cond ((process-live-p neomoon-boot-tunnel--process))
          ((null port) nil)
          ((not (neomoon-boot-tunnel-program))
           (nm-boot--fail "" "no iroh client: neomoon-iroh is not on exec-path")
           nil)
          ((not (file-exists-p (expand-file-name "host-ticket" (neomoon-boot-tunnel-dir))))
           (nm-boot--fail "" "not paired: M-x neomoon-boot-tunnel-setup")
           nil)
          (t
           (let* ((port (neomoon-boot-tunnel--settle port))
                  (proc (neomoon-boot-tunnel--spawn nil (neomoon-boot-tunnel-dir) port
                                                    (plist-get nm-boot-conf :key)
                                                    (neomoon-boot-tunnel--forward-args port)))
                  (deadline (+ (float-time) 5)))
             (while (and (process-live-p proc) (not (process-get proc 'listening))
                         (< (float-time) deadline))
               (accept-process-output proc 0.1))
             (process-live-p proc))))))

(defun neomoon-boot-tunnel--exited (proc event)
  "Start the iroh client again once PROC, the running one, ended with EVENT.
After a minute of running it starts again at once; one that ends sooner
waits twice as long each time, up to a minute, through `neomoon-defer'."
  (let ((name (process-get proc 'link)))
    (when (and (eq proc (neomoon-boot-tunnel--proc name)) (not (process-live-p proc)))
      (neomoon-boot-tunnel--set-proc name nil)
      (let* ((ran (- (float-time) (or (process-get proc 'started) 0)))
             (before (if name (cdr (gethash name neomoon-boot-tunnel--sides)) neomoon-boot-tunnel--quick))
             (n (if (> ran 60) 0 (1+ before)))
             (wait (if (zerop n) 0 (min 60 (expt 2 n))))
             (who (if name (format " of %s" name) ""))
             (start (if name (lambda () (neomoon-boot-side-start name)) #'neomoon-boot-tunnel-start))
             (said (and (buffer-live-p (process-buffer proc))
                        (with-current-buffer (process-buffer proc)
                          (car (last (split-string (neomoon-boot-tunnel--said (buffer-string))
                                                   "\n" t)))))))
        (if name (puthash name (cons nil n) neomoon-boot-tunnel--sides)
          (setq neomoon-boot-tunnel--quick n))
        (message "nm-boot: the iroh tunnel%s ended (%s%s); it starts again in %ds"
                 who (string-trim event) (if said (concat ": " said) "") wait)
        (when (= n 3)
          (nm-boot--fail "" (format "the iroh client%s ended 3 times within a minute of its start%s"
                                    who (if said (concat ": " said) ""))))
        (cond ((zerop wait) (funcall start))
              ((fboundp 'neomoon-defer)
               (neomoon-defer start wait (if name (list 'neomoon-boot-tunnel name) 'neomoon-boot-tunnel)))
              (t (message "nm-boot: the iroh tunnel%s stays down until Emacs starts again" who)))))))

(defun neomoon-boot-tunnel--key (program)
  "A fresh local key, made by PROGRAM."
  (let ((key (with-temp-buffer
               ;; the client's random secret: Emacs's own `random' is not one
               (and (eql 0 (call-process program nil '(t nil) nil "key"))
                    (string-trim (buffer-string))))))
    (unless (and key (string-match-p "\\`[0-9a-f]\\{32\\}\\'" key))
      (user-error "The iroh client made no key: %s" key))
    key))

(defun neomoon-boot-tunnel--link (program device)
  "Make the local key with PROGRAM, write DEVICE's block and start the client.
The block links to the tunnel's local end with a fresh key of the
device's own, which only the local client checks."
  (let ((key (neomoon-boot-tunnel--key program)))
    (let ((port (or (neomoon-boot-tunnel--local-port) neomoon-boot-tunnel-port)))
      ;; paired again: the running client asks for the old key
      (neomoon-boot-tunnel--stop)
      (nm-boot-install (list :url (neomoon-boot-tunnel--url port) :key key :device device)))
    (or (neomoon-boot-tunnel-start)
        (user-error "The iroh client does not start: see the buffer \" *neomoon-iroh*\""))))

(defun neomoon-boot-tunnel--pair-in (dir ticket code)
  "Have the client in DIR pair with the host of TICKET using CODE.
The program and the name the host gave the device, (PROGRAM . DEVICE)."
  (let ((program (or (neomoon-boot-tunnel-program)
                     (user-error "No iroh client here: neomoon-iroh is not on exec-path")))
        (default-directory dir))
    (make-directory default-directory t)
    (with-temp-buffer
      ;; up to a minute: not `call-process', which leaves Android's screen thread waiting for Emacs
      (let* ((proc (make-process :name "neomoon-iroh-pair" :buffer (current-buffer) :noquery t
                                 :command (list program "pair" ticket code)
                                 :connection-type 'pipe :sentinel #'ignore))
             (status (progn (while (or (accept-process-output proc 0.1) (process-live-p proc)))
                            (process-exit-status proc)))
             (said (neomoon-boot-tunnel--said (buffer-string))))
        (unless (eql status 0) (user-error "Pairing over iroh failed: %s" said))
        (cons program (car (last (split-string said "\n" t))))))))

(defun neomoon-boot-tunnel-pair (ticket code)
  "Pair this device over iroh with the host of TICKET using the pairing CODE.
The client sends the code, keeps the ticket and names the device."
  (pcase-let ((`(,program . ,device) (neomoon-boot-tunnel--pair-in (neomoon-boot-tunnel-dir) ticket code)))
    (neomoon-boot-tunnel--link program device)))

(defun neomoon-boot-tunnel-adopt (secret-file ticket-file device)
  "Keep the node key in SECRET-FILE and the host ticket in TICKET-FILE as DEVICE's.
For a machine that was paired before (a laptop's dumbpipe): the node id
stays, so the host's `allowed' needs no new line."
  (interactive (list (read-file-name "Secret file (64 hex digits): ")
                     (read-file-name "Host ticket file: ")
                     (read-string "Device name: " (system-name))))
  (let ((program (or (neomoon-boot-tunnel-program)
                     (user-error "No iroh client here: neomoon-iroh is not on exec-path")))
        (secret (string-trim (or (nm-boot--read secret-file) "")))
        (ticket (string-trim (or (nm-boot--read ticket-file) "")))
        (default-directory (neomoon-boot-tunnel-dir))
        (kept (nm-boot--file "iroh" "secret")))
    (unless (string-match-p "\\`[0-9a-f]\\{64\\}\\'" secret) (user-error "%s is not a key" secret-file))
    (when (string-empty-p ticket) (user-error "No ticket in %s" ticket-file))
    (when (and (file-exists-p kept) (not (equal secret (string-trim (nm-boot--read kept)))))
      (user-error "This device has another key already: %s" kept))
    (nm-boot--write kept secret)
    (set-file-modes kept #o600)
    (nm-boot--write (nm-boot--file "iroh" "host-ticket") (concat ticket "\n"))
    (neomoon-boot-tunnel--link program device)))

(defun neomoon-boot-tunnel-setup (from &optional ticket-file device)
  "Set this machine up for the iroh tunnel from FROM.
FROM is a neomoon://pair link, which pairs, or a file with the key of an
earlier pairing, which `neomoon-boot-tunnel-adopt' takes with TICKET-FILE
and DEVICE."
  (interactive (let ((from (read-string "Pairing link, or secret file: ")))
                 (if (string-match-p "\\`neomoon:/+pair\\?" from)
                     (list from)
                   (list from (read-file-name "Host ticket file: ")
                         (read-string "Device name: " (system-name))))))
  (if (string-match "\\`neomoon:/+pair\\?\\(.*\\)" from)
      (let* ((query (url-parse-query-string (match-string 1 from)))
             (ticket (cadr (assoc "ticket" query))) (code (cadr (assoc "code" query))))
        (unless (and ticket code) (user-error "The pairing link has no ticket and code"))
        (neomoon-boot-tunnel-pair ticket code))
    (neomoon-boot-tunnel-adopt (expand-file-name from) (expand-file-name ticket-file) device)))

;;; Side links
;;
;; A further host beside home: links/<host>/ holds the client's `secret' and `host-ticket' and
;; `link', the plist (:port N :key K :device D) of its local end, all 0600.  Home's pairing is not
;; touched by any of it.  The client (`neomoon-remote') follows the roles of that host through it.

(defconst neomoon-boot-side-name-regexp "\\`[a-z0-9][a-z0-9-]\\{0,31\\}\\'"
  "What a host's name is made of before it becomes a path.")

(defvar neomoon-boot-sides-hook nil
  "Run with no arguments when a side link was paired, removed or changed port.")

(declare-function neomoon-get "neomoon-core")

(defun neomoon-boot-side-name-p (name)
  "Non-nil when NAME is a host's name, fit to be part of a path."
  (let ((case-fold-search nil))
    (and (stringp name) (string-match-p neomoon-boot-side-name-regexp name) t)))

(defun neomoon-boot-side-dir (name)
  "The directory of the side link NAME; an error for a NAME that is none."
  (unless (neomoon-boot-side-name-p name)
    (user-error "Not a host name: %S" name))
  (file-name-as-directory (nm-boot--file "links" name)))

(defun neomoon-boot-side-conf (name)
  "The plist of the side link NAME, or nil when it has none."
  (when-let* ((text (nm-boot--read (expand-file-name "link" (neomoon-boot-side-dir name))))
              (conf (ignore-errors (car (read-from-string text))))
              ((and (natnump (plist-get conf :port)) (stringp (plist-get conf :key)))))
    conf))

(defun neomoon-boot-sides ()
  "The side links, by name: each (NAME :url URL :key KEY :device D)."
  (let ((all (nm-boot--file "links")))
    (when (file-directory-p all)
      (delq nil (mapcar (lambda (name)
                          (when-let* ((conf (neomoon-boot-side-conf name)))
                            (list name :url (neomoon-boot-tunnel--url (plist-get conf :port))
                                  :key (plist-get conf :key) :device (plist-get conf :device))))
                        (seq-filter #'neomoon-boot-side-name-p (directory-files all nil nil)))))))

(defun neomoon-boot-side--write (dir conf)
  "Write CONF as the `link' of the directory DIR, readable by this user alone."
  (with-file-modes #o600
    (nm-boot--write (expand-file-name "link" dir) (format "%S\n" conf)))
  (set-file-modes (expand-file-name "link" dir) #o600))

(defun neomoon-boot-side--free-port (name)
  "A free local port for the side link NAME, one no other side link has."
  (let ((taken (mapcar (lambda (s) (plist-get (cdr s) :url)) (neomoon-boot-sides)))
        (neomoon-boot-tunnel-forwards nil)) ; a side link has none
    (or (seq-find (lambda (p) (and (not (member (neomoon-boot-tunnel--url p) taken))
                                   (neomoon-boot-tunnel--free-p p)))
                  (number-sequence (+ neomoon-boot-tunnel-port 1000)
                                   (+ neomoon-boot-tunnel-port 2900) 100))
        (user-error "No free local port for %s" name))))

(defun neomoon-boot-side-start (name)
  "Start the client of the side link NAME unless it runs; non-nil when it does.
Nothing waits for it."
  (let ((conf (neomoon-boot-side-conf name)) (dir (neomoon-boot-side-dir name)))
    (cond ((process-live-p (neomoon-boot-tunnel--proc name)) t)
          ((null conf) nil)
          ((not (neomoon-boot-tunnel-program))
           (message "nm-boot: no iroh client for %s: neomoon-iroh is not on exec-path" name)
           nil)
          (t
           (let* ((old (plist-get conf :port))
                  (port (if (let ((neomoon-boot-tunnel-forwards nil)) (neomoon-boot-tunnel--free-p old))
                            old
                          (neomoon-boot-side--free-port name)))) ; another app's: this one moves
             (unless (eql port old)
               (message "nm-boot: port %d is taken, the tunnel to %s moves to %d" old name port)
               (neomoon-boot-side--write dir (plist-put (copy-sequence conf) :port port)))
             (neomoon-boot-tunnel--spawn name dir port (plist-get conf :key) nil)
             (unless (eql port old) (run-hooks 'neomoon-boot-sides-hook))
             t)))))

(defun neomoon-boot-sides-start ()
  "Start each side link's client; one that fails is said, the others go on."
  (pcase-dolist (`(,name . ,_) (neomoon-boot-sides))
    (condition-case err (neomoon-boot-side-start name)
      (error (message "nm-boot: no tunnel to %s: %s" name (error-message-string err))))))

(defun neomoon-boot-side-pair (name ticket code)
  "Pair over iroh with the host NAME beside home, by TICKET and CODE.
A link there already is replaced; a failure leaves everything as it was."
  (let* ((dir (neomoon-boot-side-dir name))
         (tmp (file-name-as-directory (concat (directory-file-name dir) ".new"))))
    (delete-directory tmp t)
    (with-file-modes #o700 (make-directory tmp t))
    (unwind-protect
        (pcase-let* ((`(,program . ,device) (neomoon-boot-tunnel--pair-in tmp ticket code))
                     (key (neomoon-boot-tunnel--key program))
                     (port (or (plist-get (neomoon-boot-side-conf name) :port)
                               (neomoon-boot-side--free-port name))))
          (neomoon-boot-side--write tmp (list :port port :key key :device device))
          (dolist (f '("secret" "host-ticket"))
            (let ((file (expand-file-name f tmp)))
              (when (file-exists-p file) (set-file-modes file #o600))))
          (neomoon-boot-tunnel--stop name)
          (delete-directory dir t)
          (rename-file (directory-file-name tmp) (directory-file-name dir))
          (neomoon-boot-side-start name)
          (run-hooks 'neomoon-boot-sides-hook)
          name)
      (delete-directory tmp t))))

(defun neomoon-boot-side-remove (name)
  "Take the side link NAME away: its client and its directory."
  (let ((dir (neomoon-boot-side-dir name)))
    (neomoon-boot-tunnel--stop name)
    (remhash name neomoon-boot-tunnel--sides)
    (delete-directory dir t)
    (run-hooks 'neomoon-boot-sides-hook)))

;; A ticket is the host's node and where it was reached: the node alone says
;; whether two are one host's, as the addresses change.
(defun neomoon-boot--ticket-node (ticket)
  "The part of TICKET that names the host's node, or all of it when it is short."
  (let ((ticket (string-trim ticket)))
    (if (and (string-prefix-p "endpoint" ticket) (> (length ticket) 60))
        (substring ticket 0 60)
      ticket)))

(defun neomoon-boot-side-of (host ticket gw)
  "The name of the side link a pairing link makes, or nil when it pairs home.
HOST, TICKET and GW are the link's.  Home it is with no pairing yet, no
HOST, or the name, the ticket or the address of home's.  A link with no HOST
and another node than home's takes home's place only when the user says so."
  (let* ((url (plist-get nm-boot-conf :url))
         (home (nm-boot--read (nm-boot--file "iroh" "host-ticket")))
         (other (and ticket home (not (equal (neomoon-boot--ticket-node ticket) (neomoon-boot--ticket-node home))))))
    (cond ((null url) nil)
          ((null host)
           (when (and other (not (yes-or-no-p "This code does not name its host.  Pair with it instead of the present one? ")))
             (user-error "Not paired: the present pairing stays")))
          ((equal host (and (fboundp 'neomoon-get) (neomoon-get "ui/hosts" 'self))) nil)
          ((and ticket home (not other)) nil)
          ((and gw (not ticket) (equal (file-name-as-directory gw) url)) nil)
          ((not (neomoon-boot-side-name-p host))
           (user-error "Not a host name: %S" host))
          (t host))))

;;; The start

(defun nm-boot ()
  "Start the remote client; the version that runs, or nil.
The current version is loaded whole, the good one when that fails;
a device with no version fetches one first; when nothing starts, the
failure is said."
  (interactive)
  (condition-case err
      (let* ((_tunnel (progn
                        ;; the last run's until the gateway answers: a start without them would
                        ;; end their keys, and the browser's open tabs with those
                        (setq neomoon-boot-tunnel-forwards (mapcar #'car (neomoon-boot-forwards)))
                        (neomoon-boot-tunnel-start)))
             (held (nm-boot-pointer "current"))
             (version (progn
                        (unless (and held (not (plist-get nm-boot-conf :code)))
                          (nm-boot--prepare))
                        ;; the served version wins when the gateway answers; offline keeps the held one
                        (or (and held (ignore-errors (nm-boot-fetch t))) held (nm-boot-fetch))))
             (runs (nm-boot-switch version t)))
        (unless runs
          ;; nothing runs: the gateway may serve a version that does
          (let ((served (ignore-errors (nm-boot-fetch))))
            (when (and served (not (equal served version)))
              (setq version served runs (nm-boot-switch served t)))))
        (when runs
          (setq nm-boot-started t)
          ;; the forwards after the start, so a slow gateway never holds it
          (when (fboundp 'neomoon-defer)
            (neomoon-defer #'neomoon-boot-tunnel-forwards-sync 1 'neomoon-boot-forwards))
          (when (equal runs version) (nm-boot-promote)))
        runs)
    (error (nm-boot--fail "" (format "no start: %s" (error-message-string err)))
           nil)))

(provide 'nm-boot)
;;; nm-boot.el ends here
