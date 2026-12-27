;;; neomoon-test.el --- the package: apps, the command table, settings and the API door -*- lexical-binding: t -*-

(require 'ert)
(require 'neomoon)


;;;; Apps

(defvar neomoon-apps-test--loaded nil "The test apps loaded, newest first.")

(defun neomoon-apps-test--cmd () "An app's command." (interactive))

(defun neomoon-apps-test--start () "An app's start handler.")

(defun neomoon-apps-test--other () "An unwanted app's start handler.")

(defmacro neomoon-apps-test--with (&rest body)
  "Run BODY with no apps, a fresh replica and `neomoon-dir' a temporary tree, bound as `dir'.
The index names neomoon-apt-one and the tree's apps/ holds neomoon-apt-one, neomoon-apt-two and neomoon-apt-files."
  (declare (indent 0))
  `(let* ((dir (file-name-as-directory (make-temp-file "nmapps" t))) (neomoon-dir dir)
          (apps (expand-file-name "apps" dir)) (load-path (cons apps load-path))
          (neomoon-apps-index '(neomoon-apt-one)) (neomoon-apps nil) (neomoon-apps-disabled nil) (neomoon-apps--table nil)
          (neomoon-apps-unavailable nil) (neomoon-apps-test--loaded nil) (neomoon-transport 'local)
          (neomoon-keys--rows nil) (neomoon-start-hook nil)
          (neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
     (unwind-protect
         (progn
           (make-directory apps)
           (dolist (name '("neomoon-apt-one" "neomoon-apt-two" "neomoon-apt-files"))
             (write-region (format ";; -*- lexical-binding: t -*-\n(push '%s neomoon-apps-test--loaded)\n%s(provide '%s)\n" name
                                   (if (equal name "neomoon-apt-files") "(neomoon-app neomoon-apt-files :needs (files \"reads a file\"))\n" "")
                                   name)
                           nil (expand-file-name (concat name ".el") apps)))
           ,@body)
       (neomoon-apps-test--forget)
       (delete-directory dir t))))

(defun neomoon-apps-test--forget ()
  "Forget that the test apps were loaded."
  (dolist (f '(neomoon-apt-one neomoon-apt-two neomoon-apt-files)) (setq features (delq f features))))

(defvar neomoon-start-hook)

(ert-deftest neomoon-apps-app-wires-its-commands-and-points ()
  (neomoon-apps-test--with
    (cl-letf (((symbol-function 'neomoon-keys-bind) #'ignore))
      (neomoon-app apt-test
        :feature neomoon-apt-one
        :commands ((neomoon-apps-test--cmd "x" "tools" main))
        :points ((neomoon-start-hook . neomoon-apps-test--start)))
      (should (assq 'apt-test neomoon-apps--table))
      (should-not (memq #'neomoon-apps-test--start neomoon-start-hook))
      (neomoon-apps-load))
    (should (equal (neomoon-keys-rows "tools") '((neomoon-apps-test--cmd "x" "tools" main))))
    (should (memq #'neomoon-apps-test--start neomoon-start-hook))
    (should (assq 'apt-test neomoon-apps--table))))

(ert-deftest neomoon-apps-a-start-point-new-after-start-runs-at-once ()
  "A reload brought the board's start point after start had run: it never ran, and
main and work showed empty placeholders (12-13, #506).  It runs now, with a warning;
one already in the hook does not run again."
  (neomoon-apps-test--with
    (let ((neomoon--started t) (n 0) (warned nil))
      (cl-letf (((symbol-function 'neomoon-apps-test--start) (lambda () (cl-incf n)))
                ((symbol-function 'display-warning) (lambda (&rest _) (setq warned t))))
        (neomoon-apps-register 'apt-late '(:feature neomoon-apt-one :points ((neomoon-start-hook . neomoon-apps-test--start))))
        (should (= n 1)) (should warned)
        (neomoon-apps-register 'apt-late '(:feature neomoon-apt-one :points ((neomoon-start-hook . neomoon-apps-test--start))))
        (should (= n 1))
        (should (memq #'neomoon-apps-test--start neomoon-start-hook))))))

(ert-deftest neomoon-apps-a-late-start-point-finds-its-sources ()
  "The sign-in app got its first source and start point in one reload (2026-12-26)."
  (neomoon-apps-test--with
    (let ((neomoon--started t) (neomoon-source--defs nil) found)
      (cl-letf (((symbol-function 'neomoon-apps-test--start) (lambda () (setq found (assoc "apt" neomoon-source--defs))))
                ((symbol-function 'display-warning) #'ignore))
        (neomoon-apps-register 'apt-src '(:feature neomoon-apt-one :sources (("apt" ignore ignore))
                                          :points ((neomoon-start-hook . neomoon-apps-test--start))))
        (should found)))))

(ert-deftest neomoon-region-unset-names-the-regions-with-no-view ()
  "The doctor's regions row: a region with no default and no pin shows a placeholder (12-13)."
  (let ((neomoon-region--defaults nil) (neomoon-state--docs (make-hash-table :test #'equal)))
    (should (memq 'main (neomoon-region-unset))) (should (memq 'work (neomoon-region-unset)))
    (dolist (r (neomoon-region-unset)) (neomoon-region-default r #'ignore))
    (should-not (neomoon-region-unset))))

(ert-deftest neomoon-apps-refuses-a-hook-core-does-not-offer ()
  (neomoon-apps-test--with
    (let (warned)
      (cl-letf (((symbol-function 'display-warning) (lambda (_t msg &rest _) (push msg warned))))
        (neomoon-apps--wire 'apt-bad '(:points ((after-save-hook . ignore)))))
      (should (string-match-p "no point after-save-hook" (car warned)))
      (should-not (memq 'ignore after-save-hook)))))

(ert-deftest neomoon-apps-load-index-extra-and-disabled ()
  (neomoon-apps-test--with
    (let ((neomoon-apps '(neomoon-apt-two neomoon-apt-one)))
      (neomoon-apps-load))
    (should (equal (reverse neomoon-apps-test--loaded) '(neomoon-apt-one neomoon-apt-two)))
    (setq neomoon-apps-test--loaded nil)
    (neomoon-apps-test--forget)
    (let ((neomoon-apps '(neomoon-apt-two)) (neomoon-apps-disabled '(neomoon-apt-one)))
      (neomoon-apps-load))
    (should (equal neomoon-apps-test--loaded '(neomoon-apt-two)))))

(ert-deftest neomoon-apps-remote-leaves-out-what-needs-host-files ()
  (neomoon-apps-test--with
    (let ((neomoon-apps '(neomoon-apt-files)) (neomoon-transport 'remote))
      (neomoon-apps-load))
    (should (equal (neomoon-get "ui/apps")
                   '((neomoon-apt-files . "not available remotely: needs host files (reads a file)"))))))

(ert-deftest neomoon-apps-one-file-holds-apps-each-with-its-own-needs-and-old-id ()
  (neomoon-apps-test--with
    (cl-letf (((symbol-function 'neomoon-keys-bind) #'ignore))
      (let ((neomoon-transport 'remote) (neomoon-apps-disabled '(apt-old)))
        (neomoon-apps-register 'apt-files '(:feature neomoon-apt-one :needs (files "reads a file") :points ((neomoon-start-hook . ignore))))
        (neomoon-apps-register 'apt-new '(:feature neomoon-apt-one :was apt-old :points ((neomoon-start-hook . neomoon-apps-test--start))))
        (neomoon-apps-register 'apt-free '(:feature neomoon-apt-one :points ((neomoon-start-hook . neomoon-apps-test--cmd))))
        ;; loaded but not wanted: recorded, never wired
        (neomoon-apps-register 'apt-other '(:feature neomoon-apt-two :points ((neomoon-start-hook . neomoon-apps-test--other))))
        (neomoon-apps-load))
      (should (equal neomoon-apps-unavailable
                     '((apt-files . "not available remotely: needs host files (reads a file)"))))
      (should-not (memq 'ignore neomoon-start-hook))
      (should-not (memq #'neomoon-apps-test--start neomoon-start-hook))
      (should (memq #'neomoon-apps-test--cmd neomoon-start-hook))
      (should-not (memq #'neomoon-apps-test--other neomoon-start-hook))
      (should (assq 'apt-other neomoon-apps--table)))))

(defvar neomoon-apps-test--new 3)

(ert-deftest neomoon-apps-aliases-the-variables-an-app-renamed ()
  (neomoon-apps-test--with
    (neomoon-apps-register 'apt-renamed '(:feature neomoon-apt-one :aliases ((neomoon-apps-test--old . neomoon-apps-test--new))))
    (neomoon-apps-load)
    (should (eq (indirect-variable 'neomoon-apps-test--old) 'neomoon-apps-test--new))
    (should (= neomoon-apps-test--old 3))))


;;;; Settings

(defun neomoon-apps-test--load-all ()
  "Load every app's file, so that every defcustom of the tree is defined."
  (dolist (dir '("apps" "phone" "remote"))
    (dolist (file (directory-files (expand-file-name dir neomoon-dir) t "\\`neomoon-.*\\.el\\'"))
      (require (intern (file-name-base file)) file))))

(defcustom neomoon-settings-test-knob 3 "A knob for the tests.\nSecond line." :type 'integer :group 'neomoon)

(defun neomoon-settings-test--screen (settings)
  "Write a screen.json that lets the knob change at run time and declares SETTINGS."
  (let ((file (expand-file-name "screen.json" neomoon-root)))
    (write-region (format "{\"overridable\":[\"settings-test-knob\"],\"settings\":%s}" settings) nil file nil 'quiet)
    (setenv "NEOMOON_SCREEN_JSON" file)))

(defmacro neomoon-settings-test--with (&rest body)
  "Run BODY with a fresh replica, a temporary root and the knob at its default."
  (declare (indent 0))
  `(let* ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
          (neomoon-root (make-temp-file "nmsettings" t))
          (process-environment (copy-sequence process-environment))
          (neomoon-settings-defaults nil))
     (unwind-protect (progn (set-default 'neomoon-settings-test-knob 3) (neomoon-settings-test--screen "{}") ,@body)
       (set-default 'neomoon-settings-test-knob 3)
       (delete-directory neomoon-root t))))

(ert-deftest neomoon-settings-row-of-a-defcustom ()
  (neomoon-settings-test--with
    (should (memq 'neomoon-settings-test-knob (neomoon-settings-vars)))
    (let ((row (seq-find (lambda (r) (equal (alist-get 'var r) "neomoon-settings-test-knob"))
                         (neomoon-settings-rows))))
      (should (equal (alist-get 'value row) 3))
      (should (equal (alist-get 'default row) 3))
      (should (equal (alist-get 'type row) "integer"))
      (should (equal (alist-get 'doc row) "A knob for the tests.")))))

(ert-deftest neomoon-settings-set-keeps-and-reset-forgets ()
  (neomoon-settings-test--with
    (neomoon-settings-set 'neomoon-settings-test-knob 7)
    (should (= neomoon-settings-test-knob 7))
    (should (equal (neomoon-get "ui/settings") '((neomoon-settings-test-knob . 7))))
    (neomoon-settings-set 'neomoon-settings-test-knob nil t)
    (should (= neomoon-settings-test-knob 3))
    (should-not (neomoon-get "ui/settings"))))

(ert-deftest neomoon-settings-refuses-a-stranger ()
  (neomoon-settings-test--with
    (should-error (neomoon-settings-set 'fill-column 1) :type 'user-error)
    (should-not (neomoon-get "ui/settings"))))

(ert-deftest neomoon-settings-declared-default-under-the-kept-choice ()
  (neomoon-settings-test--with
    (cl-letf (((symbol-function 'neomoon-region-default) #'ignore))
      (neomoon-settings-test--screen "{\"settings-test-knob\":5}")
      (neomoon-settings-restore)
      (should (= neomoon-settings-test-knob 5))
      (neomoon-settings-set 'neomoon-settings-test-knob 7)
      (let ((row (seq-find (lambda (r) (equal (alist-get 'var r) "neomoon-settings-test-knob"))
                           (neomoon-settings-rows))))
        (should (equal (alist-get 'default row) 5))
        (should (string-match-p "overridden here (Nix default: 5)" (neomoon-settings--overridden row)))
        (should (equal (neomoon-settings--nix row) "programs.neomoon.screen.settings.settings-test-knob = 7;")))
      (neomoon-settings-set 'neomoon-settings-test-knob nil t)
      (should (= neomoon-settings-test-knob 5)))))

(ert-deftest neomoon-settings-declared-false-is-off ()
  (neomoon-settings-test--with
    (defvar neomoon-settings-test-switch)
    (let ((neomoon-settings-test-switch t))
      (put 'neomoon-settings-test-switch 'custom-type 'boolean)
      (put 'neomoon-settings-test-switch 'standard-value '(t))
      (neomoon-settings-test--screen "{\"settings-test-switch\":false}")
      (neomoon-settings-declare)
      (should-not neomoon-settings-test-switch))))

(ert-deftest neomoon-settings-only-the-declared-overridable-change ()
  (neomoon-settings-test--with
    (write-region "{\"overridable\":[]}" nil (getenv "NEOMOON_SCREEN_JSON") nil 'quiet)
    (should-not (memq 'neomoon-settings-test-knob (neomoon-settings-vars)))
    (should-error (neomoon-settings-set 'neomoon-settings-test-knob 7) :type 'user-error)))

(ert-deftest neomoon-settings-shipped-overridable-is-the-defcustoms ()
  "screen.json's list and the code's taste settings are the same."
  (neomoon-apps-test--load-all)
  (should (equal (sort (alist-get 'overridable (json-parse-string
                                                (neomoon-source-text (expand-file-name "../screen.json" neomoon-dir))
                                                :object-type 'alist :array-type 'list))
                       #'string<)
                 (sort (cl-loop for sym in (cl-letf (((symbol-function 'neomoon-screen) #'ignore)) (neomoon-settings-vars))
                                for name = (string-remove-prefix "neomoon-" (symbol-name sym))
                                ;; the other modes are switches of an app, not of the look
                                unless (or (string-match-p "test" name)
                                           (and (string-suffix-p "-mode" name) (not (equal name "presence-wisp-mode"))))
                                collect name)
                       #'string<))))

(ert-deftest neomoon-settings-survive-a-restart ()
  (neomoon-settings-test--with
    (cl-letf (((symbol-function 'neomoon-region-default) #'ignore))
      (neomoon-settings-restore)
      (neomoon-settings-set 'neomoon-settings-test-knob 9)
      (should (file-exists-p (neomoon-ui-file "settings")))
      ;; a new run: fresh replica, the knob back at its default
      (setq neomoon-state--docs (make-hash-table :test #'equal) neomoon-state--subs nil)
      (set-default 'neomoon-settings-test-knob 3)
      (neomoon-settings-restore)
      (should (= neomoon-settings-test-knob 9)))))

(ert-deftest neomoon-settings-of-one-slot-do-not-reach-another ()
  "Both slots start from the file they shared before; from then on each keeps its own."
  (neomoon-settings-test--with
    (cl-letf (((symbol-function 'neomoon-region-default) #'ignore))
      (let ((start (lambda (slot)
                     (setenv "NEOMOON_SLOT" slot)
                     (setq neomoon-state--docs (make-hash-table :test #'equal) neomoon-state--subs nil)
                     (set-default 'neomoon-settings-test-knob 3)
                     (neomoon-settings-restore)
                     neomoon-settings-test-knob))
            (process-environment (copy-sequence process-environment)))
        (make-directory (neomoon-service-file "emacs/next") t)
        (neomoon-file-write (neomoon-service-file "emacs/next/settings.eld") "((neomoon-settings-test-knob . 5))")
        (should (= (funcall start "a") 5))
        (should (= (funcall start "b") 5))
        (neomoon-settings-set 'neomoon-settings-test-knob 9)
        (should (= (funcall start "a") 5))
        (should (= (funcall start "b") 9))))))

(defvar neomoon-settings-test-knob)

(ert-deftest neomoon-settings-restore-moves-a-kept-old-name-to-its-new-variable-once ()
  (neomoon-settings-test--with
    (cl-letf (((symbol-function 'neomoon-region-default) #'ignore)
              ((symbol-function 'neomoon-settings-vars) (lambda () '(neomoon-settings-test-knob neomoon-settings-test-knob))))
      (neomoon-settings-restore)
      (neomoon-ui-set "settings" '((neomoon-settings-test-knob . 8)))
      (neomoon-settings-restore)                         ; no new variable yet: the old one keeps it
      (should (= neomoon-settings-test-knob 8))
      (should (equal (neomoon-get "ui/settings") '((neomoon-settings-test-knob . 8))))
      (let ((neomoon-settings-test-knob 3))
        (neomoon-settings-restore)
        (should (= neomoon-settings-test-knob 8))
        (should (equal (neomoon-get "ui/settings") '((neomoon-settings-test-knob . 8))))
        (neomoon-settings-restore)
        (should (equal (neomoon-get "ui/settings") '((neomoon-settings-test-knob . 8))))))))

(defgroup neomoon-settings-test-group nil "A unit's group." :group 'neomoon)

(defcustom neomoon-settings-test-unit-knob 1 "A knob of a unit's group." :type 'integer
  :group 'neomoon-settings-test-group)

(defvar neomoon-settings-test-renamed 1)

(defvaralias 'neomoon-settings-test-was 'neomoon-settings-test-renamed)

(ert-deftest neomoon-settings-lists-the-variables-of-the-groups-under-nm ()
  (cl-letf (((symbol-function 'neomoon-screen) #'ignore))   ; none declared: every setting of the code
    (should (memq 'neomoon-settings-test-unit-knob (neomoon-settings-vars)))))

(ert-deftest neomoon-settings-restore-follows-an-alias-to-the-renamed-variable ()
  (should (eq (neomoon-settings--renamed 'neomoon-settings-test-was) 'neomoon-settings-test-renamed))
  (should (eq (neomoon-settings--renamed 'neomoon-settings-test-nothing) 'neomoon-settings-test-nothing)))

(defvar neomoon-settings-test-elsewhere 1)

(ert-deftest neomoon-settings-a-second-restore-finds-the-variable-an-app-aliased-in-between ()
  "neomoon-start restores the choices again once the apps have loaded and defined their aliases."
  (neomoon-settings-test--with
    (cl-letf (((symbol-function 'neomoon-region-default) #'ignore)
              ((symbol-function 'neomoon-settings-vars) (lambda () '(neomoon-settings-test-elsewhere))))
      (neomoon-settings-restore)
      (neomoon-ui-set "settings" '((neomoon-settings-test-moved . 6)))
      (neomoon-settings-restore)
      (should (= neomoon-settings-test-elsewhere 1))
      (defvaralias 'neomoon-settings-test-moved 'neomoon-settings-test-elsewhere)
      (neomoon-settings-restore)
      (should (= neomoon-settings-test-elsewhere 6))
      (should (equal (neomoon-get "ui/settings") '((neomoon-settings-test-elsewhere . 6)))))))


;;;; API door and commands

(defun neomoon-api-test-ok (&rest words)
  "The body of the successful call WORDS, or fail."
  (let ((r (neomoon-api-call words)))
    (should (string-prefix-p "ok\n" r))
    (substring r 3)))

(ert-deftest neomoon-api-registry-answers-the-used-entries ()
  (dolist (name '("api list" "api schema" "variable get" "variable set" "buffer get" "buffer props"
                  "window get" "face get" "library check" "daemon get" "load file" "mode set"
                  "live reload" "live result" "errors list" "errors triage" "patch apply"
                  "patch undo" "patch list" "settings get"
                  "settings set" "view refresh"
                  "ui click" "compile start" "compile result" "compile check" "ert run"))
    (should (assoc name neomoon-api-entries))))

(ert-deftest neomoon-api-door-errors-are-codes ()
  (should (string-prefix-p "err unknown" (neomoon-api-call '("no such"))))
  (should (string-prefix-p "err invalid" (neomoon-api-call '("buffer get" "chars" "x"))))
  (should (string-prefix-p "err invalid" (neomoon-api-call '("buffer get" "bogus" "1"))))
  (should (string-prefix-p "err invalid" (neomoon-api-call '("buffer props"))))
  (should (string-prefix-p "err refused" (neomoon-api-call '("variable get" "name" "auth-source")))))

(ert-deftest neomoon-api-schema-is-json ()
  (let ((rows (json-parse-string (neomoon-api-test-ok "api" "schema") :array-type 'list)))
    (should (> (length rows) 25))
    (should (equal (gethash "name" (car rows)) "api list"))))

(ert-deftest neomoon-api-reads-and-caps ()
  (let ((neomoon-api-result-max 10))
    (should (string-match-p "cut" (neomoon-api-call '("daemon get" "view" "probe")))))
  (should (string-match-p "tree" (neomoon-api-test-ok "daemon" "get" "view" "ping")))
  (with-temp-buffer
    (rename-buffer "neomoon-api-test-buf" t)
    (insert "hello world")
    (should (string-match-p "hello" (neomoon-api-test-ok "buffer" "get" "name" (buffer-name))))))

(ert-deftest neomoon-api-variable-set-only-nm ()
  (let ((neomoon-api-timeout 5))
    (should (string-prefix-p "err refused" (neomoon-api-call '("variable set" "name" "fill-column" "value" "5"))))))

(ert-deftest neomoon-api-socket-answers-one-line ()
  (let* ((dir (make-temp-file "nmsock" t)) (neomoon-root dir) (neomoon-api--sock nil) (got "")
         (req (json-serialize `((id . "s1") (to . ,(neomoon-api--daemon)) (topic . "rpc") (kind . "request")
                                (ts . ,(floor (float-time))) (from . "t")
                                (body . ((words . ["api" "list"]))))))
         (sock (neomoon-api--bus (format "%s.sock" (neomoon-api--daemon)))))
    (unwind-protect
        (cl-letf (((symbol-function 'neomoon-can) (lambda (_) t)) ((symbol-value 'noninteractive) nil))
          (neomoon-api--listen)
          (should (file-exists-p sock))
          (let ((c (make-network-process :name "neomoon-api-test" :family 'local :service sock :noquery t
                                         :filter (lambda (_p s) (setq got (concat got s))))))
            (process-send-string c (concat req "\n"))
            (with-timeout (5) (while (process-live-p c) (accept-process-output c 0.1))))
          (should (string-match-p "\"reply_to\":\"s1\".*api list" got)))
      (when (process-live-p neomoon-api--sock) (delete-process neomoon-api--sock))
      (delete-directory dir t))))

(ert-deftest neomoon-keys-table-builds-the-map-and-menu ()
  (let ((neomoon-keys--rows nil) (neomoon-keys-leader "C-c n") (neomoon-keys-map nil))
    (neomoon-keys-init)
    (should (>= (length neomoon-keys--rows) 6))
    (should (eq (lookup-key neomoon-keys-map "s") 'neomoon-settings))
    (neomoon-keys-add 'ignore "p" "view")
    (should (eq (lookup-key neomoon-keys-map "p") 'ignore))
    (should (equal (mapcar #'car (neomoon-keys-rows "tools")) '(neomoon-keys-tools)))
    (should (assoc "view" (mapcar (lambda (c) (cons (nth 2 (assoc (cdr c) neomoon-keys--rows)) 1))
                                  (neomoon-keys--candidates neomoon-keys--rows))))))

(ert-deftest neomoon-apps-wire-wires-commands-sources-points ()
  (let ((neomoon-keys--rows nil) (neomoon-apps--table nil) (neomoon-source--defs nil) (neomoon-start-hook nil))
    (neomoon-apps--wire 'demo '(:commands ((neomoon-keys-menu "d" "demo")) :sources (("demo" ignore ignore))
                                        :points ((neomoon-start-hook . ignore))))
    (should (assq 'neomoon-keys-menu neomoon-keys--rows))
    (should (assoc "demo" neomoon-source--defs))
    (should (memq 'ignore neomoon-start-hook))
    (cl-letf (((symbol-function 'display-warning) #'ignore))
      (neomoon-apps--wire 'bad '(:points ((kill-emacs-hook . ignore)))))
    (should-not (memq 'ignore kill-emacs-hook))))

(ert-deftest neomoon-apps-index-lists-the-shipped-apps ()
  (should (memq 'neomoon-presence neomoon-apps-index))
  (dolist (app neomoon-apps-index)
    (should (file-exists-p (expand-file-name (format "apps/%s.el" app) neomoon-dir)))))

(ert-deftest neomoon-settings-api-sets-and-resets ()
  (neomoon-settings-test--with
    (should (string-match-p "neomoon-settings-test-knob" (neomoon-api-test-ok "settings" "get")))
    (should (string-prefix-p "err refused" (neomoon-api-call '("settings set" "var" "fill-column" "value" "3"))))
    (neomoon-settings-restore)
    (neomoon-api-test-ok "settings" "set" "var" "neomoon-settings-test-knob" "value" "9")
    (should (= neomoon-settings-test-knob 9))
    (should (file-exists-p (neomoon-ui-file "settings")))
    (neomoon-api-test-ok "settings" "set" "var" "neomoon-settings-test-knob" "reset" "yes")
    (should (= neomoon-settings-test-knob 3))))

;; The lifecycle points: setup (start and every reload) and stop.

(defvar neomoon-setup-hook)
(defvar neomoon-stop-hook)

(ert-deftest neomoon-setup-point-runs-at-start-and-after-every-reload ()
  "A function on the setup point runs once at the start's setup and once per reload.
The reload that first brings the point runs it too: neomoon-setup is already on
the reload hook of a running editor, and a nil hook there is just empty."
  (let ((n 0) (neomoon-setup-hook nil) (gc-cons-threshold gc-cons-threshold)
        (scroll-conservatively scroll-conservatively))
    (cl-letf (((symbol-function 'neomoon-apps-test--start) (lambda (&rest _) (cl-incf n))))
      (neomoon-apps--wire 'apt-setup '(:points ((neomoon-setup-hook . neomoon-apps-test--start))))
      (should (= n 0))
      (neomoon-setup)
      (should (= n 1))
      (should (memq #'neomoon-setup neomoon-reload-functions))
      (run-hook-with-args 'neomoon-reload-functions nil)
      (should (= n 2))
      (neomoon-apps--wire 'apt-setup '(:points ((neomoon-setup-hook . neomoon-apps-test--start))))
      (should (= (length (delq nil (mapcar (lambda (f) (eq f #'neomoon-apps-test--start)) neomoon-setup-hook))) 1)))))

(ert-deftest neomoon-stop-runs-its-hook ()
  (let* ((n 0) (neomoon-stop-hook (list (lambda () (cl-incf n)))) (neomoon-roles nil) (neomoon-transport 'local))
    (cl-letf (((symbol-function 'neomoon-source-stop) #'ignore) ((symbol-function 'neomoon-heal-stop) #'ignore)
              ((symbol-function 'neomoon-api-stop) #'ignore))
      (neomoon-stop))
    (should (= n 1))))

(provide 'neomoon-test)
;;; neomoon-test.el ends here
