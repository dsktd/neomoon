;;; neomoon-core-test.el --- the replica, sources, paths, timers, commands and the API registry -*- lexical-binding: t -*-

;; Tests of neomoon-core.el: one section for each of its sections.  The door of
;; the registry and the entries about Emacs itself are tested in neomoon-api-test.el (until step 20).

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'neomoon-core)


;;;; Logging

(ert-deftest neomoon-report-reaches-whoever-listens ()
  (let* (seen (neomoon-report-functions (list (lambda (&rest a) (push a seen)))))
    (neomoon-report 'warning 'test "something" '(frame))
    (should (equal seen '((warning test "something" (frame)))))
    (let ((neomoon-report-functions nil))
      (should-not (neomoon-report 'warning 'test "nobody listens")))))


;;;; Paths

(defmacro neomoon-paths-test--with (&rest body)
  "Run BODY with `neomoon-root' a fresh temporary directory, bound as `root'."
  (declare (indent 0))
  `(let* ((root (directory-file-name (make-temp-file "nmpaths" t))) (neomoon-root root))
     (unwind-protect (progn ,@body) (delete-directory root t))))

(ert-deftest neomoon-paths-everything-under-the-root ()
  (neomoon-paths-test--with
    (should (equal (neomoon-root-file "a/b") (concat root "/a/b")))
    (should (equal (neomoon-shim-socket "manager") (concat root "/.services/manager/stream/shim.sock")))
    (should (equal (neomoon-sessions-socket "mechanic")
                   (concat root "/.services/mechanic/stream/sessions.sock")))))

(ert-deftest neomoon-paths-each-slot-has-its-own-ui-files-begun-from-the-shared-ones ()
  (neomoon-paths-test--with
    (let ((process-environment (copy-sequence process-environment))
          (write (lambda (rel text)
                   (let ((file (neomoon-service-file rel)))
                     (make-directory (file-name-directory file) t)
                     (write-region text nil file nil 'quiet))))
          (read (lambda (name)
                  (with-temp-buffer (insert-file-contents (neomoon-ui-file name)) (buffer-string)))))
      (funcall write "emacs/next/draft.eld" "shared")
      (funcall write "emacs/next/read.eld" "marks")
      (funcall write "emacs/next/settings.eld" "once")
      (funcall write "claude-neomacs-b/settings.eld" "own")
      (setenv "NEOMOON_SLOT" "b")
      (should (equal (neomoon-ui-file "draft") (concat root "/.services/editor/b/ui/draft.eld")))
      (should (equal (funcall read "draft") "shared"))
      (should (equal (funcall read "settings") "own"))
      (should-not (file-exists-p (neomoon-ui-file "read")))
      (funcall write "editor/b/ui/draft.eld" "of b")
      (funcall write "emacs/next/ops.eld" "too late")
      (should (equal (funcall read "draft") "of b"))
      (should-not (file-exists-p (neomoon-ui-file "ops")))
      ;; an added slot sends none of the shared unsent ops
      (setenv "NEOMOON_SLOT" "scratch")
      (should (equal (funcall read "draft") "shared"))
      (should-not (file-exists-p (neomoon-ui-file "ops")))
      (setenv "NEOMOON_SLOT" "a")
      (should (equal (funcall read "ops") "too late"))
      (should (equal (funcall read "draft") "shared"))
      (should (equal (funcall read "settings") "once")))))

(ert-deftest neomoon-paths-launcher-is-the-mount ()
  (neomoon-paths-test--with
    (let ((process-environment (cons "NEOMOON_LAUNCHER=/opt/fresh" process-environment)))
      (should (equal (neomoon-launcher-file "bin/x") "/opt/fresh/bin/x")))
    (let ((process-environment (cons "NEOMOON_LAUNCHER" process-environment)))
      (should (equal (neomoon-launcher-file "run.nu") "/opt/neomoon-launcher/run.nu")))))

(ert-deftest neomoon-paths-slot-name-is-the-tables-and-a-marker-promotes ()
  (let* ((root (make-temp-file "neomoon-slot" t))
         (process-environment (cl-remove-if (lambda (e) (string-match-p "\\`NEOMOON_\\(SLOT\\|NEXT\\)=" e))
                                            process-environment)))
    (cl-letf (((symbol-function 'neomoon-service-file) (lambda (rel) (expand-file-name rel root))))
      (make-directory (expand-file-name "claude-neomacs" root))
      (make-directory (expand-file-name "claude-neomacs-b" root))
      (make-directory (expand-file-name "claude-neomacs-scratch" root))
      (make-directory (expand-file-name "editor" root))
      (should-not (neomoon-slot-name))
      (should-not (neomoon-slot-live-p))
      (setenv "NEOMOON_NEXT" "1")
      (should (equal (neomoon-slot-name) "stable"))
      (should-not (neomoon-slot-live-p))
      (setenv "NEOMOON_SLOT" "b")
      (should (equal (neomoon-slot-name) "dev"))
      (should (neomoon-slot-live-p))
      (write-region "" nil (expand-file-name "claude-neomacs-b/stable" root))
      (should-not (neomoon-slot-live-p))
      ;; an added slot: its name and code count, nothing else; a taken or bad name is left out
      (write-region "[{\"name\":\"scratch\",\"id\":\"b\"},{\"name\":\"b\"},{\"name\":\"../x\"}]" nil
                    (expand-file-name "editor/slots.json" root))
      (should (equal (mapcar (lambda (s) (alist-get 'name s)) (neomoon-slots)) '("stable" "dev" "scratch")))
      (setenv "NEOMOON_SLOT" "scratch")
      (should (equal (neomoon-slot-name) "scratch"))
      (should (neomoon-slot-live-p))
      (should (equal (neomoon-slot-service "scratch") "claude-neomacs-scratch"))
      ;; a null code reads as live; a table that is no list of records adds nothing
      (dolist (case '(("[1,\"x\",{\"name\":\"nil\",\"code\":null}]" ("stable" "dev" "nil"))
                      ("{\"name\":\"two\"}" ("stable" "dev"))
                      ("7" ("stable" "dev"))))
        (write-region (car case) nil (expand-file-name "editor/slots.json" root))
        (should (equal (mapcar (lambda (s) (alist-get 'name s)) (neomoon-slots)) (cadr case)))))))

;;; neomoon-paths-test.el ends here

(ert-deftest neomoon-paths-slot-a-is-the-next-daemon-without-a-slot-name ()
  "Slot a's run sets only NEOMOON_NEXT: it is slot a, not \"no slot\" (12-12)."
  (let ((process-environment (cl-remove-if (lambda (e) (string-match-p "\\`NEOMOON_\\(SLOT\\|NEXT\\)=" e))
                                           process-environment)))
    (should-not (neomoon-slot))
    (setenv "NEOMOON_NEXT" "1")
    (should (equal (neomoon-slot) "a"))
    (setenv "NEOMOON_SLOT" "b")
    (should (equal (neomoon-slot) "b"))))


;;;; Scheduling

(defun neomoon-sched-test--wait (pred)
  "Let timers run until PRED is non-nil or two seconds pass."
  (let ((end (+ (float-time) 2)))
    (while (and (not (funcall pred)) (< (float-time) end))
      (accept-process-output nil 0.05))))

(ert-deftest neomoon-sched-defer-runs-once ()
  (let ((n 0))
    (neomoon-defer (lambda () (cl-incf n)))
    (neomoon-sched-test--wait (lambda () (> n 0)))
    (should (= n 1))))

(ert-deftest neomoon-sched-named-job-queues-once ()
  (let ((n 0))
    (neomoon-defer (lambda () (cl-incf n)) 0.05 'once)
    (neomoon-defer (lambda () (cl-incf n)) 0.05 'once)
    (neomoon-sched-test--wait (lambda () (> n 0)))
    (accept-process-output nil 0.2)
    (should (= n 1))
    (should-not (gethash 'once neomoon-sched--pending))))

(ert-deftest neomoon-sched-same-failure-is-reported-once ()
  (let ((warned 0))
    (cl-letf (((symbol-function 'display-warning) (lambda (&rest _) (cl-incf warned))))
      (dotimes (_ 3) (neomoon-sched--run 'boom (lambda () (error "same"))))
      (should (= warned 1))
      (neomoon-sched--run 'boom #'ignore)
      (neomoon-sched--run 'boom (lambda () (error "same")))
      (should (= warned 2)))))

(defun neomoon-core-test--boom (x) (- 1 x))

(ert-deftest neomoon-guard-a-failure-names-where-it-was-raised ()
  "A warning that only said number-or-marker-p, nil named no line (the phone, #652)."
  (let (seen)
    (cl-letf (((symbol-function 'display-warning) (lambda (type msg &rest _) (push (list type msg neomoon-report-frames) seen))))
      (should-not (neomoon-guard 'neomoon-x "the thing" #'ignore))
      (should-not seen)
      (should (equal (neomoon-guard 'neomoon-x "the thing" (lambda () (neomoon-core-test--boom nil)))
                     "Wrong type argument: number-or-marker-p, nil"))
      (should (equal (seq-take (car seen) 2) '(neomoon-x "the thing failed: Wrong type argument: number-or-marker-p, nil")))
      (should (equal (seq-take (nth 2 (car seen)) 2) '(- neomoon-core-test--boom)))
      (should-not neomoon-report-frames))))

(ert-deftest neomoon-sched-cancel-drops-the-job ()
  (let ((n 0))
    (neomoon-defer (lambda () (cl-incf n)) 0.05 'gone)
    (neomoon-sched-cancel 'gone)
    (accept-process-output nil 0.3)
    (should (= n 0))))

(ert-deftest neomoon-sched-idle-runs-once-after-idle ()
  (let ((n 0))
    (neomoon-idle (lambda () (cl-incf n)) 'idle)
    ;; a batch Emacs never idles: fire the queued idle timer by hand
    (should (timer--idle-delay (gethash 'idle neomoon-sched--pending)))
    (timer-event-handler (gethash 'idle neomoon-sched--pending))
    (should (= n 1))))

(ert-deftest neomoon-sched-failing-job-is-reported ()
  (let (warned)
    (cl-letf (((symbol-function 'display-warning)
               (lambda (type msg &rest _) (setq warned (list type msg)))))
      (neomoon-defer (lambda () (error "boom")))
      (neomoon-sched-test--wait (lambda () warned)))
    (should (eq (car warned) 'neomoon-sched))
    (should (string-match-p "boom" (cadr warned)))))

(ert-deftest neomoon-paths-hang-off-the-root ()
  (let ((neomoon-root "/r"))
    (should (equal (neomoon-service-file "x/y") "/r/.services/x/y"))
    (should (equal (neomoon-shim-socket "manager")
                   "/r/.services/manager/stream/shim.sock"))))


;;;; Processes

(ert-deftest neomoon-proc-sync-returns-the-code-and-output ()
  (should (equal (neomoon-proc-sync '("sh" "-c" "echo hi; exit 3")) '(3 . "hi\n"))))

(ert-deftest neomoon-proc-sync-gives-up-at-its-deadline ()
  (should (eq (car (neomoon-proc-sync '("sleep" "5") 0.2)) 'timeout)))

(ert-deftest neomoon-proc-a-missing-program-is-a-failure ()
  (should (eq (car (neomoon-proc-sync '("/nonexistent/prog"))) 'failed)))

(ert-deftest neomoon-proc-run-calls-back-once-with-the-result ()
  (let (got)
    (neomoon-proc-run '("sh" "-c" "echo ok") (lambda (code out) (push (list code out) got)))
    (let ((end (+ (float-time) 3)))
      (while (and (not got) (< (float-time) end)) (accept-process-output nil 0.05)))
    (should (equal got '((0 "ok\n"))))))


;;;; Replica

(defmacro neomoon-state-test--with (&rest body)
  "Run BODY on an empty replica with one document, \"d\"."
  `(let ((neomoon-state--docs (make-hash-table :test #'equal))
         (neomoon-state--dirty nil) (neomoon-state--subs nil))
     (neomoon-state-load "d" (list (cons 'stream (list (cons 'text "ab")))
                              (cons 'blocks (list (list (cons 'id "x")))))
                    '(:seq 0))
     (neomoon-state-flush)
     ,@body))

(ert-deftest neomoon-state-set-append-add-remove ()
  (neomoon-state-test--with
   (neomoon-state-apply "d" 'append '("stream" "text") "cd")
   (should (equal (neomoon-get "d" 'stream 'text) "abcd"))
   (neomoon-state-apply "d" 'set '("stream" "tool") "Bash")
   (should (equal (neomoon-get "d" 'stream 'tool) "Bash"))
   (neomoon-state-apply "d" 'add '("blocks") '((id . "y")))
   (should (equal (neomoon-get "d" 'blocks 1 'id) "y"))
   (neomoon-state-apply "d" 'set '("blocks" "0" "id") "z")
   (should (equal (neomoon-get "d" 'blocks 0 'id) "z"))
   (neomoon-state-apply "d" 'remove '("blocks" "0") nil)
   (should (equal (neomoon-get "d" 'blocks 0 'id) "y"))
   (neomoon-state-apply "d" 'remove '("stream" "tool") nil)
   (should-not (neomoon-get "d" 'stream 'tool))))

(ert-deftest neomoon-state-bad-delta-changes-nothing ()
  (neomoon-state-test--with
   (let ((before (neomoon-get "d")))
     (should-error (neomoon-state-apply "d" 'append '("stream" "nope") "x")
                   :type 'neomoon-state-bad)
     (should-error (neomoon-state-apply "d" 'set '("blocks" "5") "x")
                   :type 'neomoon-state-bad)
     (should-error (neomoon-state-apply "gone" 'set '("a") "x") :type 'neomoon-state-bad)
     (should (equal (neomoon-get "d") before))
     (should-not neomoon-state--dirty))))

(ert-deftest neomoon-state-flush-coalesces-to-one-call ()
  (neomoon-state-test--with
   (let (calls)
     (neomoon-subscribe '("d" stream) (lambda (paths) (push paths calls)))
     (neomoon-state-apply "d" 'append '("stream" "text") "1")
     (neomoon-state-apply "d" 'append '("stream" "text") "2")
     (neomoon-state-apply "d" 'set '("stream" "tool") "T")
     (should-not calls)
     (neomoon-state-flush)
     (should (= (length calls) 1))
     (should (equal (car calls) '(("d" stream text) ("d" stream tool))))
     (neomoon-state-flush)
     (should (= (length calls) 1)))))

(ert-deftest neomoon-state-subscribers-hear-only-their-prefix ()
  (neomoon-state-test--with
   (let (stream blocks whole)
     (neomoon-subscribe '("d" stream) (lambda (p) (push p stream)))
     (neomoon-subscribe '("d" blocks 0) (lambda (p) (push p blocks)))
     (neomoon-subscribe '("d") (lambda (p) (push p whole)))
     (neomoon-state-apply "d" 'add '("blocks") '((id . "y")))
     (neomoon-state-flush)
     (should-not stream)
     (should blocks)                    ; the array changed, so index 0 may
     (should (= (length whole) 1))
     (neomoon-state-load "d" nil)
     (neomoon-state-flush)
     (should (= (length stream) 1)))))

   ; a whole new document touches all

(ert-deftest neomoon-state-failing-subscriber-is-reported-not-fatal ()
  (neomoon-state-test--with
   (let (warned heard)
     (neomoon-subscribe '("d") (lambda (_) (error "bad view")))
     (neomoon-subscribe '("d") (lambda (_) (setq heard t)))
     (cl-letf (((symbol-function 'display-warning)
                (lambda (&rest a) (setq warned a))))
       (neomoon-state-apply "d" 'set '("stream" "tool") "T")
       (neomoon-state-flush))
     (should heard)
     (should (string-match-p "bad view" (cadr warned))))))

;; 12-24: a stall alarm said "(subscriber) 3.2s": four functions hear every path.
(ert-deftest neomoon-state-a-slow-subscriber-to-everything-is-noted-by-its-function ()
  (neomoon-state-test--with
   (let ((now 0.0) (neomoon-state-flush-hook nil))
     (cl-letf (((symbol-function 'float-time) (lambda (&rest _) now))
               ((symbol-function 'neomoon-state-test--slow) (lambda (_) (cl-incf now 3.0))))
       (pcase-dolist (`(,prefix ,fn ,name)
                      `((nil neomoon-state-test--slow "(subscriber neomoon-state-test--slow)")
                        (nil ,(lambda (_) (cl-incf now 3.0)) "(subscriber anonymous)")
                        (("d") neomoon-state-test--slow "(subscriber d)")))
         (let ((neomoon-sched-slowest nil) (neomoon-state--subs nil))
           (neomoon-subscribe prefix fn)
           (neomoon-state-apply "d" 'set '("stream" "tool") name)
           (neomoon-state-flush)
           (should (equal neomoon-sched-slowest (list name 3.0)))))))))

(ert-deftest neomoon-state-unsubscribe-and-meta ()
  (neomoon-state-test--with
   (let* ((n 0) (sub (neomoon-subscribe '("d") (lambda (_) (cl-incf n)))))
     (neomoon-unsubscribe sub)
     (neomoon-state-apply "d" 'set '("stream" "tool") "T")
     (neomoon-state-flush)
     (should (= n 0))
     (should (equal (neomoon-state-meta "d") '(:seq 0)))
     (neomoon-state-set-meta "d" '(:seq 4))
     (should (equal (neomoon-state-meta "d") '(:seq 4)))
     (should (equal (neomoon-state-keys) '("d"))))))

(ert-deftest neomoon-state-persist-writes-each-change-and-reads-it-back ()
  (let* ((dir (make-temp-file "nmpersist" t)) (file (expand-file-name "sub/x.eld" dir))
         (neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (unwind-protect
        (progn
          (neomoon-state-persist "ui/x" file)
          (should-not (neomoon-get "ui/x"))
          (neomoon-ui-set "x" '(((id . "a") (text . "café \"q\"\nline"))))
          (should (file-exists-p file))
          (setq neomoon-state--docs (make-hash-table :test #'equal) neomoon-state--subs nil)
          (neomoon-state-persist "ui/x" file)
          (should (equal (neomoon-get "ui/x" 0 'text) "café \"q\"\nline"))
          ;; a file that does not read is reported and the document stays empty
          (with-temp-file file (insert "(("))
          (setq neomoon-state--docs (make-hash-table :test #'equal) neomoon-state--subs nil)
          (let (warned)
            (cl-letf (((symbol-function 'display-warning) (lambda (&rest _) (setq warned t))))
              (neomoon-state-persist "ui/x" file))
            (should warned)
            (should-not (neomoon-get "ui/x"))))
      (delete-directory dir t))))

;;; neomoon-state-test.el ends here

(ert-deftest neomoon-state-load-of-an-equal-document-changes-nothing ()
  (neomoon-state-test--with
   (let ((held (neomoon-get "d")))
     (neomoon-state-load "d" (copy-tree held) '(:seq 0))
     (should (eq (neomoon-get "d") held))
     (should-not neomoon-state--dirty)
     (neomoon-state-load "d" held '(:seq 0))
     (should neomoon-state--dirty)
     (neomoon-state-flush)
     (neomoon-state-load "d" (copy-tree held) '(:seq 1))
     (should neomoon-state--dirty))))


;;;; Sources

(defconst neomoon-core-test--root
  (expand-file-name "fixtures/board/root" (file-name-directory (or load-file-name buffer-file-name)))
  "A workspace root with the data files, trimmed copies of the live ones.")

(defmacro neomoon-core-test--sources (&rest body)
  "Run BODY on a fresh replica with `neomoon-root' on the fixtures and two sources:
\"t-record\", one question file, and \"t-records\", the directory of them."
  `(let ((neomoon-root neomoon-core-test--root) (neomoon-state--docs (make-hash-table :test #'equal))
         (neomoon-source--seen (make-hash-table :test #'equal)) (neomoon-source--defs nil)
         (neomoon-state--dirty nil) (neomoon-state--subs nil))
     (neomoon-source-define "t-record" (lambda () (neomoon-service-file "ask/pending/792132dc.json"))
                            #'neomoon-source-json)
     (neomoon-source-define "t-records" (lambda () (neomoon-service-file "ask/pending"))
                            (lambda (dir) (mapcar #'neomoon-source-json (directory-files dir t "\\.json\\'"))))
     ,@body))

(ert-deftest neomoon-source-reads-a-file-again-only-when-it-changed ()
  "A directory's records are parsed once; a file source that did not change is not read (12-12)."
  (neomoon-core-test--sources
   (let ((parses 0))
     (cl-letf* ((decode (symbol-function 'neomoon-state-decode))
                ((symbol-function 'neomoon-state-decode) (lambda (s) (cl-incf parses) (funcall decode s))))
       (neomoon-source-read "t-records")
       (let ((n parses) (doc (neomoon-get "t-records")))
         (should (> n 0))
         (neomoon-source-read "t-records")
         (should (= parses n))
         (should (eq (neomoon-get "t-records") doc))
         (neomoon-source-read "t-record")
         (setq n parses)
         (neomoon-source-read "t-record")
         (should (= parses n)))))))

(ert-deftest neomoon-source-a-missing-file-is-an-empty-document ()
  (neomoon-core-test--sources
   (let ((neomoon-root "/nonexistent-root"))
     (neomoon-source-read "t-record")
     (should-not (neomoon-get "t-record"))
     (should (member "t-record" (neomoon-state-keys))))))

(ert-deftest neomoon-source-a-change-notifies-the-subscriber-once ()
  (neomoon-core-test--sources
   (let (seen)
     (neomoon-subscribe '("t-record") (lambda (paths) (push paths seen)))
     (neomoon-source-read "t-record")
     (should (= 1 (length seen))))))

(ert-deftest neomoon-source-the-records-come-oldest-first-as-written ()
  (neomoon-core-test--sources
   (neomoon-source-read "t-records")
   (should (equal (sort (mapcar (lambda (e) (alist-get 'id e)) (neomoon-get "t-records")) #'string<)
                  '("792132dc" "f309f1f8")))))

(ert-deftest neomoon-source-the-relayed-documents-follow-the-transport ()
  "Without a relay the `:docs' documents are followed, with one `:relay' ones."
  (let ((neomoon-source-relay-functions nil))
    (should (equal (neomoon-source-relayed-docs) '("tasks" "inbox" "queue" "tracker" "questions" "resolved" "role-colours")))
    (should-not (neomoon-source-relayed-p "usage"))
    (let ((neomoon-source-relay-functions (list (lambda () t))))
      (should (neomoon-source-relayed-p "queue"))
      (should-not (neomoon-source-relayed-p "usage")))))

(ert-deftest neomoon-source-a-role-has-a-name ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (neomoon-state-load "roles" '((mechanic . "Mia")))
    (should (equal (neomoon-role-name "mechanic") "Mia"))
    (should (equal (neomoon-role-name "scout") "Scout"))))


;;;; API registry

(defmacro neomoon-core-test--registry (&rest body)
  "Run BODY with the `api' entries and the ones the tests below define.
Entries of other modules sharing the Emacs would overflow the result cap."
  `(let ((neomoon-api-entries (seq-filter (lambda (e) (string-prefix-p "api " (car e))) neomoon-api-entries)) (neomoon-api-timeout 1) (neomoon-api-result-max 400))
     (neomoon-api-define "t echo" "Say TEXT back, N times." ((text string :required t) (n int :default 1 :max 3))
       (apply #'concat (make-list n text)))
     (neomoon-api-define "t quiet" "Refuses." () (user-error "not now"))
     ,@body))

(ert-deftest neomoon-api-an-entry-answers-ok-with-its-arguments ()
  (neomoon-core-test--registry
   (should (equal (neomoon-api-call '("t" "echo" "text" "ab" "n" "2")) "ok\nabab"))
   (should (equal (neomoon-api-call '("t" "echo" "text" "ab")) "ok\nab"))))

(ert-deftest neomoon-api-errors-are-codes ()
  (neomoon-core-test--registry
   (should (string-prefix-p "err unknown" (neomoon-api-call '("no" "such"))))
   (should (string-prefix-p "err invalid" (neomoon-api-call '("t" "echo"))))
   (should (string-prefix-p "err invalid" (neomoon-api-call '("t" "echo" "text" "a" "n" "9"))))
   (should (string-prefix-p "err invalid" (neomoon-api-call '("t" "echo" "text" "a" "bogus" "1"))))
   (should (string-prefix-p "err refused" (neomoon-api-call '("t" "quiet"))))))

(ert-deftest neomoon-api-an-answer-is-capped ()
  (neomoon-core-test--registry
   (let ((neomoon-api-result-max 20))
     (should (string-match-p "cut: 10 more" (neomoon-api-call '("t" "echo" "text" "0123456789" "n" "3")))))))

(ert-deftest neomoon-api-the-registry-describes-itself ()
  (neomoon-core-test--registry
   (should (string-match-p "t echo" (neomoon-api-call '("api" "list"))))
   (let ((rows (json-parse-string (substring (neomoon-api-call '("api" "schema")) 3) :array-type 'list)))
     (should (equal (mapcar (lambda (r) (gethash "name" r)) rows) '("api list" "api schema" "t echo" "t quiet"))))))

(defvar neomoon-roles)

(ert-deftest neomoon-focus-role-falls-back-and-set-honours-the-pin ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
        (neomoon-state--subs nil) (neomoon-roles '("mechanic")))
    (cl-letf (((symbol-function 'neomoon-state-flush) #'ignore))
      (should (equal (neomoon-focus-role) "mechanic"))
      (let ((neomoon-roles nil)) (should (equal (neomoon-focus-role) "manager")))
      (neomoon-focus-set "tally" "a")
      (should (equal (neomoon-focus) '((role . "tally") (id . "a"))))
      (should (equal (neomoon-focus-role) "tally"))
      (neomoon-ui-set "focus" '((role . "tally") (pinned . t)))
      (neomoon-focus-set "mechanic")
      (should (equal (neomoon-focus-role) "tally")))))

;; the one writer
(ert-deftest neomoon-init-turns-file-locks-off-first ()
  "The slots write the same files: a lock the other one holds is a question nobody answers at the start."
  (with-temp-buffer
    (insert-file-contents (expand-file-name "init.el" (file-name-directory (locate-library "neomoon-core.el"))))
    (should (equal (read (current-buffer)) '(setq create-lockfiles nil)))))

(ert-deftest neomoon-file-write-is-atomic-and-applies-modes ()
  (let* ((dir (make-temp-file "nmw" t)) (file (expand-file-name "a/b/x.txt" dir)))
    (neomoon-file-write file "héllo" #o600)
    (should (equal (neomoon-source-text file) "héllo"))
    (should (= (file-modes file) #o600))
    (should (= (file-modes (file-name-directory file)) #o700))
    (should (equal (directory-files (file-name-directory file) nil "\\`[^.]") '("x.txt")))
    ;; an error leaves the old content and no temporary file
    (should-error (neomoon-file-write file 42))
    (should (equal (neomoon-source-text file) "héllo"))
    (should (equal (directory-files (file-name-directory file) nil "\\`[^.]") '("x.txt")))
    (neomoon-file-write file "\300\301" nil 'no-conversion)
    (should (= (file-attribute-size (file-attributes file)) 2))))

;; both slots save the same document at once: neither takes the other's temporary file (12-26)
(ert-deftest neomoon-file-write-bears-a-second-writer ()
  (let* ((dir (make-temp-file "nmw" t)) (file (expand-file-name "x.txt" dir))
         (rename (symbol-function 'rename-file)) other)
    (cl-letf (((symbol-function 'rename-file)
               (lambda (&rest args)
                 (unless other (setq other t) (neomoon-file-write file "theirs"))
                 (apply rename args))))
      (neomoon-file-write file "ours"))
    (should (equal (neomoon-source-text file) "ours"))
    (should (equal (directory-files dir nil "\\`[^.]") '("x.txt")))))

(provide 'neomoon-core-test)
;;; neomoon-core-test.el ends here
