;;; neomoon-hosts-test.el --- the sessions of other hosts: the unit's stream, words to and from there -*- lexical-binding: t -*-

(require 'ert)
(require 'neomoon-hosts)
(require 'neomoon-preset)
(require 'neomoon-talk)

(defconst neomoon-hosts-test--doc
  '((self . "desktop")
    (hosts . ((laptop . (((key . "manager") (name . "Cedar") (colour 90 90 90)) ((key . "mechanic") (name . "Walnut") (colour 255 0 0)))))))
  "What the laptop said.")

(defmacro neomoon-hosts-test--with (&rest body)
  "Run BODY with a fresh replica and a root of its own that has a unit's socket.
A client's lines are pushed on `heard'; `answer' is a function of (PROC LINE)."
  (declare (indent 0))
  `(let* ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
          (neomoon-shim--conns (make-hash-table :test #'equal)) (neomoon-sched--pending (make-hash-table :test #'equal))
          (neomoon-root (make-temp-file "nmh" t)) (neomoon-transport 'local) (neomoon-roles '("manager" "mechanic"))
          (neomoon-preset-tab-icons nil) (neomoon-preset--role-tabs-items nil) heard (answer #'ignore) server
          (neomoon-shim-words-socket (neomoon-service-file "words")) (neomoon-hosts--ear nil))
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

(ert-deftest neomoon-hosts-the-roles-are-asked-kept-and-followed ()
  (neomoon-hosts-test--with
    (setq answer (lambda (p said)
                   (pcase (cons (alist-get 'host said) (alist-get 'session said))
                     ('("") (process-send-string p "{\"out\":\"laptop\\n\",\"words\":[\"laptop\"]}\n{\"exit\":0}\n") (delete-process p))
                     ('("laptop" . "")
                      (process-send-string p "{\"ok\":true}\n{\"you\":\"desktop\",\"roles\":[{\"key\":\"mechanic\",\"name\":\"Walnut\",\"colour\":[255,0,0]},{\"key\":\"../x\"}]}\n")
                      (delete-process p))
                     ('("laptop" . "mechanic") (process-send-string p "{\"ok\":true}\n")))))
    (neomoon-hosts-start)
    (should (neomoon-hosts-test--until (lambda () (seq-find (lambda (l) (equal (alist-get 'op l) "hello")) heard))))
    (should (equal (neomoon-shim-roles) '("laptop:mechanic")))
    (should (equal (neomoon-role-name "laptop:mechanic") "Walnut"))
    (should (equal (neomoon-get "ui/hosts" 'self) "desktop"))
    (should (equal (neomoon-get "ui/hosts" 'words) '("laptop")))
    (should (file-exists-p (neomoon-ui-file "hosts")))
    ;; the line that names the session came before the hello
    (should (equal (alist-get 'session (cadr heard)) "mechanic"))))

;; The laptop was named notebook, and its roles had two tabs each (2026-12-27).
(ert-deftest neomoon-hosts-a-host-that-got-another-name-takes-its-old-roles-along ()
  (neomoon-hosts-test--with
    (neomoon-state-load "ui/hosts" '((self . "desktop") (hosts . ((laptop . (((key . "mechanic")))) (work . (((key . "mechanic"))))))))
    (neomoon-state-load "session/laptop:mechanic" '((session (state . "idle"))) '(:epoch "e" :seq 4))
    (neomoon-ui-set "focus" '((role . "laptop:mechanic")))
    (setq answer (lambda (p said)
                   (when (equal (alist-get 'host said) "")
                     (process-send-string p "{\"out\":\"notebook\\nwork\\n\",\"words\":[\"notebook\"]}\n{\"exit\":0}\n") (delete-process p))))
    (neomoon-hosts-follow)
    (neomoon-hosts-refresh)
    (should (neomoon-hosts-test--until (lambda () (equal (neomoon-role-others) '("work:mechanic")))))
    (should (equal (neomoon-shim-roles) '("work:mechanic")))
    (should-not (neomoon-get "session/laptop:mechanic"))
    (should-not (neomoon-get "ui/focus" 'role))))

(ert-deftest neomoon-hosts-a-host-known-by-its-id-keeps-its-drafts-messages-and-focus ()
  (neomoon-hosts-test--with
    (neomoon-state-load "ui/hosts" '((self . "desktop") (ids . ((laptop . "1") (work . "2")))
                                     (hosts . ((laptop . (((key . "mechanic")))) (work . (((key . "mechanic"))))))))
    (neomoon-ui-set "focus" '((role . "laptop:mechanic")))
    (neomoon-ui-set "draft" '((laptop:mechanic . "old") (mechanic . "here")))
    (neomoon-ui-set "ops" `(((id . "o1") (role . "laptop:mechanic") (op . "say") (text . "hi") (state . queued) (at . ,(float-time)))
                            ((id . "o2") (role . "mechanic") (op . "say") (text . "ho") (state . failed))))
    (setq answer (lambda (p said)
                   (when (equal (alist-get 'host said) "")
                     (process-send-string p "{\"out\":\"notebook\\nwork\\n\",\"words\":[],\"ids\":{\"notebook\":\"1\",\"work\":\"2\"}}\n{\"exit\":0}\n") (delete-process p))))
    (neomoon-hosts-follow)
    (with-current-buffer (neomoon-talk-compose-open "laptop:mechanic") (erase-buffer) (insert "typed"))   ; not stored yet
    (neomoon-hosts-refresh)
    (should (neomoon-hosts-test--until (lambda () (equal (sort (neomoon-role-others) #'string<) '("notebook:mechanic" "work:mechanic")))))
    (should (equal (sort (neomoon-shim-roles) #'string<) '("notebook:mechanic" "work:mechanic")))   ; followed though it is off
    (should-not (get-buffer "*nm:compose laptop:mechanic*"))
    (should (equal (neomoon-talk--compose-draft "notebook:mechanic") "typed"))
    (should (equal (neomoon-talk--compose-draft "mechanic") "here"))
    (should (equal (mapcar (lambda (r) (alist-get 'role r)) (neomoon-get "ui/ops")) '("notebook:mechanic" "mechanic")))
    (should (equal (neomoon-get "ui/focus" 'role) "notebook:mechanic"))
    (should (equal (neomoon-get "ui/hosts" 'ids) '((notebook . "1") (work . "2"))))))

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
  (neomoon-hosts-test--words                     ; the socket is there, the laptop has no `words'
    (neomoon-state-load "ui/hosts" neomoon-hosts-test--doc)
    (with-temp-buffer
      (setq-local neomoon-talk--compose-role "laptop:mechanic")
      (insert "hi")
      (should (string-match-p "write on laptop" (neomoon-talk-compose-target)))
      (should-error (neomoon-talk-compose-send) :type 'user-error)
      (should (equal (buffer-string) "hi"))
      (should-not (neomoon-get "ui/ops")))))

(defmacro neomoon-hosts-test--words (&rest body)
  "Run BODY with a second socket, the one for the user's words; as in `--with'."
  (declare (indent 0))
  `(neomoon-hosts-test--with
     (neomoon-ui-set "ops" nil)
     (let ((words (make-network-process :name "nmh-words" :server t :family 'local :service neomoon-shim-words-socket :coding 'utf-8 :noquery t
                                        :filter (lambda (p s) (push (neomoon-state-decode s) heard) (funcall answer p (car heard))))))
       (unwind-protect (progn ,@body)
         (neomoon-hosts-stop)
         (delete-process words)))))

(ert-deftest neomoon-hosts-what-is-written-there-goes-through-the-editors-socket ()
  (neomoon-hosts-test--words
    (neomoon-state-load "session/laptop:mechanic" '((session (state . "idle"))) '(:epoch "e" :seq 4))
    (neomoon-state-load "ui/hosts" '((words . ("laptop"))))
    (let (say)
      (setq answer (lambda (p said)
                     (cond ((alist-get 'session said) (process-send-string p "{\"ok\":true}\n"))
                           ((alist-get 'words said) (setq say said) (process-send-string p "{\"ok\":\"delivered\"}\n")))))
      (neomoon-shim-connect "laptop:mechanic")
      (should (neomoon-hosts-test--until (lambda () (eq (neomoon-get "ui/shim/laptop:mechanic" 'state) 'live))))
      (with-temp-buffer
        (setq-local neomoon-talk--compose-role "laptop:mechanic")
        (should (string-suffix-p " on laptop" (neomoon-talk-compose-target))))
      (let ((id (neomoon-op-say "laptop:mechanic" "hi ü")))
        (should (neomoon-hosts-test--until (lambda () (eq (alist-get 'state (car (neomoon-get "ui/ops"))) 'queued))))
        (should (equal say `((host . "laptop") (words (to . "mechanic") (id . ,id) (text . "hi ü")))))
        ;; one that is never read fails here; nothing is written to a box of this host
        (neomoon-op--sweep "laptop:mechanic" id)
        (should (equal (alist-get 'error (car (neomoon-get "ui/ops"))) "expired"))
        (should-not (file-exists-p (neomoon-service-file "bus"))))
      ;; a button's message is only in the other host's box too: dim until the session there holds it
      (neomoon-ui-set "ops" nil)
      (let ((id (neomoon-op-say "laptop:mechanic" "yes" "click u/a")))
        (should (neomoon-hosts-test--until (lambda () (not (gethash id neomoon-op--inflight)))))
        (should (eq (alist-get 'state (neomoon-op-at "click u/a")) 'queued))
        (should (string-match-p "… Yes" (neomoon-widget-op-button "click u/a" "Yes" 'secondary #'ignore)))
        (neomoon-state-load "session/laptop:mechanic" '((blocks ((id . "b") (type . "user") (text . "yes")))) '(:epoch "e" :seq 5))
        (neomoon-op--sweep "laptop:mechanic")
        (should-not (neomoon-op-at "click u/a"))))))

(ert-deftest neomoon-hosts-a-refusal-fails-the-message-and-a-lost-link-keeps-it ()
  (neomoon-hosts-test--words
    (neomoon-state-load "session/laptop:mechanic" '((session (state . "idle"))) '(:epoch "e" :seq 4))
    (setq answer (lambda (p said)
                   (cond ((alist-get 'session said) (process-send-string p "{\"ok\":true}\n"))
                         ((equal (alist-get 'text (alist-get 'words said)) "lost") (delete-process p))
                         ((alist-get 'words said) (process-send-string p "{\"refused\":\"no editor runs there now\"}\n")))))
    (neomoon-shim-connect "laptop:mechanic")
    (neomoon-op-say "laptop:mechanic" "no")
    (should (neomoon-hosts-test--until (lambda () (equal (alist-get 'error (car (neomoon-get "ui/ops"))) "no editor runs there now"))))
    (neomoon-ui-set "ops" nil)
    (neomoon-op-say "laptop:mechanic" "lost")
    (should (neomoon-hosts-test--until (lambda () (equal (alist-get 'error (car (neomoon-get "ui/ops"))) "disconnected"))))
    (should (eq (alist-get 'state (car (neomoon-get "ui/ops"))) 'pending))))

(ert-deftest neomoon-hosts-words-from-there-go-into-the-roles-box-once ()
  (neomoon-hosts-test--words
    (make-directory (neomoon-service-file "bus/mechanic/user") t)
    (let (said (tell '((from . "laptop") (to . "mechanic") (id . "o1-1") (text . "hi\e[31m"))) (n 0))
      (setq answer (lambda (p line)
                     (if (not (alist-get 'serve line)) (push line said)
                       (when (<= (cl-incf n) 3)
                         (process-send-string p (concat (json-serialize (if (= n 3) (cons '(to . "nobody") tell) tell)) "\n"))))))
      (neomoon-hosts-listen)
      (should (neomoon-hosts-test--until (lambda () (= (length said) 3))))
      (should (equal (nthcdr 1 said) '(((ok . "delivered")) ((ok . "delivered")))))
      (should (equal (car said) '((refused . "no role nobody there"))))
      (let ((files (directory-files (neomoon-service-file "bus/mechanic/user/laptop") t "\\`[0-9]+\\'")))
        (should (= (length files) 1))
        (should (equal (neomoon-source-text (car files)) "hi")))
      ;; and it waits for the next
      (should (neomoon-hosts-test--until (lambda () (= n 4)))))))

(provide 'neomoon-hosts-test)
;;; neomoon-hosts-test.el ends here
