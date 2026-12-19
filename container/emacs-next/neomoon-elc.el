;;; neomoon-elc.el --- The tree byte-compiled, in a directory beside the slot -*- lexical-binding: t -*-

;;; Commentary:

;; The tree is never compiled where it lies: the tests and the batch tools
;; load it with -L and would take a stale .elc for the source.  The compiled
;; copy is one directory per state of the sources, `neomoon-elc-dir', made
;; whole by a batch Emacs in the background and renamed into place, so a
;; directory that exists is complete.  The daemon's init puts it first on
;; `load-path' when it is there (`neomoon-elc-use'); when it is not, and after
;; a live reload, the sources run at once and their compiled copy is loaded
;; when it is built (`neomoon-elc-build').  A copy that cannot be built is a
;; warning, and the sources stay (P4).  This file needs nothing of the tree
;; when it loads: the init loads it first.

;;; Code:

(defvar neomoon-elc-tree nil
  "The directory of the sources, as the daemon's init names it.
It is nil without that init: the sources are then `neomoon-dir'.")

(defvar neomoon-elc--pending nil
  "The files that run from source until their compiled copy is built.
The value t is all of them.")

(defvar neomoon-elc--proc nil "The batch Emacs that builds a copy, while one runs.")

(defvar neomoon-dir)
(defvar neomoon-reload-functions)
(declare-function neomoon-idle "neomoon-core")
(declare-function neomoon-proc-run "neomoon-core")
(declare-function neomoon-reload-order "neomoon-live")
(declare-function neomoon-redraw "neomoon-live")

(defun neomoon-elc-root ()
  "The directory that holds the compiled copies: the slot's, else Emacs's own."
  (file-name-as-directory
   (expand-file-name "tree-elc" (or (getenv "NEOMOON_SLOT_DIR") user-emacs-directory))))

(defun neomoon-elc-files ()
  "Every .el file of the tree, apps included.
They are the files `neomoon-reload-files' names."
  (let* ((dir (or neomoon-elc-tree neomoon-dir)) (apps (expand-file-name "apps" dir))
         (re "\\`\\(?:nm\\|neomoon\\)\\(?:-[^.]*\\)?\\.el\\'"))
    (append (directory-files dir t re) (and (file-directory-p apps) (directory-files apps t re)))))

(defun neomoon-elc-dir ()
  "The directory of the copy compiled from the sources as they are now.
Its name is a hash of this Emacs build, the packages and every file's name, size
and time: a macro of one file changes the code of another, so one changed
file is a new copy of all."
  (expand-file-name
   (secure-hash 'sha1 (format "%S" (list emacs-version invocation-directory (getenv "NEOMOON_SITE_LISP")
                                         (mapcar (lambda (f)
                                                   (let ((a (file-attributes f)))
                                                     (list f (file-attribute-size a)
                                                           (file-attribute-modification-time a))))
                                                 (neomoon-elc-files)))))
   (neomoon-elc-root)))

(defun neomoon-elc--first (dir)
  "Put DIR first on `load-path' and take every other copy off it."
  (let ((root (neomoon-elc-root)))
    (ignore-errors (set-file-times dir)) ; the copy in use is the newest: the last to be dropped
    (setq load-path (cons dir (seq-remove (lambda (d) (string-prefix-p root (expand-file-name d))) load-path)))))

(defun neomoon-elc-use (tree)
  "Name TREE as the sources and put their compiled copy first on `load-path'.
Without a copy every file runs from source until `neomoon-elc-build' has one."
  (setq neomoon-elc-tree (file-name-as-directory tree))
  (let ((dir (neomoon-elc-dir)))
    (if (file-directory-p dir) (neomoon-elc--first dir) (setq neomoon-elc--pending t))))

(defun neomoon-elc-batch (dest files)
  "In a batch Emacs: byte-compile FILES into DEST, each beside a source link.
The link is how a definition's file leads back to the source.  The first
file that fails ends it, with one line that says why."
  (require 'bytecomp)
  (dolist (f files)
    (let ((byte-compile-dest-file-function
           (lambda (_) (expand-file-name (concat (file-name-nondirectory f) "c") dest))))
      (unless (eq t (condition-case err (byte-compile-file f) (error (message "%s" (error-message-string err)))))
        (message "neomoon-elc: %s does not compile" f)
        (kill-emacs 1))
      (make-symbolic-link f (expand-file-name (file-name-nondirectory f) dest) t))))

(defun neomoon-elc--swap (dir)
  "Load from DIR the compiled copy of each loaded file that runs from source."
  (let ((files (seq-filter (lambda (f) (featurep (intern (file-name-base f))))
                           (if (eq neomoon-elc--pending t) (neomoon-elc-files)
                             (delete-dups neomoon-elc--pending)))))
    (neomoon-elc--first dir)
    (setq neomoon-elc--pending nil)
    (when files
      (dolist (f (neomoon-reload-order files))
        (condition-case err (load (expand-file-name (concat (file-name-nondirectory f) "c") dir) nil t t)
          (error (display-warning 'neomoon-elc (format "%s, compiled: %s" f (error-message-string err)) :error))))
      (neomoon-redraw)
      ;; what a reload runs after its loads, less the build this is the end of
      (let ((neomoon-reload-functions (remq #'neomoon-elc-build neomoon-reload-functions)))
        (run-hook-with-args 'neomoon-reload-functions files)))))

(defun neomoon-elc--built (dir code out)
  "The batch Emacs that compiled into DIR.tmp ended with CODE and the output OUT."
  (let ((tmp (concat dir ".tmp")))
    (cond ((not (equal dir (neomoon-elc-dir))) (delete-directory tmp t)) ; the sources moved on: their reload builds
          ((not (eql code 0))
           (delete-directory tmp t)
           (display-warning 'neomoon-elc (format "The tree is not compiled (%s) and runs from source, slower:\n%s"
                                                 code (substring out (max 0 (- (length out) 600))))))
          (t (rename-file tmp dir)
             (neomoon-elc--swap dir)
             ;; the two newest stay: the one in use and the one before it
             (dolist (old (nthcdr 2 (sort (directory-files (neomoon-elc-root) t "\\`[^.]") #'file-newer-than-file-p)))
               (delete-directory old t))))))

(defun neomoon-elc-build (&optional files)
  "Have the compiled copy of the sources as they are now, then load it over FILES.
FILES are the ones a reload just loaded from source (this is one of
`neomoon-reload-functions').  A copy that exists is loaded at once; else a
batch Emacs, this daemon's own binary with its `load-path', compiles the
whole tree in the background, and a build of older sources is stopped."
  (unless (eq neomoon-elc--pending t) (setq neomoon-elc--pending (append files neomoon-elc--pending)))
  (let* ((dir (neomoon-elc-dir)) (tmp (concat dir ".tmp")) (root (neomoon-elc-root))
         (tree (or neomoon-elc-tree neomoon-dir)))
    (cond ((file-directory-p dir) (neomoon-elc--swap dir))
          ((and (process-live-p neomoon-elc--proc) (equal dir (process-get neomoon-elc--proc 'dir))))
          (t (when (process-live-p neomoon-elc--proc) (delete-process neomoon-elc--proc))
             (delete-directory tmp t)
             (make-directory tmp t)
             (setq neomoon-elc--proc
                   (neomoon-proc-run
                    (list "nice" "-n" "19" (expand-file-name invocation-name invocation-directory) "-Q" "--batch"
                          "--eval"
                          (format "(setq load-path '%S)"
                                  (append (list (directory-file-name tree) (expand-file-name "apps" tree))
                                          (seq-remove (lambda (d) (string-prefix-p root (expand-file-name d)))
                                                      load-path)))
                          "-l" "neomoon-elc"
                          "--eval" (format "(neomoon-elc-batch %S '%S)" tmp (neomoon-elc-files)))
                    (lambda (code out) (neomoon-elc--built dir code out)) 600))
             (when neomoon-elc--proc (process-put neomoon-elc--proc 'dir dir))))))

(defun neomoon-elc-start ()
  "After the daemon's start: have the copy built after every reload.
And now, once the editor is idle, when the start found none."
  (add-hook 'neomoon-reload-functions #'neomoon-elc-build t)
  (when neomoon-elc--pending (neomoon-idle #'neomoon-elc-build 'neomoon-elc)))

(provide 'neomoon-elc)
;;; neomoon-elc.el ends here
