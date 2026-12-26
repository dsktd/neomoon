;;; neomoon-services-test.el --- how far an update is, the sign-in, the toolbox rows and the host terminal -*- lexical-binding: t -*-

;; Four apps of one file: the update's build and roll, the manager's sign-in,
;; the tools menu's own rows, and the host terminal's mirror.

(require 'ert)
(require 'cl-lib)
(require 'neomoon-test-util)
(require 'neomoon-services)


;;;; Update

(defmacro neomoon-services-test--update-with (&rest body)
  "Run BODY on a fresh replica with an empty update directory.
`put' writes one of its files and reads the source again; `lines' is the
view's text as a list of lines."
  (declare (indent 0))
  `(let* ((neomoon-root (make-temp-file "neomoon-services-update" t)) (neomoon-state--docs (make-hash-table :test #'equal))
          (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-source--watches nil)
          (neomoon-services-update-zone t))
     (make-directory (neomoon-service-file "update") t)
     (cl-flet ((put (name text)
                 (write-region text nil (neomoon-service-file (concat "update/" name)) nil 'silent)
                 (neomoon-source-read "update"))
               (lines ()
                 (with-current-buffer (neomoon-view-open 'update)
                   (neomoon-view-render)
                   (split-string (neomoon-test-visible (buffer-string)) "\n"))))
       (unwind-protect (progn ,@body)
         (mapc (lambda (b) (when (buffer-live-p b) (kill-buffer b))) neomoon-view--live)
         (delete-directory neomoon-root t)))))

(ert-deftest neomoon-services-update-nothing-recorded-says-so ()
  (neomoon-services-test--update-with
    (neomoon-source-read "update")
    (should (equal (lines) '("No build is recorded" "No recreate is recorded"
                             "Recreate on the current image: on the host, neom container restart")))))

(ert-deftest neomoon-services-update-a-build-a-staged-image-and-the-roles ()
  (neomoon-services-test--update-with
    (put "stage-state" "building 1796277000 14/31\n")
    (should (equal (car (lines)) "Building the image · step 14/31 · since 12-03 05:50"))
    (put "stage-state" "building 1796277000 0/0\n")
    (should (equal (car (lines)) "Building the image · since 12-03 05:50"))
    (put "stage-state" "ready 1796277615 4deab9c9\n")
    (should (equal (car (lines)) "The image is built · 12-03 06:00"))
    (put "staged.json" "{\"image\":\"4deab9c9\",\"built\":1796277591,\"rev\":\"57b9e741ae7663957e8d\"}")
    (should (equal (car (lines))
                   "An image is staged · built 12-03 05:59 · rev 57b9e74 · the next recreate takes it"))
    (put "state" "done 1796167679\n")
    (put "images.json" "{\"manager\":{\"current\":{\"rev\":\"841959bdeba6\",\"time\":1796167693}},\"editor\":{\"current\":{}}}")
    (should (equal (seq-subseq (lines) 1 4)
                   '("Last recreated 12-01 23:27" "  manager    rev 841959b · since 12-01 23:28"
                     "  editor     rev – · since –")))))

(ert-deftest neomoon-services-update-a-failure-says-so-with-its-log ()
  (neomoon-services-test--update-with
    (put "stage-state" "failed 1796277615\n")
    (put "state" "failed 1796167679 mechanic rolled-back\n")
    (should (equal (seq-take (lines) 2)
                   '("The build failed 12-03 06:00: see update/stage.log"
                     "The last recreate failed 12-01 23:27 · mechanic went back to its previous image")))
    (put "state" "failed 1796167679 manager unhealthy\n")
    (should (string-suffix-p "manager failed its health gate: see update/failed-manager.log" (nth 1 (lines))))))

(ert-deftest neomoon-services-the-strip-says-when-a-restart-is-coming ()
  (neomoon-services-test--update-with
    (cl-letf* ((process-environment (cons "NEOMOON_SLOT=a" process-environment)) (now 10000)
               ((symbol-function 'float-time) (lambda (&optional _) (float now)))
               (strip (lambda () (and-let* ((s (neomoon-services-restart-strip))) (string-trim (substring-no-properties s))))))
      (neomoon-source-read "update")
      (should-not (funcall strip))
      (put "state" "done 5000\n")
      (put "stage-state" "building 9900 0/0\n")
      (should (equal (funcall strip) "Containers restart once the update is built"))
      (put "stage-state" "building 9900 12/29\n")
      (should (equal (funcall strip) "Containers restart once the update is built (step 12/29)"))
      (put "stage-state" "ready 9990 abc\n")
      (should (equal (funcall strip) "Containers restart in a moment"))
      ;; the roll: this slot is still on its old container, then on its new one
      (put "state" "running 9995\n")
      (put "images.json" "{\"editor-a\": {\"current\": {\"rev\": \"x\", \"time\": 5000}}}")
      (should (equal (funcall strip) "Containers are restarting, this editor may be next"))
      (put "images.json" "{\"editor-a\": {\"current\": {\"rev\": \"y\", \"time\": 9998}}}")
      (should (equal (funcall strip) "Containers are restarting"))
      (put "state" "done 9995\n")
      (should-not (funcall strip))
      (put "held.json" "{\"roles\": [{\"role\": \"manager\", \"work\": \"a turn\"}, {\"role\": \"mechanic\", \"work\": \"a turn\"}]}")
      (should (equal (funcall strip) "Restart waits until manager, mechanic are quiet"))
      ;; any restart, an update's or not, names its containers as it starts
      (put "restarting.json" "{\"at\": 9999, \"roles\": [\"manager\", \"editor-a\"]}")
      (should (equal (funcall strip) "Restarting now: manager, this editor"))
      (setq now 10200) ; it died half-way: the word goes
      (should (equal (funcall strip) "Restart waits until manager, mechanic are quiet"))
      (delete-file (neomoon-service-file "update/restarting.json"))
      (put "held.json" "{\"roles\": []}")
      ;; a stable editor is left alone by a switch and says so, another slot's wait is not this one's
      (put "waiting.json" "[{\"role\": \"editor-a\", \"name\": \"claude-emacs\", \"since\": 1}]")
      (should (equal (funcall strip) "Update waits for your restart"))
      (put "waiting.json" "[{\"role\": \"editor-c\", \"name\": \"claude-emacs-c\", \"since\": 1}]")
      (should-not (funcall strip))
      ;; a build that died says nothing for ever
      (put "stage-state" "building 9996 3/29\n")
      (setq now 20000)
      (should-not (funcall strip)))))

(ert-deftest neomoon-services-update-is-an-app-with-its-source ()
  (should (assoc "update" neomoon-source--defs))
  (should (memq 'neomoon-services-update-start neomoon-start-hook))
  (should (assq 'neomoon-services-update neomoon-keys--rows)))


;;;; Sign-in

(defmacro neomoon-services-test--signin-with (replies &rest body)
  "Run BODY against a fake service answering REPLIES (JSON lines) in turn.
`seen' holds the requests it got, newest first."
  (declare (indent 1))
  `(let* ((dir (make-temp-file "nmsi" t)) (neomoon-services-signin-socket (expand-file-name "s" dir))
          (neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
          (neomoon-services--signin-nonce nil) (neomoon-sched--pending (make-hash-table :test #'equal))
          (replies ,replies) seen
          (server (make-network-process
                   :name "fake" :server t :family 'local :service neomoon-services-signin-socket :noquery t
                   :filter (lambda (p s) (push (neomoon-state-decode s) seen)
                             (process-send-string p (concat (pop replies) "\n"))))))
     (unwind-protect (progn ,@body) (delete-process server) (delete-directory dir t))))

(defun neomoon-services-test--signin-wait (pred)
  (let ((n 0)) (while (and (not (funcall pred)) (< (cl-incf n) 50)) (accept-process-output nil 0.05))))

(ert-deftest neomoon-services-signin-start-then-code-carries-the-nonce-and-keeps-no-code ()
  (neomoon-services-test--signin-with '("{\"state\":\"open\",\"nonce\":\"n1\",\"url\":\"https://claude.ai/x\"}"
                          "{\"state\":\"checking\"}")
    (neomoon-services-signin-start)
    (neomoon-services-test--signin-wait (lambda () (neomoon-get "ui/signin")))
    (should (equal (alist-get 'state (neomoon-get "ui/signin")) "open"))
    (should (equal neomoon-services--signin-nonce "n1"))
    (neomoon-services--signin-send " secret-code ")
    (neomoon-services-test--signin-wait (lambda () (equal (alist-get 'state (neomoon-get "ui/signin")) "checking")))
    (let ((req (car seen)))
      (should (equal (alist-get 'op req) "code"))
      (should (equal (alist-get 'nonce req) "n1"))
      (should (equal (alist-get 'code req) "secret-code")))
    (should-not (string-match-p "secret-code" (format "%S" (neomoon-get "ui/signin"))))
    (should-not (assq 'nonce (neomoon-get "ui/signin")))))

(ert-deftest neomoon-services-signin-no-service-is-a-failed-state ()
  (let ((neomoon-services-signin-socket "/nonexistent/sock") (neomoon-state--docs (make-hash-table :test #'equal))
        (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (neomoon-services-signin-start)
    (should (equal (alist-get 'state (neomoon-get "ui/signin")) "failed"))
    (should (string-match-p "not running" (alist-get 'message (neomoon-get "ui/signin"))))))

(ert-deftest neomoon-services-signin-draws-only-claude-urls ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (neomoon-ui-set "signin" '((state . "open") (url . "https://evil.example/x")))
    (should-error (neomoon-services-signin-open-page) :type 'user-error)
    (should (string-match-p "Waiting" (cadr (assoc "state" (neomoon-services--signin-nodes nil)))))
    (neomoon-ui-set "signin" '((state . "open") (url . "https://claude.ai/x")))
    (should (string-match-p "o opens" (car (cdr (assoc "state" (neomoon-services--signin-nodes nil))))))))
;; A new machine: no role has a sign-in, and nobody knows the view.
(ert-deftest neomoon-services-signin-opens-once-for-a-role-without-one ()
  (let* ((dir (make-temp-file "nmsi" t)) (neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
         (neomoon-state--subs nil) (neomoon-services--signin-role "manager") (neomoon-services--signin-told nil) pinned
         (say (lambda (name in checked)
                (write-region (json-serialize `((signed_in . ,in) (expires . :null) (checked . ,checked))) nil (expand-file-name name dir) nil 'quiet)))
         (now (truncate (float-time))))
    (unwind-protect
        (cl-letf (((symbol-function 'neomoon-region-pin) (lambda (&rest a) (push a pinned))))
          (funcall say "status.json" t now)
          (funcall say "status-mechanic.json" :false now)
          (funcall say "status-gone.json" :false (- now 90000))
          (neomoon-state-load "signin" (neomoon-services--signin-read dir))
          (should (equal (mapcar (lambda (r) (alist-get 'role r)) (neomoon-get "signin")) '("manager" "mechanic")))
          (neomoon-services--signin-offer)
          (neomoon-services--signin-offer)
          (should (equal pinned '((stage signin))))
          (should (equal neomoon-services--signin-role "mechanic"))
          (should (string-suffix-p "signin/sock-mechanic" (neomoon-services--signin-socket)))
          (let ((text (mapconcat (lambda (n) (neomoon-services--signin-draw (cdr n) nil)) (neomoon-services--signin-nodes nil) "")))
            (should (string-match-p "mechanic +not signed in\n" text))
            (should (string-match-p "manager .* Sign in " text))))
      (delete-directory dir t))))


;;;; Toolbox

(defmacro neomoon-services-test--toolbox-with (&rest body)
  "Run BODY with fresh state and `find-file-other-window' recording to VISITED."
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         visited)
     (cl-letf (((symbol-function 'find-file-other-window) (lambda (f) (setq visited f))))
       ,@body)))

(ert-deftest neomoon-services-toolbox-report-opens-the-newest-or-says-none ()
  (neomoon-services-test--toolbox-with
   (should-error (neomoon-services-toolbox-report) :type 'user-error)
   (neomoon-state-load "reports" '("a.md" "b.md"))
   (neomoon-services-toolbox-report)
   (should (equal visited (expand-file-name "b.md" (neomoon-services--toolbox-report-dir))))))

(ert-deftest neomoon-services-toolbox-readers-keep-only-their-files ()
  (let ((dir (make-temp-file "neomoon-services-toolbox" t)))
    (unwind-protect
        (progn (dolist (f '("2026-12-05.md" "notes.txt" "x.md")) (write-region "" nil (expand-file-name f dir)))
               (should (equal (neomoon-services--toolbox-reports dir) '("2026-12-05.md" "x.md"))))
      (delete-directory dir t))))

(ert-deftest neomoon-services-toolbox-services-shows-the-list ()
  (cl-letf (((symbol-function 'neomoon-proc-run)
             (lambda (argv cb) (should (equal argv '("claude-services" "list"))) (funcall cb 0 "proxy up\n")))
            ((symbol-function 'display-buffer) #'ignore))
    (neomoon-services-toolbox-services)
    (should (equal (with-current-buffer "*nm:services*" (buffer-string)) "proxy up\n"))))

(ert-deftest neomoon-services-toolbox-rows-are-in-the-tools-menu ()
  (let ((keys (mapcar (lambda (s) (plist-get (cdr s) :key)) (neomoon-keys--tool-suffixes nil))))
    (dolist (k '("M" "e")) (should (member k keys)))))


;;;; Host terminal

(defconst neomoon-services-test--term-waiting
  "{\"seq\":3,\"private\":false,\"pending\":{\"why\":\"free space\",\"text\":\"df -h\",\"state\":\"waiting\"},\"exit_code\":null}")
(defconst neomoon-services-test--term-idle
  "{\"seq\":7,\"private\":false,\"pending\":null,\"last_proposal\":\"ran\",\"exit_code\":2}")

(defmacro neomoon-services-test--term-with (&rest body)
  "Run BODY on a fresh replica with an empty mirror and a spool with requests/.
`term' writes a terminal's mirror, `requests' reads the spool's requests,
`view' is the visible text of the term view."
  (declare (indent 0))
  `(let* ((neomoon-root (make-temp-file "neomoon-services-term" t)) (neomoon-services-term-mirror (make-temp-file "neomoon-mirror" t))
          (neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
          (neomoon-source--watches nil) (neomoon-view--live nil) (process-environment process-environment))
     (setenv "NEOMOON_TERM_SPOOL" nil)
     (make-directory (neomoon-service-file "host-term/requests") t)
     (cl-flet ((term (name state screen)
                 (let ((dir (expand-file-name name neomoon-services-term-mirror)))
                   (make-directory dir t)
                   (write-region state nil (expand-file-name "state.json" dir) nil 'silent)
                   (write-region screen nil (expand-file-name "screen.txt" dir) nil 'silent)))
               (requests ()
                 (mapcar #'neomoon-test-json (directory-files (neomoon-service-file "host-term/requests")
                                                         t "\\`term-.*\\.json\\'")))
               (view ()
                 (let ((buf (neomoon-view-open 'term "main")))
                   (unwind-protect (with-current-buffer buf (neomoon-view-render)
                                                        (neomoon-test-visible (buffer-string)))
                     (kill-buffer buf)))))
       (unwind-protect (progn ,@body)
         (neomoon-source-stop)
         (delete-directory neomoon-root t)
         (when (file-directory-p neomoon-services-term-mirror) (delete-directory neomoon-services-term-mirror t))))))

(ert-deftest neomoon-services-term-documents-follow-the-mirror ()
  (neomoon-services-test--term-with
    (neomoon-services-term-refresh)
    (should (eq (neomoon-get "host/term" 'shared) t))
    (should-not (neomoon-get "host/term" 'names))
    (term "main" neomoon-services-test--term-waiting "a\nb\nc\n")
    (neomoon-services-term-refresh)
    (should (equal (neomoon-get "host/term" 'names) '("main")))
    (should (equal (neomoon-get "host/term/main" 'pending 'text) "df -h"))
    (should (equal (neomoon-get "host/term/main" 'screen) "a\nb\nc"))
    (should (equal (neomoon-get "host/term/main" 'name) "main"))
    ;; the terminal closes: its document empties
    (delete-directory (expand-file-name "main" neomoon-services-term-mirror) t)
    (neomoon-services-term-refresh)
    (should-not (neomoon-get "host/term/main"))))

(ert-deftest neomoon-services-term-a-private-terminal-has-no-screen ()
  (neomoon-services-test--term-with
    (term "main" "{\"seq\":1,\"private\":true,\"pending\":null}" "secret\n")
    (neomoon-services-term-refresh)
    (should-not (neomoon-get "host/term/main" 'screen))
    (should (string-match-p "private: the mirror is paused" (view)))
    (should-not (string-match-p "secret" (view)))
    (should (string-match-p "private" (neomoon-api-call '("term" "read"))))))

(ert-deftest neomoon-services-term-view-is-read-only-and-says-where-ret-goes ()
  (neomoon-services-test--term-with
    (term "main" neomoon-services-test--term-waiting "$ ls\nfile\n")
    (neomoon-services-term-refresh)
    (let ((text (view)))
      (should (string-match-p "host terminal main  read only" text))
      (should (string-match-p "proposal (waiting): free space" text))
      (should (string-match-p "df -h" text))
      (should (string-match-p "Press RET in the host terminal" text))
      (should (string-match-p "\\$ ls\nfile" text)))
    (let ((buf (neomoon-view-open 'term "main")))
      (unwind-protect
          (with-current-buffer buf
            (should buffer-read-only)
            (should-not (eq (key-binding (kbd "RET")) #'neomoon-services-term-propose)))
        (kill-buffer buf)))))

(ert-deftest neomoon-services-term-says-when-the-mirror-is-not-shared ()
  (neomoon-services-test--term-with
    (delete-directory neomoon-services-term-mirror t)
    (neomoon-services-term-refresh)
    (should (string-match-p "host terminal not shared" (view)))
    (should (string-match-p "neom container restart" (view)))
    (let ((reply (neomoon-api-call '("term" "read"))))
      (should (string-prefix-p "err refused\n" reply))
      (should (string-match-p "host terminal not shared" reply)))
    ;; a proposal still goes out, and says it is blind
    (let ((reply (neomoon-api-call '("term" "propose" "text" "ls"))))
      (should (string-match-p "proposed blind" reply))
      (should (= 1 (length (requests)))))
    ;; the mount arrives later: a refresh finds it
    (make-directory neomoon-services-term-mirror)
    (term "main" neomoon-services-test--term-idle "$ \n")
    (should (string-prefix-p "ok\n" (neomoon-api-call '("term" "read"))))))

(ert-deftest neomoon-services-term-read-gives-exit-code-outcome-and-screen ()
  (neomoon-services-test--term-with
    (should (string-match-p "No host terminal is open" (neomoon-api-call '("term" "read"))))
    (term "main" neomoon-services-test--term-idle "one\ntwo\n$ false\n")
    (let ((reply (neomoon-api-call '("term" "read" "lines" "2"))))
      (should (string-match-p "terminal main  seq 7  exit 2  last proposal ran" reply))
      (should (string-match-p "no pending proposal" reply))
      (should (string-match-p "two\n\\$ false" reply))
      (should-not (string-match-p "one" reply)))
    (should (string-match-p "No host terminal named other"
                            (neomoon-api-call '("term" "read" "name" "other"))))))

(ert-deftest neomoon-services-term-propose-writes-one-request-within-the-hosts-limits ()
  (neomoon-services-test--term-with
    (term "main" neomoon-services-test--term-idle "$ \n")
    (let ((reply (neomoon-api-call (list "term" "propose" "text" " df -h " "why" (make-string 300 ?w)))))
      (should (string-prefix-p "ok\nproposed:" reply))
      (should (= 1 (length (requests))))
      (should (equal (alist-get 'text (car (requests))) "df -h"))
      (should (= 120 (length (alist-get 'why (car (requests)))))))
    (dolist (bad (list "a\nb" "  " (make-string 401 ?x)))
      (should (string-prefix-p "err refused\n" (neomoon-api-call (list "term" "propose" "text" bad)))))
    (should (string-match-p "too late"
                            (neomoon-api-call (list "term" "propose" "text" "ls" "asked"
                                               (number-to-string (- (floor (float-time)) 600))))))
    (should (= 1 (length (requests))))
    ;; one pending at a time
    (term "main" neomoon-services-test--term-waiting "$ \n")
    (should (string-match-p "already pending" (neomoon-api-call '("term" "propose" "text" "ls"))))
    (should (= 1 (length (requests))))))

(ert-deftest neomoon-services-term-propose-needs-a-spool-the-host-made ()
  (neomoon-services-test--term-with
    (delete-directory (neomoon-service-file "host-term") t)
    (delete-directory neomoon-services-term-mirror t)
    (should (string-match-p "No host terminal has run here"
                            (neomoon-api-call '("term" "propose" "text" "ls"))))
    (should-not (file-exists-p (neomoon-service-file "host-term")))))

(ert-deftest neomoon-services-term-run-on-host-button-under-one-line-shell-blocks ()
  (neomoon-services-test--term-with
    (neomoon-services-term-hook-fence)
    (should (string-match-p "neom doctor\n *Run on host"
                            (neomoon-test-visible (neomoon-md-render "```nu\nneom doctor\n```"))))
    (should (string-match-p "Run on host" (neomoon-test-visible (neomoon-md-render "```sh\nls -l\n```"))))
    (should-not (string-match-p "Run on host" (neomoon-test-visible (neomoon-md-render "```nu\ncd x\nls\n```"))))
    (should-not (string-match-p "Run on host" (neomoon-test-visible (neomoon-md-render "```elisp\n(+ 1 2)\n```"))))
    ;; pressing it proposes the line and runs nothing
    (term "main" neomoon-services-test--term-idle "$ \n")
    (let* ((drawn (neomoon-md-render "```nu\nneom doctor\n```"))
           (pos (string-match "Run on host" (substring-no-properties drawn))))
      (with-temp-buffer
        (insert drawn)
        (goto-char (+ (point-min) pos 1))
        (neomoon-widget-press))
      (should (equal (mapcar (lambda (r) (alist-get 'text r)) (requests)) '("neom doctor")))
      (should (equal (alist-get 'why (car (requests))) "Run on host button")))))

(provide 'neomoon-services-test)
;;; neomoon-services-test.el ends here
