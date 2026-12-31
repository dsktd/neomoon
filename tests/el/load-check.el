;;; load-check.el --- Does a running editor take the next tree, and does it start? -*- lexical-binding: t -*-

;; Loaded by bin/neomoon-promote into a batch editor of its own, before the init.el of a tree in a made-up home.
;; `load-check' with a command draws every view on the fixtures, has the command put the next tree in the place of
;; this one, reloads as the editor would and draws the same buffers again, which hold what the old code made.
;; Without one it looks at a fresh start: no error in it, and the views of the run before draw.

;;; Code:

(require 'cl-lib)

(defconst load-check--fixtures
  (expand-file-name "../el-next/fixtures/" (file-name-directory (or load-file-name buffer-file-name))))

(defvar load-check--errors nil "What went wrong, newest first.")

;; a file that does not load, an app that does not start and a subscriber that fails are warnings to the tree
(advice-add 'display-warning :before
            (lambda (type message &optional level &rest _)
              (when (eq level :error) (push (format "%s: %s" type message) load-check--errors))))

(defun load-check--json (file)
  "The fixture FILE, decoded as the replica holds it."
  (with-temp-buffer
    (insert-file-contents (expand-file-name file load-check--fixtures))
    (neomoon-state-decode (buffer-string))))

(defun load-check--draw (buf)
  "Draw BUF from nothing; the error's text, or nil."
  (condition-case err (with-current-buffer buf (neomoon-view-clear) nil)
    (error (format "%s: %s" (buffer-name buf) (error-message-string err)))))

(defun load-check--open ()
  "Open every view on the fixtures, once for each argument it takes; those that draw.
One that does not take an argument fails with it, which is no error."
  (let (load-check--errors)
    (dolist (doc (load-check--json "board/state.json")) (neomoon-state-load (symbol-name (car doc)) (cdr doc)))
    (neomoon-state-load "session/edits" (load-check--json "edits.state.json"))
    (neomoon-state-load "session/toolrows" (load-check--json "toolrows.state.json"))
    (cl-loop for name in (neomoon-view-names) nconc
             (cl-loop for arg in '(nil "manager" "edits" "toolrows" "manager/toolu_a")
                      for buf = (ignore-errors (neomoon-view-open name arg))
                      if (and buf (null (load-check--draw buf))) collect buf
                      else do (when buf (kill-buffer buf))))))

(defun load-check--structs ()
  "The slots of every struct of the tree, by its name."
  (let (out)
    (mapatoms (lambda (s) (when (and (string-prefix-p "neomoon-" (symbol-name s)) (cl-struct-p (cl--find-class s)))
                            (push (cons s (mapcar #'car (cl-struct-slot-info s))) out))))
    out))

(defun load-check--reload (command)
  "Put the next tree here with COMMAND, reload and draw again; the names of the views."
  (let* ((views (load-check--open)) (names (mapcar #'buffer-name views)) (structs (load-check--structs)))
    (unless views (error "No view draws before the reload"))
    (unless (eql 0 (apply #'call-process (car command) nil nil nil (cdr command))) (error "The next tree is not here"))
    (setq load-check--errors nil) ; those of the old tree's start
    (neomoon-reload)
    (dolist (buf views) (when-let* ((why (load-check--draw buf))) (push why load-check--errors)))
    (pcase-dolist (`(,name . ,slots) structs)
      (unless (equal slots (mapcar #'car (cl-struct-slot-info name)))
        (push (format "%s: its slots changed, and a running editor holds old ones" name) load-check--errors)))
    names))

(defun load-check (&optional command)
  "Check the reload to the tree that COMMAND puts here, else this fresh start.
Print what went wrong and exit 1, or say how many views drew."
  (remove-hook 'neomoon-reload-functions 'neomoon-elc-build) ; nothing here lives to use a compiled copy
  (let ((file (expand-file-name "~/views")) views)
    (condition-case err
        (if command (with-temp-file file (prin1 (setq views (load-check--reload command)) (current-buffer)))
          (setq views (mapcar #'buffer-name (load-check--open)))
          (dolist (name (with-temp-buffer (insert-file-contents file) (read (current-buffer))))
            (unless (or (member name views)
                        (not (neomoon-view-defined-p (intern (car (split-string (string-trim name "\\*nm:" "\\*")))))))
              (push (format "%s: does not draw" name) load-check--errors))))
      (error (push (error-message-string err) load-check--errors)))
    (princ (concat (if load-check--errors (string-join (reverse load-check--errors) "\n") (format "%d views drew" (length views)))
                   "\n"))
    (kill-emacs (if load-check--errors 1 0))))

;;; load-check.el ends here
