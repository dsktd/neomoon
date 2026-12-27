;;; neomoon-test-util.el --- helpers the tests of the new tree share -*- lexical-binding: t -*-

(defvar neomoon-widget-space)
(setq neomoon-widget-space ?\s)   ; the tests name a button by its text as one types it

(defvar treesit-extra-load-path)
;; the grammars of tests/el/emacs.nix; the site file beside them, which knows them, is not read with -Q
(when-let* ((site (locate-library "site-start")))
  (add-to-list 'treesit-extra-load-path (expand-file-name "../../../lib" (file-name-directory site))))

(defun neomoon-test-visible (text)
  "TEXT as a reader sees it, as plain text a diff can show.
A `display' string replaces its text, a space spec is one space, invisible
text is dropped, trailing blanks at the very end are cut."
  (let ((pos 0) (end (length text)) out)
    (while (< pos end)
      (let* ((next (min (next-single-property-change pos 'display text end)
                        (next-single-property-change pos 'invisible text end)))
             (display (get-text-property pos 'display text)))
        (cond ((get-text-property pos 'invisible text))
              ((stringp display) (push display out))
              ((eq (car-safe display) 'space) (push " " out))
              (t (push (substring text pos next) out)))
        (setq pos next)))
    (replace-regexp-in-string " +\\'" "" (string-trim-right (substring-no-properties (apply #'concat (nreverse out)))))))

(defun neomoon-test-wire-index ()
  "Wire the apps of the index files the tests loaded, as `neomoon-apps-load' does at the start."
  (pcase-dolist (`(,name . ,props) (and (boundp 'neomoon-apps--table) (reverse neomoon-apps--table)))
    (when (memq (plist-get props :feature) neomoon-apps-index) (neomoon-apps--wire name props))))

(defun neomoon-test--hooks ()
  "Every hook and function variable of Neomoon with its value."
  (let (out)
    (mapatoms (lambda (s) (when (and (default-boundp s) (string-match-p "\\`neomoon-.*-\\(hook\\|functions?\\)\\'" (symbol-name s)))
                            (push (cons s (default-value s)) out))))
    out))

(defmacro neomoon-test-apps-put-back (&rest body)
  "Run BODY, which starts every app, then put the hooks and queued jobs back.
The test files share one Emacs: the apps would stay wired for the later ones."
  (declare (indent 0))
  `(let ((hooks (neomoon-test--hooks)) (jobs (hash-table-keys neomoon-sched--pending)))
     (unwind-protect (progn ,@body)
       (pcase-dolist (`(,hook . ,value) hooks) (set-default hook value))
       (dolist (job (hash-table-keys neomoon-sched--pending))
         (unless (member job jobs) (neomoon-sched-cancel job))))))

(defun neomoon-test-json (file)
  "The JSON FILE decoded the way the replica holds it."
  (require 'neomoon-link)
  (with-temp-buffer (insert-file-contents file) (neomoon-state-decode (buffer-string))))

(provide 'neomoon-test-util)
;;; neomoon-test-util.el ends here
