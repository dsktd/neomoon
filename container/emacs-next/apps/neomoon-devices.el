;;; neomoon-devices.el --- The desktop's side of devices: pair one, mirror the look to it -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; A remote client is this tree on a device, reached through the gateway.  The
;; desktop pairs it (a code, shown as the QR code of a neomoon://pair link, and
;; the line that installs the boot where the Neomoon app is not) and writes its
;; look for the client to apply; no path and no secret travels.  The APK
;; defines the `neomoon-pair' names, so none is defined here.  Terms: see
;; neomoon.el.


;;;; Structure:

;; Two apps, one `neomoon-app' form each, so each switches off alone; :was names the
;; id it had (`nm-pair', `nm-look'), which `neomoon-apps-disabled' still takes.  The
;; view `pair'; look/look.json under the services as the document "look".

;; `neomoon-devices-pair-device', `-pair-port' (8443), `-pair-ttl' (600 s) and
;; `-look-max-source' (64 KiB): the old names of these still work.


;;;; Usage:

;; `neomoon-devices-pair' (P) makes a code and shows its QR code.  The look is
;; published and applied by itself, when a theme or a setting changes.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'url-util)
(require 'neomoon)
(require 'neomoon-core)
(require 'neomoon-frame)
(require 'neomoon-view)


;;;; Customization

(defgroup neomoon-devices nil "Pairing a device and mirroring the desktop's look to it."
  :group 'neomoon :prefix "neomoon-devices-")     ; `neomoon' once neomoon.el has it (step 20)

(defconst neomoon-devices-pair-device "neomoon-phone"
  "The name of the device the next pairing is for: [a-z0-9-], at most 32.")
(defconst neomoon-devices-pair-port 8443 "The proxy's TLS port as a device reaches it.")
(defconst neomoon-devices-pair-ttl 600 "Seconds a pairing code stays valid.")
(defconst neomoon-devices-look-max-source 65536 "The largest theme source (bytes) that is sent.")
(defvar neomoon-devices-pair-qrencode '("nix" "shell" "nixpkgs#qrencode" "-c" "qrencode")
  "The qrencode command; it is asked for an SVG on its output.")


;;;; Pairing
;; A code (once, ten minutes), its page and the QR link, for the gateway.

(defun neomoon-devices--pair-random (bytes)
  "BYTES random bytes from the kernel, in hex."
  (let ((out (neomoon-proc-sync (list "od" "-An" "-N" (number-to-string bytes) "-tx1"
                                 "/dev/urandom"))))
    (unless (eql (car out) 0) (user-error "No random bytes: od failed"))
    (replace-regexp-in-string "[ \n]" "" (cdr out))))

(defun neomoon-devices--pair-proxy (name)
  "The text of the proxy's file NAME, or a `user-error' that says what to do."
  (let ((file (neomoon-service-file (concat "proxy/" name))))
    (unless (file-readable-p file) (user-error "No %s yet: start the proxy first" file))
    (neomoon-source-text file)))

(defun neomoon-devices--pair-host ()
  "The first name of the proxy's certificate a device can reach.
A `user-error' while the proxy has no login: it answers nobody then."
  (unless (seq-some (lambda (name) (file-exists-p (neomoon-service-file (concat "proxy/" name)))) '("users" "open"))
    (user-error "The proxy lets nobody in yet: run claude-services proxy-password"))
  (or (seq-find (lambda (h) (and (string-match-p "\\`[A-Za-z0-9._-]+\\'" h)
                                 (not (member h '("127.0.0.1" "localhost")))))
                (split-string (or (ignore-errors (neomoon-devices--pair-proxy "hosts")) "") "\n" t))
      (user-error "No host for the device: put its name or address in %s"
                  (neomoon-service-file "proxy/hosts"))))

(defun neomoon-devices--pair-base (host)
  "The gateway's address behind the proxy on HOST."
  (format "https://%s:%d/neomoon-gateway/" host neomoon-devices-pair-port))

(defun neomoon-devices--pair-lan ()
  "This host's first address on the LAN, as the host service writes it, or nil."
  (let ((file (neomoon-service-file "neomoon-iroh/lan-addrs")))
    (and (file-readable-p file)
         (let ((text (neomoon-source-text file)))
           (and (string-match "^\\([0-9.]+\\):[0-9]+$" text) (match-string 1 text))))))

(defun neomoon-devices--pair-pin ()
  "The SHA-256 of the proxy's root certificate (DER)."
  (secure-hash 'sha256 (base64-decode-string
                        (replace-regexp-in-string "-----[^-]+-----\\|\n\\|\r" ""
                                                  (neomoon-devices--pair-proxy "root.crt")))))

(defun neomoon-devices-pair-line (conf)
  "The text that, evaluated on a device, installs the boot with CONF and starts."
  (concat
   ";;; -*- lexical-binding: t -*-\n"
   (let ((print-escape-newlines t))
     (prin1-to-string
      `(let ((file (locate-user-emacs-file "nm-remote/nm-boot.el"))
             (coding-system-for-write 'utf-8-unix))
         (make-directory (file-name-directory file) t)
         (write-region ,(neomoon-source-text (expand-file-name "remote/nm-boot.el" neomoon-dir)) ; writes: boot
                       nil file nil 'silent)
         (load file nil t)
         (nm-boot-install ',conf)
         (nm-boot))))
   "\n"))

(defun neomoon-devices-pair-link (base code pin &optional ticket)
  "The neomoon:// link that pairs the app with the gateway at BASE.
CODE is the pairing code, PIN the SHA-256 of the proxy's root, TICKET
neomoon-iroh's (its node and relay, no secret), for a pairing over iroh,
which needs no BASE and PIN."
  (concat "neomoon://pair?"
          (url-build-query-string (seq-filter #'cadr `(("gw" ,base) ("code" ,code) ("pin" ,pin) ("ticket" ,ticket))))))

(defun neomoon-devices-pair-apk-url (base link)
  "The URL under the gateway at BASE that serves the APK stamped with LINK.
One scan of its QR code downloads an app that pairs itself at its first start."
  (concat base "client/pair/neomoon.apk?link=" (url-hexify-string link)))

(defun neomoon-devices-pair-make (name)
  "Write a pairing for the device NAME; the document ui/pair of it.
Its page is had over HTTPS, from the proxy.  Where iroh runs the client pairs
over that, so the proxy needs no login: it still serves the stamped APK, at
the host's address on the LAN."
  (unless (and (string-match-p "\\`[a-z0-9][a-z0-9-]\\{0,31\\}\\'" name)
               (not (member name '("host" "neomoon-desktop"))))
    (user-error "A device name is [a-z0-9-], at most 32, and not the desktop's"))
  (let* ((id (neomoon-devices--pair-random 8)) (secret (neomoon-devices--pair-random 16))
         (code (concat id "." secret))
         (dir (neomoon-service-file "neomoon-gateway/pair/"))
         (ticket (let ((file (neomoon-service-file "neomoon-iroh/ticket")))
                   (and (file-readable-p file) (string-trim (neomoon-source-text file)))))
         (web (condition-case err
                  (list :url (neomoon-devices--pair-base (neomoon-devices--pair-host))
                        :pin (neomoon-devices--pair-pin))
                (user-error (unless ticket (signal (car err) (cdr err))))))
         (base (plist-get web :url))
         (from (or base (when-let* ((lan (neomoon-devices--pair-lan))) (neomoon-devices--pair-base lan))))
         (link (neomoon-devices-pair-link base code (plist-get web :pin) ticket))
         (now (floor (float-time)))
         (line (and web (neomoon-devices-pair-line (append web (list :code code :device name))))))
    (neomoon-file-write (concat dir id ".json")
                    (json-serialize `((name . ,name) (sha256 . ,(secure-hash 'sha256 secret))
                                      (created . ,now) (expires . ,(+ now neomoon-devices-pair-ttl))
                                      (secrets . :false)
                                      (readonly . :false) (alarms . :false)))
                    #o600)
    (when web (neomoon-file-write (concat dir id ".line") line #o600))
    `((device . ,name) (link . ,link)
      ,@(and web `((url . ,(concat base "p/" id)) (line . ,line)))
      ,@(and from `((apk . ,(neomoon-devices-pair-apk-url from link))))
      (expires . ,(+ now neomoon-devices-pair-ttl)))))

(defun neomoon-devices--pair-svg (out)
  "The SVG in OUT, a command's output, or nil.
A first `nix shell' prints what it fetches before it; with that in
front `create-image' still makes an image, but an empty one."
  (when-let* ((start (string-search "<svg" out)))
    (let ((end (string-search "</svg>" out start)))
      (substring out start (and end (+ end (length "</svg>")))))))

(defun neomoon-devices--pair-scan ()
  "What the QR code says: where the stamped APK is, else the link for the app.
The link too once the user said that the phone has the app."
  (or (and (not (neomoon-get "ui/pair" 'has-app)) (neomoon-get "ui/pair" 'apk)) (neomoon-get "ui/pair" 'link)))

(defun neomoon-devices--pair-has-app (has)
  "Draw the QR code for a phone that HAS the app, or for one that needs it."
  (neomoon-ui-set "pair" `((has-app . ,has)
                           ,@(seq-remove (lambda (c) (memq (car c) '(qr has-app))) (neomoon-get "ui/pair"))))
  (neomoon-devices--pair-qr (neomoon-devices--pair-scan)))

(defun neomoon-devices--pair-qr (url)
  "Draw URL, what `neomoon-devices--pair-scan' says, as a QR code into ui/pair.
Only when qrencode answers."
  (neomoon-proc-run (append neomoon-devices-pair-qrencode (list "-t" "SVG" "-s" "4" "-l" "L" "-o" "-" url))
               (lambda (code out)
                 (when (equal url (neomoon-devices--pair-scan))
                   (neomoon-ui-set "pair" (cons (cons 'qr (or (and (eql code 0) (neomoon-devices--pair-svg out)) 'none))
                                           (assq-delete-all 'qr (copy-alist (neomoon-get "ui/pair")))))))
               120))

(defun neomoon-devices--pair-nodes (_)
  "The page: the head, the proxy's code and address, the link, the buttons."
  (let* ((doc (neomoon-get "ui/pair")) (url (alist-get 'url doc)))
    (if (null doc) (list (cons "none" '(none)))
      `(("head" head ,(alist-get 'device doc) ,(alist-get 'expires doc)
         ,(cond ((null (alist-get 'apk doc)) nil) ((alist-get 'has-app doc) 'link) (t 'apk)))
        ("qr" qr ,(alist-get 'qr doc))
        ("url" url ,url ,(alist-get 'link doc))))))

(defun neomoon-devices--pair-draw (data _)
  "The text of the node DATA of the pair view."
  (pcase data
    ('(none) (concat "No pairing yet.  " (neomoon-widget-button "New code" 'primary #'neomoon-devices-pair) "\n"))
    (`(head ,device ,expires ,scan)
     (concat (propertize (format "Pair %s" device) 'face 'neomoon-title) "\n"
             (propertize (concat (format-time-string "One use, until %H:%M." expires)
                                 (if (eq scan 'apk) "  Scan the code with the camera: it installs Neomoon already paired."
                                   "  Scan the code with the camera of a phone that has the app.")
                                 "\n\n")
                         'face 'neomoon-time)
             (and scan (concat (neomoon-widget-button (if (eq scan 'apk) "The phone has the app" "The phone needs the app")
                                                      'secondary (lambda () (neomoon-devices--pair-has-app (eq scan 'apk))))
                               "\n\n"))))
    (`(qr ,qr)
     (let ((image (and (stringp qr) (display-graphic-p) (image-type-available-p 'svg)
                       (ignore-errors (create-image qr 'svg t)))))
       (cond (image (concat (propertize " " 'display image) "\n"))
             ((null qr) (propertize "drawing the code\n" 'face 'neomoon-time))
             (t (propertize "(no QR code here: open the address on the device)\n"
                            'face 'neomoon-time)))))
    (`(url ,url ,link)
     (concat (and url (concat url "\n"))
             (propertize "For a phone that has the app, open or paste; on a laptop, neom remote open '<it>':\n" 'face 'neomoon-time)
             (or link "") "\n\n"
             (neomoon-widget-button "New code" 'primary #'neomoon-devices-pair)
             (mapconcat (lambda (b) (concat "  " (neomoon-widget-button (car b) 'secondary
                                                                        (lambda () (kill-new (neomoon-get "ui/pair" (cdr b))) (message "Copied")))))
                        `(("Copy link" . link) ,@(and url '(("Copy line" . line)))) "")
             "\n"))))

(neomoon-defview pair
  :reads '(("ui/pair"))
  :nodes #'neomoon-devices--pair-nodes
  :draw #'neomoon-devices--pair-draw)

(defun neomoon-devices-pair ()
  "Make a pairing code for `neomoon-devices-pair-device' and show its link."
  (interactive)
  (neomoon-ui-set "pair" (neomoon-devices-pair-make neomoon-devices-pair-device))
  (neomoon-devices--pair-qr (neomoon-devices--pair-scan))
  (when (neomoon-can 'cli)
    (ignore-errors (delete-file (neomoon-service-file "neomoon-gateway/disabled")))
    (when (executable-find "claude-services")
      (neomoon-proc-run '("claude-services" "start" "neomoon-gateway") #'ignore)))
  (neomoon-region-pin 'stage 'pair) (or (neomoon-region-show 'stage) (pop-to-buffer (neomoon-view-open 'pair))))   ; the stage starts hidden

;;;; The look
;; What travels and what never does, the desktop's capture, a client's apply.

(defconst neomoon-devices--look-face-attrs
  '(:foreground :background :weight :slant :underline :overline :strike-through :box
                :inverse-video :extend :inherit :height :width :distant-foreground)
  "The attributes of a face that travel; fonts have a section of their own.")

(defconst neomoon-devices--look-base-faces
  '(default cursor region fringe mode-line mode-line-inactive header-line link shadow highlight
            minibuffer-prompt error warning success bold italic line-number vertical-border
            secondary-selection isearch lazy-highlight)
  "The faces besides nm- and neomoon- ones that carry the desktop's colours.")

(defconst neomoon-devices--look-private
  (concat "\\(path\\|dir\\|file\\|url\\|key\\|token\\|secret\\|password\\|socket\\|host\\|root\\|"
          "command\\|link\\|device\\|user\\|mail\\|address\\|credential\\)")
  "A setting whose name matches is host-specific or secret.")
(defconst neomoon-devices--look-own-settings '(neomoon-apps neomoon-apps-disabled neomoon-roles neomoon-preset-zoom)
  "Settings that describe the host's wiring or its screen, not its look.")
(defconst neomoon-devices--look-theme-heads
  '(deftheme custom-theme-set-faces custom-theme-set-variables provide-theme provide)
  "The only top-level forms a theme source may have.")

(deftheme neomoon-devices-look "The desktop's face specs, applied where its theme is missing.")

(defvar read-eval)
(defvar neomoon-devices--look-sub nil "The subscription to the document \"look\".")
(defvar neomoon-devices--look-local-sub nil "The subscription to the settings, on the desktop.")
(defvar neomoon-devices--look-missing-fonts nil "The families already reported as not installed.")
(defvar neomoon-devices--look-written nil "The text of the file as last written.")


(defun neomoon-devices--look-private-p (var value)
  "Non-nil when the setting VAR with VALUE is host-specific or secret."
  (or (memq var neomoon-devices--look-own-settings)
      (string-match-p neomoon-devices--look-private (symbol-name var))
      (string-match-p "\"\\(/\\|~\\|[a-z]+://\\)" (prin1-to-string value))))

(defun neomoon-devices--look-plain-p (v)
  "Non-nil when V is made of symbols, numbers, strings and proper lists of them."
  (cond ((or (symbolp v) (numberp v)) t)
        ((stringp v) (not (string-match-p "[/\\]" v)))
        ((proper-list-p v) (cl-every #'neomoon-devices--look-plain-p v))))

(defun neomoon-devices--look-frame ()
  "The frame whose look travels: a window's, never the daemon's own terminal frame
while there is another; nil when no window is open."
  (if (display-graphic-p) (selected-frame) (seq-find #'display-graphic-p (frame-list))))

(defun neomoon-devices--look-spec (face)
  "The own attributes of FACE that travel, as a plist."
  (let (plist)
    (pcase-dolist (`(,attr . ,value) (face-all-attributes face (or (neomoon-devices--look-frame) (selected-frame))))
      (when (and (memq attr neomoon-devices--look-face-attrs) value (not (eq value 'unspecified))
                 (not (and (eq attr :height) (integerp value)))
                 (neomoon-devices--look-plain-p value))
        (setq plist (plist-put plist attr value))))
    plist))

(defun neomoon-devices--look-faces ()
  "The faces section: name and printed spec of every nm-, neomoon- and base face."
  (cl-loop for face in (append neomoon-devices--look-base-faces
                               (seq-filter (lambda (f) (string-match-p "\\`\\(nm\\|neomoon\\)-" (symbol-name f)))
                                           (face-list)))
           for spec = (neomoon-devices--look-spec face)
           when spec collect (cons (symbol-name face) (prin1-to-string spec))))

(defun neomoon-devices--look-theme-source (name)
  "The source of the theme NAME when it is not built in and small, else nil."
  (let* ((dirs (cl-loop for d in custom-theme-load-path
                        for dir = (if (eq d 'custom-theme-directory) custom-theme-directory d)
                        when (stringp dir) collect (expand-file-name dir)))
         (file (locate-file (format "%s-theme.el" name) dirs)))
    (when (and file (<= (file-attribute-size (file-attributes file)) neomoon-devices-look-max-source))
      (neomoon-source-text file))))

(defun neomoon-devices--look-themes ()
  "The theme section: each enabled theme with its order, oldest first."
  (cl-loop for name in (reverse (remq 'neomoon-devices-look custom-enabled-themes))
           for i from 0
           collect `(,(symbol-name name) . ((order . ,i) (source . ,(neomoon-devices--look-theme-source name))))))

(defun neomoon-devices--look-font ()
  "The font section: family and size of default, families of the pitch faces.
None with no window open: the terminal frame's font is \"default\", of height 1."
  (when-let* ((frame (neomoon-devices--look-frame))
              (family (lambda (f) (let ((x (face-attribute f :family frame)))
                                    (and (stringp x) (not (string= x "unspecified")) x))))
              (height (face-attribute 'default :height frame)))
    (delq nil
          (list (when-let* ((x (funcall family 'default)))
                  `("default" . ((family . ,x) ,@(and (integerp height) `((height . ,(if (fboundp 'neomoon-preset-unzoomed) (neomoon-preset-unzoomed height) height)))))))
                (when-let* ((x (funcall family 'fixed-pitch))) `("fixed-pitch" . ((family . ,x))))
                (when-let* ((x (funcall family 'variable-pitch))) `("variable-pitch" . ((family . ,x))))))))

(defun neomoon-devices--look-settings ()
  "The settings section: the user's choices, printed, without the private ones."
  (cl-loop for (var . value) in (neomoon-get "ui/settings")
           unless (neomoon-devices--look-private-p var value)
           collect (cons (symbol-name var) (prin1-to-string value))))

(defun neomoon-devices-look-capture ()
  "The look of this editor as the sections of the document."
  `(("theme" . ,(neomoon-devices--look-themes)) ("faces" . ,(neomoon-devices--look-faces))
    ("font" . ,(neomoon-devices--look-font)) ("settings" . ,(neomoon-devices--look-settings))))

(defun neomoon-devices-look-file ()
  "The file the docs service serves as the document \"look\"."
  (neomoon-service-file "look/look.json"))

(defun neomoon-devices-look-publish ()
  "Write the look when it changed since the last write."
  (let ((text (json-encode (neomoon-devices-look-capture))) (file (neomoon-devices-look-file)))
    (unless (equal text neomoon-devices--look-written)
      (neomoon-file-write file text)
      (setq neomoon-devices--look-written text))))

(defun neomoon-devices--look-changed (&rest _)
  "Write the look soon, once for a burst of changes."
  (neomoon-defer #'neomoon-devices-look-publish 0.5 'neomoon-devices-look-publish))


(defun neomoon-devices--look-safe-source-p (text name)
  "Non-nil when TEXT is the source of a theme NAME and has only theme forms."
  (condition-case nil
      (let ((read-eval nil) (pos 0) (forms 0) (ok t))
        (condition-case nil
            (while t
              (pcase-let ((`(,form . ,next) (read-from-string text pos)))
                (setq pos next forms (1+ forms))
                (unless (and (consp form) (memq (car form) neomoon-devices--look-theme-heads)) (setq ok nil))))
          (end-of-file nil))
        (and ok (> forms 0)
             (string-match-p (format "(deftheme[ \t\n]+%s[ \t\n)]" (regexp-quote (symbol-name name))) text)))
    (error nil)))

(defun neomoon-devices--look-load-source (name text)
  "Write the source TEXT of the theme NAME among the client's files; load it."
  (let* ((dir (neomoon-service-file "emacs/next/look/")) (file (expand-file-name (format "%s-theme.el" name) dir)))
    (neomoon-file-write file (concat ";;; -*- lexical-binding: t -*-\n" text))
    (add-to-list 'custom-theme-load-path dir)
    (load-theme name t)))

(defun neomoon-devices--look-apply-themes (themes)
  "Make the THEMES of the document the enabled ones; return those that failed."
  (let (missing)
    (pcase-dolist (`(,name . ,props)
                   (sort (copy-sequence themes)
                         (lambda (a b) (< (or (alist-get 'order (cdr a)) 0) (or (alist-get 'order (cdr b)) 0)))))
      (unless (or (memq name custom-enabled-themes) (not (string-match-p "\\`[a-z0-9][a-z0-9-]*\\'" (symbol-name name))))
        (let ((source (alist-get 'source props)))
          (unless (condition-case err
                      (cond ((memq name (custom-available-themes)) (load-theme name t) t)
                            ((and (stringp source) (neomoon-devices--look-safe-source-p source name))
                             (neomoon-devices--look-load-source name source) t))
                    (error (display-warning 'neomoon-devices-look (format "theme %s: %s" name (error-message-string err)))
                           nil))
            (push name missing)))))
    (let ((keep (append '(neomoon-devices-look neomoon-desk) (mapcar #'car themes))))
      (when themes
        (dolist (old custom-enabled-themes)
          (unless (memq old keep) (disable-theme old)))))
    missing))

(defun neomoon-devices--look-read-spec (text)
  "The face spec printed in TEXT, only its known attributes, or nil."
  (let ((v (condition-case nil (let ((read-eval nil)) (car (read-from-string text))) (error nil))) spec)
    (when (proper-list-p v)
      (cl-loop for (k x) on v by #'cddr
               when (and (memq k neomoon-devices--look-face-attrs) (neomoon-devices--look-plain-p x))
               do (setq spec (plist-put spec k x))))
    spec))

(defun neomoon-devices--look-apply-faces (faces all)
  "Apply FACES, an alist of face and printed spec: nm- ones, every one with ALL."
  (let (specs)
    (pcase-dolist (`(,face . ,text) faces)
      (when (and (facep face) (stringp text)
                 (or all (string-match-p "\\`\\(nm\\|neomoon\\)-" (symbol-name face))))
        (when-let* ((spec (neomoon-devices--look-read-spec text)))
          (push `(,face ((t ,@spec))) specs))))
    (when specs
      (apply #'custom-theme-set-faces 'neomoon-devices-look (nreverse specs))
      (enable-theme 'neomoon-devices-look))))

(defun neomoon-devices--look-installed-p (family)
  "Non-nil when the font FAMILY exists on this display."
  (and (display-graphic-p) (find-font (font-spec :family family))))

(defun neomoon-devices--look-apply-font (fonts)
  "Use the families and size of FONTS where installed; say once where not."
  (pcase-dolist (`(,face . ,props) fonts)
    (let ((family (alist-get 'family props)) (height (alist-get 'height props)))
      (when (and (facep face) (stringp family))
        (cond ((neomoon-devices--look-installed-p family)
               (set-face-attribute face nil :family family)
               (when (and (eq face 'default) (integerp height) (<= 40 height 400))
                 (set-face-attribute face nil :height height)))
              ((not (member family neomoon-devices--look-missing-fonts))
               (push family neomoon-devices--look-missing-fonts)
               (message "neomoon-devices-look: the font %s is not installed here" family)))))))

(defun neomoon-devices--look-apply-settings (settings)
  "Set each of SETTINGS (var and printed value) that is a setting of that type,
as the settings page does: through its :set (evil follows
`neomoon-preset-evil')."
  (require 'wid-edit)
  (pcase-dolist (`(,var . ,text) settings)
    (let ((value (condition-case nil (let ((read-eval nil)) (car (read-from-string text))) (error 'neomoon-devices--look-bad))))
      (when (and (memq var (neomoon-settings-vars)) (not (eq value 'neomoon-devices--look-bad))
                 (not (neomoon-devices--look-private-p var value))
                 (widget-apply (widget-convert (get var 'custom-type)) :match value))
        (funcall (or (get var 'custom-set) #'set-default) var value)))))

(defun neomoon-devices-look-apply ()
  "Apply the document \"look\" when this client has one."
  (when-let* ((doc (neomoon-get "look")))
    (condition-case err
        (let ((missing (neomoon-devices--look-apply-themes (alist-get 'theme doc))))
          (neomoon-devices--look-apply-faces (alist-get 'faces doc) (or missing (null (alist-get 'theme doc))))
          (neomoon-devices--look-apply-font (alist-get 'font doc))
          (neomoon-devices--look-apply-settings (alist-get 'settings doc)))
      (error (display-warning 'neomoon-devices-look (format "apply: %s" (error-message-string err)))))))

(defun neomoon-devices--look-start ()
  "Follow the document on a remote client, publish it on the desktop."
  (when neomoon-devices--look-sub (neomoon-unsubscribe neomoon-devices--look-sub) (setq neomoon-devices--look-sub nil))
  (when neomoon-devices--look-local-sub (neomoon-unsubscribe neomoon-devices--look-local-sub) (setq neomoon-devices--look-local-sub nil))
  (cond ((neomoon-source-relayed-p "look")
         (setq neomoon-devices--look-sub (neomoon-subscribe '("look") (lambda (_) (neomoon-devices-look-apply))))
         (neomoon-devices-look-apply))
        ((neomoon-can 'files)
         (add-hook 'enable-theme-functions #'neomoon-devices--look-changed)
         (add-hook 'disable-theme-functions #'neomoon-devices--look-changed)
         (add-hook 'after-make-frame-functions #'neomoon-devices--look-changed)   ; the first window brings the font
         (setq neomoon-devices--look-local-sub (neomoon-subscribe '("ui/settings") #'neomoon-devices--look-changed))
         (neomoon-devices--look-changed))))


;;;; Device state
;; What the gateway keeps of a paired device in devices/NAME/ (seen, conn.json, status.json, push/),
;; read only, but for the check queued in push/.

(defun neomoon-devices--dir (name)
  "The gateway's directory of the paired device NAME; an API error if none."
  (let ((dir (neomoon-service-file "neomoon-gateway/devices/")))
    (unless (and (string-match-p "\\`[a-z0-9][a-z0-9-]\\{0,31\\}\\'" name)
                 (file-exists-p (expand-file-name (concat name ".json") dir)))
      (neomoon-api-fail 'invalid "no paired device %s" name))
    (file-name-as-directory (expand-file-name name dir))))

(defun neomoon-devices--json (name file)
  "FILE of the device NAME's directory as JSON data, or :null."
  (let ((path (expand-file-name file (neomoon-devices--dir name))))
    (or (and (file-readable-p path)
             (ignore-errors (json-parse-string (neomoon-source-text path) :null-object :null :false-object :false)))
        :null)))

(neomoon-api-define "remote status" "The paired device NAME: last seen, open streams, and its last status snapshot (Emacs, Android build, version, connection, and its screen: frame and display in pixels and characters, DPI, fold posture). Refresh it with remote check."
    ((name string :required t))
  (let ((seen (file-attribute-modification-time
               (file-attributes (expand-file-name "seen" (neomoon-devices--dir name))))))
    (json-serialize
     `((device . ,name) (last_seen . ,(if seen (format-time-string "%FT%TZ" seen t) :null))
       (last_seen_ago . ,(if seen (floor (float-time (time-since seen))) :null))
       (conn . ,(neomoon-devices--json name "conn.json")) (status . ,(neomoon-devices--json name "status.json")))
     :null-object :null :false-object :false)))

(neomoon-api-define "remote frame" "The screen of the paired device NAME from its last status snapshot: frame and display in pixels and characters, character cell, DPI, fold posture, and when it was taken."
    ((name string :required t))
  (let ((status (neomoon-devices--json name "status.json")))
    (if (eq status :null) (neomoon-api-fail 'missing "%s has sent no status yet: remote check" name)
      (json-serialize `((time . ,(or (gethash "time" status) :null)) (frame . ,(or (gethash "frame" status) :null))
                        (screen . ,(or (gethash "screen" status) :null)))
                      :null-object :null :false-object :false))))

(neomoon-api-define "remote check" "Ask the paired device NAME for a fresh status snapshot over its stream; read it with remote status a few seconds later."
    ((name string :required t))
  (let* ((id (format "nmc-%x" (floor (* 1000 (float-time)))))
         (file (expand-file-name (concat "push/" id ".json") (neomoon-devices--dir name))))
    (neomoon-file-write file (json-serialize `((cmd . "check") (id . ,id))))
    (format "check queued for %s: its stream sends it within a second, the answer shows in remote status" name)))


;;;; Forwards
;; The services a paired device may reach besides the gateway: the `+name' words of its line in
;; neomoon-iroh's `allowed' (`<node> <device> [flags] +graphs').  Granting is the host's
;; (`neom device forward add|del'); this lists them.

(defun neomoon-devices--forwards-read (file)
  "The devices of the allowed FILE, each with its services.\nThe value is ((DEVICE . (SERVICE...))...)."
  (let (out)
    (dolist (line (split-string (neomoon-source-text file) "\n" t))
      (let ((words (split-string (car (split-string line "#")))))
        (when (and (>= (length words) 2) (string-match-p "\\`[0-9a-f]\\{64\\}\\'" (car words)))
          (push (cons (cadr words)
                      (cl-loop for w in (cddr words) when (string-prefix-p "+" w) collect (substring w 1)))
                out))))
    (nreverse out)))

(defun neomoon-devices--link-read (file)
  "The device link prefix of the gateway's env FILE, \"https://<host>/d/\", or nil."
  (when (string-match "^NEOMOON_DEVICE_LINK_HOST=\\([a-z0-9][a-z0-9.-]*[a-z0-9]\\)$" (neomoon-source-text file))
    (concat "https://" (match-string 1 (neomoon-source-text file)) "/d/")))

(defun neomoon-devices--forwards-nodes (_)
  "One node per device that has a line in `allowed'."
  (or (mapcar (lambda (d) (cons (car d) d)) (neomoon-get "device-forwards"))
      (list (cons "none" '("none")))))

(defun neomoon-devices--forwards-draw (d _)
  "The line of the device D: its name and its forwards."
  (if (equal d '("none")) "No device is allowed over iroh.\n"
    (concat (format "%-20s" (car d))
            (mapconcat (lambda (svc) (concat " " svc " " (neomoon-widget-button "Link" 'secondary (lambda () (neomoon-devices-link svc)))))
                       (cdr d) "")
            (unless (cdr d) " gateway only")
            "\n")))

(neomoon-defview device-forwards
  :reads '(("device-forwards") ("device-link"))
  :nodes #'neomoon-devices--forwards-nodes
  :draw #'neomoon-devices--forwards-draw)

(defun neomoon-devices-forwards ()
  "Show which services each device may reach over iroh."
  (interactive)
  (neomoon-region-pin 'stage 'device-forwards))

;;;; Apps
;; One form per feature; :was is its id before the rename, :aliases its old variables.

;;;; Device links
;; https://<host>/d/<service> opens SERVICE on a paired device granted it; making one grants
;; nothing.  The host is the gateway's link prefix on a remote (`neomoon-boot-tunnel-link'), else
;; the gateway's NEOMOON_DEVICE_LINK_HOST read into "device-link".

(defvar neomoon-boot-tunnel-link)
(declare-function neomoon-boot-forwards "nm-boot")

(defun neomoon-devices-link (service)
  "Copy the device link of SERVICE to the kill ring and say whom it opens for."
  (interactive
   (list (completing-read "Link for service: "
                          (delete-dups (append (and (fboundp 'neomoon-boot-forwards) (mapcar #'car (neomoon-boot-forwards)))
                                               (mapcan (lambda (d) (copy-sequence (cdr d))) (neomoon-get "device-forwards"))))
                          nil nil)))
  (let ((prefix (or (bound-and-true-p neomoon-boot-tunnel-link) (neomoon-get "device-link"))))
    (if (not (and (stringp prefix) (string-match-p "\\`[a-z0-9][a-z0-9_-]\\{0,31\\}\\'" service)))
        (user-error "No device link host: set NEOMOON_DEVICE_LINK_HOST in the gateway's env, and use a service name")
      (kill-new (concat prefix service))
      (message "%s%s copied.  Opens only on paired devices granted %s (neom device forward add <device> %s)"
               prefix service service service))))

(neomoon-app neomoon-devices-pair :was nm-pair
  :needs (files "writes the pairing and starts the gateway")
  :commands ((neomoon-devices-pair "P" "tools" stage))
  :aliases ((nm-pair-device . neomoon-devices-pair-device)
            (nm-pair-port . neomoon-devices-pair-port) (nm-pair-ttl . neomoon-devices-pair-ttl)))
(neomoon-app neomoon-devices-forwards
  :needs (files "reads the iroh service's allowed file")
  :commands ((neomoon-devices-forwards "V" "tools" stage))
  :sources (("device-forwards" (lambda () (neomoon-service-file "neomoon-iroh/allowed"))
             neomoon-devices--forwards-read)
            ("device-link" (lambda () (neomoon-service-file "neomoon-gateway/env"))
             neomoon-devices--link-read)))
(neomoon-app neomoon-devices-look :was nm-look
  :aliases ((nm-look-max-source . neomoon-devices-look-max-source))
  :points ((neomoon-start-hook . neomoon-devices--look-start)))
(provide 'neomoon-devices)
;;; neomoon-devices.el ends here
