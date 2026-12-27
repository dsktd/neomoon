;;; neomoon-hosts-test.el --- the sessions of other hosts: tabs, their order, the unit's stream -*- lexical-binding: t -*-

(require 'ert)
(require 'neomoon-hosts)
(require 'neomoon-preset)
(require 'neomoon-talk)

(defconst neomoon-hosts-test--doc
  '((self . "desktop")
    (hosts . ((laptop . (((key . "manager") (name . "Foil") (colour 90 90 90)) ((key . "mechanic") (name . "Rivet") (colour 255 0 0)))))))
  "What the laptop said.")

(defmacro neomoon-hosts-test--with (&rest body)
  "Run BODY with a fresh replica and a root of its own that has a unit's socket.
A client's lines are pushed on `heard'; `answer' is a function of (PROC LINE)."
  (declare (indent 0))
  `(let* ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
          (neomoon-shim--conns (make-hash-table :test #'equal)) (neomoon-sched--pending (make-hash-table :test #'equal))
          (neomoon-root (make-temp-file "nmh" t)) (neomoon-transport 'local) (neomoon-roles '("manager" "mechanic"))
          (neomoon-preset-tab-icons nil) (neomoon-preset--role-tabs-items nil) heard (answer #'ignore) server)
     (make-directory (neomoon-service-file "remote-run") t)
     (unwind-protect
         (progn
           (setq server (make-network-process
                         :name "nmh-unit" :server t :family 'local :service (neomoon-service-file "remote-run/sock")
                         :coding 'utf-8 :noquery t
                         :filter (lambda (p s) (dolist (l (split-string s "\n" t))
                                                 (push (neomoon-state-decode l) heard)
                                                 (funcall answer p (car heard))))))
           ,@body)
       (mapc #'neomoon-shim-disconnect (neomoon-shim-roles))
       (maphash (lambda (_ timer) (cancel-timer timer)) neomoon-sched--pending)
       (when server (delete-process server))
       (delete-directory neomoon-root t))))

(defun neomoon-hosts-test--until (fn)
  "Wait until FN gives non-nil, at most 3 seconds; what it gave."
  (let ((n 0) got)
    (while (and (not (setq got (funcall fn))) (< (cl-incf n) 150)) (accept-process-output nil 0.02))
    got))

(ert-deftest neomoon-hosts-every-host-has-the-tabs-in-one-order ()
  (neomoon-hosts-test--with
    (neomoon-state-load "ui/hosts" neomoon-hosts-test--doc)
    (neomoon-state-load "session/laptop:mechanic" '((session (state . "idle"))))
    (should (equal (neomoon-board-session-roles) '("manager" "mechanic" "laptop:manager" "laptop:mechanic")))
    ;; the laptop's own view of the same four
    (neomoon-state-load "ui/hosts" '((self . "laptop") (hosts . ((desktop . (((key . "manager")) ((key . "mechanic"))))))))
    (neomoon-state-drop "session/laptop:mechanic")
    (should (equal (neomoon-board-session-roles) '("desktop:manager" "desktop:mechanic" "manager" "mechanic")))))

(ert-deftest neomoon-hosts-a-tab-has-its-hosts-name-for-the-role-a-gap-and-is-dim-while-it-is-off ()
  (neomoon-hosts-test--with
    (neomoon-state-load "ui/hosts" neomoon-hosts-test--doc)
    (neomoon-state-load "ui/focus" '((role . "manager")))
    (let ((items (neomoon-preset-role-tabs-format)))
      (should (equal (mapcar #'car items)
                     '(neomoon-role-manager neomoon-role-mechanic neomoon-hosts-gap neomoon-role-laptop:manager neomoon-role-laptop:mechanic)))
      (should (string-match-p "Rivet" (nth 2 (nth 4 items)))))
    (let ((colour (lambda () (plist-get (car (get-text-property 1 'face (nth 2 (neomoon-preset--role-tabs-item "laptop:mechanic" "manager")))) :foreground))))
      (should (equal (funcall colour) (neomoon-theme-color 'dim)))
      (neomoon-state-load "ui/shim/laptop:mechanic" '((state . live)))
      (should (equal (funcall colour) (neomoon-role-colour "laptop:mechanic")))
      (should-not (equal (funcall colour) (neomoon-theme-color 'dim))))))

(ert-deftest neomoon-hosts-the-roles-are-asked-kept-and-followed ()
  (neomoon-hosts-test--with
    (setq answer (lambda (p said)
                   (pcase (cons (alist-get 'host said) (alist-get 'session said))
                     ('("") (process-send-string p "{\"out\":\"laptop\\n\"}\n{\"exit\":0}\n") (delete-process p))
                     ('("laptop" . "")
                      (process-send-string p "{\"ok\":true}\n{\"you\":\"desktop\",\"roles\":[{\"key\":\"mechanic\",\"name\":\"Rivet\",\"colour\":[255,0,0]},{\"key\":\"../x\"}]}\n")
                      (delete-process p))
                     ('("laptop" . "mechanic") (process-send-string p "{\"ok\":true}\n")))))
    (neomoon-hosts-start)
    (should (neomoon-hosts-test--until (lambda () (seq-find (lambda (l) (equal (alist-get 'op l) "hello")) heard))))
    (should (equal (neomoon-shim-roles) '("laptop:mechanic")))
    (should (equal (neomoon-role-name "laptop:mechanic") "Rivet"))
    (should (equal (neomoon-get "ui/hosts" 'self) "desktop"))
    (should (file-exists-p (neomoon-ui-file "hosts")))
    ;; the line that names the session came before the hello
    (should (equal (alist-get 'session (cadr heard)) "mechanic"))))

(ert-deftest neomoon-hosts-a-host-that-is-off-is-absent-and-its-session-stays ()
  (neomoon-hosts-test--with
    (neomoon-state-load "session/laptop:mechanic" '((session (state . "idle"))) '(:epoch "e" :seq 4))
    (setq answer (lambda (p said) (when (alist-get 'session said) (process-send-string p "{\"refused\":\"laptop: is it on?\"}\n"))))
    (neomoon-shim-connect "laptop:mechanic")
    (should-not (eq (neomoon-get "ui/shim/laptop:mechanic" 'state) 'live))   ; not before the host answered
    (should (neomoon-hosts-test--until (lambda () (eq (neomoon-get "ui/shim/laptop:mechanic" 'state) 'absent))))
    (should (equal (neomoon-get "ui/shim/laptop:mechanic" 'text) "laptop: is it on?"))
    (should (neomoon-get "session/laptop:mechanic"))
    (should-not (neomoon-link-down "laptop:mechanic"))))

(ert-deftest neomoon-hosts-a-resumed-session-is-live-once-its-host-answers ()
  (neomoon-hosts-test--with
    (neomoon-state-load "session/laptop:mechanic" '((session (state . "idle"))) '(:epoch "e" :seq 4))
    (setq answer (lambda (p said) (when (alist-get 'session said) (process-send-string p "{\"ok\":true}\n"))))
    (neomoon-shim-connect "laptop:mechanic")
    (should (neomoon-hosts-test--until (lambda () (eq (neomoon-get "ui/shim/laptop:mechanic" 'state) 'live))))
    (should (= (neomoon-shim--conn-resyncs (gethash "laptop:mechanic" neomoon-shim--conns)) 0))))

(ert-deftest neomoon-hosts-a-whole-result-comes-after-the-units-line ()
  (neomoon-hosts-test--with
    (setq answer (lambda (p said)
                   (if (alist-get 'session said) (process-send-string p "{\"ok\":true}\n")
                     (process-send-string p "{\"type\":\"result\",\"id\":\"t\",\"ok\":true,\"text\":\"whole\"}\n"))))
    (let (got)
      (neomoon-shim-result "laptop:mechanic" "t" (lambda (r) (setq got (or r 'none))))
      (should (neomoon-hosts-test--until (lambda () got)))
      (should (equal got '("whole" nil))))))

(ert-deftest neomoon-hosts-the-compose-box-says-that-a-role-is-only-read-from-here ()
  (neomoon-hosts-test--with
    (neomoon-state-load "ui/hosts" neomoon-hosts-test--doc)
    (with-temp-buffer
      (setq-local neomoon-talk--compose-role "laptop:mechanic")
      (insert "hi")
      (should (string-match-p "write on laptop" (neomoon-talk-compose-target)))
      (should-error (neomoon-talk-compose-send) :type 'user-error)
      (should (equal (buffer-string) "hi"))
      (should-not (neomoon-get "ui/ops")))))

(provide 'neomoon-hosts-test)
;;; neomoon-hosts-test.el ends here
