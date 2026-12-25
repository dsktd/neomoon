;;; neomoon-health-test.el --- the doctor, the live fixer and the warnings that go away -*- lexical-binding: t -*-

;; Three apps of one file: the checks as a stage scene, the allowlist gate and
;; timeline of the live fixer, and the *Warnings* entries that go away.

(require 'ert)
(require 'cl-lib)
(require 'neomoon-test-util)
(require 'neomoon-health)


;;;; The doctor

(defconst neomoon-health-test--doctor-answer
  (concat "{\"where\":\"editor\",\"checks\":["
          "{\"area\":\"Roles\",\"id\":\"manager.channel\",\"name\":\"manager\",\"status\":\"ok\",\"summary\":\"fine\",\"hint\":\"\"},"
          "{\"area\":\"Host\",\"id\":\"host.staged\",\"name\":\"staged image\",\"status\":\"warn\",\"summary\":\"waits\",\"hint\":\"recreate\"},"
          "{\"area\":\"Services\",\"id\":\"svc.proxy\",\"name\":\"proxy\",\"status\":\"fail\",\"summary\":\"down\",\"hint\":null}]}"))

(defmacro neomoon-health-test--doctor-with (&rest body)
  "Run BODY on a fresh replica; the checks are not run until `answer' is called.
`runs' collects (ARGV PROBE LIMIT) of each run; `answer' ends the run
with a code and an output; `text' is the scene as its view shows it,
below its title."
  (declare (indent 0))
  `(let* ((neomoon-root (make-temp-file "neomoon-health-doctor" t)) (neomoon-state--docs (make-hash-table :test #'equal))
          (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil)
          (neomoon-stage--rates (make-hash-table :test #'equal))
          (neomoon-health--doctor-data nil) (neomoon-health--doctor-problem nil) (neomoon-health--doctor-running nil) (runs nil) (pending nil)
          (neomoon-health-doctor-runner (lambda (argv done limit)
                              (push (list argv (getenv "NEOMOON_DOCTOR_PROBE") limit) runs)
                              (setq pending done))))
     (cl-flet ((answer (code out) (funcall pending code out))
               (text () (string-remove-prefix "Doctor\n" (neomoon-stage-text (neomoon-stage-scene "doctor")))))
       (unwind-protect
           (cl-letf (((symbol-function 'neomoon-region-pin) #'ignore)
                     ((symbol-function 'neomoon-region-window) #'ignore))
             ,@body)
         (delete-directory neomoon-root t)))))

(ert-deftest neomoon-health-doctor-runs-the-checks-with-the-probe-and-draws-what-is-not-ok ()
  (neomoon-health-test--doctor-with
    (neomoon-health-doctor)
    (should (equal (text) "running the checks...\n"))
    (should (equal (alist-get 'lifetime (neomoon-stage-scene "doctor")) "system"))
    (pcase-let ((`((,argv ,probe ,limit)) runs))
      (should (equal argv '("neomoon-doctor" "json")))
      (should (= limit neomoon-health-doctor-timeout))
      (let ((facts (json-parse-string probe :object-type 'alist)))
        (should (= (alist-get 'pid facts) (emacs-pid)))
        (should (equal (alist-get 'tree facts) "emacs-next"))))
    ;; a second ask while one runs starts no second run
    (neomoon-health-doctor-refresh)
    (should (= 1 (length runs)))
    ;; the command exits 1 when a check fails: the answer still counts
    (answer 1 neomoon-health-test--doctor-answer)
    (should (string-match-p "1 ok · 1 warn · 1 fail · 0 unknown · seen from editor" (text)))
    (should (string-match-p "Services proxy +down" (text)))
    (should (string-match-p "Host staged image +waits" (text)))
    (should (string-match-p "recreate" (text)))
    (should (equal (neomoon-api-call '("doctor get"))
                   (concat "ok\n1 ok · 1 warn · 1 fail · 0 unknown\n"
                           "fail svc.proxy: down\nwarn host.staged: waits -> recreate")))))

(ert-deftest neomoon-health-doctor-a-run-without-an-answer-says-so-and-keeps-the-last-one ()
  (neomoon-health-test--doctor-with
    (neomoon-health-doctor-refresh)
    (answer 0 neomoon-health-test--doctor-answer)
    (neomoon-health-doctor-refresh)
    (should (string-match-p "running again" (text)))
    (answer 'timeout "")
    (should (string-prefix-p "the checks did not run (timeout): " (text)))
    (should (alist-get 'checks neomoon-health--doctor-data))
    (neomoon-health-doctor-refresh)
    (answer 127 "neomoon-doctor: not found\nmore")
    (should (string-prefix-p "the checks did not run (127): neomoon-doctor: not found\n" (text)))))

(ert-deftest neomoon-health-doctor-a-remote-client-shows-the-served-document ()
  (neomoon-health-test--doctor-with
    (let ((neomoon-transport 'remote))
      (neomoon-state-load "doctor" '((info (state (where . "manager")))
                                (checks ("svc.proxy" (id . "svc.proxy") (area . "Services") (name . "proxy")
                                                     (status . "fail") (summary . "down"))
                                        ("a" (id . "a") (status . "ok")))))
      (neomoon-health-doctor-refresh)
      (should-not runs)
      (should (string-match-p "1 ok · 0 warn · 1 fail · 0 unknown · seen from manager" (text)))
      (should (string-match-p "Services proxy +down" (text))))))

(ert-deftest neomoon-health-doctor-probe-is-an-api-entry ()
  (let ((facts (json-parse-string (substring (neomoon-api-call '("doctor probe")) 3) :object-type 'alist)))
    (should (integerp (alist-get 'uptime_s facts)))
    (should (vectorp (alist-get 'roles facts))))
  (should (assq 'neomoon-health-doctor neomoon-keys--rows)))


;;;; Warnings

(ert-deftest neomoon-health-warnings-resolved-entries-leave-and-others-stay ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (when (get-buffer "*Warnings*") (kill-buffer "*Warnings*"))
    (advice-add 'display-warning :around #'neomoon-health--warnings-tag)
    (unwind-protect
        (progn
          (display-warning 'neomoon-test "first problem" :warning)
          (display-warning 'neomoon-test "second problem" :warning)
          (let ((sig (neomoon-heal-signature 'warning 'neomoon-test "first problem")))
            (neomoon-state-load "resolved" `((sigs . ((,(intern sig) . ((at . ,(+ 10 (floor (float-time))))))))))
            (neomoon-health-warnings-clear))
          (with-current-buffer "*Warnings*"
            (should-not (string-match-p "first problem" (buffer-string)))
            (should (string-match-p "second problem" (buffer-string)))))
      (advice-remove 'display-warning #'neomoon-health--warnings-tag)
      (when (get-buffer "*Warnings*") (kill-buffer "*Warnings*")))))

(ert-deftest neomoon-health-warning-at-is-the-newest-entry-of-the-signature ()
  (when (get-buffer "*Warnings*") (kill-buffer "*Warnings*"))
  (advice-add 'display-warning :around #'neomoon-health--warnings-tag)
  (unwind-protect
      (progn
        (should-not (neomoon-health-warning-at "00000000"))
        (display-warning 'neomoon-test "first problem" :warning)
        (display-warning 'neomoon-test "second problem" :warning)
        (let ((sig (neomoon-heal-signature 'warning 'neomoon-test "first problem")))
          (should (eq (car (neomoon-health-warning-at sig)) (get-buffer "*Warnings*")))
          (with-current-buffer "*Warnings*"
            (goto-char (cdr (neomoon-health-warning-at sig)))
            (should (equal sig (car (get-text-property (point) 'neomoon-health-warning)))))
          (should-not (neomoon-health--warning-work "a/x" "brief" nil))
          (should (equal (neomoon-health-warning-at sig) (neomoon-health--warning-work "a/x" "brief" sig)))))
    (advice-remove 'display-warning #'neomoon-health--warnings-tag)
    (when (get-buffer "*Warnings*") (kill-buffer "*Warnings*"))))

(ert-deftest neomoon-health-warnings-clear-pulses-where-the-entry-was-and-tells-the-hook ()
  (let* ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
        marks cleared (neomoon-health-warning-cleared-functions (list (lambda (sig) (push sig cleared)))))
    (when (get-buffer "*Warnings*") (kill-buffer "*Warnings*"))
    (advice-add 'display-warning :around #'neomoon-health--warnings-tag)
    (unwind-protect
        (let ((sig (progn (display-warning 'neomoon-test "first problem" :warning)
                          (neomoon-heal-signature 'warning 'neomoon-test "first problem"))))
          (neomoon-state-load "resolved" `((sigs . ((,(intern sig) . ((at . ,(+ 10 (floor (float-time))))))))))
          (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) 'win))
                    ((symbol-function 'neomoon-fx--box) (lambda (&rest _) '(1 2 3 4)))
                    ((symbol-function 'neomoon-fx-mark) (lambda (&rest a) (push a marks))))
            (neomoon-health-warnings-clear))
          (should (equal (list sig) cleared))
          (should (equal '(1 2 3 4) (nth 2 (car marks))))
          (should (eq 'pulse (nth 1 (car marks)))))
      (advice-remove 'display-warning #'neomoon-health--warnings-tag)
      (when (get-buffer "*Warnings*") (kill-buffer "*Warnings*")))))

(ert-deftest neomoon-health-warnings-resolve-writes-the-document ()
  (let ((neomoon-root (make-temp-file "neomoon-warn" t)))
    (unwind-protect
        (progn (neomoon-health-warnings-resolve '("abcd1234") 100)
               (should (equal (alist-get 'at (alist-get 'abcd1234 (alist-get 'sigs (neomoon-source-json (neomoon-health-warnings-file))))) 100)))
      (delete-directory neomoon-root t))))


;;;; The live fixer

(defun neomoon-health-test--livefix-ok (form &optional target)
  (neomoon-health-livefix-check form (or target 'neomoon-health-test-f)))

(ert-deftest neomoon-health-livefix-gate-accepts-a-guard ()
  (neomoon-health-test--livefix-ok '(defun neomoon-health-test-f (x &optional y)
                          "Doc."
                          (let ((z (car-safe x))) (if (and z y) (plist-get z :a) (message "no %s" y)))))
  (neomoon-health-test--livefix-ok '(advice-add 'neomoon-health-test-f :around
                                    (lambda (orig &rest args) (and (car args) (apply orig args))))))

(ert-deftest neomoon-health-livefix-gate-refuses-what-is-not-on-the-list ()
  (dolist (form '((defun neomoon-health-test-f (x) (delete-file x))
                  (defun neomoon-health-test-f (x) (funcall x))
                  (defun neomoon-health-test-f (x) (setq neomoon-health-livefix x))
                  (defun neomoon-health-test-f (default-directory) default-directory)
                  (defun neomoon-health-test-f (x) (plist-get x :a #'ignore))
                  (defun neomoon-health-test-g (x) x)
                  (defvar neomoon-health-test-v 1)
                  (advice-add 'neomoon-health-test-f :around #'delete-file)))
    (should-error (neomoon-health-test--livefix-ok form) :type 'user-error))
  (should-error (neomoon-health-test--livefix-ok '(defun neomoon-heal-report () nil) 'neomoon-heal-report) :type 'user-error))

(ert-deftest neomoon-health-livefix-heal-applies-only-gated-patches ()
  (let ((dir (make-temp-file "nmlf" t)) (neomoon-heal--patches nil))
    (unwind-protect
        (let ((good (expand-file-name "g.el" dir)) (bad (expand-file-name "b.el" dir)))
          (with-temp-file good (insert "(defun neomoon-health-test-f () 'guarded)"))
          (with-temp-file bad (insert "(defun neomoon-health-test-f () (delete-file \"x\"))"))
          (should-error (neomoon-heal-patch-apply "b" bad "neomoon-health-test-f") :type 'user-error)
          (should (equal (neomoon-heal-patch-apply "g" good "neomoon-health-test-f") "g"))
          (should (eq (neomoon-health-test-f) 'guarded)))
      (ignore-errors (fmakunbound 'neomoon-health-test-f))
      (delete-directory dir t))))

(ert-deftest neomoon-health-livefix-timeline-reads-the-ledger ()
  (let* ((neomoon-root (make-temp-file "nmlf" t)) (neomoon-state--docs (make-hash-table :test #'equal))
         (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-source--watches nil)
         (dir (neomoon-service-file "livefix")))
    (unwind-protect
        (progn
          (make-directory (concat dir "/requests") t)
          (write-region "{\"patches\":[{\"id\":\"abc123\",\"ts\":100,\"model\":\"haiku\",\"patch\":\"/p/abc123.el\"}],\"calls\":[1,2],\"done\":{}}"
                        nil (concat dir "/state.json") nil 'silent)
          (write-region "- error: boom in neomoon-x\n" nil (concat dir "/requests/abc123.md") nil 'silent)
          (neomoon-source-read "livefix")
          (should (= (alist-get 'calls (neomoon-get "livefix")) 2))
          (with-current-buffer (neomoon-view-open 'livefix)
            (neomoon-view-render)
            (let ((text (neomoon-test-visible (buffer-string))))
              (should (string-match-p "abc123 +haiku +pending +boom in neomoon-x +abc123.el" text))
              (should (string-match-p "daily .* 2/20" text)))))
      (mapc (lambda (b) (when (buffer-live-p b) (kill-buffer b))) neomoon-view--live)
      (delete-directory neomoon-root t))))

(ert-deftest neomoon-health-the-strip-says-what-is-wrong-with-the-network ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
        (dir (make-temp-file "netwatch" t)))
    (unwind-protect
        (cl-flet ((state (text) (with-temp-file (expand-file-name "state.json" dir) (insert text)) (neomoon-health--network-read dir)))
          (should-not (neomoon-health--network-read dir)) ; the service is not there
          (should-not (state "{\"ok\": true, \"kind\": null, \"text\": \"\", \"since\": null, \"at\": 5}"))
          (should-not (neomoon-health-network-strip))
          (neomoon-state-load "network" (state "{\"ok\": false, \"kind\": \"dns\", \"text\": \"DNS does not answer\", \"since\": 60, \"at\": 60}"))
          (should (string-match-p "\\` DNS does not answer (since [0-9:]+) \\'" (neomoon-health-network-strip))))
      (delete-directory dir t))))

(provide 'neomoon-health-test)
;;; neomoon-health-test.el ends here
