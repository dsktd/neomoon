;;; neomoon-trial-test.el --- a worktree's transcript beside today's -*- lexical-binding: t -*-

;; The worktree is this checkout, or a copy of it with one word changed.  Everything is compared
;; from outside: what the editor holds before a trial, while it is open and after it is removed.

(require 'ert)
(require 'cl-lib)
(require 'evil)
(require 'neomoon)
(require 'neomoon-test-stub)
(require 'neomoon-test-util)
(require 'neomoon-board)
(require 'neomoon-fences)
(require 'neomoon-inbox)
(require 'neomoon-transcript)
(require 'neomoon-talk)
(require 'neomoon-embed)
(require 'neomoon-trial)

(defconst neomoon-trial-test--here (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(defun neomoon-trial-test--editor ()
  "What the editor holds that a trial could change, as (NAME . VALUE)...
Functions, with their advice, and hooks of every symbol that is not the trial's,
but not generic functions: Emacs builds those again as they are called."
  (let ((state (list (cons 'views (mapcar (lambda (n) (list n (gethash n neomoon-view--defs) (copy-tree (neomoon-view-keymap n))))
                                          (seq-remove #'neomoon-trial--p (neomoon-view-names))))
                     (cons 'features (copy-sequence (seq-remove #'neomoon-trial--p features)))
                     (cons 'after-load (mapcar #'copy-sequence after-load-alist)))))
    (dolist (v '(neomoon-api-entries neomoon-apps--table neomoon-apps-points neomoon-keys--rows neomoon-source--defs neomoon-fx--binds
                 neomoon-fx--kinds-more neomoon-md-link-function neomoon-md-fence-function neomoon-md-image-function
                 neomoon-transcript-kinds neomoon-region-away abbrev-table-name-list global-map))
      (push (cons v (copy-tree (symbol-value v))) state))
    (mapatoms (lambda (s)
                (unless (neomoon-trial--p s)
                  (when (and (fboundp s) (not (get s 'cl--generic))) (push (cons (list 'function s) (symbol-function s)) state))
                  (when (get s 'custom-group) (push (cons (list 'group s) (copy-sequence (get s 'custom-group))) state))
                  (when (and (default-boundp s) (string-match-p "-\\(?:hook\\|functions?\\)\\'" (symbol-name s)))
                    (push (cons (list 'hook s) (copy-tree (default-value s))) state)))))
    state))

(defun neomoon-trial-test--changed (before)
  "The names of what is not as in BEFORE, leaving out what Emacs autoloaded since."
  (let ((now (make-hash-table :test #'equal)))
    (pcase-dolist (`(,k . ,v) (neomoon-trial-test--editor)) (puthash k v now))
    (cl-loop for (k . v) in before
             unless (or (equal v (gethash k now)) (autoloadp v)) collect k)))

(defun neomoon-trial-test--names ()
  "The names of a trial that Emacs knows."
  (let (out) (mapatoms (lambda (s) (when (neomoon-trial--p s) (push s out)))) out))

(defmacro neomoon-trial-test--with (&rest body)
  "Run BODY with the transcript of r in the main window, written to in the chat; SAID gets what is sent."
  (declare (indent 0))
  `(let ((neomoon-root (make-temp-file "nmtrial" t)) (neomoon-state--docs (make-hash-table :test #'equal))
         (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-region--defaults nil)
         (neomoon-region-away nil) (neomoon-region--hidden nil) (neomoon-embed-on t) (neomoon-roles '("r")) said)
     (unwind-protect
         (cl-letf (((symbol-function 'neomoon-shim-send) (lambda (&rest _) "o"))
                   ((symbol-function 'neomoon-op-say) (lambda (role text &rest _) (push (cons role text) said))))
           (save-window-excursion
             (neomoon-state-load "session/r"
                                 '((session (state . "idle")) (turns ((id . "t1") (started . 1) (state . "done")))
                                   (blocks ((id . "u0") (turn . "t1") (type . "user") (text . "do the thing"))
                                           ((id . "a1") (turn . "t1") (type . "text") (text . "It is [done](https://example.org).")))))
             (neomoon-region-apply 'focus)
             (neomoon-talk--start)
             (neomoon-region-default 'main (lambda () (neomoon-transcript-open "r")))
             (neomoon-region-update)
             (neomoon-embed--start)
             ,@body))
       (neomoon-trial-remove)
       (dolist (b '("*nm:compose r*" "*nm:transcript r*"))
         (when (get-buffer b) (let ((kill-buffer-hook nil)) (kill-buffer b))))
       (neomoon-sched-cancel '(neomoon-talk-compose "r"))
       (delete-directory neomoon-root t))))

(defun neomoon-trial-test--text (buffer) (with-current-buffer buffer (buffer-substring-no-properties (point-min) (point-max))))

(ert-deftest neomoon-trial-today-is-untouched-and-nothing-stays ()
  "Loading, loading again and removing change nothing that is today's, and leave no name behind."
  (neomoon-trial-test--with
    (let ((before (neomoon-trial-test--editor)) (windows (length (window-list))))
      (neomoon-trial-load (cons neomoon-trial-test--here 'transcript))
      ;; evil's commands have the trial's wrapper too while it is there, and the flush its reader
      (should-not (seq-difference (neomoon-trial-test--changed before)
                                  '((function evil-delete) (function evil-change) (function evil-upcase) (function evil-downcase)
                                    (function evil-paste-after) (function evil-paste-before)
                                    (hook neomoon-state-flush-hook) (hook after-make-frame-functions))))
      (neomoon-trial-reload)
      (should (get-buffer "*nm:trial-transcript r*"))
      (neomoon-trial-remove)
      (should-not (neomoon-trial-test--changed before))
      (should-not (neomoon-trial-test--names))
      (should-not (get-buffer "*nm:trial-transcript r*"))
      (should-not (seq-some #'neomoon-trial--p (hash-table-keys neomoon-sched--pending)))
      (should-not (seq-some #'neomoon-trial--p (buffer-local-value 'after-change-functions (get-buffer "*nm:compose r*"))))
      (should (= windows (length (window-list)))))))

(ert-deftest neomoon-trial-both-draw-the-session ()
  "The two show the same session, in two windows, each with its own code."
  (let ((dir (make-temp-file "nmtree" t)))
    (unwind-protect
        (neomoon-trial-test--with
          (let ((apps (expand-file-name "container/emacs-next/apps/" dir)))
            (make-directory apps t)
            (dolist (f (directory-files (expand-file-name "container/emacs-next/apps" neomoon-trial-test--here) t "neomoon-\\(transcript\\|embed\\).*\\.el\\'"))
              (neomoon-file-write (expand-file-name (file-name-nondirectory f) apps)
                                  (string-replace "\"You\"" "\"Changed\"" (neomoon-source-text f)))))
          (neomoon-trial-load (cons dir 'transcript))
          (let ((today (neomoon-trial-test--text "*nm:transcript r*")) (trial (neomoon-trial-test--text "*nm:trial-transcript r*")))
            (should (and (get-buffer-window "*nm:transcript r*") (get-buffer-window "*nm:trial-transcript r*")))
            (dolist (text (list today trial)) (should (string-search "do the thing" text)) (should (string-search "It is done" text)))
            ;; the speaker is in the margin, a property of the text
            (should (string-search "Changed" (prin1-to-string (with-current-buffer "*nm:trial-transcript r*" (buffer-string)))))
            (should-not (string-search "Changed" (prin1-to-string (with-current-buffer "*nm:transcript r*" (buffer-string))))))
          ;; a delta reaches both
          (neomoon-state-apply "session/r" 'append '("blocks" "1" "text") " And more.")
          (neomoon-state-flush)
          (dolist (b '("*nm:transcript r*" "*nm:trial-transcript r*")) (should (string-search "And more." (neomoon-trial-test--text b)))))
      (delete-directory dir t))))

(ert-deftest neomoon-trial-the-box-is-its-own-and-sends-once ()
  "The trial's box is its own node on the one draft: typed there it is sent once, and a draft outlives the trial."
  (neomoon-trial-test--with
    (with-current-buffer "*nm:compose r*" (insert "a draft"))
    (neomoon-trial-load (cons neomoon-trial-test--here 'transcript))
    (let ((texts (lambda () (list (with-current-buffer "*nm:trial-transcript r*" (funcall (intern-soft "trial-neomoon-embed--text")))
                                  (with-current-buffer "*nm:transcript r*" (neomoon-embed--text))
                                  (neomoon-trial-test--text "*nm:compose r*")))))
      (should (equal (funcall texts) '("a draft" "a draft" "a draft")))
      (select-window (get-buffer-window "*nm:trial-transcript r*"))
      (set-buffer (window-buffer))
      (goto-char (cdr (funcall (intern-soft "trial-neomoon-embed--bounds"))))
      (funcall (intern-soft "trial-neomoon-embed--track"))
      (should (eq (current-local-map) (symbol-value (intern-soft "trial-neomoon-embed-map"))))
      (should-not (buffer-local-value 'neomoon-embed--active (get-buffer "*nm:transcript r*")))
      (insert " more")
      (should (equal (funcall texts) '("a draft more" "a draft more" "a draft more")))
      (execute-kbd-macro (kbd "C-c C-c"))
      (should (equal said '(("r" . "a draft more"))))
      (should (equal (funcall texts) '("" "" "")))
      (insert "kept")
      (neomoon-trial-remove)
      (should (equal (neomoon-trial-test--text "*nm:compose r*") "kept"))
      (should (equal (with-current-buffer "*nm:transcript r*" (neomoon-embed--text)) "kept"))
      (should (equal (length said) 1)))))

(ert-deftest neomoon-trial-refuses ()
  "Not on the stable slot; and a file that does not read leaves nothing defined."
  (cl-letf (((symbol-function 'neomoon-reload-stable-p) #'always))
    (should-error (neomoon-trial-load (cons neomoon-trial-test--here 'transcript)) :type 'user-error))
  (let ((dir (make-temp-file "nmtree" t)))
    (unwind-protect
        (progn
          (neomoon-file-write (expand-file-name "container/emacs-next/apps/neomoon-transcript.el" dir) "(defun neomoon-transcript-open (")
          (should-error (neomoon-trial-load (cons dir 'transcript)) :type 'user-error)
          (should-not (neomoon-trial-test--names)))
      (delete-directory dir t))))

(provide 'neomoon-trial-test)
;;; neomoon-trial-test.el ends here
