;;; neomoon-edit-test.el --- code editing: on and off, the minibuffer, code buffers, Neomoon's own views -*- lexical-binding: t -*-

(require 'ert)
(require 'cl-lib)
(require 'evil)
(require 'neomoon-test-util)
(require 'neomoon-talk)
(require 'neomoon-transcript)
(require 'neomoon-board)
(require 'neomoon-edit)

(defvar vertico--index) (defvar vertico--candidates)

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

(ert-deftest neomoon-edit-the-setting-acts-at-once-and-is-off-by-default ()
  (should-not (eval (car (get 'neomoon-edit 'standard-value)) t))
  (let ((neomoon--started t) (neomoon-edit nil) (user-emacs-directory (make-temp-file "edit" t)))
    (unwind-protect
        (progn (neomoon-edit--set-on 'neomoon-edit t) (should neomoon-edit--on)
               (neomoon-edit--set-on 'neomoon-edit nil) (should-not neomoon-edit--on))
      (neomoon-edit--stop))))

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

(ert-deftest neomoon-edit-an-unsafe-file-local-variable-is-dropped-without-a-question ()
  (neomoon-edit-test--on
    (cl-letf (((symbol-function 'hack-local-variables-confirm) (lambda (&rest _) (ert-fail "asked"))))
      (neomoon-edit-test--file "a.py" (concat "x = 1\n# Local " "Variables:\n# eval: (setq neomoon-edit-test--ran t)\n# compile-command: \"rm\"\n# fill-column: 90\n# End:\n")
        (should-not (boundp 'neomoon-edit-test--ran))
        (should (eql fill-column 90))))))


;;;; Neomoon's own views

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

(ert-deftest neomoon-edit-the-leader-has-its-rows-only-while-on ()
  (let ((neomoon-preset-leader-functions '(neomoon-edit--leader)))
    (should-not (neomoon-preset--leader-suffixes nil))
    (neomoon-edit-test--on (should (length= (neomoon-preset--leader-suffixes nil) (length (neomoon-edit--leader)))))))

(provide 'neomoon-edit-test)
;;; neomoon-edit-test.el ends here
