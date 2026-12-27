;;; neomoon-devices-test.el --- pairing a device and mirroring the desktop look to it -*- lexical-binding: t -*-

;; Two apps of one file: the desktop's pairing of a device with the gateway,
;; and the desktop's look written for, and applied by, a remote client.

(require 'ert)
(require 'neomoon)
(require 'neomoon-test-util)
(require 'cl-lib)
(require 'neomoon-link)
(require 'neomoon-health)
(require 'neomoon-devices)
(require 'neomoon-preset)


;;;; Forwards

(ert-deftest neomoon-devices-forwards-read-the-plus-words-of-allowed ()
  (let ((file (make-temp-file "nm-allowed")) (node (make-string 64 ?a)))
    (write-region (format "# c\n%s laptop readonly +graphs +design\n%s phone\nbad x +y\n" node node)
                  nil file nil 'silent)
    (should (equal (neomoon-devices--forwards-read file)
                   '(("laptop" "graphs" "design") ("phone"))))))

(ert-deftest neomoon-devices-link-read-takes-the-host-of-the-gateway-env ()
  (let ((file (make-temp-file "nm-env")))
    (write-region "SOCKET=/x\nNEOMOON_DEVICE_LINK_HOST=dsktd.lol\n" nil file nil 'silent)
    (should (equal (neomoon-devices--link-read file) "https://dsktd.lol/d/"))
    (write-region "SOCKET=/x\n" nil file nil 'silent)
    (should-not (neomoon-devices--link-read file))))

(ert-deftest neomoon-devices-link-copies-the-link-and-says-who-it-opens-for ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
        (kill-ring nil) said)
    (cl-letf (((symbol-function 'message) (lambda (fmt &rest a) (setq said (apply #'format fmt a)))))
      (should-error (neomoon-devices-link "graphs") :type 'user-error)
      (should-not kill-ring)
      (neomoon-state-load "device-link" "https://dsktd.lol/d/")
      (neomoon-devices-link "graphs")
      (should (equal (car kill-ring) "https://dsktd.lol/d/graphs"))
      (should (string-match-p "Opens only on paired devices granted graphs (neom device forward add <device> graphs)" said))
      (should-error (neomoon-devices-link "../x") :type 'user-error))))

;;;; Pairing

(defvar neomoon-devices-test--pair-ran nil "The commands the app ran, newest first.")

(defmacro neomoon-devices-test--pair-with (&rest body)
  "Run BODY with a temporary root that has a proxy, and no command run."
  (declare (indent 0))
  `(let* ((neomoon-root (directory-file-name (make-temp-file "nmpair" t)))
          (neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
          (neomoon-state--subs nil) (neomoon-transport 'remote) (neomoon-devices-test--pair-ran nil))
     (make-directory (neomoon-service-file "proxy") t)
     (write-region "127.0.0.1\nbox.example\n" nil (neomoon-service-file "proxy/hosts") nil 'silent)
     (write-region "" nil (neomoon-service-file "proxy/users") nil 'silent)
     (write-region "-----BEGIN CERTIFICATE-----\nAAEC\n-----END CERTIFICATE-----\n" nil
                   (neomoon-service-file "proxy/root.crt") nil 'silent)
     (cl-letf (((symbol-function 'neomoon-proc-run)
                (lambda (argv callback &optional _t)
                  (push argv neomoon-devices-test--pair-ran)
                  (funcall callback 0 "<svg xmlns=\"http://www.w3.org/2000/svg\"/>")))
               ((symbol-function 'neomoon-region-pin) #'ignore))
       (unwind-protect (progn ,@body) (delete-directory neomoon-root t)))))

(ert-deftest neomoon-devices-pair-writes-a-pairing-the-gateway-reads ()
  (neomoon-devices-test--pair-with
    (neomoon-devices-pair)
    (let* ((doc (neomoon-get "ui/pair")) (dir (neomoon-service-file "neomoon-gateway/pair/"))
           (files (directory-files dir nil "\\.json\\'"))
           (id (file-name-base (car files)))
           (pairing (neomoon-test-json (concat dir (car files))))
           (form (read (alist-get 'line doc)))
           (conf (cadr (cadr (seq-find (lambda (f) (eq (car-safe f) 'nm-boot-install)) form)))))
      (should (= 1 (length files)))
      (should (string-match-p "\\`[a-z0-9]\\{16\\}\\'" id))
      (should (equal (alist-get 'name pairing) "neomoon-phone"))
      (should (> (alist-get 'expires pairing) (float-time)))
      (should (equal (file-modes (concat dir (car files))) #o600))
      (should (equal (alist-get 'url doc) (concat "https://box.example:8443/neomoon-gateway/p/" id)))
      ;; the line carries the code whose secret the pairing holds the hash of, and the pin
      (should (equal (plist-get conf :url) "https://box.example:8443/neomoon-gateway/"))
      (should (equal (plist-get conf :device) "neomoon-phone"))
      (should (equal (plist-get conf :pin)
                     "ae4b3280e56e2faf83f414a6e3dabe9d5fbe18976544c05fed121accb85b53fc"))
      (let ((code (split-string (plist-get conf :code) "\\.")))
        (should (equal (car code) id))
        (should (equal (secure-hash 'sha256 (cadr code)) (alist-get 'sha256 pairing))))
      ;; and the boot itself, so the device needs nothing else
      (should (member (neomoon-source-text (expand-file-name "remote/nm-boot.el" neomoon-dir))
                      (flatten-tree form)))
      (should (equal (neomoon-source-text (concat dir id ".line")) (alist-get 'line doc)))
      (should (member (alist-get 'apk doc) (car neomoon-devices-test--pair-ran))))))

(ert-deftest neomoon-devices-pair-qr-is-a-neomoon-link-with-gateway-code-and-pin ()
  (neomoon-devices-test--pair-with
    (neomoon-devices-pair)
    (let* ((doc (neomoon-get "ui/pair"))
           (conf (cadr (cadr (seq-find (lambda (f) (eq (car-safe f) 'nm-boot-install))
                                       (read (alist-get 'line doc))))))
           (link (alist-get 'link doc))
           (query (url-parse-query-string
                   (substring link (length "neomoon://pair?")))))
      (should (string-prefix-p "neomoon://pair?" link))
      (should (equal (car (alist-get "gw" query nil nil #'equal)) (plist-get conf :url)))
      (should (equal (car (alist-get "code" query nil nil #'equal)) (plist-get conf :code)))
      (should (equal (car (alist-get "pin" query nil nil #'equal)) (plist-get conf :pin)))
      ;; the old form still works: the page and the line are there too
      (should (string-match-p "/neomoon-gateway/p/" (alist-get 'url doc)))
      (should (equal (car neomoon-devices-test--pair-ran)
                     (append neomoon-devices-pair-qrencode
                             (list "-t" "SVG" "-s" "4" "-l" "L" "-o" "-" (alist-get 'apk doc))))))))

;; The first `nix shell' in a container prints its fetch before the SVG: the page showed no code
(ert-deftest neomoon-devices-pair-qr-drops-what-nix-prints-around-the-svg ()
  (let ((svg "<svg width=\"1cm\"><g/></svg>"))
    (neomoon-devices-test--pair-with
      (cl-letf (((symbol-function 'neomoon-proc-run)
                 (lambda (_argv callback &rest _)
                   (funcall callback 0 (concat "this path will be fetched (0.01 MiB download)\n"
                                               "<?xml version=\"1.0\"?>\n" svg "\nwarning: late\n")))))
        (neomoon-devices-pair)
        (should (equal (neomoon-get "ui/pair" 'qr) svg)))
      (cl-letf (((symbol-function 'neomoon-proc-run)
                 (lambda (_argv callback &rest _) (funcall callback 0 "warning: no output\n"))))
        (neomoon-devices-pair)
        (should (eq (neomoon-get "ui/pair" 'qr) 'none))))))

(ert-deftest neomoon-devices-pair-apk-url-carries-the-link-under-the-gateway ()
  (neomoon-devices-test--pair-with
    (neomoon-devices-pair)
    (let* ((doc (neomoon-get "ui/pair")) (apk (alist-get 'apk doc))
           (prefix "/neomoon-gateway/client/pair/neomoon.apk?link="))
      (should (string-match-p (regexp-quote prefix) apk))
      (should (string-prefix-p "https://" apk))
      (should (equal (url-unhex-string (substring apk (+ (string-match (regexp-quote prefix) apk)
                                                         (length prefix))))
                     (alist-get 'link doc)))
      (should-not (string-match-p "[&# ]" (substring apk (string-search "link=" apk))))
      (should (equal (neomoon-devices-pair-apk-url "https://h:1/p/" "neomoon://pair?a=b&c=d")
                     "https://h:1/p/client/pair/neomoon.apk?link=neomoon%3A%2F%2Fpair%3Fa%3Db%26c%3Dd")))))

(ert-deftest neomoon-devices-pair-link-carries-the-iroh-ticket-when-the-service-has-one ()
  "With neomoon-iroh running, the app gets its ticket and pairs over iroh with the same code."
  (neomoon-devices-test--pair-with
    (neomoon-devices-pair)
    (should-not (string-match-p "ticket=" (neomoon-get "ui/pair" 'link)))
    (make-directory (neomoon-service-file "neomoon-iroh") t)
    (write-region "endpointabc234\n" nil (neomoon-service-file "neomoon-iroh/ticket") nil 'silent)
    (neomoon-devices-pair)
    (let* ((link (neomoon-get "ui/pair" 'link))
           (query (url-parse-query-string (substring link (length "neomoon://pair?")))))
      (should (equal (car (alist-get "ticket" query nil nil #'equal)) "endpointabc234"))
      (should (alist-get "code" query nil nil #'equal)))))

(ert-deftest neomoon-devices-pair-page-has-the-address-and-buttons-and-no-prompt ()
  (neomoon-devices-test--pair-with
    (with-current-buffer (neomoon-view-open 'pair)
      (unwind-protect
          (progn
            (should (string-match-p "No pairing yet" (buffer-string)))
            (cl-letf (((symbol-function 'read-string) (lambda (&rest _) (error "A prompt")))
                      ((symbol-function 'read-from-minibuffer) (lambda (&rest _) (error "A prompt"))))
              (goto-char (point-min))
              (search-forward "New code")
              (funcall (neomoon-widget-at (1- (point)))))
            (neomoon-view-render)
            (should (string-match-p "Pair neomoon-phone" (buffer-string)))
            (should (string-match-p "https://box.example:8443/neomoon-gateway/p/" (buffer-string)))
            (should (string-match-p "New code.*Copy line" (buffer-string)))
            (goto-char (point-min))
            (search-forward "Copy line")
            (funcall (neomoon-widget-at (1- (point))))
            (should (equal (current-kill 0) (neomoon-get "ui/pair" 'line))))
        (kill-buffer)))))

(ert-deftest neomoon-devices-pair-refuses-a-bad-name-and-a-missing-proxy ()
  (neomoon-devices-test--pair-with
    (let ((neomoon-devices-pair-device "neomoon-desktop")) (should-error (neomoon-devices-pair) :type 'user-error))
    (let ((neomoon-devices-pair-device "Bad Name")) (should-error (neomoon-devices-pair) :type 'user-error))
    (delete-file (neomoon-service-file "proxy/root.crt"))
    (should-error (neomoon-devices-pair) :type 'user-error)
    (should-not (file-exists-p (neomoon-service-file "neomoon-gateway/pair/")))))

(ert-deftest neomoon-devices-pair-offers-no-address-of-a-proxy-without-a-login ()
  "The user, 12-27: the code led to a page that answered nobody."
  (neomoon-devices-test--pair-with
    (delete-file (neomoon-service-file "proxy/users"))
    (should-error (neomoon-devices-pair) :type 'user-error)
    (make-directory (neomoon-service-file "neomoon-iroh") t)
    (write-region "endpointabc234\n" nil (neomoon-service-file "neomoon-iroh/ticket") nil 'silent)
    (neomoon-devices-pair)
    (should-not (neomoon-get "ui/pair" 'url))
    (should-not (string-search "gw=" (neomoon-get "ui/pair" 'link)))
    ;; the stamped APK alone is served without a login: by the host's address, with the same link
    (write-region "192.0.2.7:47614\n198.51.100.2:47614\n" nil (neomoon-service-file "neomoon-iroh/lan-addrs") nil 'silent)
    (neomoon-devices-pair)
    (should-not (neomoon-get "ui/pair" 'url))
    (should (equal (neomoon-get "ui/pair" 'apk)
                   (neomoon-devices-pair-apk-url "https://192.0.2.7:8443/neomoon-gateway/" (neomoon-get "ui/pair" 'link))))
    (should (equal (car (last (car neomoon-devices-test--pair-ran))) (neomoon-get "ui/pair" 'apk)))
    (write-region "" nil (neomoon-service-file "proxy/open") nil 'silent)   ; open to the LAN
    (neomoon-devices-pair)
    (should (neomoon-get "ui/pair" 'url))))

(ert-deftest neomoon-devices-pair-over-iroh-needs-no-proxy ()
  "The user, 12-27: a laptop's pairing stopped at a proxy file it has no use for."
  (neomoon-devices-test--pair-with
    (delete-directory (neomoon-service-file "proxy") t)
    (should-error (neomoon-devices-pair) :type 'user-error)
    (make-directory (neomoon-service-file "neomoon-iroh") t)
    (write-region "endpointabc234\n" nil (neomoon-service-file "neomoon-iroh/ticket") nil 'silent)
    (neomoon-devices-pair)
    ;; no address of the APK: the code is the link, for a phone that has the app
    (should (equal (car (last (car neomoon-devices-test--pair-ran))) (neomoon-get "ui/pair" 'link)))
    (should (string-match-p "\\`neomoon://pair\\?code=[a-z0-9]+\\.[a-z0-9]+&ticket=endpointabc234\\'" (neomoon-get "ui/pair" 'link)))
    (should (= 1 (length (directory-files (neomoon-service-file "neomoon-gateway/pair/") nil "\\`[^.]"))))
    (with-current-buffer (neomoon-view-open 'pair)
      (unwind-protect
          (progn
            (neomoon-view-render)
            (should-not (string-match-p "installs\\|Copy line" (buffer-string)))
            (should (string-match-p "phone that has the app" (buffer-string)))
            (goto-char (point-min))
            (search-forward "Copy link")
            (funcall (neomoon-widget-at (1- (point))))
            (should (equal (current-kill 0) (neomoon-get "ui/pair" 'link))))
        (kill-buffer)))))


;;;; The look

(defmacro neomoon-devices-test--look-with (&rest body)
  "Run BODY on a fresh replica, themes and root; nothing leaks out."
  (declare (indent 0))
  `(let* ((neomoon-root (make-temp-file "neomoon-devices-look" t)) (neomoon-state--docs (make-hash-table :test #'equal))
          (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-devices--look-missing-fonts nil)
          (custom-enabled-themes nil) (custom-known-themes (copy-sequence custom-known-themes))
          (custom-theme-load-path (list t)) (neomoon-devices--look-sub nil) (neomoon-devices--look-local-sub nil))
     (unwind-protect (progn ,@body) (delete-directory neomoon-root t))))

(defun neomoon-devices-test--look-doc (json) (neomoon-state-load "look" (neomoon-state-decode json)))

(ert-deftest neomoon-devices-look-private-settings-are-not-written ()
  (should (neomoon-devices--look-private-p 'neomoon-remote-dir "x"))
  (should (neomoon-devices--look-private-p 'neomoon-remote-link-key "x"))
  (should (neomoon-devices--look-private-p 'nm-foo "/home/x/file"))
  (should (neomoon-devices--look-private-p 'neomoon-apps '(a)))
  (should-not (neomoon-devices--look-private-p 'nm-board-width 40)))

(ert-deftest neomoon-devices-look-capture-has-faces-and-settings-without-host-things ()
  (neomoon-devices-test--look-with
    (neomoon-state-load "ui/settings" '((nm-board-width . 40) (neomoon-remote-dir . "/home/x/") (neomoon-remote-link-key . "k")))
    (let ((doc (neomoon-devices-look-capture)))
      (should (assoc "neomoon-title" (alist-get "faces" doc nil nil #'equal)))
      (should (equal (alist-get "settings" doc nil nil #'equal) '(("nm-board-width" . "40"))))
      (should-not (string-match-p "/home" (json-encode doc))))))

(ert-deftest neomoon-devices-look-font-is-a-windows-never-the-terminal-frames ()
  "The daemon published its terminal frame's font at its start: \"default\", of height 1 (#9)."
  (let ((window nil) asked)
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional f) (and f (eq f window))))
              ((symbol-function 'frame-list) (lambda () (delq nil (list 'terminal window))))
              ((symbol-function 'face-attribute)
               (lambda (_face attr frame &rest _) (push frame asked)
                 (if (eq attr :height) (if (eq frame 'window) 105 1) (if (eq frame 'window) "Iosevka" "default")))))
      (should-not (neomoon-devices--look-font))
      (setq window 'window)
      (should (equal (alist-get "default" (neomoon-devices--look-font) nil nil #'equal) '((family . "Iosevka") (height . 105))))
      (should (equal (delete-dups asked) '(window))))))

(ert-deftest neomoon-devices-look-publish-writes_once ()
  (neomoon-devices-test--look-with
    (neomoon-devices-look-publish)
    (let ((time (file-attribute-modification-time (file-attributes (neomoon-devices-look-file)))))
      (should (alist-get 'faces (neomoon-test-look-json)))
      (neomoon-devices-look-publish)
      (should (equal time (file-attribute-modification-time (file-attributes (neomoon-devices-look-file))))))))

(defun neomoon-test-look-json ()
  (with-temp-buffer (insert-file-contents (neomoon-devices-look-file)) (neomoon-state-decode (buffer-string))))

(ert-deftest neomoon-devices-look-no-document-changes-nothing ()
  (neomoon-devices-test--look-with
    (let (called)
      (cl-letf (((symbol-function 'load-theme) (lambda (&rest _) (setq called t))))
        (neomoon-devices-look-apply))
      (should-not called))))

(ert-deftest neomoon-devices-look-loads-an-available-theme ()
  (neomoon-devices-test--look-with
    (let (loaded)
      (neomoon-devices-test--look-doc "{\"theme\":{\"modus-vivendi\":{\"order\":0,\"source\":null}},\"faces\":{}}")
      (cl-letf (((symbol-function 'custom-available-themes) (lambda () '(modus-vivendi)))
                ((symbol-function 'load-theme) (lambda (n &rest _) (push n loaded) (push n custom-enabled-themes))))
        (neomoon-devices-look-apply))
      (should (equal loaded '(modus-vivendi))))))

(defconst neomoon-devices-test--look-source
  "(deftheme neomoon-devices-test-look \"t\")\n(custom-theme-set-faces 'neomoon-devices-test-look '(neomoon-title ((t :foreground \"#112233\"))))\n(provide-theme 'neomoon-devices-test-look)\n")

(ert-deftest neomoon-devices-look-source-theme-is-written-and-loaded ()
  (neomoon-devices-test--look-with
    (neomoon-devices-test--look-doc (json-encode `((theme . ((neomoon-devices-test-look . ((order . 0) (source . ,neomoon-devices-test--look-source)))))
                                      (faces . ((neomoon-title . "(:foreground \"#112233\")"))))))
    (unwind-protect
        (progn (neomoon-devices-look-apply)
               (should (memq 'neomoon-devices-test-look custom-enabled-themes))
               (should (equal (face-attribute 'neomoon-title :foreground nil nil) "#112233")))
      (disable-theme 'neomoon-devices-test-look) (disable-theme 'neomoon-devices-look))))

(ert-deftest neomoon-devices-look-unsafe-source-is-refused-and-faces-apply-directly ()
  (neomoon-devices-test--look-with
    (let ((evil "(deftheme neomoon-devices-test-bad \"t\")\n(shell-command \"touch /tmp/neomoon-look-bad\")\n"))
      (should-not (neomoon-devices--look-safe-source-p evil 'neomoon-devices-test-bad))
      (should (neomoon-devices--look-safe-source-p neomoon-devices-test--look-source 'neomoon-devices-test-look))
      (neomoon-devices-test--look-doc (json-encode `((theme . ((neomoon-devices-test-bad . ((order . 0) (source . ,evil)))))
                                        (faces . ((nm-warn-test . "(:foreground \"red\")")
                                                  (neomoon-note . "(:slant italic :bogus 1)"))))))
      (neomoon-devices-look-apply)
      (should-not (memq 'neomoon-devices-test-bad custom-enabled-themes))
      (should-not (file-exists-p "/tmp/neomoon-look-bad"))
      (disable-theme 'neomoon-devices-look))))

(defcustom neomoon-lookknob-number 60 "A setting for the tests." :type 'number :group 'neomoon)
(defcustom neomoon-lookknob-words '("true") "A setting for the tests." :type '(repeat string) :group 'neomoon)

(ert-deftest neomoon-devices-look-settings-are-checked-and-private-ones-skipped ()
  (neomoon-devices-test--look-with
    (cl-letf (((symbol-function 'neomoon-screen) #'ignore))
      (unwind-protect
          (progn
            (neomoon-devices-test--look-doc (json-encode '((settings . ((neomoon-lookknob-number . "12") (neomoon-lookknob-words . "(\"/bin/rm\")")
                                                           (nm-not-a-setting . "1"))))))
            (neomoon-devices-look-apply)
            (should (= 12 (default-value 'neomoon-lookknob-number)))
            (should (equal (default-value 'neomoon-lookknob-words) '("true")))
            (neomoon-devices-test--look-doc (json-encode '((settings . ((neomoon-lookknob-number . "\"slow\""))))))
            (neomoon-devices-look-apply)
            (should (= 12 (default-value 'neomoon-lookknob-number))))
        (set-default 'neomoon-lookknob-number 60)))))

;; task 639: the laptop had its own evil; now the desktop's choice reaches it as a setting
(ert-deftest neomoon-devices-look-evil-follows-the-desktops-setting ()
  "The look's `neomoon-preset-evil' goes through its :set, so a running client turns evil off."
  (neomoon-devices-test--look-with
    (let ((old (default-value 'neomoon-preset-evil)) (neomoon--started t) ran)
      (unwind-protect
          (cl-letf (((symbol-function 'neomoon-preset--evil-start) (lambda () (push neomoon-preset-evil ran))))
            (neomoon-devices-test--look-doc (json-encode '((settings . ((neomoon-preset-evil . "nil"))))))
            (neomoon-devices-look-apply)
            (should-not (default-value 'neomoon-preset-evil))
            (should (equal ran '(nil))))
        (set-default 'neomoon-preset-evil old)))))

(ert-deftest neomoon-devices-look-missing-font-is-logged-once ()
  (neomoon-devices-test--look-with
    (let (messages)
      (neomoon-devices-test--look-doc "{\"font\":{\"default\":{\"family\":\"Nope Mono\",\"height\":120}}}")
      (cl-letf (((symbol-function 'neomoon-devices--look-installed-p) #'ignore)
                ((symbol-function 'message) (lambda (f &rest a) (push (apply #'format f a) messages))))
        (neomoon-devices-look-apply) (neomoon-devices-look-apply))
      (should (= 1 (length messages))))))

(ert-deftest neomoon-devices-look-installed-font-is-used ()
  (neomoon-devices-test--look-with
    (let (set)
      (neomoon-devices-test--look-doc "{\"font\":{\"default\":{\"family\":\"Real Mono\",\"height\":130}}}")
      (cl-letf (((symbol-function 'neomoon-devices--look-installed-p) (lambda (_) t))
                ((symbol-function 'set-face-attribute) (lambda (face _f &rest a) (push (cons face a) set))))
        (neomoon-devices-look-apply))
      (should (member '(default :height 130) set))
      (should (member '(default :family "Real Mono") set)))))

(ert-deftest neomoon-devices-look-remote-starts-following ()
  (neomoon-devices-test--look-with
    (let ((neomoon-transport 'remote) applied)
      (cl-letf (((symbol-function 'neomoon-devices-look-apply) (lambda () (push t applied))))
        (neomoon-devices--look-start)
        (neomoon-state-load "look" '((faces)))
        (neomoon-state-flush))
      (should (>= (length applied) 2)))))

;;;; Device state

(ert-deftest neomoon-devices-remote-entries-read-the-gateway-files ()
  (let* ((neomoon-root (make-temp-file "nmdev" t))
         (dir (expand-file-name ".services/neomoon-gateway/devices/" neomoon-root)))
    (unwind-protect
        (progn
          (make-directory (expand-file-name "neomoon-phone" dir) t)
          (write-region "{}" nil (expand-file-name "neomoon-phone.json" dir))
          (write-region "{\"time\":\"T\",\"frame\":\"40x80\",\"screen\":{\"dpi\":420,\"posture\":\"folded\"}}"
                        nil (expand-file-name "neomoon-phone/status.json" dir))
          (should (string-prefix-p "err invalid" (neomoon-api-call '("remote" "frame" "name" "other"))))
          (let ((frame (json-parse-string (substring (neomoon-api-call '("remote" "frame" "name" "neomoon-phone")) 3))))
            (should (equal (gethash "dpi" (gethash "screen" frame)) 420)))
          (let ((status (json-parse-string (substring (neomoon-api-call '("remote" "status" "name" "neomoon-phone")) 3))))
            (should (equal (gethash "frame" (gethash "status" status)) "40x80"))
            (should (eq (gethash "conn" status) :null)))
          (should (string-prefix-p "ok" (neomoon-api-call '("remote" "check" "name" "neomoon-phone"))))
          (let ((push (directory-files (expand-file-name "neomoon-phone/push" dir) t "\\.json\\'")))
            (should (= (length push) 1))
            (should (equal (gethash "cmd" (json-parse-string (with-temp-buffer (insert-file-contents (car push)) (buffer-string))))
                           "check"))))
      (delete-directory neomoon-root t))))

(provide 'neomoon-devices-test)
;;; neomoon-devices-test.el ends here
