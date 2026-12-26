;;; neomoon-difft.el --- The changed tokens of a drawn diff, from difftastic -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: tools
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; A diff is drawn line by line first (neomoon-fences).  Once somebody opens it,
;; difftastic compares the two texts in the background and the tokens it calls
;; changed get a face, in place, over the line's own.  No difft, a language it
;; does not know, a parse error, a timeout or a large file leave the line diff
;; as it is.  Nothing runs for a diff nobody opened (P9).

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'neomoon-core)
(require 'neomoon-view)

(defface neomoon-difft-added '((t :inherit diff-refine-added))
  "A token that is new, on an added line." :group 'neomoon)
(defface neomoon-difft-removed '((t :inherit diff-refine-removed))
  "A token that is gone, on a removed line." :group 'neomoon)

(defvar neomoon-difft-command "difft" "The difftastic program.")
(defconst neomoon-difft-max 200000 "Texts with more characters are not compared.")
(defconst neomoon-difft-jobs 2 "Comparisons that may run at once.")
(defconst neomoon-difft-timeout 10 "Seconds a comparison may take.")

(defvar neomoon-difft--marks (make-hash-table :test #'equal)
  "By key: `run' while it is under way, `none', or a table of the marks,
\(PAIR SIDE LINE) to a list of (START . END) columns.")
(defvar neomoon-difft--offers (make-hash-table :test #'equal)
  "By key (a tool row's id): the function that gives its pairs.")
(defvar neomoon-difft--queue nil "The (KEY . PAIRS-FUNCTION) still to compare.")
(defvar neomoon-difft--running 0 "Comparisons in progress.")

;; A pair is a plist: :old and :new, the two texts compared; :name, the file's
;; name, which names the language; :line and :column, where the drawn fragment
;; starts in both; :old-lines and :new-lines, the fragment's lines as drawn.

(defun neomoon-difft--chars (line bytes)
  "How many characters of LINE the first BYTES bytes of its UTF-8 are."
  (let ((u (encode-coding-string line 'utf-8)))
    (length (decode-coding-string (substring u 0 (min bytes (length u))) 'utf-8))))

(defun neomoon-difft--trim (lhs rhs &optional plain)
  "The changes LHS and RHS of a line pair without the words both sides keep.
difftastic lists every word of a changed string or comment, and of a line it
compared as PLAIN text."
  (if (not (seq-every-p (lambda (c) (or plain (member (alist-get 'highlight c) '("string" "comment"))))
                        (append lhs rhs)))
      (list lhs rhs)
    (let ((same (lambda (a b) (equal (alist-get 'content a) (alist-get 'content b)))))
      (while (and lhs rhs (funcall same (car lhs) (car rhs))) (pop lhs) (pop rhs))
      (setq lhs (reverse lhs) rhs (reverse rhs))
      (while (and lhs rhs (funcall same (car lhs) (car rhs))) (pop lhs) (pop rhs))
      (list (reverse lhs) (reverse rhs)))))

(defun neomoon-difft--add (table index pair side entry changes)
  "Put CHANGES of difft's ENTRY, on SIDE of PAIR number INDEX, into TABLE."
  (when-let* ((n (alist-get 'line_number entry))
              (k (- n (plist-get pair :line)))
              ((>= k 0))
              (drawn (nth k (plist-get pair (if (eq side 'old) :old-lines :new-lines))))
              (full (nth n (split-string (plist-get pair (if (eq side 'old) :old :new)) "\n"))))
    (dolist (c changes)
      (unless (string-blank-p (alist-get 'content c))
        (let* ((skip (if (= k 0) (plist-get pair :column) 0))
               (at (lambda (b) (max 0 (min (length drawn) (- (neomoon-difft--chars full b) skip)))))
               (from (funcall at (alist-get 'start c))) (to (funcall at (alist-get 'end c))))
          (when (< from to) (push (cons from to) (gethash (list index side k) table))))))))

(defun neomoon-difft--read (table index pair output &optional plain)
  "Put the marks of difft's JSON OUTPUT for PAIR number INDEX into TABLE.
With PLAIN those of a comparison as text too."
  (when-let* ((at (string-match "^{" output))
              (json (ignore-errors (json-parse-string (substring output at) :object-type 'alist :array-type 'list)))
              ;; "Text": a language it does not know, or one that did not parse
              (text (if (string-prefix-p "Text" (or (alist-get 'language json) "Text")) 'text 'code))
              ((or plain (eq text 'code))))
    (dolist (chunk (alist-get 'chunks json))
      (dolist (entry chunk)
        (let ((lhs (alist-get 'lhs entry)) (rhs (alist-get 'rhs entry)))
          (pcase-let ((`(,old ,new) (if (and lhs rhs)
                                        (neomoon-difft--trim (alist-get 'changes lhs) (alist-get 'changes rhs) (eq text 'text))
                                      (list (alist-get 'changes lhs) (alist-get 'changes rhs)))))
            (neomoon-difft--add table index pair 'old lhs old)
            (neomoon-difft--add table index pair 'new rhs new)))))))

(defun neomoon-difft--run (pair callback)
  "Compare the texts of PAIR and call CALLBACK with difft's output, or nil."
  (if (> (max (length (plist-get pair :old)) (length (plist-get pair :new))) neomoon-difft-max)
      (funcall callback nil)
    (let* ((dir (make-temp-file "neomoon-difft" t))
           (name (file-name-nondirectory (plist-get pair :name)))
           (old (expand-file-name (concat "old/" name) dir))
           (new (expand-file-name (concat "new/" name) dir)))
      (neomoon-file-write old (plist-get pair :old) #o600)
      (neomoon-file-write new (plist-get pair :new) #o600)
      (let ((default-directory "/")
            (process-environment (cons "DFT_UNSTABLE=yes" process-environment)))
        (neomoon-proc-run (list neomoon-difft-command "--display" "json" "--graph-limit" "1000000" old new)
                          (lambda (code output)
                            (ignore-errors (delete-directory dir t))
                            (funcall callback (and (eq code 0) output)))
                          neomoon-difft-timeout)))))

(defun neomoon-difft-fragment (name old new)
  "The marks of the short text OLD against NEW, of a file called NAME.
A table as in `neomoon-difft--marks', for pair 0, or nil without difft.  It
waits for the answer, some 6 ms."
  (when (and (executable-find neomoon-difft-command) (< (+ (length old) (length new)) 4000))
    (let* ((dir (make-temp-file "neomoon-difft" t)) (table (make-hash-table :test #'equal)) (default-directory "/")
           (process-environment (append '("DFT_UNSTABLE=yes" "DFT_PARSE_ERROR_LIMIT=20") process-environment))   ; a fragment rarely parses whole
           (files (mapcar (lambda (side) (expand-file-name (concat side "/" (file-name-nondirectory name)) dir)) '("old" "new"))))
      (unwind-protect
          (progn
            (cl-mapc (lambda (file text) (neomoon-file-write file (concat text "\n") #o600)) files (list old new))
            (pcase (neomoon-proc-sync (append (list neomoon-difft-command "--display" "json") files) 1)
              (`(0 . ,output)
               (neomoon-difft--read table 0 (list :old old :new new :line 0 :column 0 :old-lines (split-string old "\n") :new-lines (split-string new "\n"))
                               output t)
               table)))
        (ignore-errors (delete-directory dir t))))))

(defun neomoon-difft--paint (&optional object)
  "Give the changed tokens of OBJECT's diff rows their face.
OBJECT is a string, or nil for the current buffer.  A row is found by the
property `neomoon-difft-row', (KEY PAIR SIDE LINE), on its marker character."
  (let ((pos (if object 0 (point-min))) (end (if object (length object) (point-max))))
    (while (< pos end)
      (when-let* ((row (get-text-property pos 'neomoon-difft-row object))
                  (table (gethash (car row) neomoon-difft--marks))
                  ((hash-table-p table)))
        (dolist (r (gethash (cdr row) table))
          (let ((from (+ pos 1 (car r))) (to (+ pos 1 (cdr r))))
            (when (<= to end)
              (add-face-text-property from to (if (eq (nth 2 row) 'old) 'neomoon-difft-removed 'neomoon-difft-added)
                                      nil object)))))
      (setq pos (next-single-property-change pos 'neomoon-difft-row object end)))))

(defun neomoon-difft-painted (text)
  "A copy of the diff TEXT with the marks known so far."
  (let ((copy (copy-sequence text)))
    (neomoon-difft--paint copy)
    copy))

(defun neomoon-difft--finish (key table)
  "Keep TABLE as the marks of KEY, paint the open views, take the next job."
  (cl-decf neomoon-difft--running)
  (puthash key (if (zerop (hash-table-count table)) 'none table) neomoon-difft--marks)
  (dolist (buf (neomoon-view-buffers))
    (with-current-buffer buf
      (with-silent-modifications (neomoon-difft--paint))))
  (neomoon-difft--pump))

(defun neomoon-difft--step (key table pairs index)
  "Compare PAIRS, number INDEX first, one after the other, into TABLE."
  (if (null pairs)
      (neomoon-difft--finish key table)
    (condition-case nil
        (neomoon-difft--run (car pairs)
                            (lambda (output)
                              (when output (neomoon-difft--read table index (car pairs) output))
                              (neomoon-difft--step key table (cdr pairs) (1+ index))))
      (error (neomoon-difft--finish key table)))))

(defun neomoon-difft--pump ()
  "Start queued comparisons while there is room."
  (while (and neomoon-difft--queue (< neomoon-difft--running neomoon-difft-jobs))
    (pcase-let ((`(,key . ,pairs) (pop neomoon-difft--queue)))
      (cl-incf neomoon-difft--running)
      (neomoon-difft--step key (make-hash-table :test #'equal) (ignore-errors (funcall pairs)) 0))))

(defun neomoon-difft-want (key pairs)
  "Compare what the function PAIRS gives, once per KEY, in the background."
  (unless (gethash key neomoon-difft--marks)
    (puthash key 'run neomoon-difft--marks)
    (setq neomoon-difft--queue (nconc neomoon-difft--queue (list (cons key pairs))))
    (neomoon-defer #'neomoon-difft--pump 0 'neomoon-difft)))

(defun neomoon-difft-offer (id pairs)
  "The tool row ID has a diff whose pairs PAIRS gives; compare them if it is open."
  (puthash id pairs neomoon-difft--offers)
  (when (alist-get (intern id) (neomoon-get "ui/folds"))
    (neomoon-difft-want id pairs)))

(defun neomoon-difft--opened (&rest _)
  "Compare the offered diffs whose fold is now open."
  (pcase-dolist (`(,key . ,open) (neomoon-get "ui/folds"))
    (when-let* ((open) (id (symbol-name key)) (pairs (gethash id neomoon-difft--offers)))
      (neomoon-difft-want id pairs))))

(defvar neomoon-difft--subscription nil "The subscription to the folds.")

(defun neomoon-difft-watch (&rest _)
  "Watch the folds, once."
  (when neomoon-difft--subscription (neomoon-unsubscribe neomoon-difft--subscription))
  (setq neomoon-difft--subscription (neomoon-subscribe '("ui/folds") #'neomoon-difft--opened)))

(provide 'neomoon-difft)
;;; neomoon-difft.el ends here
