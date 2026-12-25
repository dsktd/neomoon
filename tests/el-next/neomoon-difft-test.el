;;; neomoon-difft-test.el --- the changed tokens of an edit's diff -*- lexical-binding: t -*-

;; difft is a stub that prints what the real one printed for the same texts
;; (difftastic 0.72; its offsets are bytes); the last test runs the real one
;; where it is installed.

(require 'ert)
(require 'cl-lib)
(require 'neomoon-test-util)
(require 'neomoon-fences)

(defun neomoon-difft-test--wait (pred)
  "Wait up to 10 s until PRED holds."
  (let ((end (+ (float-time) 10)))
    (while (and (not (funcall pred)) (< (float-time) end))
      (accept-process-output nil 0.02) (sit-for 0.02)))
  (should (funcall pred)))

(defmacro neomoon-difft-test--with (json &rest body)
  "Run BODY with a stub difft printing JSON, empty tables and `dir', `runs'.
`runs' is the file the stub appends to on every run."
  (declare (indent 1))
  `(let* ((dir (make-temp-file "neomoon-difft-test" t))
          (runs (expand-file-name "runs" dir))
          (neomoon-difft-command (expand-file-name "difft" dir))
          (neomoon-difft--marks (make-hash-table :test #'equal))
          (neomoon-difft--offers (make-hash-table :test #'equal))
          (neomoon-difft--queue nil) (neomoon-difft--running 0)
          (neomoon-fences--diff-cache (make-hash-table :test #'equal)))
     (write-region ,json nil (expand-file-name "out" dir) nil 'silent)
     (write-region (format "#!/bin/sh\necho run >>'%s'\ncat '%s/out'\n" runs dir) nil neomoon-difft-command nil 'silent)
     (set-file-modes neomoon-difft-command #o755)
     (neomoon-ui-set "folds" nil)
     (neomoon-difft-watch)
     (unwind-protect (progn ,@body)
       (neomoon-ui-set "folds" nil)
       (delete-directory dir t))))

(defun neomoon-difft-test--json (language &rest entries)
  "difft's JSON for LANGUAGE with one chunk of ENTRIES."
  (json-serialize `((language . ,language) (status . "changed") (chunks . [,(vconcat entries)]))))

(defun neomoon-difft-test--side (line &rest changes)
  "A side of an entry: LINE, CHANGES each (START END CONTENT &optional HIGHLIGHT)."
  `((line_number . ,line)
    (changes . ,(vconcat (mapcar (lambda (c) `((start . ,(nth 0 c)) (end . ,(nth 1 c)) (content . ,(nth 2 c))
                                               (highlight . ,(or (nth 3 c) "normal"))))
                                 changes)))))

(defun neomoon-difft-test--marked (text)
  "The marked pieces of TEXT, each (FACE . STRING), in order."
  (let ((pos 0) out)
    (while (< pos (length text))
      (let* ((next (next-single-property-change pos 'face text (length text)))
             (face (get-text-property pos 'face text))
             (mine (seq-find (lambda (f) (memq f '(neomoon-difft-added neomoon-difft-removed))) (ensure-list face))))
        (when mine (push (cons mine (substring-no-properties text pos next)) out))
        (setq pos next)))
    (nreverse out)))

(defun neomoon-difft-test--edit (id file old new)
  "An Edit tool_use block."
  `((id . ,id) (tool . "Edit") (input (file_path . ,file) (old_string . ,old) (new_string . ,new))))

(defun neomoon-difft-test--open (id)
  "Open the fold of the row ID."
  (neomoon-ui-set "folds" (list (cons (intern id) t))))

(defconst neomoon-difft-test--old "(setq s \"héllo wörld\" x 1)")
(defconst neomoon-difft-test--new "(setq s \"héllo wörld\" y 1)")

(defun neomoon-difft-test--elisp ()
  "What difft prints for the two lines above, the change on file line 1."
  (neomoon-difft-test--json "Emacs Lisp"
                            `((lhs . ,(neomoon-difft-test--side 1 '(24 25 "x")))
                              (rhs . ,(neomoon-difft-test--side 1 '(24 25 "y"))))))

(defun neomoon-difft-test--run (id tool)
  "Draw TOOL with its fold open and give its body once difft ended."
  (neomoon-difft-test--open id)
  (neomoon-fences-diff-body tool)
  (neomoon-difft-test--wait (lambda () (not (memq (gethash id neomoon-difft--marks) '(nil run)))))
  (neomoon-fences-diff-body tool))

(ert-deftest neomoon-difft-marks-the-changed-tokens-by-column-not-byte ()
  (neomoon-difft-test--with (neomoon-difft-test--elisp)
    (let ((file (expand-file-name "a.el" dir)))
      (write-region (concat ";; head\n" neomoon-difft-test--new "\n") nil file nil 'silent)
      (let ((body (neomoon-difft-test--run
                   "t1" (neomoon-difft-test--edit "t1" file neomoon-difft-test--old neomoon-difft-test--new))))
        (should (equal (neomoon-difft-test--marked body)
                       '((neomoon-difft-removed . "x") (neomoon-difft-added . "y"))))
        ;; the line's own face stays under the mark
        (should (memq 'diff-added (ensure-list (get-text-property (string-search "y 1" body) 'face body))))))))

(ert-deftest neomoon-difft-a-change-inside-a-line-is-placed-in-its-fragment ()
  (neomoon-difft-test--with
      (neomoon-difft-test--json "Python" `((lhs . ,(neomoon-difft-test--side 1 '(12 13 "1")))
                                           (rhs . ,(neomoon-difft-test--side 1 '(12 13 "2")))))
    (let ((file (expand-file-name "a.py" dir)))
      (write-region "import a\nname = call(2)\n" nil file nil 'silent)
      (should (equal (neomoon-difft-test--marked
                      (neomoon-difft-test--run "t1" (neomoon-difft-test--edit "t1" file "call(1)" "call(2)")))
                     '((neomoon-difft-removed . "1") (neomoon-difft-added . "2")))))))

(ert-deftest neomoon-difft-compares-the-whole-file-with-the-edit-undone ()
  (let ((file (make-temp-file "neomoon-difft" nil ".py" "a = 1\nb = 3\nc = 4\n")))
    (unwind-protect
        (let ((pairs (neomoon-fences--diff-pairs file '(("b = 2" "b = 3") ("c = 2" "c = 4")) nil)))
          (should (= (length pairs) 2))
          (should (equal (plist-get (car pairs) :old) "a = 1\nb = 2\nc = 2\n"))
          (should (equal (plist-get (car pairs) :new) "a = 1\nb = 3\nc = 2\n"))
          (should (equal (plist-get (cadr pairs) :new) "a = 1\nb = 3\nc = 4\n"))
          (should (equal (mapcar (lambda (p) (plist-get p :line)) pairs) '(1 2)))
          ;; the file no longer holds the new text: the fragments
          (let ((pair (car (neomoon-fences--diff-pairs file '(("x" "gone")) nil))))
            (should (equal (list (plist-get pair :old) (plist-get pair :new) (plist-get pair :line)) '("x" "gone" 0)))))
      (delete-file file))))

(ert-deftest neomoon-difft-words-a-string-keeps-are-not-marked ()
  (let ((hl (lambda (words) (mapcar (lambda (w) `((content . ,w) (highlight . "comment"))) words))))
    (pcase-let ((`(,old ,new) (neomoon-difft--trim (funcall hl '("#" "the" "quick" "fox"))
                                                   (funcall hl '("#" "the" "slow" "fox")))))
      (should (equal (mapcar (lambda (c) (alist-get 'content c)) (append old new)) '("quick" "slow"))))))

(ert-deftest neomoon-difft-nothing-runs-for-a-fold-nobody-opened ()
  (neomoon-difft-test--with (neomoon-difft-test--elisp)
    (let ((file (expand-file-name "a.el" dir)))
      (write-region (concat ";;\n" neomoon-difft-test--new "\n") nil file nil 'silent)
      (neomoon-fences-diff-body (neomoon-difft-test--edit "t1" file neomoon-difft-test--old neomoon-difft-test--new))
      (sit-for 0.1)
      (should (zerop (hash-table-count neomoon-difft--marks)))
      (should-not neomoon-difft--queue)
      (should-not (file-exists-p runs)))))

(ert-deftest neomoon-difft-opening-the-fold-marks-the-drawn-row-in-place ()
  (neomoon-difft-test--with (neomoon-difft-test--elisp)
    (let* ((file (expand-file-name "a.el" dir))
           (tool (neomoon-difft-test--edit "t1" file neomoon-difft-test--old neomoon-difft-test--new)))
      (write-region (concat ";;\n" neomoon-difft-test--new "\n") nil file nil 'silent)
      (with-temp-buffer
        ;; the row as the transcript draws it, its body folded and indented
        (insert (neomoon-transcript--draw-tool (list 'tool tool nil nil nil) "r"))
        (setq buffer-read-only t)
        (let ((buf (current-buffer)))
          (cl-letf (((symbol-function 'neomoon-view-buffers) (lambda () (list buf))))
            (neomoon-difft-test--open "t1")
            (neomoon-difft-test--wait (lambda () (hash-table-p (gethash "t1" neomoon-difft--marks))))))
        (should (equal (neomoon-difft-test--marked (buffer-string))
                       '((neomoon-difft-removed . "x") (neomoon-difft-added . "y"))))))))

(ert-deftest neomoon-difft-a-write-is-not-compared ()
  (neomoon-difft-test--with "{}"
    (neomoon-difft-test--open "w")
    (neomoon-fences-diff-body '((id . "w") (tool . "Write") (input (file_path . "/nonexistent/w") (content . "a\n"))))
    (should (zerop (hash-table-count neomoon-difft--marks)))))

(ert-deftest neomoon-difft-the-line-diff-stays-when-difft-cannot-help ()
  (dolist (case (list
                 ;; unknown language or a parse error, garbage, a failing or missing program
                 (cons (neomoon-difft-test--json "Text (1 Python parse errors)"
                                                 `((rhs . ,(neomoon-difft-test--side 0 '(0 1 "b")))))
                       nil)
                 (cons "not json" nil)
                 (cons "{}" (lambda (dir) (write-region "#!/bin/sh\nexit 2\n" nil (expand-file-name "difft" dir) nil 'silent)))
                 (cons "{}" (lambda (dir) (delete-file (expand-file-name "difft" dir))))))
    (neomoon-difft-test--with (car case)
      (when (cdr case) (funcall (cdr case) dir))
      (let* ((tool (neomoon-difft-test--edit "t1" "/nonexistent/a.zzz" "a" "b"))
             (plain (neomoon-fences-diff-body tool))
             (body (neomoon-difft-test--run "t1" tool)))
        (should (eq (gethash "t1" neomoon-difft--marks) 'none))
        (should (equal-including-properties plain body))))))

(ert-deftest neomoon-difft-a-large-text-is-not-compared ()
  (neomoon-difft-test--with "{}"
    (let ((done 'no))
      (neomoon-difft--run (list :name "a.py" :old (make-string (1+ neomoon-difft-max) ?a) :new "")
                          (lambda (out) (setq done out)))
      (should-not done)
      (should-not (file-exists-p runs)))))

(ert-deftest neomoon-difft-with-the-real-difftastic ()
  (skip-unless (executable-find "difft"))
  (neomoon-difft-test--with "{}"
    (setq neomoon-difft-command "difft")
    (let ((file (expand-file-name "a.el" dir)))
      (write-region (concat ";; héad\n" neomoon-difft-test--new "\n") nil file nil 'silent)
      (should (equal (neomoon-difft-test--marked
                      (neomoon-difft-test--run
                       "t1" (neomoon-difft-test--edit "t1" file neomoon-difft-test--old neomoon-difft-test--new)))
                     '((neomoon-difft-removed . "x") (neomoon-difft-added . "y")))))))

(provide 'neomoon-difft-test)
;;; neomoon-difft-test.el ends here
