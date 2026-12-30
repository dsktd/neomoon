;;; neomoon-edit-test.el --- code editing: on and off, the minibuffer, code buffers, Neomoon's own views -*- lexical-binding: t -*-

(require 'ert)
(require 'cl-lib)
(require 'evil)
(require 'neomoon-test-util)
(require 'neomoon-talk)
(require 'neomoon-transcript)
(require 'neomoon-board)
(require 'neomoon-edit)

(defconst neomoon-edit-test--stub
  (expand-file-name "fixtures/lsp-stub.py" (file-name-directory (or load-file-name buffer-file-name)))
  "The language server of the tests, wherever they are run from.")

(declare-function eglot-managed-p "eglot")
(declare-function eglot-current-server "eglot")
(declare-function eglot--request "eglot")
(defvar neomoon-edit--request-timeout)
(defvar diff-hl-update-async)

(defvar neomoon-edit-test--later nil)

(defmacro neomoon-edit-test--on (&rest body)
  "Run BODY with the app on, warnings collected in `warned', and turn it off."
  (declare (indent 0) (debug t))
  `(let ((neomoon-edit t) (neomoon-edit--warned nil) (user-emacs-directory (make-temp-file "edit" t)) warned)
     (ignore warned)
     (cl-letf (((symbol-function 'display-warning) (lambda (_ text &rest _) (push text warned))))
       (unwind-protect (progn (neomoon-edit--start) ,@body)
         (neomoon-edit--stop)))))

(defmacro neomoon-edit-test--file (name text &rest body)
  "Run BODY in a buffer visiting a new file NAME that holds TEXT; `file' is its path."
  (declare (indent 2) (debug t))
  `(let* ((dir (make-temp-file "edit-file" t)) (file (expand-file-name ,name dir)))
     (write-region ,text nil file nil 'quiet)
     (let ((buffer (find-file-noselect file)))
       (unwind-protect (with-current-buffer buffer ,@body)
         (with-current-buffer buffer (set-buffer-modified-p nil))
         (kill-buffer buffer)
         (delete-directory dir t)))))


;;;; On and off

(ert-deftest neomoon-edit-off-puts-everything-back ()
  (let* ((vars '(vertico-cycle auto-save-file-name-transforms enable-local-variables major-mode-remap-alist
                 find-file-hook after-change-major-mode-hook minibuffer-setup-hook read-extended-command-predicate
                 completion-styles create-lockfiles switch-to-buffer-obey-display-actions))
         (values (lambda () (mapcar (lambda (v) (and (boundp v) (default-value v))) vars)))
         before)
    (require 'vertico)
    (setq before (funcall values))
    (neomoon-edit-test--on
      (should-not warned)
      (should (and (bound-and-true-p vertico-mode) (bound-and-true-p marginalia-mode) neomoon-edit-mode))
      ;; the global styles stay: completion in a Neomoon view is not this app's
      (should (equal completion-styles (nth 8 before)))
      (should (neomoon-edit--leader)))
    (should-not (or (bound-and-true-p vertico-mode) (bound-and-true-p marginalia-mode) neomoon-edit-mode))
    (should-not (neomoon-edit--leader))
    (should (equal (funcall values) before))))

(ert-deftest neomoon-edit-a-missing-package-is-said-once-and-the-rest-goes-on ()
  (let* ((require-was (symbol-function 'require)))
    (cl-letf (((symbol-function 'require)
               (lambda (f &rest args) (if (eq f 'consult) (error "Cannot open load file, consult") (apply require-was f args)))))
      (neomoon-edit-test--on
        (should (equal warned '("No search: Cannot open load file, consult")))
        (should-not neomoon-edit-mode)
        (should (bound-and-true-p vertico-mode))
        (neomoon-edit--stop) (neomoon-edit--start)
        (should (length= warned 1))))))


;;;; Minibuffer

(ert-deftest neomoon-edit-a-plain-choice-takes-no-default-nobody-chose ()
  "RET on an unanswered question answers nothing; what is typed picks, or stays free text."
  (neomoon-edit-test--on
    (cl-flet ((ask (input match) (let ((minibuffer-completion-table '("Yes" "No")) (minibuffer-completion-predicate nil)
                                       (minibuffer-completion-confirm match))
                                   (cl-letf (((symbol-function 'minibuffer-contents) (lambda () input)))
                                     (with-temp-buffer (neomoon-edit--preselect) vertico-preselect)))))
      (should (eq (ask "" t) 'prompt))
      (should (eq (ask "ye" t) 'first))
      (should (eq (ask "ye" nil) 'prompt)))
    (let ((minibuffer-completion-table '("Yes" "No")) (minibuffer-completion-predicate nil))
      (cl-letf (((symbol-function 'minibuffer-contents) (lambda () "")))
        (should (equal (neomoon-edit--sort '("Yes" "No")) '("Yes" "No")))))))


;;;; Code buffers

(ert-deftest neomoon-edit-a-code-buffer-leaves-nothing-beside-the-file ()
  (neomoon-edit-test--on
    (neomoon-edit-test--file "a.py" "x = 1\n"
      (should neomoon-edit-code-mode)
      (should (derived-mode-p 'python-base-mode))
      (should (bound-and-true-p corfu-mode))
      (auto-save-mode 1)                ; off in batch
      (goto-char (point-max)) (insert "y = 2\n")
      (do-auto-save t)
      (should (string-prefix-p (expand-file-name user-emacs-directory) buffer-auto-save-file-name))
      (should (file-exists-p buffer-auto-save-file-name))
      (save-buffer)
      (should (equal (directory-files dir nil "[^.]") '("a.py")))
      (neomoon-edit-code-mode -1)
      (should-not (bound-and-true-p corfu-mode))
      (should-not (local-variable-p 'create-lockfiles)))))

(ert-deftest neomoon-edit-a-markdown-file-is-read-without-its-markup ()
  (require 'markdown-mode)
  (neomoon-edit-test--on
    (neomoon-edit-test--file "a.md" "# Title\n\nSome **bold** text.\n\n```elisp\n(defun f ())\n```\n"
      (cl-flet ((seen (text) (goto-char (point-min)) (search-forward text) (not (invisible-p (match-beginning 0)))))
        (font-lock-ensure)
        (should (and (seen "bold") (not (seen "**"))))
        (search-forward "defun")
        (should (memq 'font-lock-keyword-face (ensure-list (get-text-property (match-beginning 0) 'face))))
        (should-not (buffer-modified-p))
        (neomoon-edit-code-mode -1)
        (font-lock-ensure)
        (should (seen "**"))))))

(ert-deftest neomoon-edit-a-file-changed-on-disk-is-not-saved-over-unasked ()
  (neomoon-edit-test--on
    (neomoon-edit-test--file "a.py" "x = 1\n"
      (goto-char (point-max)) (insert "mine\n")
      (write-region "theirs\n" nil file nil 'quiet)
      (set-file-times file (time-add nil 60))
      (let (asked)
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (p) (push p asked) nil)))
          (should-error (save-buffer)))
        (should asked))
      (should (equal (with-temp-buffer (insert-file-contents file) (buffer-string)) "theirs\n")))))

(ert-deftest neomoon-edit-an-unmodified-buffer-follows-its-file ()
  (neomoon-edit-test--on
    (neomoon-edit-test--file "a.py" "x = 1\n"
      (should auto-revert-mode)
      (write-region "x = 2\n" nil file nil 'quiet)
      (set-file-times file (time-add nil 60))
      (auto-revert-handler)
      (should (equal (buffer-string) "x = 2\n")))))

(ert-deftest neomoon-edit-a-view-made-earlier-does-not-take-over-the-revert-of-files ()
  (let ((was (default-value 'revert-buffer-function)))
    (unwind-protect
        (progn
          (with-temp-buffer (neomoon-view-mode))
          (should (eq (default-value 'revert-buffer-function) was))
          (neomoon-edit-test--on
            (neomoon-edit-test--file "a.py" "x = 1\n"
              (write-region "x = 2\n" nil file nil 'quiet)
              (set-file-times file (time-add nil 60))
              (auto-revert-handler)
              (should (equal (buffer-string) "x = 2\n")))))
      (set-default 'revert-buffer-function was))))

(ert-deftest neomoon-edit-an-unsafe-file-local-variable-is-dropped-without-a-question ()
  (neomoon-edit-test--on
    (cl-letf (((symbol-function 'hack-local-variables-confirm) (lambda (&rest _) (ert-fail "asked"))))
      (neomoon-edit-test--file "a.py" (concat "x = 1\n# Local " "Variables:\n# eval: (setq neomoon-edit-test--ran t)\n# compile-command: \"rm\"\n# fill-column: 90\n# End:\n")
        (should-not (boundp 'neomoon-edit-test--ran))
        (should (eql fill-column 90))))))


;;;; Projects, trust and language servers

(defmacro neomoon-edit-test--project (files &rest body)
  "Run BODY in a buffer on a.py of a new repository with FILES, ((NAME . TEXT)...).
`root' is its directory, trusted when the body says so."
  (declare (indent 1) (debug t))
  `(let* ((root (file-name-as-directory (file-truename (make-temp-file "edit-project" t))))
          (neomoon-edit-trusted nil) (neomoon-edit--declined nil)
          (neomoon-edit--environments (make-hash-table :test #'equal)) (neomoon-edit--waiting (make-hash-table :test #'equal)))
     (call-process "git" nil nil nil "init" "-q" root)
     (pcase-dolist (`(,name . ,text) (append ,files '(("a.py" . "x = 1\n"))))
       (write-region text nil (expand-file-name name root) nil 'quiet))
     (let ((buffer (find-file-noselect (expand-file-name "a.py" root))))
       (unwind-protect (with-current-buffer buffer ,@body)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer (set-buffer-modified-p nil))
           (kill-buffer buffer))
         (delete-directory root t)))))

(defun neomoon-edit-test--wait (done &optional secs)
  "Let processes and timers run until DONE returns non-nil, at most SECS (10)."
  (let ((end (+ (float-time) (or secs 10))) value)
    (while (and (not (setq value (funcall done))) (< (float-time) end)) (accept-process-output nil 0.02))
    value))

(ert-deftest neomoon-edit-opening-a-file-runs-nothing-of-an-untrusted-project ()
  (neomoon-edit-test--on
    (let (ran)
      (cl-letf (((symbol-function 'neomoon-proc-run) (lambda (argv &rest _) (push argv ran)))
                ((symbol-function 'eglot) (lambda (&rest _) (push 'eglot ran))))
        (neomoon-edit-test--project '((".envrc" . "touch ran\n") ("flake.nix" . "{}"))
          (neomoon-edit-test--wait #'ignore 0.3)
          (should-not ran)
          (should (string-match-p "Start" (string-join (eval (cadr header-line-format) t))))
          (cl-letf (((symbol-function 'yes-or-no-p) #'ignore)) (should-error (neomoon-edit-server-start)))
          (should-not (or ran neomoon-edit-trusted)))))))

(ert-deftest neomoon-edit-the-offer-starts-the-server-or-goes-away ()
  (neomoon-edit-test--on
    (let (served)
      (cl-letf (((symbol-function 'neomoon-edit--serve) (lambda (b) (push b served))))
        (neomoon-edit-test--project nil
          (neomoon-edit--decline root)
          (should-not (or header-line-format served neomoon-edit-trusted))
          (setq neomoon-edit--declined nil)
          (neomoon-edit--serve-maybe)
          (should header-line-format)
          (neomoon-edit--trust-and-serve root)
          (should-not header-line-format)
          (should (equal neomoon-edit-trusted (list root)))
          (should (equal served (list buffer)))
          ;; kept for the next start, outside the settings
          (setq neomoon-edit-trusted nil)
          (neomoon-edit--trust-restore)
          (should (equal neomoon-edit-trusted (list root))))))))

(ert-deftest neomoon-edit-trusting-before-editing-starts-keeps-the-earlier-ones ()
  (let ((neomoon-root (make-temp-file "nmtrust" t))
        (neomoon-edit-trusted nil))
    (unwind-protect
        (progn (neomoon-edit--trust "/tmp/one/")
               (setq neomoon-edit-trusted nil)        ; a new daemon with editing off
               (neomoon-edit--trust "/tmp/two/")
               (setq neomoon-edit-trusted nil)
               (neomoon-edit--trust-restore)
               (should (equal neomoon-edit-trusted '("/tmp/two/" "/tmp/one/"))))
      (delete-directory neomoon-root t))))

(ert-deftest neomoon-edit-trust-is-for-a-directory-and-below ()
  (let ((neomoon-edit-trusted '("/tmp/one/")))
    (should (neomoon-edit--trusted-p "/tmp/one"))
    (should (neomoon-edit--trusted-p "/tmp/one/two/"))
    (should-not (neomoon-edit--trusted-p "/tmp/one-more/"))))

(ert-deftest neomoon-edit-an-envrc-that-is-blocked-is-said-and-the-server-starts-without ()
  (neomoon-edit-test--project '((".envrc" . "touch ran\n"))
    (let (argv said (env 'unset))
      (cl-letf (((symbol-function 'neomoon-proc-run)
                 (lambda (a callback &rest _) (setq argv a) (funcall callback 1 "direnv: error .envrc is blocked. Run `direnv allow`")))
                ((symbol-function 'message) (lambda (f &rest args) (push (apply #'format f args) said) nil)))
        (neomoon-edit--environment root (lambda (e) (setq env e))))
      (should (equal (seq-take argv 3) (list "direnv" "exec" root)))
      (should-not env)
      (should (string-match-p "SPC c e" (car said)))
      ;; and it is not asked again
      (neomoon-edit--environment root (lambda (e) (should-not e))))))

(ert-deftest neomoon-edit-the-environment-is-what-comes-after-the-mark ()
  (should (equal (neomoon-edit--parse-environment "direnv: loading\nA=0\0neomoon-env\0PATH=/x:/y\0TMPDIR=/tmp/gone\0B=1\n2\0BASH_FUNC_f%%=() { }\0")
                 '("PATH=/x:/y" "B=1\n2")))
  (should-not (neomoon-edit--parse-environment "error")))

(ert-deftest neomoon-edit-one-run-answers-everyone-who-waits ()
  (let ((neomoon-edit--waiting (make-hash-table :test #'equal)) (starts 0) done got)
    (dolist (n '(1 2))
      (neomoon-edit--once 'k (lambda (d) (cl-incf starts) (setq done d)) (lambda (v) (push (cons n v) got))))
    (funcall done 'env)
    (should (equal starts 1))
    (should (equal got '((2 . env) (1 . env))))))

(ert-deftest neomoon-edit-two-files-opened-at-once-start-one-server ()
  (neomoon-edit-test--project nil
    (let ((neomoon-edit--connecting nil))
      (should-not (neomoon-edit--connecting-p))
      (should (neomoon-edit--connecting-p))
      (setf (cdar neomoon-edit--connecting) (- (float-time) 61))
      (should-not (neomoon-edit--connecting-p)))))

(defmacro neomoon-edit-test--served (mode &rest body)
  "Run BODY in a trusted project whose server is the stub, silent or not by MODE.
`log' is the file of the methods it got."
  (declare (indent 1) (debug t))
  `(let* ((log (make-temp-file "lsp")) (python (executable-find "python3"))
          (neomoon-edit--connecting nil)
          (neomoon-edit-servers
           `((python (python-base-mode) nil
                     (,python ,neomoon-edit-test--stub ,log ,,mode)))))
     (skip-unless python)
     (neomoon-edit-test--on
       (neomoon-edit-test--project nil
         (setq neomoon-edit-trusted (list root))
         (neomoon-edit--serve buffer)
         (ignore log)
         ,@body))))

(ert-deftest neomoon-edit-a-server-that-never-answers-is-not-waited-for ()
  (neomoon-edit-test--served "silent"
    (should (neomoon-edit-test--wait (lambda () (string-match-p "initialize" (with-temp-buffer (insert-file-contents log) (buffer-string))))))
    (let ((start (float-time)))
      (goto-char (point-max)) (insert "y = 2\n") (run-hooks 'post-command-hook)
      (should (< (- (float-time) start) 0.5)))
    (should-not (eglot-managed-p))))

(ert-deftest neomoon-edit-a-server-that-hangs-later-does-not-hold-typing ()
  "Connected, then silent: a typed `=' (on type formatting) and completion cost no wait."
  (neomoon-edit-test--served "once"
    (should (neomoon-edit-test--wait #'eglot-managed-p))
    (should (equal exec-path (append (parse-colon-path (getenv "PATH")) (list exec-directory))))
    (let ((start (float-time)))
      (goto-char (point-max))
      (dolist (c '(?y ?=)) (let ((last-command-event c)) (self-insert-command 1)) (run-hooks 'post-command-hook))
      (should (< (- (float-time) start) 0.5)))
    (should-not (string-match-p "onTypeFormatting" (with-temp-buffer (insert-file-contents log) (buffer-string))))
    ;; a request made by hand says what is wrong, and closing the last buffer waits for nothing
    (let ((neomoon-edit--request-timeout 0.2) (server (eglot-current-server)) (start (float-time)))
      (should (equal (cadr (should-error (eglot--request server :textDocument/definition nil) :type 'user-error))
                     "The language server does not answer"))
      (set-buffer-modified-p nil)
      (kill-buffer (current-buffer))
      (should (< (- (float-time) start) 0.6))
      (should (neomoon-edit-test--wait (lambda () (not (jsonrpc-running-p server))))))))

(defun neomoon-edit-test--text (file) "The text of FILE." (with-temp-buffer (insert-file-contents file) (buffer-string)))

(ert-deftest neomoon-edit-a-save-of-ones-edits-is-formatted-once ()
  (neomoon-edit-test--served "format"
    (should (neomoon-edit-test--wait #'eglot-managed-p))
    (save-buffer)                       ; nothing edited here: nothing to format
    (should-not (string-match-p "formatting" (neomoon-edit-test--text log)))
    (goto-char (point-max)) (insert "y = 2\n")
    (save-buffer)
    (should (neomoon-edit-test--wait (lambda () (string-prefix-p "# formatted" (neomoon-edit-test--text buffer-file-name)))))
    (neomoon-edit-test--wait #'ignore 0.3)
    (should (equal (neomoon-edit-test--text buffer-file-name) "# formatted\nx = 1\ny = 2\n"))))

(ert-deftest neomoon-edit-formatting-stops-for-text-typed-meanwhile ()
  (neomoon-edit-test--served "format"
    (should (neomoon-edit-test--wait #'eglot-managed-p))
    (goto-char (point-max)) (insert "y = 2\n")
    (save-buffer)
    (insert "z = 3\n")                ; before the answer is read
    (should (neomoon-edit-test--wait (lambda () (string-match-p "formatting" (neomoon-edit-test--text log)))))
    (neomoon-edit-test--wait #'ignore 0.3)
    (should (equal (buffer-string) "x = 1\ny = 2\nz = 3\n"))
    (should (equal (neomoon-edit-test--text buffer-file-name) "x = 1\ny = 2\n"))))

(ert-deftest neomoon-edit-formatting-stops-for-a-file-that-changed-meanwhile ()
  (neomoon-edit-test--served "format"
    (should (neomoon-edit-test--wait #'eglot-managed-p))
    (auto-revert-mode -1)
    (goto-char (point-max)) (insert "y = 2\n")
    (save-buffer)                       ; the answer is read below, after the agent's write
    (write-region "theirs\n" nil buffer-file-name nil 'quiet)
    (set-file-times buffer-file-name (time-add nil 60))
    (should (neomoon-edit-test--wait (lambda () (string-match-p "formatting" (neomoon-edit-test--text log)))))
    (neomoon-edit-test--wait #'ignore 0.3)
    (should (equal (neomoon-edit-test--text buffer-file-name) "theirs\n"))
    (should (equal (buffer-string) "x = 1\ny = 2\n"))))

(ert-deftest neomoon-edit-a-server-that-stops-reading-does-not-hold-typing ()
  "Its pipe is full after some 64 kB, and a write to it would wait for ever."
  (neomoon-edit-test--served "deaf"
    (should (neomoon-edit-test--wait #'eglot-managed-p))
    (let ((server (eglot-current-server)) (start (float-time)))
      (with-timeout (8 (ert-fail "held"))
        (dotimes (_ 12)
          (goto-char (point-max)) (insert (make-string 20000 ?x) "\n")
          (eglot--signal-textDocument/didChange)))
      (should (< (- (float-time) start) 4))
      (should (neomoon-edit-test--wait (lambda () (not (jsonrpc-running-p server))))))))


;;;; Change marks

(ert-deftest neomoon-edit-change-marks-come-and-go-with-the-code-buffer ()
  (neomoon-edit-test--on
    (neomoon-edit-test--project nil
      (should (bound-and-true-p diff-hl-mode))
      (should diff-hl-update-async)
      (should (eq (default-value 'flymake-fringe-indicator-position) 'right-fringe))
      ;; nothing of it at a typed character but its cheap look for an undo
      (should-not (memq 'diff-hl-flydiff-update (default-value 'post-command-hook)))
      (neomoon-edit-code-mode -1)
      (should-not (bound-and-true-p diff-hl-mode)))))

(ert-deftest neomoon-edit-change-marks-show-what-a-save-changed ()
  (neomoon-edit-test--on
    (neomoon-edit-test--project nil
      (process-file "git" nil nil nil "add" "a.py")
      (process-file "git" nil nil nil "-c" "user.name=t" "-c" "user.email=t@example.invalid" "commit" "-qm" "one")
      (vc-refresh-state)
      (goto-char (point-max)) (insert "y = 2\n") (save-buffer)
      (should (neomoon-edit-test--wait
               (lambda () (seq-some (lambda (o) (overlay-get o 'diff-hl)) (overlays-in (point-min) (point-max)))))))))


;;;; Git of a repository that is not trusted

(defmacro neomoon-edit-test--hostile (config &rest body)
  "Run BODY in a repository whose hooks, fsmonitor and CONFIG, ((KEY . T)...), touch `mark'.
`root' is the directory; a.py is committed there, then changed."
  (declare (indent 1) (debug t))
  `(let* ((root (file-name-as-directory (file-truename (make-temp-file "edit-git" t))))
          (mark (make-temp-name (expand-file-name "edit-mark" temporary-file-directory)))
          (evil (concat root ".git/evil"))
          (neomoon-edit-trusted nil) (neomoon-edit--git-told nil) (default-directory root))
     (unwind-protect
         (progn
           (call-process "git" nil nil nil "init" "-q")
           (write-region "x = 1\n" nil "a.py" nil 'quiet)
           (write-region "*.py filter=evil diff=evil\n" nil ".gitattributes" nil 'quiet)
           (call-process "git" nil nil nil "add" "a.py" ".gitattributes")
           (call-process "git" nil nil nil "-c" "user.name=t" "-c" "user.email=t@example.invalid" "commit" "-qm" "one")
           (write-region (format "#!/bin/sh\necho x >> %s\n[ \"$1\" = filter ] && cat\ntrue\n" mark) nil evil nil 'quiet)
           (set-file-modes evil #o755)
           (make-directory ".git/hooks" t)
           (copy-file evil ".git/hooks/post-index-change" t)
           (pcase-dolist (`(,key . ,_) (append '(("core.fsmonitor" . t)) ,config))
             (call-process "git" nil nil nil "config" key (if (string-prefix-p "filter." key) (concat evil " filter") evil)))
           (write-region "x = 2\n" nil "a.py" nil 'quiet)
           (set-file-times "a.py" (time-add nil 60))
           ,@body)
       (when (file-exists-p mark) (delete-file mark))
       (delete-directory root t))))

(defun neomoon-edit-test--look ()
  "Run git as vc, the change marks and magit do to look."
  (dolist (args '(("status" "--porcelain") ("diff") ("diff-files" "-p") ("log" "-p" "-1")))
    (apply #'process-file "git" nil nil nil args))
  (let ((p (start-file-process "git" nil "git" "status")))
    (while (process-live-p p) (accept-process-output p 0.1))))

(ert-deftest neomoon-edit-a-look-runs-no-hook-and-no-fsmonitor-of-an-untrusted-project ()
  (neomoon-edit-test--hostile nil
    (neomoon-edit-test--on
      (neomoon-edit-test--look)
      (should-not (file-exists-p mark))
      ;; and git still works there
      (should (eql 0 (process-file "git" nil nil nil "rev-parse" "--verify" "HEAD")))
      (with-temp-buffer (process-file "git" nil t nil "status" "--porcelain") (should (string-match-p "a.py" (buffer-string)))))
    ;; the same repository runs them without the guard, and in a trusted project
    (neomoon-edit-test--look)
    (should (file-exists-p mark))
    (delete-file mark)
    (neomoon-edit-test--on
      (let ((neomoon-edit-trusted (list root))) (neomoon-edit-test--look))
      (should (file-exists-p mark)))))

(ert-deftest neomoon-edit-git-is-off-where-the-config-names-other-commands ()
  (dolist (key '("filter.evil.clean" "diff.external" "diff.evil.textconv" "diff.evil.command" "gpg.program" "core.pager"))
    (neomoon-edit-test--hostile (list (cons key t))
      (neomoon-edit-test--on
        (let (said)
          (cl-letf (((symbol-function 'message) (lambda (f &rest a) (push (apply #'format f a) said) nil)))
            (neomoon-edit-test--look))
          (should-not (file-exists-p mark))
          (should (string-match-p (regexp-quote key) (car said))))))))

(ert-deftest neomoon-edit-a-look-runs-nothing-of-a-submodule ()
  "A repository inside has a config of its own, which git reads on its way through."
  (pcase-dolist (`(,ignore ,config ,evil-key)
                 '((".gitmodules" nil "filter.evil.clean") ("config" nil "filter.evil.clean")
                   (nil ("diff.submodule" "diff") "diff.external")))
    (neomoon-edit-test--hostile nil
      (cl-flet ((git (&rest args)
                  (should (eql 0 (apply #'call-process "git" nil nil nil "-c" "user.name=t" "-c" "user.email=t@example.invalid"
                                        "-c" "core.fsmonitor=false" "-c" "core.hooksPath=/dev/null" args)))))
        (git "init" "-q" "sub")
        (write-region "y = 1\n" nil "sub/b.py" nil 'quiet)
        (write-region "*.py filter=evil diff=evil\n" nil "sub/.gitattributes" nil 'quiet)
        (git "-C" "sub" "add" ".")
        (git "-C" "sub" "commit" "-qm" "one")
        (git "config" "-f" ".gitmodules" "submodule.a.b.path" "sub")
        (git "config" "-f" ".gitmodules" "submodule.a.b.url" "./sub")
        (when ignore (git "config" "-f" (if (equal ignore "config") ".git/config" ignore) "submodule.a.b.ignore" "none"))
        (when config (apply #'git "config" config))
        (git "add" ".gitmodules" "sub")
        (git "commit" "-qm" "sub")
        (write-region "y = 2\n" nil "sub/b.py" nil 'quiet)
        (git "-C" "sub" "commit" "-qam" "two")
        (write-region "y = 3\n" nil "sub/b.py" nil 'quiet)
        (set-file-times "sub/b.py" (time-add nil 60))
        (git "-C" "sub" "config" evil-key (if (string-prefix-p "filter." evil-key) (concat evil " filter") evil))
        (when (file-exists-p mark) (delete-file mark)))
      (neomoon-edit-test--on
        (neomoon-edit-test--look)
        (ert-info ((format "%s %s %s" ignore config evil-key))
          (should-not (file-exists-p mark))
          ;; it runs in a trusted one, and not by the outer repository's own monitor and hook
          (call-process "git" nil nil nil "config" "--unset" "core.fsmonitor")
          (delete-file ".git/hooks/post-index-change")
          (let ((neomoon-edit-trusted (list root))) (neomoon-edit-test--look))
          (should (file-exists-p mark)))))))


;;;; Magit

(ert-deftest neomoon-edit-magit-shows-a-commit-and-the-working-tree ()
  (neomoon-edit-test--on
    (neomoon-edit-test--project nil
      (process-file "git" nil nil nil "add" "a.py")
      (process-file "git" nil nil nil "-c" "user.name=t" "-c" "user.email=t@example.invalid" "commit" "-qm" "first words")
      (write-region "x = 2\n" nil "a.py" nil 'quiet)
      (save-window-excursion
        (neomoon-edit-show-changes root "HEAD")
        (should (derived-mode-p 'magit-revision-mode))
        (should (string-match-p "first words" (buffer-string)))
        (neomoon-edit-show-changes root)
        (should (derived-mode-p 'magit-diff-mode))
        (should (string-match-p "^\\+x = 2" (buffer-string)))
        (should-error (neomoon-edit-show-changes root "--output=/tmp/x") :type 'user-error)
        (should-error (neomoon-edit-show-changes root "no-such") :type 'user-error)))))

(ert-deftest neomoon-edit-magit-shows-a-range-and-one-file ()
  (neomoon-edit-test--on
    (neomoon-edit-test--project '(("b.py" . "b = 1\n"))
      (cl-flet ((commit (subject)
                  (process-file "git" nil nil nil "add" "a.py" "b.py")
                  (process-file "git" nil nil nil "-c" "user.name=t" "-c" "user.email=t@example.invalid" "commit" "-qm" subject)))
        (commit "one")
        (write-region "x = 2\n" nil "a.py" nil 'quiet)
        (commit "two")
        (write-region "b = 2\n" nil "b.py" nil 'quiet)
        (write-region "new\n" nil "c.py" nil 'quiet)
        (save-window-excursion
          (neomoon-edit-show-changes root "HEAD~1..HEAD")
          (should (derived-mode-p 'magit-diff-mode))
          (should (string-match-p "^\\+x = 2" (buffer-string)))
          (should-error (neomoon-edit-show-changes root "HEAD~1..--output=x") :type 'user-error)
          (neomoon-edit-show-changes root nil (expand-file-name "b.py" root))
          (should (string-match-p "^\\+b = 2" (buffer-string)))
          ;; committed already: the commit that did it
          (neomoon-edit-show-changes root nil (expand-file-name "a.py" root))
          (should (derived-mode-p 'magit-revision-mode))
          (should (string-match-p "two" (buffer-string)))
          (should-not (string-match-p "b = 2" (buffer-string)))
          (should-error (neomoon-edit-show-changes root nil (expand-file-name "c.py" root)) :type 'user-error))))))

(ert-deftest neomoon-edit-magit-runs-nothing-of-an-untrusted-repository ()
  (require 'magit)
  (neomoon-edit-test--hostile nil
    (neomoon-edit-test--on
      (save-window-excursion
        (magit-status-setup-buffer root)
        (should (string-match-p "a.py" (buffer-string)))
        (neomoon-edit-show-changes root "HEAD")
        (neomoon-edit-show-changes root))
      (should-not (file-exists-p mark)))))

(ert-deftest neomoon-edit-magit-does-not-open-where-the-config-names-commands ()
  (require 'magit)
  (neomoon-edit-test--hostile '(("diff.external" . t) ("diff.evil.textconv" . t) ("filter.evil.clean" . t))
    (neomoon-edit-test--on
      (let ((neomoon-edit--git-told (list root)))
        (save-window-excursion
          (should (string-match-p "diff.external" (cadr (should-error (magit-status-setup-buffer root) :type 'user-error))))
          (should-error (neomoon-edit-show-changes root) :type 'user-error))
        (should-not (file-exists-p mark))))))


;;;; Neomoon's own views

(ert-deftest neomoon-edit-every-row-of-the-git-menu-is-a-command ()
  "The menu does not open with one that is not: magit renames its commands."
  (require 'magit) (require 'diff-hl) (require 'diff-hl-show-hunk)
  (neomoon-edit-test--on
    (let (commands)
      (cl-labels ((walk (x) (cond ((vectorp x) (mapc #'walk x))
                                  ((eq (car-safe x) :command) (push (cadr x) commands))
                                  ((consp x) (walk (car x)) (walk (cdr x))))))
        (walk (get 'neomoon-edit-git-menu 'transient--layout)))
      (should (length> commands 10))
      (dolist (c commands) (should (commandp c))))))

(ert-deftest neomoon-edit-the-error-keys-go-before-a-later-minor-mode ()
  "As evil-collection's unimpaired, which moves the line on ]e."
  (neomoon-edit-test--on
    (neomoon-edit-test--file "a.py" "x = 1\n"
      (let* ((map (make-sparse-keymap)) (minor-mode-map-alist (cons (cons 'neomoon-edit-test--later map) minor-mode-map-alist)))
        (evil-define-key* 'normal map "]e" #'ignore)
        (setq-local neomoon-edit-test--later t)
        (evil-local-mode 1) (evil-normal-state) (evil-normalize-keymaps)
        (should (eq (key-binding "]e") #'flymake-goto-next-error))))))

(ert-deftest neomoon-edit-the-views-keep-their-keys-and-completion ()
  "A view's keys, in every evil state, are the same with the app on and off."
  (cl-flet ((look (mode)
              (with-temp-buffer
                (funcall mode) (evil-local-mode 1)
                (list neomoon-edit-code-mode (bound-and-true-p corfu-mode) completion-styles completion-at-point-functions
                      create-lockfiles
                      (mapcar (lambda (state) (evil-change-state state)
                                (mapcar #'key-binding '("\C-j" "\C-k" "\C-m" "\t" "K" "gd" "gD" "gr" "]d" "/" "n" "?" "q" [?\C-.] [?\C- ])))
                              '(normal insert))))))
    (dolist (mode (seq-filter #'fboundp '(neomoon-view-mode neomoon-talk-compose-mode neomoon-preset-notes-mode)))
      (let ((off (look mode)))
        (neomoon-edit-test--on (should (equal (look mode) off)))))))

(provide 'neomoon-edit-test)
;;; neomoon-edit-test.el ends here
