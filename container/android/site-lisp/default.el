;;; default.el --- Neomoon's start on a phone -*- lexical-binding: t -*-

;; Loaded after the user's init file.  A paired device has the nm-boot
;; block in init.el, which sets `nm-boot-conf'; when that block could not
;; load its own copy of nm-boot, the copy shipped in the APK starts the
;; client.  A device the old client already paired keeps its key and starts
;; with no QR code.  A device that is not paired yet, or whose client does not start, shows how to
;; pair it.  An APK that carries a pairing link not tried before pairs the device, again too.

;;; Code:

(require 'cl-lib)
(defvar nm-boot-conf)
(defvar nm-boot-started)
(declare-function nm-boot "nm-boot")
(declare-function nm-boot--file "nm-boot")
(declare-function nm-boot--read "nm-boot")
(declare-function nm-boot--write "nm-boot")
(declare-function nm-boot-install "nm-boot")
(declare-function neomoon-boot-tunnel-pair "nm-boot")
(declare-function neomoon-boot-tunnel-program "nm-boot")
(declare-function neomoon-boot-side-of "nm-boot")
(declare-function neomoon-boot-side-pair "nm-boot")
(defvar server-process)

(defun neomoon-pair (url code pin)
  "Pair this device with the gateway at URL using pairing CODE and PIN.
PIN is the SHA-256 of the proxy's root certificate, as neomoon-devices-pair shows it."
  (interactive
   (list (read-string "Gateway URL: " "https://")
         (read-string "Pairing code: ")
         (read-string "Certificate pin: ")))
  (require 'nm-boot)
  (nm-boot-install (list :url (file-name-as-directory url) :code code
                         :pin pin :device (system-name)))
  (nm-boot))

(defconst neomoon-pair-uri-regexp "neomoon:/+pair\\?\\([^ \t\n]*\\)"
  "Matches a pairing link; group 1 is its query.
The link can arrive as a file name, behind a directory emacsclient adds.")

(defun neomoon-pair-uri (uri)
  "Pair this device with the link URI, neomoon://pair?gw=..&code=..&pin=..[&ticket=..&host=..]
The desktop's neomoon-devices-pair shows it as a QR code.  With a ticket
it pairs over iroh, through the APK's own client; else over HTTPS.  A link
of a host other than the one this device is paired with adds that one beside
it (`neomoon-boot-side-of'), over iroh; home's pairing stays."
  (unless (string-match neomoon-pair-uri-regexp uri)
    (user-error "Not a Neomoon pairing link: %s" uri))
  (require 'url-util)
  (require 'nm-boot)
  (let* ((query (url-parse-query-string (match-string 1 uri)))
         (get (lambda (k) (car (alist-get k query nil nil #'equal))))
         (gw (funcall get "gw")) (code (funcall get "code"))
         (pin (funcall get "pin")) (ticket (funcall get "ticket"))
         ;; an nm-boot from before side links pairs home, as it did
         (side (and (fboundp 'neomoon-boot-side-of) (neomoon-boot-side-of (funcall get "host") ticket gw))))
    (cond (side
           (unless (and ticket code (neomoon-boot-tunnel-program))
             (user-error "A second host is paired over iroh, and this link has no ticket"))
           (neomoon-boot-side-pair side ticket code))
          ((and ticket code (neomoon-boot-tunnel-program))
           (neomoon-boot-tunnel-pair ticket code)
           (nm-boot))
          ((and gw code pin (string-prefix-p "https://" gw))
           (neomoon-pair gw code pin))
          (t (user-error "The pairing link lacks a ticket, or gw, code and pin")))))

(defun neomoon--pair-arg ()
  "Pair from a link given on the command line; see `command-line-functions'."
  (let ((arg (symbol-value 'argi)))
    (when (string-match-p neomoon-pair-uri-regexp arg)
      (neomoon--pair-later arg)
      t)))

(defvar neomoon--pair-tried nil "The link of the last pairing that failed and why, (URI . TEXT), or nil.")

(defun neomoon--pair-now (uri)
  "Pair from the link URI; when that fails show why, and how to try again."
  (setq neomoon--pair-tried nil)
  (message "Pairing...")
  (condition-case err
      (progn (neomoon-pair-uri uri)
             (unless nm-boot-started (error "Paired, but Neomoon did not start: see *Messages*"))
             (message "Paired"))
    (error (setq neomoon--pair-tried (cons uri (error-message-string err)))
           (message "%s" (cdr neomoon--pair-tried))
           (switch-to-buffer (neomoon-pair-buffer)))))

(defun neomoon--pair-later (uri &optional until)
  "Pair from the link URI once Android's permission questions are answered.
NeomoonPush keeps the file `asking' while they are open; a pairing beside
them holds up the screen.  UNTIL is when to go on without an answer."
  (require 'nm-boot)
  (let ((until (or until (+ (float-time) 120))))
    (run-at-time 0.3 nil (lambda ()
                           (if (and (file-exists-p (nm-boot--file "asking")) (< (float-time) until))
                               (neomoon--pair-later uri until)
                             (neomoon--pair-now uri))))))

(defun neomoon--pair-visit (fn files &rest args)
  "Pair later from the links among FILES; call FN with the rest and ARGS.
An :around advice of `server-visit-files' for links emacsclient passes.
Pairing takes longer than emacsclient waits, so it runs after the answer."
  (let (rest)
    (dolist (f files)
      (if (string-match-p neomoon-pair-uri-regexp (car f))
          (neomoon--pair-later (car f))
        (push f rest)))
    (apply fn (nreverse rest) args)))

(defun neomoon--open-arg ()
  "Take a notification's neomoon://open, a share's neomoon://share or a device
link's neomoon://d/<service> off
the command line.  nm-phone-intent reads it from `command-line-args' once
Neomoon starts."
  (string-match-p "\\`neomoon:/+\\(?:\\(?:open\\|share\\)\\?\\|d/\\)" (symbol-value 'argi)))

(add-hook 'command-line-functions #'neomoon--pair-arg)
(add-hook 'command-line-functions #'neomoon--open-arg)
(advice-add 'server-visit-files :around #'neomoon--pair-visit)
;; A link opened while Neomoon runs comes through emacsclient, which needs the server.
(unless noninteractive
  (require 'server)
  (unless (process-live-p server-process) (server-start)))

;; The pairing link the gateway stamped into this APK (an extra pair in its signing block, which
;; the signature does not cover): a phone that installed the APK from the desktop's QR code pairs
;; itself at its first start.
(defconst neomoon-stamp-id #x4e4d5041 "The ID of the stamped pair in the APK Signing Block.")

(defun neomoon--apk-bytes (file start end)
  "The bytes of FILE from START to END, as a unibyte string."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file nil start end)
    (buffer-string)))

(defun neomoon--le (bytes pos n)
  "The N-byte little-endian number in BYTES at POS."
  (let ((v 0))
    (dotimes (i n) (setq v (+ v (ash (aref bytes (+ pos i)) (* 8 i)))))
    v))

(defun neomoon-apk-path ()
  "The path of this app's APK, from EMACS_CLASS_PATH or the maps of this process."
  (or (let ((p (getenv "EMACS_CLASS_PATH"))) (and p (string-suffix-p ".apk" p) (file-readable-p p) p))
      (with-temp-buffer
        (insert-file-contents "/proc/self/maps")
        (and (re-search-forward " \\(/[^ \n]*/base\\.apk\\)$" nil t) (match-string 1)))))

(defun neomoon-apk-stamp (file)
  "The value of the stamped pair in the signing block of the APK FILE, or nil."
  (let* ((size (file-attribute-size (file-attributes file)))
         (tail (neomoon--apk-bytes file (max 0 (- size 65557)) size))
         (eocd (cl-loop for i downfrom (- (length tail) 22) to 0
                        when (equal (substring tail i (+ i 4)) "PK\5\6") return i))
         (cd (and eocd (neomoon--le tail (+ eocd 16) 4)))
         (foot (and cd (> cd 32) (neomoon--apk-bytes file (- cd 24) cd))))
    (when (and foot (equal (substring foot 8) "APK Sig Block 42"))
      (let* ((bs (neomoon--le foot 0 4))
             (pairs (neomoon--apk-bytes file (- cd bs) (- cd 24)))
             (pos 0) value)
        (while (and (not value) (<= (+ pos 12) (length pairs)))
          (let ((len (neomoon--le pairs pos 4)))
            (when (= (neomoon--le pairs (+ pos 8) 4) neomoon-stamp-id)
              (setq value (decode-coding-string (substring pairs (+ pos 12) (+ pos 8 len)) 'utf-8)))
            (setq pos (+ pos 8 len))))
        value))))

(defun neomoon-pair-from-apk ()
  "Pair with the link stamped into this APK unless it was tried; never signal.
A code works once, so a link is tried once: an APK installed over this one
from a new QR code has another, and pairs a paired device again."
  (condition-case err
      (let* ((apk (neomoon-apk-path)) (link (and apk (neomoon-apk-stamp apk)))
             (tried (nm-boot--file "stamp")) (sum (and link (secure-hash 'sha256 link))))
        (when (and link (string-match-p neomoon-pair-uri-regexp link)
                   (not (equal sum (nm-boot--read tried))))
          (nm-boot--write tried sum)
          (neomoon--pair-later link)
          t))
    (error (message "Pairing from the APK failed: %s" (error-message-string err)) nil)))

(defun neomoon-pair-buffer ()
  "The buffer a device starts in that is not paired, or whose client does not start."
  (with-current-buffer (get-buffer-create "*Pair this device*")
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert (propertize "Pair this device\n\n" 'face 'bold)
              (if neomoon--pair-tried (concat (propertize (cdr neomoon--pair-tried) 'face 'error) "\n\n") "")
              "On the desktop, run neomoon-devices-pair and scan its QR code with the\ncamera.  Or type its URL, code and pin here.\n\n")
      (when neomoon--pair-tried
        (insert-text-button "Try again" 'action (lambda (_) (neomoon--pair-now (car neomoon--pair-tried))))
        (insert "   "))
      (insert-text-button "Pair" 'action (lambda (_) (call-interactively #'neomoon-pair)))
      (insert "\n"))
    (special-mode)
    (current-buffer)))

;; The old client's link, kept as `homun-conf' in init.el, and the certificate it trusts in
;; `neomoon-dir'.  Rename compat: the new client's own files know nothing of it.
(defvar homun-conf)
(defvar neomoon-dir)
(declare-function nm-boot-adopt "nm-boot")
(declare-function homun-start "ext:homun-init")

(defun neomoon-adopt-paired ()
  "Take the old client's link when it holds a device key; non-nil if taken.
Only a link with an address and a key counts: one that waits for a
pairing code is left to the pairing.  The gateway still checks the key
at every request, so no device gains access it did not have."
  (let* ((old (and (boundp 'homun-conf) homun-conf))
         (url (plist-get old :url)) (key (plist-get old :key))
         (device (or (plist-get old :device) (system-name)))
         (ca (and (boundp 'neomoon-dir) neomoon-dir
                  (expand-file-name "ca.pem" neomoon-dir))))
    (when (and (stringp url) (stringp key) (not (string-empty-p key))
               (not (plist-get old :code)))
      (cond ((not (string-prefix-p "https:" url))
             (nm-boot-install (list :url url :key key :device device))
             t)
            ((and ca (file-readable-p ca))
             (nm-boot-adopt url key device ca)
             t)))))

(cond ((featurep 'nm-boot))             ; the init.el block started it
      ((bound-and-true-p nm-boot-conf)
       (require 'nm-boot)
       (nm-boot))
      ((progn (require 'nm-boot nil t)
              (neomoon-adopt-paired))
       ;; paired already with the old client's key: no QR code
       (nm-boot)))

(require 'nm-boot)
(unless nm-boot-started (setq initial-buffer-choice #'neomoon-pair-buffer))
(neomoon-pair-from-apk)

;;; default.el ends here
