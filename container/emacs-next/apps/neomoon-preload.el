;;; neomoon-preload.el --- Load the autoloaded libraries while idle -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; The first command that needs an autoloaded library stalls the editor while it loads.
;; After the start, one library is loaded per idle step instead, so that command is
;; instant.  The libraries are found in the data: every autoload in the obarray whose
;; file is under the site packages (NEOMOON_SITE_LISP) or this tree.  Emacs's and
;; Neomacs's own libraries are left alone (hundreds, some start processes or open windows).
;; A step that finds input pending waits for the next idle; a library that fails to load
;; is warned of once and skipped.  One app, so `neomoon-apps-disabled' switches it off,
;; and `neomoon-preload' does too.


;;;; Configuration:

;; `neomoon-preload': non-nil (the default) loads while idle.

;;; Code:

(require 'seq)
(require 'neomoon)

(defgroup neomoon-preload nil "Idle loading of autoloaded libraries." :group 'neomoon)

(defcustom neomoon-preload t
  "Whether the editor loads its autoloaded libraries while idle after the start."
  :type 'boolean :group 'neomoon-preload)

(defvar neomoon-preload--queue nil "The (LIBRARY . SYMBOL) pairs not loaded yet; SYMBOL autoloads LIBRARY.")
(defvar neomoon-preload--started nil "Non-nil once the queue was filled: a reload starts no second loader.")

(defun neomoon-preload--index ()
  "The library files on `load-path', by bare name; the first directory wins.
One listing per directory: `locate-library' probes every directory for
every name, which took seconds over the hundreds of autoloaded ones."
  (let ((index (make-hash-table :test #'equal))
        (suffix (concat (regexp-opt (get-load-suffixes)) "\\'")))
    (dolist (dir load-path index)
      (dolist (file (ignore-errors (directory-files (or dir default-directory) nil suffix t)))
        (let ((name (substring file 0 (string-match suffix file))))
          (unless (gethash name index)
            (puthash name (expand-file-name file dir) index)))))))

(defun neomoon-preload--collect ()
  "The autoloads defined now, one (LIBRARY . SYMBOL) per library.
Only libraries under the site packages or the tree, named by load path:
an absolute name (evil-collection's per-mode setups) is lazy on purpose
and would pull in whole modes nobody opened."
  ;; A prefix test, not `file-in-directory-p': the site packages are symlinks into
  ;; each package's own store path, and that one compares true names.
  (let ((roots (mapcar (lambda (d) (file-name-as-directory (expand-file-name d)))
                       (delq nil (list (getenv "NEOMOON_SITE_LISP") neomoon-dir))))
        (index (neomoon-preload--index)) (seen (make-hash-table :test #'equal)) out)
    (mapatoms
     (lambda (sym)
       (let ((def (and (fboundp sym) (symbol-function sym))))
         (when (and (autoloadp def) (stringp (cadr def)) (not (file-name-absolute-p (cadr def)))
                    (not (gethash (cadr def) seen)))
           (puthash (cadr def) t seen)
           ;; a name with a directory or a suffix in it is not in the index
           (let ((path (or (gethash (cadr def) index) (locate-library (cadr def)))))
             (when (and path (seq-some (lambda (r) (string-prefix-p r (expand-file-name path))) roots))
               (push (cons (cadr def) sym) out)))))))
    out))

(defun neomoon-preload--step ()
  "Load the next library still autoloaded, then queue the one after it.
The first step lists them.  With input pending the library waits
for the next idle."
  (unless neomoon-preload--started
    (setq neomoon-preload--started t
          neomoon-preload--queue (neomoon-preload--collect)))
  (when neomoon-preload--queue
    ;; An idle timer armed during the same idle period waits for the next one, so while
    ;; the user stays idle the next step is a short defer; once they type, an idle one.
    (if (or (input-pending-p) (not (current-idle-time)))
        (neomoon-idle #'neomoon-preload--step 'neomoon-preload)
      (pcase-let ((`(,name . ,sym) (pop neomoon-preload--queue)))
        (when (autoloadp (and (fboundp sym) (symbol-function sym)))
          (condition-case err (load name nil t)
            (error (display-warning 'neomoon-preload (format "%s: %s" name (error-message-string err)))))))
      (neomoon-defer #'neomoon-preload--step 0.1 'neomoon-preload))))

(defun neomoon-preload-start ()
  "Begin loading the autoloaded libraries while idle.
Nothing with `neomoon-preload' off."
  (when (and neomoon-preload (not neomoon-preload--started) (not noninteractive))
    (neomoon-idle #'neomoon-preload--step 'neomoon-preload)))

(neomoon-app neomoon-preload
  :points ((neomoon-start-hook . neomoon-preload-start)))

(provide 'neomoon-preload)
;;; neomoon-preload.el ends here
