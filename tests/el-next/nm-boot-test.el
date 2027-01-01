;;; nm-boot-test.el --- the device's boot: versions, the whole-set load, the roll back -*- lexical-binding: t -*-

;; The gateway is a function here (`nm-boot-get-function'): it serves a
;; bundle made of a few small files, so each test names what the device
;; fetched.  The last test is the plan's: a batch Emacs loads the bundle as
;; it was at each of the last ten commits that changed it, then updates to
;; the bundle of this tree, the whole set in manifest order.

(require 'ert)
(require 'cl-lib)
(require 'neomoon-live)
(require 'nm-boot)
(require 'nm-boot-test-util)

(ert-deftest nm-boot-order-file-is-current ()
  "The checked-in load order is the dependency sort of the checked-in files."
  (let* ((tree (expand-file-name "container/emacs-next/" nm-boot-test--root))
         (files (append (directory-files tree t "\\`[^.].*\\.el\\'")
                        (directory-files (concat tree "apps/") t "\\`[^.].*\\.el\\'")
                        (directory-files (concat tree "remote/") t "\\`[^.].*\\.el\\'")
                        (directory-files (concat tree "phone/") t "\\`[^.].*\\.el\\'")))
         (order (mapcar #'file-name-nondirectory
                        (neomoon-reload-order
                         (seq-remove (lambda (f) (equal (file-name-nondirectory f) "init.el"))
                                     files)))))
    (should (equal (split-string (neomoon-source-text (concat tree "remote/bundle.order")) "\n" t)
                   order))
    (should (member "nm-boot.el" order))
    ;; a file comes after every file of the bundle it requires
    (should (< (cl-position "nm-boot.el" order :test #'equal)
               (cl-position "neomoon-remote.el" order :test #'equal)))))

(ert-deftest nm-boot-block-is-the-contract ()
  "The init.el block is the text the gateway writes for a tunnel device."
  (should (equal (format nm-boot-block '(:url "http://127.0.0.1:18443/" :device "laptop"))
                 (neomoon-source-text (expand-file-name "tests/contract/nm-boot-block.txt"
                                                   nm-boot-test--root)))))

(ert-deftest nm-boot-manifest-must-match-its-version ()
  (let ((text (nm-boot-test--manifest (nm-boot-test--bundle 'one))))
    (should (equal (mapcar #'cadr (cdr (nm-boot-manifest text)))
                   '("nm-boot.el" "nm-t-a.el" "nm-t-b.el")))
    (should-error (nm-boot-manifest (replace-regexp-in-string "nm-t-a" "nm-t-x" text)))
    (should-error (nm-boot-manifest (concat text "junk\n")))
    (should-error (nm-boot-manifest "<html>not found</html>"))))

(ert-deftest nm-boot-gives-the-files-ten-minutes-and-the-rest-one ()
  "A slow relay took longer than a short limit for the whole set."
  (should (= 600 (nm-boot-wait "client/bundle")))
  (should (= 600 (nm-boot-wait "client/bundle?files=nm-a.el")))
  (should (= 60 (nm-boot-wait "client/bundle/manifest")))
  (should (= 60 (nm-boot-wait "pair"))))

(ert-deftest nm-boot-first-start-fetches-loads-in-order-and-keeps-it ()
  (nm-boot-test--with
    (let ((v (nm-boot-test--version nm-boot-test--serves)))
      (should (equal (nm-boot) v))
      (should (equal nm-boot-test--value '(one a b)))
      (should (equal (reverse nm-boot-test--asked)
                     '("client/bundle/manifest" "client/bundle" "started")))
      (should (equal (list nm-boot-version (nm-boot-pointer "current") (nm-boot-pointer "good"))
                     (list v v v)))
      (should (equal neomoon-remote-link-key "tunnel"))
      (should-not neomoon-remote-link-ca-file)
      (should (file-exists-p (expand-file-name "nm-boot.el" nm-boot-dir)))
      ;; the next start asks the gateway nothing
      (setq nm-boot-test--asked nil nm-boot-test--value nil)
      (should (equal (nm-boot) v))
      (should (equal (reverse nm-boot-test--asked) '("client/bundle/manifest" "started")))
      (should (equal nm-boot-test--value '(one a b))))))

(ert-deftest nm-boot-start-takes-the-served-version-over-the-held-one ()
  (nm-boot-test--with
    (let ((one (nm-boot)))
      (setq nm-boot-test--serves (nm-boot-test--bundle 'two))
      (let ((two (nm-boot-test--version nm-boot-test--serves)))
        (should-not (equal one two))
        (should (equal (nm-boot) two))
        (should (equal nm-boot-test--value '(two a b)))
        (should (equal (nm-boot-pointer "current") two))))))

(ert-deftest nm-boot-start-offline-keeps-the-held-version ()
  (nm-boot-test--with
    (let ((one (nm-boot)))
      (setq nm-boot-test--value nil)
      (let ((nm-boot-get-function (lambda (&rest _) (error "Cannot reach the gateway"))))
        (should (equal (nm-boot) one))
        (should (equal nm-boot-test--value '(one a b)))))))

(ert-deftest nm-boot-failed-held-version-tries-the-served-one ()
  "A held version that fails with no good one is not final."
  (nm-boot-test--with
    (setq nm-boot-test--serves (nm-boot-test--bundle 'one t))
    (let ((bad (nm-boot-fetch)) (calls 0) (fixed (nm-boot-test--bundle 'two)))
      (nm-boot--write (nm-boot--file "current") bad)
      (let ((nm-boot-get-function
             (lambda (path &rest r)
               ;; the quick check cannot reach it, the retry can
               (when (and (equal path "client/bundle/manifest") (= 1 (cl-incf calls)))
                 (error "Cannot reach the gateway"))
               (setq nm-boot-test--serves fixed)
               (apply #'nm-boot-test--gateway path r))))
        (should (equal (nm-boot) (nm-boot-test--version fixed)))
        (should (equal nm-boot-test--value '(two a b)))
        (should nm-boot-started)))))

(ert-deftest nm-boot-update-fetches-only-what-differs ()
  (nm-boot-test--with
    (nm-boot)
    (setq nm-boot-test--serves (nm-boot-test--bundle 'two) nm-boot-test--asked nil)
    (let ((manifest (nm-boot-manifest (nm-boot-test--manifest nm-boot-test--serves))))
      (should (equal (nm-boot-missing manifest) '("nm-t-a.el")))
      (let ((v (nm-boot-fetch)))
        (should (equal (reverse nm-boot-test--asked)
                       '("client/bundle/manifest" "client/bundle?files=nm-t-a.el")))
        (should (equal (nm-boot-switch v) v))
        (should (equal nm-boot-test--value '(two a b)))
        (nm-boot-promote)
        (should (equal (directory-files (expand-file-name "versions" nm-boot-dir) nil "\\`[0-9a-f]")
                       (list v)))))))

(ert-deftest nm-boot-stage-refuses-a-set-that-is-not-the-manifests ()
  (nm-boot-test--with
    (let* ((files (nm-boot-test--bundle 'one)) (text (nm-boot-test--manifest files))
           (v (nm-boot-test--version files)))
      ;; a file is missing from the fetch
      (should-error (nm-boot-stage text (nm-boot-test--frames (cdr files))))
      ;; a body that is not the one its line names
      (should-error (nm-boot-stage text (replace-regexp-in-string
                                         "defun nm-t-a" "defun nm-t-z" (nm-boot-test--frames files))))
      ;; a fetch cut short
      (should-error (nm-boot-stage text (substring (nm-boot-test--frames files) 0 -20)))
      (should-not (file-exists-p (expand-file-name (concat "versions/" v) nm-boot-dir)))
      (should (equal (nm-boot-stage text (nm-boot-test--frames files)) v)))))

(ert-deftest nm-boot-update-that-fails-mid-load-leaves-the-good-version-running ()
  "The step's done-when: the previous version runs, whole, and it is said."
  (nm-boot-test--with
    (let ((one (nm-boot)) (two (nm-boot-test--version (nm-boot-test--bundle 'two t))))
      (setq nm-boot-test--serves (nm-boot-test--bundle 'two t))
      (should (equal (nm-boot-switch (nm-boot-fetch)) one))
      ;; the first file of version two was loaded, then version one whole again
      (should (equal nm-boot-test--value '(one a b)))
      (should (equal (funcall 'nm-t-a) 'one))
      (should (equal (list nm-boot-version (nm-boot-pointer "current") (nm-boot-pointer "good"))
                     (list one one one)))
      (should (equal (car (nm-boot-failed)) two))
      (should (string-match-p (format "version %s failed (boom); version %s runs again" two one)
                              (cdr (nm-boot-failed))))
      (should (equal (caar nm-boot-test--said) "error"))
      (should (string-match-p "boom" (cdar nm-boot-test--said)))
      ;; a start after it runs the good version and keeps the failure for the settings page
      (should (equal (nm-boot) one))
      (should (equal (car (nm-boot-failed)) two))
      ;; a later version that loads forgets it
      (setq nm-boot-test--serves (nm-boot-test--bundle 'three))
      (let ((three (nm-boot-fetch)))
        (should (equal (nm-boot-switch three) three))
        (nm-boot-promote)
        (should-not (nm-boot-failed))))))

(ert-deftest nm-boot-start-that-fails-goes-back-to-the-good-version ()
  (nm-boot-test--with
    (let ((one (nm-boot)))
      (setq nm-boot-test--serves (nm-boot-test--bundle 'two t))
      ;; version two is made current without having been loaded (a crash mid-update)
      (let ((two (nm-boot-fetch)))
        (nm-boot--write (nm-boot--file "current") two)
        (setq nm-boot-test--asked nil nm-boot-started nil)
        (should (equal (nm-boot) one))
        (should nm-boot-started)
        (should (equal (reverse nm-boot-test--asked) '("client/bundle/manifest" "started")))
        (should (equal (nm-boot-pointer "current") one))
        (should (equal (car (nm-boot-failed)) two))))))

(ert-deftest nm-boot-with-nothing-that-starts-says-so-and-leaves-the-other-client ()
  (nm-boot-test--with
    (setq nm-boot-test--serves (nm-boot-test--bundle 'one t))
    (should-not (nm-boot))
    (should-not nm-boot-started)
    (should (string-match-p "no good version" (cdr (nm-boot-failed))))
    (should nm-boot-test--said)
    ;; a gateway that cannot be reached is a failure said, not an error in init.el
    (delete-directory nm-boot-dir t)
    (let ((nm-boot-get-function (lambda (&rest _) (error "Cannot reach the gateway"))))
      (should-not (nm-boot))
      (should (string-match-p "no start: Cannot reach" (cdr (nm-boot-failed)))))))

(ert-deftest nm-boot-install-writes-the-block-first ()
  (nm-boot-test--with
    (let ((old ";;; -*- lexical-binding: t -*-\n(setq mine 1)\n;; other begin\n(other-start)\n;; other end\n"))
      (write-region old nil user-init-file nil 'silent)
      (nm-boot-install '(:url "https://h/neomoon-gateway/" :key "k" :pin "p" :device "neomoon-phone"))
      (nm-boot-install '(:url "https://h/neomoon-gateway/" :key "k2" :pin "p" :device "neomoon-phone"))
      (let ((text (neomoon-source-text user-init-file)))
        (should (= 1 (cl-count-if (lambda (l) (string-prefix-p ";; nm-boot begin" l))
                                  (split-string text "\n"))))
        (should (string-match-p ":key \"k2\"" text))
        (should (< (string-match ";; nm-boot end" text) (string-match ";; other begin" text)))
        (should (string-prefix-p ";;; -*- lexical-binding: t -*-\n;; nm-boot begin" text))
        ;; the block is Lisp that reads
        (with-temp-buffer (insert text) (goto-char (point-min))
                          (should (condition-case nil (while t (read (current-buffer)))
                                    (end-of-file t)))))
      (nm-boot-uninstall)
      (should (equal (neomoon-source-text user-init-file) old)))
    ;; a device with no init.el gets one
    (delete-file user-init-file)
    (nm-boot-install '(:url "http://127.0.0.1:1/" :device "laptop"))
    (should (string-prefix-p ";; -*- lexical-binding: t; -*-\n;; nm-boot begin"
                             (neomoon-source-text user-init-file)))))

(ert-deftest nm-boot-adopt-takes-the-old-clients-link-and-its-certificate ()
  (nm-boot-test--with
    (let ((ca (expand-file-name "old-ca.pem" dir)))
      (write-region "-----BEGIN CERTIFICATE-----\nAAEC\n-----END CERTIFICATE-----\n" nil ca
                    nil 'silent)
      (nm-boot-adopt "https://h/neomoon-gateway/" "k" "neomoon-phone" ca)
      ;; the pin is the SHA-256 of the certificate's DER, here the bytes 0, 1, 2
      (should (equal nm-boot-conf
                     '(:url "https://h/neomoon-gateway/" :key "k"
                            :pin "ae4b3280e56e2faf83f414a6e3dabe9d5fbe18976544c05fed121accb85b53fc"
                            :device "neomoon-phone")))
      (should (file-exists-p (expand-file-name "ca.pem" nm-boot-dir)))
      (should (string-match-p ":key \"k\"" (neomoon-source-text user-init-file)))
      ;; so the first fetch asks for no certificate
      (should (nm-boot))
      (should-not (member "ca.crt" nm-boot-test--asked))
      (should (equal neomoon-remote-link-ca-file (expand-file-name "ca.pem" nm-boot-dir))))))

(ert-deftest nm-boot-trades-a-pairing-code-for-the-key-once ()
  (nm-boot-test--with
    (nm-boot-install '(:url "http://127.0.0.1:1/" :code "abcdefgh12345678.s3cret"
                            :pin "p" :device "neomoon-phone"))
    (should (nm-boot))
    (should (equal (plist-get nm-boot-conf :key) "k9"))
    (should-not (plist-get nm-boot-conf :code))
    (should (equal neomoon-remote-link-key "k9"))
    (let ((text (neomoon-source-text user-init-file)))
      (should (string-match-p ":key \"k9\"" text))
      (should-not (string-match-p "s3cret" text)))
    (should (equal (car (last nm-boot-test--asked)) "pair"))))

;;; The APK's iroh tunnel

(defmacro neomoon-boot-test--tunnel (exit &rest body)
  "Run BODY on a device whose iroh client is a script; its pair exits with EXIT.
The ports in `taken' are another program's; the machine's own do not count."
  (declare (indent 1))
  `(nm-boot-test--with
     (let* ((taken nil)
            (fake (expand-file-name "fake-iroh" dir))
            (neomoon-boot-tunnel-program (list "no-such-iroh-client" fake))
            (neomoon-boot-tunnel--process nil) (neomoon-boot-tunnel--quick 0)
            (neomoon-boot-tunnel--sides (make-hash-table :test #'equal))
            (neomoon-boot-sides-hook nil)
            (env (expand-file-name "env" dir)))
       (with-temp-file fake
         (insert "#!/bin/sh\n"
                 "case $1 in\n"
                 ;; a refusal comes after a panic the client caught; 134 is a panic of its own
                 (format " pair) [ %d = 0 ] || { echo \"thread 'main' panicked at a.rs:1:2:\"; echo caught; echo \"note: run with \\`RUST_BACKTRACE=1\\` for a backtrace\"; [ %d = 134 ] || echo \"Error: the host refused: used\"; } >&2; [ %d = 0 ] || exit %d\n"
                         ,exit ,exit ,exit ,exit)
                 "  printf '%s\\n' \"$2\" > host-ticket; echo neomoon-phone;;\n"
                 " key) echo 00112233445566778899aabbccddeeff;;\n"
                 ;; connect: say it listens, then stay until Emacs closes its input
                 (format " connect) echo \"$NEOMOON_TUNNEL_KEY $2\" > %s; echo \"$*\" > %s.args; echo \"listening 127.0.0.1:$2 for x\"; exec cat;;\n" env env)
                 "esac\n"))
       (set-file-modes fake #o755)
       (unwind-protect
           (cl-letf (((symbol-function 'neomoon-boot-tunnel--free-p)
                      (lambda (port) (not (memq port taken)))))
             ,@body)
         (dolist (proc (cons neomoon-boot-tunnel--process
                             (mapcar #'car (hash-table-values neomoon-boot-tunnel--sides))))
           (when (process-live-p proc)
             (set-process-sentinel proc #'ignore)
             (delete-process proc)))
         (dolist (b (buffer-list))
           (when (string-prefix-p " *neomoon-iroh" (buffer-name b)) (kill-buffer b)))))))

(ert-deftest neomoon-boot-tunnel-pair-links-to-the-local-end-with-a-key-of-its-own ()
  "A pairing over iroh keeps the ticket, writes a block with a fresh key and starts the client."
  (neomoon-boot-test--tunnel 0
    (neomoon-boot-tunnel-pair "endpointabc" "0123456789abcdef.s3cret")
    (should (equal (neomoon-source-text (expand-file-name "host-ticket" (neomoon-boot-tunnel-dir)))
                   "endpointabc\n"))
    (should (equal (plist-get nm-boot-conf :url) "http://127.0.0.1:18443/"))
    (should (equal (plist-get nm-boot-conf :device) "neomoon-phone"))
    (should (equal (plist-get nm-boot-conf :key) "00112233445566778899aabbccddeeff"))
    (should-not (plist-get nm-boot-conf :code))
    (should (string-match-p ":url \"http://127.0.0.1:18443/\"" (neomoon-source-text user-init-file)))
    ;; the client runs with the block's key, which it asks of every local caller
    (should (process-live-p neomoon-boot-tunnel--process))
    (should (equal (neomoon-source-text env) (format "%s 18443\n" (plist-get nm-boot-conf :key))))
    ;; a second start leaves the running client alone
    (let ((proc neomoon-boot-tunnel--process))
      (should (neomoon-boot-tunnel-start))
      (should (eq proc neomoon-boot-tunnel--process)))))

(ert-deftest neomoon-boot-tunnel-moves-off-a-port-another-app-holds ()
  "A second app on the phone has the first port: this one takes the next and keeps it in its block."
  (neomoon-boot-test--tunnel 0
    (setq taken '(18443 18543))
    (neomoon-boot-tunnel-pair "endpointabc" "0123456789abcdef.s3cret")
    (should (process-live-p neomoon-boot-tunnel--process))
    (should (equal (plist-get nm-boot-conf :url) "http://127.0.0.1:18643/"))
    (should (equal (plist-get nm-boot-conf :device) "neomoon-phone"))
    (should (string-match-p ":url \"http://127.0.0.1:18643/\"" (neomoon-source-text user-init-file)))
    (should (string-suffix-p " 18643\n" (neomoon-source-text env)))
    ;; the other app is gone: the port of the block stays
    (setq taken nil)
    (neomoon-boot-tunnel--stop)
    (should (neomoon-boot-tunnel-start))
    (should (equal (plist-get nm-boot-conf :url) "http://127.0.0.1:18643/"))
    ;; taken later, while the remote runs: its link follows
    (setq taken '(18643))
    (let ((neomoon-remote-link-url "http://127.0.0.1:18643/"))
      (neomoon-boot-tunnel--stop)
      (should (neomoon-boot-tunnel-start))
      (should (equal neomoon-remote-link-url "http://127.0.0.1:18443/")))))

(ert-deftest neomoon-boot-tunnel-paired-again-runs-with-the-new-key ()
  "A second pairing stops the client that asks for the old key and keeps its port."
  (neomoon-boot-test--tunnel 0
    (neomoon-boot-tunnel-pair "endpointabc" "0123456789abcdef.s3cret")
    (let ((old neomoon-boot-tunnel--process))
      (neomoon-boot-tunnel-pair "endpointxyz" "0123456789abcdef.s3cret")
      (should-not (eq old neomoon-boot-tunnel--process))
      (should-not (process-live-p old))
      (should (process-live-p neomoon-boot-tunnel--process))
      (should (equal (plist-get nm-boot-conf :url) "http://127.0.0.1:18443/")))))

(ert-deftest neomoon-boot-tunnel-free-p-sees-listeners-on-the-forwards-ports-too ()
  (let* ((server (make-network-process :name "taken" :server t :noquery t :family 'ipv4
                                       :host "127.0.0.1" :service t))
         (port (process-contact server :service)))
    (unwind-protect
        (let ((neomoon-boot-tunnel-forwards nil))
          (should-not (neomoon-boot-tunnel--free-p port))
          (setq neomoon-boot-tunnel-forwards '("graphs"))
          (should-not (neomoon-boot-tunnel--free-p (1- port))))
      (delete-process server))
    (let ((neomoon-boot-tunnel-forwards nil))
      (should (neomoon-boot-tunnel--free-p port)))))

(ert-deftest neomoon-boot-tunnel-forwards-follow-the-gateways-list ()
  "The gateway's list becomes `<port>=<name>' args after the gateway's; the client restarts only on a change."
  (neomoon-boot-test--tunnel 0
    (neomoon-boot-tunnel-pair "endpointabc" "0123456789abcdef.s3cret")
    (let* ((list-json "{\"forwards\":[\"graphs\",\"design\"]}") (proc neomoon-boot-tunnel--process)
           (nm-boot-get-function (lambda (path &rest _) (should (equal path "client/forwards")) list-json))
           (neomoon-boot-tunnel-forwards nil))
      (should (equal (neomoon-boot-tunnel--forward-args 18443) nil))
      (should (neomoon-boot-tunnel-forwards-sync))
      (should-not (eq proc neomoon-boot-tunnel--process))
      (should (equal neomoon-boot-tunnel-forwards '("graphs" "design")))
      (should (equal (neomoon-boot-tunnel--forward-args 18443) '("18444=graphs" "18445=design")))
      (should (equal (string-trim (neomoon-source-text (concat env ".args")))
                     "connect 18443 18444=graphs 18445=design"))
      ;; the same list again leaves the running client alone
      (setq proc neomoon-boot-tunnel--process)
      (should-not (neomoon-boot-tunnel-forwards-sync))
      (should (eq proc neomoon-boot-tunnel--process))
      ;; a shorter list restarts it
      (setq list-json "{\"forwards\":[]}")
      (should (neomoon-boot-tunnel-forwards-sync))
      (should (equal (string-trim (neomoon-source-text (concat env ".args"))) "connect 18443")))))

(ert-deftest neomoon-boot-tunnel-keeps-the-gateways-link-prefix ()
  "The \"link\" of the forwards answer is kept; an old gateway's answer has none; garbage is none."
  (neomoon-boot-test--tunnel 0
    (neomoon-boot-tunnel-pair "endpointabc" "0123456789abcdef.s3cret")
    (let* ((json "{\"forwards\":[],\"link\":\"https://dsktd.lol/d/\"}") (hooks 0)
           (nm-boot-get-function (lambda (&rest _) json))
           (neomoon-boot-tunnel-forwards nil) (neomoon-boot-tunnel-link nil)
           (neomoon-boot-tunnel-forwards-hook (list (lambda () (cl-incf hooks)))))
      (neomoon-boot-tunnel-forwards-sync)
      (should (equal neomoon-boot-tunnel-link "https://dsktd.lol/d/"))
      (setq hooks 0)
      (neomoon-boot-tunnel-forwards-sync)
      (should (= hooks 0))
      (setq json "{\"forwards\":[],\"link\":\"https://evil/x\"}")
      (neomoon-boot-tunnel-forwards-sync)
      (should-not neomoon-boot-tunnel-link)
      (should (= hooks 1))
      (setq json "{\"forwards\":[]}")
      (neomoon-boot-tunnel-forwards-sync)
      (should-not neomoon-boot-tunnel-link)
      (should-not (nm-boot-failed)))))

(ert-deftest neomoon-boot-tunnel-forwards-with-no-such-route-change-nothing ()
  "No list (an older gateway's 404, no link): the client keeps running as it was, with no error filed."
  (neomoon-boot-test--tunnel 0
    (neomoon-boot-tunnel-pair "endpointabc" "0123456789abcdef.s3cret")
    (let ((proc neomoon-boot-tunnel--process) (neomoon-boot-tunnel-forwards '("graphs"))
          (nm-boot-get-function (lambda (path &rest _) (error "The gateway answered 404: %s" path))))
      (should-not (neomoon-boot-tunnel-forwards-sync))
      (should (eq proc neomoon-boot-tunnel--process))
      (should (equal neomoon-boot-tunnel-forwards '("graphs")))
      (should-not (nm-boot-failed)))))

(ert-deftest neomoon-boot-forwards-read-the-clients-file ()
  "The file's forwards come in port order, and the app's start runs the client with them at once."
  (neomoon-boot-test--tunnel 0
    (neomoon-boot-tunnel-pair "endpointabc" "0123456789abcdef.s3cret")
    (should-not (neomoon-boot-forwards))
    (nm-boot--write (expand-file-name "forwards.json" (neomoon-boot-tunnel-dir))
                    "{\"board\":{\"port\":18445,\"key\":\"k\",\"url\":\"b\"},\"graphs\":{\"port\":18444,\"key\":\"k\",\"url\":\"g\"}}")
    (should (equal (neomoon-boot-forwards)
                   '(("graphs" :port 18444 :url "g") ("board" :port 18445 :url "b"))))
    (neomoon-boot-tunnel--stop)
    (let ((neomoon-boot-tunnel-forwards nil))
      (nm-boot)
      (should (equal (string-trim (neomoon-source-text (concat env ".args")))
                     "connect 18443 18444=graphs 18445=board")))))

(ert-deftest neomoon-boot-tunnel-setup-pairs-from-a-link-or-adopts-an-old-key ()
  "A link pairs; a key file and a ticket file keep the node id, the block is the same."
  (neomoon-boot-test--tunnel 0
    (neomoon-boot-tunnel-setup "neomoon://pair?gw=https%3A%2F%2Fh%2F&code=0123456789abcdef.s3cret&ticket=endpointabc")
    (should (equal (neomoon-source-text (expand-file-name "host-ticket" (neomoon-boot-tunnel-dir)))
                   "endpointabc\n"))
    (should (equal (plist-get nm-boot-conf :device) "neomoon-phone")))
  (neomoon-boot-test--tunnel 0
    (let ((secret (make-string 64 ?a)))
      (write-region secret nil (expand-file-name "old-secret" dir) nil 'silent)
      (write-region "endpointxyz\n" nil (expand-file-name "old-ticket" dir) nil 'silent)
      (neomoon-boot-tunnel-setup (expand-file-name "old-secret" dir)
                                 (expand-file-name "old-ticket" dir) "laptop")
      (let ((kept (expand-file-name "secret" (neomoon-boot-tunnel-dir))))
        (should (equal (neomoon-source-text kept) secret))
        (should (= (file-modes kept) #o600)))
      (should (equal (neomoon-source-text (expand-file-name "host-ticket" (neomoon-boot-tunnel-dir)))
                     "endpointxyz\n"))
      (should (equal (plist-get nm-boot-conf :url) "http://127.0.0.1:18443/"))
      (should (equal (plist-get nm-boot-conf :device) "laptop"))
      (should (process-live-p neomoon-boot-tunnel--process))
      ;; another key is not overwritten; a file that is no key is refused
      (write-region (make-string 64 ?b) nil (expand-file-name "old-secret" dir) nil 'silent)
      (should-error (neomoon-boot-tunnel-adopt (expand-file-name "old-secret" dir)
                                               (expand-file-name "old-ticket" dir) "laptop")
                    :type 'user-error)
      (should-error (neomoon-boot-tunnel-adopt (expand-file-name "old-ticket" dir)
                                               (expand-file-name "old-ticket" dir) "laptop")
                    :type 'user-error))))

(ert-deftest neomoon-boot-tunnel-pair-that-the-host-refuses-says-why ()
  (neomoon-boot-test--tunnel 3
    (let ((err (should-error (neomoon-boot-tunnel-pair "endpointabc" "0123456789abcdef.x")
                             :type 'user-error)))
      (should (equal (cadr err) "Pairing over iroh failed: Error: the host refused: used")))
    (should-not (file-exists-p user-init-file))
    (should-not neomoon-boot-tunnel--process)))

(ert-deftest neomoon-boot-tunnel-pair-that-panics-says-where-and-what ()
  (neomoon-boot-test--tunnel 134
    (let ((err (should-error (neomoon-boot-tunnel-pair "endpointabc" "0123456789abcdef.x")
                             :type 'user-error)))
      (should (equal (cadr err) "Pairing over iroh failed: thread 'main' panicked at a.rs:1:2:\ncaught")))))

(ert-deftest neomoon-boot-tunnel-that-ends-starts-again-later-each-time ()
  "A client that ends soon after its start comes back through neomoon-defer, waiting longer each time."
  (neomoon-boot-test--tunnel 0
    (neomoon-boot-tunnel-pair "endpointabc" "0123456789abcdef.s3cret")
    (let (deferred)
      (cl-letf (((symbol-function 'neomoon-defer)
                 (lambda (fn secs name) (push (list fn secs name) deferred))))
        (dotimes (_ 3)
          (let ((proc neomoon-boot-tunnel--process))
            (set-process-sentinel proc #'ignore)
            (delete-process proc)
            (neomoon-boot-tunnel--exited proc "killed\n")
            (should-not neomoon-boot-tunnel--process)
            (neomoon-boot-tunnel-start))))
      (should (equal (mapcar #'cadr (reverse deferred)) '(2 4 8)))
      (should (equal (car (car deferred)) #'neomoon-boot-tunnel-start))
      (should (equal (nth 2 (car deferred)) 'neomoon-boot-tunnel)))))

(ert-deftest neomoon-boot-tunnel-needs-the-client-the-ticket-and-the-local-link ()
  "A laptop's tunnel (dumbpipe, no key) and a device on HTTPS start no client."
  (neomoon-boot-test--tunnel 0
    (should-not (neomoon-boot-tunnel-start))
    (neomoon-boot-tunnel-pair "endpointabc" "0123456789abcdef.s3cret")
    (set-process-sentinel neomoon-boot-tunnel--process #'ignore)
    (delete-process neomoon-boot-tunnel--process)
    (setq neomoon-boot-tunnel--process nil)
    (let ((nm-boot-conf (list :url "http://127.0.0.1:18443/" :device "laptop")))
      (should-not (neomoon-boot-tunnel-start)))
    (let ((nm-boot-conf (list :url "https://box:8443/neomoon-gateway/" :key "k" :device "p")))
      (should-not (neomoon-boot-tunnel-start)))
    (let ((neomoon-boot-tunnel-program '("no-such-iroh-client")))
      (should-not (neomoon-boot-tunnel-start)))))

(ert-deftest neomoon-boot-tunnel-failures-are-said-through-the-report ()
  "No client, not paired, a refusal and quick exits reach `nm-boot-report-function'."
  (neomoon-boot-test--tunnel 0
    (let* ((reports nil)
           (nm-boot-report-function (lambda (_kind text) (push text reports)))
           (nm-boot-conf (list :url "http://127.0.0.1:18443/" :key "k" :device "laptop")))
      ;; not paired: the client is here, the ticket is not
      (should-not (neomoon-boot-tunnel-start))
      (should (string-match-p "not paired" (car reports)))
      ;; no client on exec-path
      (let ((neomoon-boot-tunnel-program '("no-such-iroh-client")))
        (should-not (neomoon-boot-tunnel-start))
        (should (string-match-p "no iroh client" (car reports))))
      ;; the host refuses the node: said once, from the client's own line
      (nm-boot--write (expand-file-name "host-ticket" (neomoon-boot-tunnel-dir)) "endpointabc\n")
      (should (neomoon-boot-tunnel-start))
      (let ((proc neomoon-boot-tunnel--process) (n (length reports)))
        (neomoon-boot-tunnel--output proc "neomoon-iroh: connection closed: this node is not allowed\n")
        (neomoon-boot-tunnel--output proc "neomoon-iroh: connection closed: this node is not allowed\n")
        (should (= (length reports) (1+ n)))
        (should (string-match-p "not allowed" (car reports)))
        ;; the third quick end in a row is said
        (setq neomoon-boot-tunnel--quick 2 n (length reports))
        (set-process-sentinel proc #'ignore)
        (delete-process proc)
        (cl-letf (((symbol-function 'neomoon-defer) #'ignore))
          (neomoon-boot-tunnel--exited proc "exited abnormally\n"))
        (should (= (length reports) (1+ n)))
        (should (string-match-p "ended 3 times" (car reports)))))))

;;; Updating from the bundles of the last commits

(defun nm-boot-test--git (&rest args)
  "The output of git ARGS in the repository, or nil when it fails."
  (with-temp-buffer
    (let ((default-directory nm-boot-test--root))
      (and (eql 0 (ignore-errors (apply #'call-process "git" nil '(t nil) nil args)))
           (buffer-string)))))

(defun nm-boot-test--tree-bundle (tree)
  "The bundle of the checkout TREE (a container/emacs-next/), in load order."
  (let* ((files (seq-remove
                 (lambda (f) (equal (file-name-nondirectory f) "init.el"))
                 (apply #'append (directory-files tree t "\\`[^.].*\\.el\\'")
                        (mapcar (lambda (sub)
                                  (let ((dir (expand-file-name sub tree)))
                                    (and (file-directory-p dir)
                                         (directory-files dir t "\\`[^.].*\\.el\\'"))))
                                '("apps/" "remote/" "phone/"))))))
    (mapcar (lambda (f) (cons (file-name-nondirectory f)
                              (encode-coding-string (neomoon-source-text f) 'utf-8 t)))
            (neomoon-reload-order files))))

(defun nm-boot-test--old-tree (commit dir)
  "Check container/emacs-next/ of COMMIT out under DIR; the tree, or nil."
  (let ((default-directory nm-boot-test--root))
    (and (eql 0 (call-process-shell-command
                 (format "git archive %s container/emacs-next | tar -x -C %s"
                         commit (shell-quote-argument dir))))
         (expand-file-name "container/emacs-next/" dir))))

(ert-deftest nm-boot-updates-from-the-last-ten-bundles ()
  "A device on any of the last ten bundles loads this tree's whole, in order."
  (let* ((commits (split-string
                   (or (nm-boot-test--git "log" "-n" "10" "--format=%H" "--"
                                          ":(glob)container/emacs-next/*.el"
                                          ":(glob)container/emacs-next/phone/*.el"
                                          ":(glob)container/emacs-next/remote/*.el")
                       "")
                   "\n" t))
         (work (file-name-as-directory (make-temp-file "nmboot-old" t)))
         (new (nm-boot-test--tree-bundle
               (expand-file-name "container/emacs-next/" nm-boot-test--root)))
         (emacs (expand-file-name invocation-name invocation-directory))
         (boot (expand-file-name "container/emacs-next/remote/nm-boot.el" nm-boot-test--root))
         (coding-system-for-write 'binary)
         (done 0))
    (skip-unless (and commits (executable-find "tar")))
    (unwind-protect
        (progn
          (write-region (nm-boot-test--manifest new) nil (concat work "new.manifest") nil 'silent)
          (write-region (nm-boot-test--frames new) nil (concat work "new.frames") nil 'silent)
          (dolist (commit commits)
            (let* ((dir (file-name-as-directory (expand-file-name commit work)))
                   (tree (progn (make-directory dir) (nm-boot-test--old-tree commit dir)))
                   (old (and tree (nm-boot-test--tree-bundle tree))))
              (should old)
              (write-region (nm-boot-test--manifest old) nil (concat dir "manifest") nil 'silent)
              (write-region (nm-boot-test--frames old) nil (concat dir "frames") nil 'silent)
              (with-temp-buffer
                (let ((code (call-process
                             emacs nil t nil "-Q" "--batch" "-l" boot "--eval"
                             (prin1-to-string
                              `(let* ((nm-boot-dir ,(concat dir "device/"))
                                      (nm-boot-report-function #'ignore)
                                      (read (lambda (f) (nm-boot--read (expand-file-name f ,dir))))
                                      (old (nm-boot-stage (funcall read "manifest")
                                                          (funcall read "frames")))
                                      (new nil))
                                 (unless (equal (nm-boot-switch old) old)
                                   (message "the old bundle does not load") (kill-emacs 3))
                                 (setq new (nm-boot-stage (funcall read "../new.manifest")
                                                          (funcall read "../new.frames")))
                                 (unless (and (equal (nm-boot-switch new) new)
                                              (equal nm-boot-version new) (fboundp 'neomoon-remote)
                                              (not (nm-boot-failed)))
                                   (kill-emacs 4)))))))
                  ;; a commit whose own bundle does not load is not a version a device ran
                  (unless (eql code 3)
                    (setq done (1+ done))
                    (unless (eql code 0)
                      (ert-fail (format "update from %s: exit %s: %s" (substring commit 0 8) code
                                        (buffer-string)))))))))
          (message "updated from %d of the last %d bundles" done (length commits))
          (should (> done 0)))
      (delete-directory work t))))

;;; nm-boot-test.el ends here

;;; Side links

(defmacro neomoon-boot-side-test--paired (&rest body)
  "Run BODY on a device paired with home over iroh, `home-files' what home holds."
  (declare (indent 0))
  `(neomoon-boot-test--tunnel 0
     (neomoon-boot-tunnel-pair "endpointhome" "0123456789abcdef.s3cret")
     (cl-flet ((home-files ()
                 (list nm-boot-conf (neomoon-source-text user-init-file)
                       (neomoon-source-text (nm-boot--file "iroh" "host-ticket"))
                       neomoon-boot-tunnel--process)))
       ,@body)))

(ert-deftest neomoon-boot-side-pairing-a-second-host-leaves-home-as-it-was ()
  (neomoon-boot-side-test--paired
    (let ((before (home-files)) (hooks 0))
      (add-hook 'neomoon-boot-sides-hook (lambda () (cl-incf hooks)))
      (neomoon-boot-side-pair "laptop" "endpointlaptop" "0123456789abcdef.s3cret")
      (should (equal (home-files) before))
      (should (= hooks 1))
      (let ((side (assoc "laptop" (neomoon-boot-sides))))
        (should (equal (plist-get (cdr side) :url) "http://127.0.0.1:19443/"))
        (should (equal (plist-get (cdr side) :device) "neomoon-phone")))
      (let ((dir (neomoon-boot-side-dir "laptop")))
        (should (equal (neomoon-source-text (expand-file-name "host-ticket" dir)) "endpointlaptop\n"))
        (dolist (f '("link" "host-ticket"))
          (should (= (logand (file-modes (expand-file-name f dir)) #o077) 0))))
      (should (process-live-p (neomoon-boot-tunnel--proc "laptop")))
      ;; a second host gets a port of its own, and one paired again keeps its
      (neomoon-boot-side-pair "desk2" "endpointdesk" "0123456789abcdef.s3cret")
      (neomoon-boot-side-pair "laptop" "endpointlaptop2" "0123456789abcdef.s3cret")
      (should (equal (mapcar (lambda (s) (list (car s) (plist-get (cdr s) :url))) (neomoon-boot-sides))
                     '(("desk2" "http://127.0.0.1:19543/") ("laptop" "http://127.0.0.1:19443/"))))
      (should (equal (neomoon-source-text (expand-file-name "host-ticket" (neomoon-boot-side-dir "laptop")))
                     "endpointlaptop2\n"))
      (should (equal (home-files) before)))))

(ert-deftest neomoon-boot-side-a-pairing-that-fails-changes-nothing ()
  (neomoon-boot-side-test--paired
    (neomoon-boot-side-pair "laptop" "endpointlaptop" "0123456789abcdef.s3cret")
    (let ((before (home-files)) (sides (neomoon-boot-sides))
          (proc (neomoon-boot-tunnel--proc "laptop")))
      (let ((failing (expand-file-name "failing-iroh" dir)))
        (with-temp-file failing
          (insert "#!/bin/sh\ncase $1 in pair) echo 'Error: the host refused' >&2; exit 1;; esac\n"))
        (set-file-modes failing #o755)
        (setq neomoon-boot-tunnel-program (list failing)))
      (should-error (neomoon-boot-side-pair "laptop" "endpointnew" "0123456789abcdef.s3cret")
                    :type 'user-error)
      (should-error (neomoon-boot-side-pair "other" "endpointnew" "0123456789abcdef.s3cret")
                    :type 'user-error)
      (should (equal (home-files) before))
      (should (equal (neomoon-boot-sides) sides))
      (should (eq (neomoon-boot-tunnel--proc "laptop") proc))
      (should (equal (neomoon-source-text (expand-file-name "host-ticket" (neomoon-boot-side-dir "laptop")))
                     "endpointlaptop\n"))
      (should (equal (directory-files (nm-boot--file "links") nil "\\`[^.]") '("laptop"))))))

(ert-deftest neomoon-boot-side-a-bad-host-name-is-refused ()
  (neomoon-boot-side-test--paired
    (dolist (bad (list "../x" "a/b" "-a" "A" "" (make-string 33 ?a) "a\nb"))
      (should-error (neomoon-boot-side-pair bad "endpointbad" "0123456789abcdef.s3cret") :type 'user-error)
      (should-error (neomoon-boot-side-of bad "endpointbad" nil) :type 'user-error))
    (should-not (file-exists-p (nm-boot--file "links")))))

(ert-deftest neomoon-boot-side-of-says-home-or-side ()
  (neomoon-boot-side-test--paired
    (cl-letf (((symbol-function 'neomoon-get)
               (lambda (&rest path) (and (equal path '("ui/hosts" self)) "desktop"))))
      (should-not (neomoon-boot-side-of "desktop" "endpointother" nil))
      (should-not (neomoon-boot-side-of "laptop" "endpointhome" nil))
      (should (equal (neomoon-boot-side-of "laptop" "endpointother" nil) "laptop"))
      (should-not (neomoon-boot-side-of "laptop" nil "http://127.0.0.1:18443"))
      (should (equal (neomoon-boot-side-of "laptop" nil "https://other/") "laptop")))
    (let ((nm-boot-conf nil))
      (should-not (neomoon-boot-side-of "laptop" "endpointother" nil))))
  ;; a ticket with other addresses is still the same node's
  (let ((node (concat "endpoint" (make-string 52 ?a))))
    (should (equal (neomoon-boot--ticket-node (concat node "bbbb")) (neomoon-boot--ticket-node (concat node "cccc\n"))))
    (should-not (equal (neomoon-boot--ticket-node (concat "endpoint" (make-string 52 ?z) "bbbb"))
                       (neomoon-boot--ticket-node (concat node "bbbb"))))))

(ert-deftest neomoon-boot-side-of-asks-before-a-nameless-link-takes-homes-place ()
  (neomoon-boot-test--tunnel 0
    (neomoon-boot-tunnel-pair "endpointabc" "0123456789abcdef.s3cret")
    (let ((asked 0) (answer nil))
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) (cl-incf asked) answer)))
        (should-error (neomoon-boot-side-of nil "endpointxyz" nil) :type 'user-error)
        (setq answer t)
        (should-not (neomoon-boot-side-of nil "endpointxyz" nil))
        (should (= asked 2))
        ;; home's own, again: nothing to ask
        (should-not (neomoon-boot-side-of nil "endpointabc" nil))
        (should (= asked 2))))))

(ert-deftest neomoon-boot-side-remove-takes-the-client-and-the-directory ()
  (neomoon-boot-side-test--paired
    (let ((before (home-files)))
      (neomoon-boot-side-pair "laptop" "endpointlaptop" "0123456789abcdef.s3cret")
      (let ((proc (neomoon-boot-tunnel--proc "laptop")) (dir (neomoon-boot-side-dir "laptop")))
        (neomoon-boot-side-remove "laptop")
        (should-not (process-live-p proc))
        (should-not (file-exists-p dir))
        (should-not (neomoon-boot-sides))
        (should (equal (home-files) before))))))

(ert-deftest neomoon-boot-side-a-taken-port-moves-and-says-so ()
  (neomoon-boot-side-test--paired
    (neomoon-boot-side-pair "laptop" "endpointlaptop" "0123456789abcdef.s3cret")
    (neomoon-boot-tunnel--stop "laptop")
    (let ((hooks 0))
      (add-hook 'neomoon-boot-sides-hook (lambda () (cl-incf hooks)))
      (setq taken '(19443))
      (neomoon-boot-sides-start)
      (should (= hooks 1))
      (should (equal (plist-get (cdr (assoc "laptop" (neomoon-boot-sides))) :url) "http://127.0.0.1:19543/"))
      (should (process-live-p (neomoon-boot-tunnel--proc "laptop"))))))
