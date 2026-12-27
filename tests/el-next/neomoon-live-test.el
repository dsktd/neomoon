;;; neomoon-live-test.el --- live reload, the heal, the profiler and the inspector -*- lexical-binding: t -*-

(require 'ert)
(require 'neomoon-live)
(require 'neomoon-link)
(require 'neomoon)


;;;; Live reload

(defvar neomoon-reload-test--loads nil "The features loaded, newest first.")

(defun neomoon-reload-test--write (dir name body)
  "Write DIR/NAME.el whose code is BODY and that records its own load."
  (write-region (format ";;; %s.el -*- lexical-binding: t -*-\n%s\n(push '%s neomoon-reload-test--loads)\n(provide '%s)\n"
                        name body name name)
                nil (expand-file-name (concat name ".el") dir)))

(defmacro neomoon-reload-test--with (&rest body)
  "Run BODY with `neomoon-dir' a temporary tree of three files, bound as `dir'.
neomoon-rlt-a requires neomoon-rlt-b, which requires neomoon-rlt-c."
  (declare (indent 0))
  `(let* ((dir (file-name-as-directory (make-temp-file "nmreload" t))) (neomoon-dir dir)
          (neomoon-reload--stamps (make-hash-table :test #'equal)) (neomoon-reload-test--loads nil)
          (neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
          (neomoon-view--live nil) (neomoon-reload-functions nil))
     (unwind-protect
         (progn (neomoon-reload-test--write dir "neomoon-rlt-a" "(require 'neomoon-rlt-b)")
                (neomoon-reload-test--write dir "neomoon-rlt-b" "(require 'neomoon-rlt-c)")
                (neomoon-reload-test--write dir "neomoon-rlt-c" "")
                ,@body)
       (delete-directory dir t))))

(ert-deftest neomoon-reload-loads-dependencies-first ()
  (neomoon-reload-test--with
    (should (equal (mapcar #'file-name-base (neomoon-reload-order (neomoon-reload-files)))
                   '("neomoon-rlt-c" "neomoon-rlt-b" "neomoon-rlt-a")))))

(ert-deftest neomoon-reload-takes-the-files-and-requires-of-both-prefixes ()
  (neomoon-reload-test--with
    (neomoon-reload-test--write dir "neomoon-rlt-d" "(require 'neomoon-rlt-a)")
    (neomoon-reload-test--write dir "other-rlt" "")
    (should-not (member "other-rlt.el" (mapcar #'file-name-nondirectory (neomoon-reload-files))))
    (should (equal (mapcar #'file-name-base (neomoon-reload-order (neomoon-reload-files)))
                   '("neomoon-rlt-c" "neomoon-rlt-b" "neomoon-rlt-a" "neomoon-rlt-d")))))

(ert-deftest neomoon-reload-only-what-changed ()
  (neomoon-reload-test--with
    (let ((r (neomoon-reload)))
      (should (equal (alist-get 'files r) '("neomoon-rlt-c.el" "neomoon-rlt-b.el" "neomoon-rlt-a.el")))
      (should (equal (neomoon-get "ui/reload" 'state) "done"))
      ;; the session daemon's stage gate reads this JSON
      (should (equal (gethash "verify" (json-parse-string (substring (neomoon-api-call '("live" "result")) 3))) "ok")))
    (should-not (neomoon-reload-changed))
    (set-file-times (expand-file-name "neomoon-rlt-b.el" dir) (time-add nil 10))
    (should (equal (neomoon-reload-changed) (list (expand-file-name "neomoon-rlt-b.el" dir))))
    (setq neomoon-reload-test--loads nil)
    (neomoon-reload)
    (should (equal neomoon-reload-test--loads '(neomoon-rlt-b)))))

(ert-deftest neomoon-reload-a-broken-file-does-not-stop-the-rest ()
  (neomoon-reload-test--with
    (write-region "(this is not closed" nil (expand-file-name "neomoon-rlt-b.el" dir))
    (neomoon-reload-test--write dir "neomoon-rlt-d" "")
    (let* ((seen nil) (neomoon-reload-functions (list (lambda (files) (setq seen files))))
           (r (cl-letf (((symbol-function 'display-warning) #'ignore)) (neomoon-reload))))
      ;; a requires the broken b, so it fails with it; c and d load
      (should (equal (alist-get 'files r) '("neomoon-rlt-c.el" "neomoon-rlt-d.el")))
      (should (equal (mapcar #'car (alist-get 'errors r)) '("neomoon-rlt-b.el" "neomoon-rlt-a.el")))
      (should (= (length seen) 4))
      (should (equal (neomoon-get "ui/reload") r))
      (should (equal (gethash "verify" (json-parse-string (substring (neomoon-api-call '("live" "result")) 3))) "errors"))
      ;; the files that failed stay changed until they load
      (should (equal (neomoon-reload-changed) (mapcar (lambda (f) (expand-file-name f dir))
                                                 '("neomoon-rlt-a.el" "neomoon-rlt-b.el")))))))


(ert-deftest neomoon-reload-repeats-the-setup ()
  "A reload runs `neomoon-setup' again, so a promoted start-time fix takes effect live (12-12)."
  (require 'neomoon)
  (let ((gc-cons-threshold 800000))
    (run-hook-with-args 'neomoon-reload-functions nil)
    (should (= gc-cons-threshold (* 64 1024 1024)))))

(ert-deftest neomoon-good-apply-refuses-live-code ()
  "Only a slot on the good checkout takes a promote live; live code goes through the dev slot (12-12)."
  (let ((neomoon-dir (make-temp-file "neomoon-live" t)))
    (should-not (neomoon-reload-stable-p)))
  (let* ((root (make-temp-file "neomoon-svc" t)) (neomoon-dir (expand-file-name "editor/good/container/emacs-next/" root)))
    (make-directory neomoon-dir t)
    (should (neomoon-reload-stable-p))))

(ert-deftest neomoon-reload-takes-the-package-file-itself ()
  "The package file (neomoon.el, today nm.el) is a file of the tree and its feature a dependency (12-12)."
  (neomoon-reload-test--with
    (neomoon-reload-test--write dir "neomoon" "(require 'neomoon-rlt-a)")
    (neomoon-reload-test--write dir "neomoon-rlt-e" "(require 'neomoon)")
    (should (equal (mapcar #'file-name-base (neomoon-reload-order (neomoon-reload-files)))
                   '("neomoon-rlt-c" "neomoon-rlt-b" "neomoon-rlt-a" "neomoon" "neomoon-rlt-e")))))


;;;; The compiled copy

(require 'neomoon-elc)

(defmacro neomoon-elc-test--with (&rest body)
  "Run BODY in the temporary tree of `neomoon-reload-test--with', loaded, with a slot directory of its own.
neomoon-rlt-c defines the function neomoon-rlt-f."
  (declare (indent 0))
  `(neomoon-reload-test--with
     (let ((process-environment (cons (concat "NEOMOON_SLOT_DIR=" dir "slot") process-environment))
           (neomoon-elc-tree nil) (neomoon-elc--pending nil) (neomoon-elc--proc nil) (load-path (cons dir load-path)))
       ;; the batch Emacs of the build loads these too, and has no list of loads
       (pcase-dolist (`(,name ,body) '(("neomoon-rlt-a" "(require 'neomoon-rlt-b)") ("neomoon-rlt-b" "(require 'neomoon-rlt-c)")
                                       ("neomoon-rlt-c" "(defun neomoon-rlt-f () 1)")))
         (neomoon-reload-test--write dir name (concat "(defvar neomoon-reload-test--loads nil)\n" body)))
       (neomoon-reload)
       (setq neomoon-reload-test--loads nil)
       ;; the reload tests load a file that requires one of these and count on the require failing
       (unwind-protect (progn ,@body)
         (setq features (seq-difference features '(neomoon-rlt-a neomoon-rlt-b neomoon-rlt-c)))))))

(defun neomoon-elc-test--wait ()
  "Wait until the build has ended and was taken in: its buffer is killed then."
  (with-timeout (120 (error "the build did not end"))
    (while (buffer-live-p (process-buffer neomoon-elc--proc)) (accept-process-output nil 0.1))))

(ert-deftest neomoon-elc-names-the-files-of-the-reload ()
  (should (equal (neomoon-elc-files) (neomoon-reload-files)))
  (neomoon-reload-test--with
    (should (equal (neomoon-elc-files) (neomoon-reload-files)))
    (let ((was (neomoon-elc-dir)))
      (should (equal (neomoon-elc-dir) was))
      (set-file-times (expand-file-name "neomoon-rlt-b.el" dir) (time-add nil 10))
      (should-not (equal (neomoon-elc-dir) was)))))

(ert-deftest neomoon-elc-builds-in-the-background-and-loads-what-ran-from-source ()
  (neomoon-elc-test--with
    (should (interpreted-function-p (symbol-function 'neomoon-rlt-f)))
    (let ((copy (neomoon-elc-dir)))
      (neomoon-elc-build (list (expand-file-name "neomoon-rlt-c.el" dir) (expand-file-name "neomoon-rlt-a.el" dir)))
      (should-not (file-exists-p copy))   ; nothing waits for the build
      (neomoon-elc-test--wait)
      ;; the whole tree is in the copy, and the two files of the reload were loaded from it
      (should (equal (directory-files copy nil "\\.elc\\'") '("neomoon-rlt-a.elc" "neomoon-rlt-b.elc" "neomoon-rlt-c.elc")))
      (should (equal (sort (copy-sequence neomoon-reload-test--loads) #'string<) '(neomoon-rlt-a neomoon-rlt-c)))
      (should (byte-code-function-p (symbol-function 'neomoon-rlt-f)))
      (should (equal (car load-path) copy))
      (should-not (directory-files (neomoon-elc-root) nil "\\.tmp\\'"))
      ;; a stale definition still leads the heal to the source
      (should (equal (neomoon-heal--stale-files "void-function" '(neomoon-rlt-f))
                     (list (expand-file-name "neomoon-rlt-c.el" dir))))
      ;; a start with these sources takes the copy and leaves nothing to build
      (let ((load-path (list dir)) (neomoon-elc--pending nil))
        (neomoon-elc-use dir)
        (should (equal load-path (list copy dir)))
        (should-not neomoon-elc--pending))
      ;; a start with other sources has none: everything is to be built
      (set-file-times (expand-file-name "neomoon-rlt-b.el" dir) (time-add nil 10))
      (let ((load-path (list copy dir)) (neomoon-elc--pending nil))
        (neomoon-elc-use dir)
        (should (equal load-path (list copy dir)))
        (should (eq neomoon-elc--pending t))))))

(ert-deftest neomoon-elc-a-file-that-does-not-compile-is-a-warning-and-no-copy ()
  (neomoon-elc-test--with
    (write-region "(defun neomoon-rlt-g (" nil (expand-file-name "neomoon-rlt-b.el" dir))
    (let ((copy (neomoon-elc-dir)) warned)
      (cl-letf (((symbol-function 'display-warning) (lambda (_type text &rest _) (push text warned))))
        (neomoon-elc-build)
        (neomoon-elc-test--wait))
      (should (string-match-p "runs from source" (car warned)))
      (should-not (file-exists-p copy))
      (should-not (file-exists-p (concat copy ".tmp")))
      (should-not neomoon-reload-test--loads))))


;;;; Heal

(defmacro neomoon-heal-test-with (&rest body)
  "Run BODY with a fresh error file, a fresh table and a recording emitter."
  (declare (indent 0))
  `(let* ((dir (make-temp-file "nmheal" t))
          (neomoon-heal-file (expand-file-name "errors.jsonl" dir))
          (neomoon-heal--seen (make-hash-table :test #'equal))
          (neomoon-heal--busy nil) (neomoon-heal--failures 0) (neomoon-heal--last-load nil)
          (neomoon-heal-signal-functions nil) (events nil) (neomoon-heal--patches nil)
          (neomoon-heal-emit-function (lambda (k d) (push (cons k d) events))))
     (unwind-protect (progn ,@body) (delete-directory dir t))))

(defun neomoon-heal-test-lines ()
  "The lines of the error file."
  (and (file-exists-p neomoon-heal-file)
       (split-string (with-temp-buffer (insert-file-contents neomoon-heal-file) (buffer-string))
                     "\n" t)))

(ert-deftest neomoon-heal-a-report-of-core-is-recorded-once-the-heal-listens ()
  (neomoon-heal-test-with
    (let ((neomoon-report-functions nil))
      (neomoon-report 'error "cmd" "nobody listens")
      (should-not (neomoon-heal-test-lines))
      (add-hook 'neomoon-report-functions #'neomoon-heal-report)
      (neomoon-report 'error "cmd" "heard" '(frame))
      (should (= (length (neomoon-heal-test-lines)) 1)))))

(ert-deftest neomoon-heal-one-signal-per-signature ()
  (neomoon-heal-test-with
    (let (hooked)
      (add-hook 'neomoon-heal-signal-functions (lambda (r) (push r hooked)))
      (dotimes (i 5) (neomoon-heal-report 'error "cmd" (format "boom %d at 0x%x" i i)))
      (should (= (length hooked) 1))
      (should (= (length events) 1))
      (should (equal (caar events) "error.new"))
      (should (= (length (neomoon-heal-test-lines)) 1))
      (should (= (plist-get (car (neomoon-heal-list)) :count) 5))
      (neomoon-heal-report 'error "cmd" "another")
      (should (= (length hooked) 2)))))

(ert-deftest neomoon-heal-user-input-is-not-an-error ()
  (should (neomoon-heal-user-input-p '(quit) ""))
  (should (neomoon-heal-user-input-p '(minibuffer-quit) nil))
  (should (neomoon-heal-user-input-p '(text-read-only) ""))
  (should (neomoon-heal-user-input-p '(error "Non-character input-event") "Error running timer"))
  (should (neomoon-heal-user-input-p '(beginning-of-buffer) ""))
  (should (neomoon-heal-user-input-p '(end-of-buffer) nil))
  (should (neomoon-heal-user-input-p '(beginning-of-line) ""))
  (should (neomoon-heal-user-input-p '(end-of-line) nil))
  (should (neomoon-heal-user-input-p '(user-error "Nope") ""))
  (should (neomoon-heal-user-input-p '(mark-inactive) nil))
  (should (neomoon-heal-user-input-p '(error "Kill ring is empty") ""))
  (should (neomoon-heal-user-input-p '(buffer-read-only) ""))
  (should-not (neomoon-heal-user-input-p '(user-error "Nope") "Error running timer"))
  (should-not (neomoon-heal-user-input-p '(error "Kill ring is empty") "Error running timer"))
  (should-not (neomoon-heal-user-input-p '(error "Other") ""))
  (should-not (neomoon-heal-user-input-p '(end-of-buffer) "Error running timer"))
  (should-not (neomoon-heal-user-input-p '(text-read-only) "Error running timer"))
  (should-not (neomoon-heal-user-input-p '(void-function foo) "")))

(ert-deftest neomoon-heal-command-error-skips-quit ()
  (neomoon-heal-test-with
    (let ((neomoon-heal--previous-error-function #'ignore))
      (neomoon-heal--command-error '(quit) "" nil)
      (should-not (neomoon-heal-test-lines))
      (neomoon-heal--command-error '(void-function foo) "" nil)
      (should (neomoon-heal-test-lines)))))

(ert-deftest neomoon-heal-errors-of-one-closure-are-one-signature ()
  (neomoon-heal-test-with
    (let ((neomoon-heal--previous-error-function #'ignore))
      (dotimes (i 5)
        ;; as in mouse.el: the same code with other cells, its place in the doc slot
        (let ((this-command (make-byte-code 0 "\300\207" (vector i) 1 '("mouse.elc" . 27856))))
          (neomoon-heal--command-error '(error "#<window 22> is not a valid window") "" nil)))
      (should (= (length (neomoon-heal-test-lines)) 1))
      (should (string-match-p "mouse\\.elc" (format "%s" (neomoon-heal-test-lines)))))))

(ert-deftest neomoon-heal-tenth-is-written-again ()
  (neomoon-heal-test-with
    (dotimes (_ 10) (neomoon-heal-report 'error "cmd" "same"))
    (should (= (length (neomoon-heal-test-lines)) 2))))

(ert-deftest neomoon-heal-detects-a-failed-job-warning ()
  (neomoon-heal-test-with
    (neomoon-heal-start)
    (unwind-protect
        (progn (display-warning 'neomoon-sched "job x failed" :error)
               (display-warning 'bytecomp "docstring" :error)
               (display-warning 'neomoon-sched "minor" :warning)
               (should (= (length (neomoon-heal-list)) 1)))
      (neomoon-heal-stop))))

(ert-deftest neomoon-heal-a-guarded-failure-is-recorded-with-its-frames ()
  "The warning of a view or a job that failed carries where: the record and the log line (#652)."
  (neomoon-heal-test-with
    (neomoon-heal-start)
    (unwind-protect
        (progn (neomoon-guard 'neomoon-view "*nm:x*" (lambda () (string-to-char nil)))
               (should (equal (car (plist-get (car (neomoon-heal-list)) :frames)) 'string-to-char))
               (should (string-search "\"frames\":[\"string-to-char\"" (car (neomoon-heal-test-lines)))))
      (neomoon-heal-stop))))

(ert-deftest neomoon-heal-ops-and-blocks-come-through-the-core-report ()
  (neomoon-heal-test-with
    (let ((neomoon-report-functions (list #'neomoon-heal-report)))
      (neomoon-op--report 'late '((op . "say") (text . "secret")))
      (neomoon-report 'unhandled 'link "bad"))
    (should (= (length (neomoon-heal-list)) 2))
    (should-not (string-match-p "secret" (car (neomoon-heal-test-lines))))))

(ert-deftest neomoon-heal-patch-only-its-target ()
  (neomoon-heal-test-with
    (let ((file (expand-file-name "p.el" dir)))
      (defun neomoon-patchtest-fn () 1)
      (with-temp-file file (insert "(defun neomoon-patchtest-fn () 2)\n"))
      (should (equal (neomoon-heal-patch-apply "p1" file "neomoon-patchtest-fn") "p1"))
      (should (= (neomoon-patchtest-fn) 2))
      (should (equal (neomoon-heal-patch-ids) '("p1")))
      (neomoon-heal-patch-undo "p1")
      (should (= (neomoon-patchtest-fn) 1))
      (with-temp-file file (insert "(defun neomoon-patchtest-fn () 2)\n(delete-file \"x\")\n"))
      (should-error (neomoon-heal-patch-apply "p2" file "neomoon-patchtest-fn") :type 'user-error)
      (should-error (neomoon-heal-patch-apply "p3" file "other-fn") :type 'user-error))))

(ert-deftest neomoon-heal-patch-takes-both-prefixes ()
  (neomoon-heal-test-with
    (let ((file (expand-file-name "p.el" dir)))
      (defun neomoon-patchtest-fn () 1)
      (with-temp-file file (insert "(defun neomoon-patchtest-fn () 2)\n"))
      (should (equal (neomoon-heal-patch-apply "n1" file "neomoon-patchtest-fn") "n1"))
      (should (= (neomoon-patchtest-fn) 2))
      (neomoon-heal-patch-undo "n1")
      (with-temp-file file (insert "(defun xm-heal-test-fn () 2)\n"))
      (should-error (neomoon-heal-patch-apply "n2" file "xm-heal-test-fn") :type 'user-error))))

(ert-deftest neomoon-heal-injected-error-signal-patch-reload ()
  "An error in a function of the tree is one signal, then a patch, then a reload."
  (neomoon-heal-test-with
    (let ((neomoon-reload--stamps (make-hash-table :test #'equal))
          (file (expand-file-name "neomoon-inj.el" dir)) (neomoon-dir (file-name-as-directory dir)))
      (with-temp-file file (insert "(defun neomoon-inj () (error \"injected\"))\n(provide 'neomoon-inj)\n"))
      (neomoon-reload (list file))
      (should-error (neomoon-inj))
      (neomoon-heal-report 'error "neomoon-inj" "injected" '(neomoon-inj))
      (neomoon-heal-report 'error "neomoon-inj" "injected" '(neomoon-inj))
      (should (= (length (neomoon-heal-test-lines)) 1))
      (let ((patch (expand-file-name "patch.el" dir)))
        (with-temp-file patch (insert "(defun neomoon-inj () 'guarded)\n"))
        (neomoon-heal-patch-apply "i1" patch "neomoon-inj")
        (should (eq (neomoon-inj) 'guarded)))
      (with-temp-file file (insert "(defun neomoon-inj () 'fixed)\n(provide 'neomoon-inj)\n"))
      (set-file-times file (time-add (current-time) 5))
      (should (equal (alist-get 'files (neomoon-reload (list file))) '("neomoon-inj.el")))
      (should (eq (neomoon-inj) 'fixed)))))

(ert-deftest neomoon-reload-order-puts-requires-first ()
  (let* ((dir (make-temp-file "nmord" t))
         (a (expand-file-name "neomoon-a.el" dir)) (b (expand-file-name "neomoon-b.el" dir)))
    (unwind-protect
        (progn (with-temp-file a (insert "(require 'neomoon-b)\n"))
               (with-temp-file b (insert "(provide 'neomoon-b)\n"))
               (should (equal (neomoon-reload-order (list a b)) (list b a)))
               (should (equal (neomoon-reload-order (list b a)) (list b a))))
      (delete-directory dir t))))

(ert-deftest neomoon-reload-marks-views-dirty ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
        (neomoon-state--subs nil) (neomoon-reload--stamps (make-hash-table :test #'equal)))
    (neomoon-defview rl-test :reads '(nil) :nodes (lambda (_) (list (cons 'a (format "%s" (neomoon-get "k")))))
      :draw (lambda (d _) d))
    (neomoon-state-load "k" "1")
    (let ((buf (neomoon-view-open 'rl-test)))
      (unwind-protect
          (progn (with-current-buffer buf (setq neomoon-view--dirty nil))
                 (neomoon-redraw)
                 (should (buffer-live-p buf)))
        (kill-buffer buf)))))


(defvar neomoon-heal-test--sent nil "The stall texts sent.")

(defmacro neomoon-heal-test-stalls (active &rest body)
  "Run BODY with stall sends collected; the value is their texts in order."
  (declare (indent 1))
  `(let ((neomoon-heal-test--sent nil) (neomoon-heal--stall-gaps nil) (neomoon-heal--stall-alarmed 0)
         (neomoon-sched-slowest nil)
         (neomoon-heal-stall-send-function (lambda (text) (push text neomoon-heal-test--sent))))
     (neomoon-heal-test-with
       (cl-letf (((symbol-function 'neomoon-heal--active-p) (lambda () ,active))
                 ((symbol-function 'neomoon-profile-start) (lambda (_) "profiling")))
         ,@body))
     (nreverse neomoon-heal-test--sent)))

(ert-deftest neomoon-heal-stall-long-gap-asks-the-mechanic-once ()
  (let ((sent (neomoon-heal-test-stalls t
                (setq neomoon-sched-slowest '("neomoon-state-flush" 1.5))
                (neomoon-heal--stall 1000.0 4.2)
                (neomoon-heal--stall 1100.0 3.0))))
    (should (= 1 (length sent)))
    (should (string-prefix-p "stall: 4.2s at " (car sent)))
    (should (string-match-p "(1 in the last minute); slowest run: neomoon-state-flush 1.5s; top: none, profiler on for 60 s (profile report); log "
                            (car sent)))))

;; 12-24: the alarm named a small file source, whose run held a 3 s flush of other changes.
(ert-deftest neomoon-heal-stall-names-the-slow-part-of-a-flush ()
  (let* ((neomoon-sched-slowest nil) (neomoon-state-flush-hook nil) (now 0.0) (slow (lambda (_) (cl-incf now 3.0)))
         (sub (neomoon-subscribe '("heal-test") slow)))
    (unwind-protect
        (cl-letf (((symbol-function 'float-time) (lambda (&rest _) now)))
          (neomoon-sched--run "source small"
                              (lambda () (cl-incf now 0.2) (neomoon-state-load "heal-test" 1) (neomoon-state-flush)))
          (should (equal neomoon-sched-slowest '("(subscriber heal-test)" 3.0)))
          (setq neomoon-sched-slowest nil neomoon-state-flush-hook (list (lambda () (cl-incf now 0.1))))
          (neomoon-sched--run "a slow job" (lambda () (cl-incf now 2.0) (neomoon-state-flush)))
          (should (equal (car neomoon-sched-slowest) "a slow job")))
      (neomoon-unsubscribe sub))))

(ert-deftest neomoon-heal-stall-burst-and-idle-slot ()
  (should-not (neomoon-heal-test-stalls t
                (neomoon-heal--stall 1000.0 0.6) (neomoon-heal--stall 1070.0 0.6)
                (neomoon-heal--stall 1140.0 0.6)))
  (should (= 1 (length (neomoon-heal-test-stalls t
                         (neomoon-heal--stall 1000.0 0.6) (neomoon-heal--stall 1010.0 0.6)
                         (neomoon-heal--stall 1020.0 0.6)))))
  (should-not (neomoon-heal-test-stalls nil (neomoon-heal--stall 1000.0 30.0))))

(ert-deftest neomoon-heal-stall-tick-measures-lateness ()
  (let ((neomoon-heal--on t) (neomoon-heal--stall-last nil) (seen nil))
    (cl-letf (((symbol-function 'neomoon-heal--stall) (lambda (_n gap) (push gap seen)))
              ((symbol-function 'neomoon-defer) #'ignore))
      (let ((now (float-time)))
        (setq neomoon-heal--stall-last (- now neomoon-heal-stall-period 3.0))
        (neomoon-heal--tick)
        (should (= 1 (length seen)))
        (should (< (abs (- (car seen) 3.0)) 0.5))
        (neomoon-heal--tick)
        (should (= 1 (length seen)))))))

(ert-deftest neomoon-heal-stall-tick-ignores-a-host-suspend ()
  (let ((neomoon-heal--on t) (neomoon-heal--suspends 4) (seen nil))
    (cl-letf (((symbol-function 'neomoon-heal--stall) (lambda (_n gap) (push gap seen)))
              ((symbol-function 'neomoon-defer) #'ignore)
              ((symbol-function 'neomoon-source-text) (lambda (_f) "5\n")))
      (setq neomoon-heal--stall-last (- (float-time) neomoon-heal-stall-period 2000.0))
      (neomoon-heal--tick)
      (should-not seen)
      (setq neomoon-heal--stall-last (- (float-time) neomoon-heal-stall-period 3.0))
      (neomoon-heal--tick)
      (should (= 1 (length seen))))))

(ert-deftest neomoon-heal-active-slot-follows-the-last-send ()
  (let* ((root (make-temp-file "slots" t)) (slot nil)
         (process-environment (copy-sequence process-environment))
         (file (lambda (rel) (expand-file-name rel root)))
         (ids '("a" "b"))
         (active (lambda () (seq-filter (lambda (s) (setq slot s) (neomoon-heal--active-p)) ids))))
    (unwind-protect
        (cl-letf (((symbol-function 'neomoon-slot) (lambda () slot))
                  ((symbol-function 'neomoon-service-file) file))
          (dolist (d '("editor" "claude-neomacs" "claude-neomacs-b")) (make-directory (funcall file d)))
          (should (equal (funcall active) '("a")))
          (write-region "b\n" nil (funcall file "editor/use"))
          (should (equal (funcall active) '("b")))
          ;; a send outranks the file, and the later one wins
          (write-region "{}" nil (funcall file "claude-neomacs/ops.jsonl"))
          (set-file-times (funcall file "claude-neomacs/ops.jsonl") 1000)
          (should (equal (funcall active) '("a")))
          (write-region "{}" nil (funcall file "claude-neomacs-b/ops.jsonl"))
          (set-file-times (funcall file "claude-neomacs-b/ops.jsonl") 2000)
          (delete-file (funcall file "editor/use"))
          (should (equal (funcall active) '("b")))
          ;; a third slot: its sends count like the others'
          (write-region (concat "{\"slots\":[{\"name\":\"stable\",\"id\":\"a\"},{\"name\":\"dev\",\"id\":\"b\"},"
                                "{\"name\":\"scratch\",\"id\":\"scratch\"}]}")
                        nil (funcall file "screen.json"))
          (setenv "NEOMOON_SCREEN_JSON" (funcall file "screen.json"))
          (make-directory (funcall file "claude-neomacs-scratch"))
          (write-region "{}" nil (funcall file "claude-neomacs-scratch/ops.jsonl"))
          (set-file-times (funcall file "claude-neomacs-scratch/ops.jsonl") 3000)
          (setq ids '("a" "b" "scratch"))
          (should (equal (funcall active) '("scratch")))
          (setq slot nil)
          (should (neomoon-heal--active-p)))
      (delete-directory root t))))

(ert-deftest neomoon-heal-slot-tag-names-the-slot ()
  (cl-letf (((symbol-function 'neomoon-slot-name) (lambda () "dev"))
            ((symbol-function 'neomoon-heal--active-p) (lambda () t)))
    (should (equal (substring-no-properties (neomoon-heal--slot-tag)) " DEV ")))
  (cl-letf (((symbol-function 'neomoon-slot-name) (lambda () "stable"))
            ((symbol-function 'neomoon-heal--active-p) (lambda () nil)))
    (should (equal (substring-no-properties (neomoon-heal--slot-tag)) " STABLE ")))
  (cl-letf (((symbol-function 'neomoon-slot-name) #'ignore))
    (should-not (neomoon-heal--slot-tag))))

(ert-deftest neomoon-heal-stall-names-the-top-stack-while-profiling ()
  (let ((sent (neomoon-heal-test-stalls t
                (cl-letf (((symbol-function 'neomoon-profile-top) (lambda (&rest _) "neomoon-slow < neomoon-state-flush (7 samples)")))
                  (neomoon-heal--stall 1000.0 4.2)))))
    (should (string-match-p "top: neomoon-slow < neomoon-state-flush (7 samples); log " (car sent)))))


(ert-deftest neomoon-heal-an-error-that-was-mended-is-neither-reported-nor-shown ()
  (let ((neomoon-heal-mend-functions (list (lambda (data _) (eq (car data) 'mended)))) reported shown)
    (cl-letf (((symbol-function 'neomoon-heal-report) (lambda (&rest _) (setq reported t))))
      (let ((neomoon-heal--previous-error-function (lambda (&rest _) (setq shown t))))
        (neomoon-heal--command-error '(mended) "" nil)
        (should-not (or reported shown))
        (neomoon-heal--command-error '(void-function foo) "" nil)
        (should (and reported shown))))))


;;;; Profiler

(defun neomoon-profile-test--burn (secs)
  "Spend SECS of CPU in a function the profile can name."
  (let ((end (+ (float-time) secs)) (n 0))
    (while (< (float-time) end) (setq n (1+ n)))
    n))

(ert-deftest neomoon-profile-top-is-nil-unless-profiling ()
  (let ((neomoon-profile--report nil))
    (should-not (neomoon-profile-top))))

(ert-deftest neomoon-profile-names-the-function-that-ran ()
  (let ((neomoon-profile--report nil) (neomoon-profile--base nil))
    (neomoon-profile-start 60)
    (unwind-protect
        (progn (should (neomoon-profile-running-p))
               (should-error (neomoon-profile-start 5) :type 'neomoon-api-error)
               (neomoon-profile-test--burn 0.5)
               (should (string-match-p "neomoon-profile-test--burn" (neomoon-profile-top)))
               (neomoon-profile-mark)
               (should-not (neomoon-profile-top)))
      (neomoon-sched-cancel 'neomoon-profile)
      (neomoon-profile--finish 60 (current-time)))
    (should (stringp neomoon-profile--report))
    (should (string-match-p "neomoon-profile-test--burn" neomoon-profile--report))
    (should-not (neomoon-profile-top))
    (should (equal "no profile yet" (let ((neomoon-profile--report nil))
                                      (funcall (plist-get (alist-get "profile report" neomoon-api-entries nil nil #'equal)
                                                          :handler)))))))


;;;; Inspector

(defmacro neomoon-inspect-test--with (&rest body)
  "Run BODY with two documents loaded and the inspector drawn and shown.
Its :every is off: these test what a flush draws, not when."
  `(let* ((every (get 'inspect 'neomoon-view-every))
          (neomoon-state--docs (make-hash-table :test #'equal))
         (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil)
         (neomoon-inspect--open (make-hash-table :test #'equal)))
     (neomoon-state-load "a" '((stream . ((text . "hello") (tool . "")))
                          (blocks . (((id . "x") (text . "t0")) ((id . "y") (text . "t1"))))))
     (neomoon-state-load "b" '((n . 1)))
     (neomoon-state-flush)
     (put 'inspect 'neomoon-view-every nil)
     (unwind-protect
         (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) t))
                   ((symbol-function 'pop-to-buffer) #'ignore))
           (neomoon-state-inspect)
           ,@body)
       (put 'inspect 'neomoon-view-every every)
       (kill-buffer "*nm:inspect*"))))

(defun neomoon-inspect-test--text ()
  (with-current-buffer "*nm:inspect*" (substring-no-properties (buffer-string))))

(ert-deftest neomoon-inspect-draws-documents-as-a-tree ()
  (neomoon-inspect-test--with
   (let ((text (neomoon-inspect-test--text)))
     (should (string-match-p "^▾ a$" text))
     (should (string-match-p "^  ▸ stream (2)$" text))
     (should (string-match-p "^▾ b$" text))
     (should (string-match-p "^  n: 1$" text)))))

(ert-deftest neomoon-inspect-toggle-opens-and-folds ()
  (neomoon-inspect-test--with
   (with-current-buffer "*nm:inspect*"
     (goto-char (point-min)) (search-forward "stream")
     (neomoon-inspect-toggle)
     (should (string-match-p "^    text: \"hello\"$" (neomoon-inspect-test--text)))
     (goto-char (point-min)) (search-forward "▾ stream")
     (neomoon-inspect-toggle)
     (should-not (string-match-p "hello" (neomoon-inspect-test--text))))))

(ert-deftest neomoon-inspect-redraws-only-the-changed-line ()
  (neomoon-inspect-test--with
   (with-current-buffer "*nm:inspect*"
     (goto-char (point-min)) (search-forward "stream") (neomoon-inspect-toggle))
   (neomoon-state-apply "a" 'append '("stream" "text") " world")
   (neomoon-state-flush)
   (should (equal (with-current-buffer "*nm:inspect*" neomoon-view-drawn) '(("a" stream text))))
   (should (string-match-p "hello world" (neomoon-inspect-test--text)))))

(ert-deftest neomoon-inspect-adds-a-document-and-an-array-element ()
  (neomoon-inspect-test--with
   (neomoon-state-load "c" '((k . "v")))
   (neomoon-state-flush)
   (should (string-match-p "^▾ c$" (neomoon-inspect-test--text)))
   (with-current-buffer "*nm:inspect*"
     (goto-char (point-min)) (search-forward "blocks") (neomoon-inspect-toggle))
   (neomoon-state-apply "a" 'add '("blocks") '((id . "z")))
   (neomoon-state-flush)
   (should (string-match-p "^    ▸ 2 (1)$" (neomoon-inspect-test--text)))))

(ert-deftest neomoon-inspect-hidden-buffer-waits-and-draws-when-shown ()
  (neomoon-inspect-test--with
   (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) nil)))
     (neomoon-state-apply "b" 'set '("n") 2)
     (neomoon-state-flush)
     (should (string-match-p "n: 1" (neomoon-inspect-test--text)))
     (with-current-buffer "*nm:inspect*" (should neomoon-view--dirty)))
   (with-current-buffer "*nm:inspect*" (neomoon-view--shown nil))
   (should (string-match-p "n: 2" (neomoon-inspect-test--text)))))

(ert-deftest neomoon-start-follows-the-configured-roles ()
  (let (seen (neomoon-roles '("r1" "r2")))
    (cl-letf (((symbol-function 'neomoon-shim-connect) (lambda (r &rest _) (push r seen))))
      (neomoon-start))
    ;; then the documents of `session docs' the desktop follows through the link
    (should (equal (nreverse seen) (append '("r1" "r2") (neomoon-source-relayed-docs))))))

(ert-deftest neomoon-inspect-draws-the-real-bad-draft-and-a-failing-view-never-fails-open ()
  (neomoon-inspect-test--with
   ;; the laptop's real ui/draft: pairs keyed by strings, text as the cdr
   (neomoon-state-load "ui/draft" '(("manager" . "fix these issues") ("r" . "")))
   (neomoon-state-flush)
   (should (string-match-p "fix these issues" (neomoon-inspect-test--text)))
   (kill-buffer "*nm:inspect*")
   (cl-letf (((symbol-function 'neomoon-view-render)
              (lambda (&rest _) (signal 'wrong-type-argument '(listp "")))))
     (neomoon-state-inspect)
     (should (get-buffer "*nm:inspect*")))))

(ert-deftest neomoon-api-buffer-open-splits-beside-once-and-goes-to-the-line ()
  (let ((file (make-temp-file "nmopen" nil ".txt" "one\ntwo\nthree\n")))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (should (string-prefix-p "ok\nnmopen" (neomoon-api-call (list "buffer" "open" "file" file "line" "3"))))
          (let ((win (get-buffer-window (get-file-buffer file))))
            (should win)
            (should (= (length (window-list)) 2))
            (should (= (with-current-buffer (window-buffer win) (line-number-at-pos (window-point win))) 3)))
          (neomoon-api-call (list "buffer" "open" "file" file))
          (should (= (length (window-list)) 2))
          (should (string-match-p "side is right or below"
                                  (neomoon-api-call (list "buffer" "open" "file" file "side" "up")))))
      (kill-buffer (get-file-buffer file))
      (delete-file file))))

(provide 'neomoon-live-test)
;;; neomoon-live-test.el ends here
