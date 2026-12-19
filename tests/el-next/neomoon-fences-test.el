;;; neomoon-fences-test.el --- diffs, copy and eval buttons, formatting and diagrams of a fence -*- lexical-binding: t -*-

;; Four apps of one file: the diff of an Edit row, the buttons under a code
;; block, the formatter of long elisp and JSON, and the mermaid diagram.

(require 'ert)
(require 'cl-lib)
(require 'neomoon-services)
(require 'neomoon-test-util)
(require 'neomoon-fences)


;;;; Diffs

(defmacro neomoon-fences-test--diff-with (&rest body)
  "Run BODY with an empty cache and `file', a file of ten numbered lines."
  `(let ((neomoon-fences--diff-cache (make-hash-table :test #'equal))
         (file (make-temp-file "neomoon-fences-diff")))
     (write-region "l1\nl2\nl3\nl4\nNEW\nl6\nl7\nl8\nl9\nl10\n" nil file nil 'silent)
     (unwind-protect (progn ,@body) (delete-file file))))

(defun neomoon-fences-test--diff-edit (id file old new &rest more)
  "A tool_use block of an Edit of FILE from OLD to NEW, with MORE input."
  `((id . ,id) (tool . "Edit") (input (file_path . ,file) (old_string . ,old) (new_string . ,new) ,@more)))

(ert-deftest neomoon-fences-diff-ops-keep-the-common-lines ()
  (should (equal (neomoon-fences--diff-ops '("a" "b" "c") '("a" "x" "c"))
                 '((" " . "a") ("-" . "b") ("+" . "x") (" " . "c"))))
  (should (equal (neomoon-fences--diff-ops nil '("a")) '(("+" . "a"))))
  (let ((neomoon-fences-diff-lcs-limit 1))
    (should (equal (neomoon-fences--diff-ops '("a" "b") '("a" "c"))
                   '(("-" . "a") ("-" . "b") ("+" . "a") ("+" . "c"))))))

(ert-deftest neomoon-fences-diff-an-edit-shows-with-context-from-the-file ()
  (neomoon-fences-test--diff-with
   (should (equal (substring-no-properties (neomoon-fences-diff-body (neomoon-fences-test--diff-edit "b1" file "l5" "NEW")))
                  "@@ -2,7 +2,7 @@\n l2\n l3\n l4\n-l5\n+NEW\n l6\n l7\n l8\n"))))

(ert-deftest neomoon-fences-diff-lines-carry-the-new-line-number ()
  (neomoon-fences-test--diff-with
   (let* ((text (neomoon-fences-diff-body (neomoon-fences-test--diff-edit "b1" file "l5" "NEW")))
          (at (lambda (s) (string-search s text))))
     (should (equal (get-text-property (funcall at "+NEW") 'neomoon-fences-diff-line text) (cons file 5)))
     (should (equal (get-text-property (funcall at " l6") 'neomoon-fences-diff-line text) (cons file 6))))))

(ert-deftest neomoon-fences-diff-without-the-file-the-hunk-starts-at-one ()
  (let ((neomoon-fences--diff-cache (make-hash-table :test #'equal)))
    (should (equal (substring-no-properties
                    (neomoon-fences-diff-body (neomoon-fences-test--diff-edit "b2" "/nonexistent/x.el" "a\nb" "a\nc" '(replace_all . t))))
                   "replace_all: every occurrence, first one shown\n@@ -1,2 +1,2 @@\n a\n-b\n+c\n"))))

(ert-deftest neomoon-fences-diff-write-and-multiedit-are-diffs-and-other-tools-are-not ()
  (let ((neomoon-fences--diff-cache (make-hash-table :test #'equal)))
    (should (equal (substring-no-properties
                    (neomoon-fences-diff-body '((id . "w") (tool . "Write")
                                    (input (file_path . "/nonexistent/w") (content . "a\nb\n")))))
                   "@@ -1,0 +1,2 @@\n+a\n+b\n"))
    (should (equal (substring-no-properties
                    (neomoon-fences-diff-body '((id . "m") (tool . "MultiEdit")
                                    (input (file_path . "/nonexistent/m")
                                           (edits ((old_string . "a") (new_string . "b"))
                                                  ((old_string . "c") (new_string . "")))))))
                   "@@ -1,1 +1,1 @@\n-a\n+b\n@@ -1,1 +1,0 @@\n-c\n"))
    (should-not (neomoon-fences-diff-body '((id . "r") (tool . "Read") (input (file_path . "/w/a")))))
    (should-not (neomoon-fences-diff-body '((id . "e") (tool . "Edit") (input (old_string . "a")))))))

(ert-deftest neomoon-fences-diff-the-body-is-built-once-per-block ()
  (neomoon-fences-test--diff-with
   (let ((reads 0) (real (symbol-function 'neomoon-source-text)))
     (cl-letf (((symbol-function 'neomoon-source-text) (lambda (f) (cl-incf reads) (funcall real f))))
       (neomoon-fences-diff-body (neomoon-fences-test--diff-edit "b1" file "l5" "NEW"))
       (neomoon-fences-diff-body (neomoon-fences-test--diff-edit "b1" file "l5" "NEW"))
       (should (= reads 1))))))

(ert-deftest neomoon-fences-diff-the-fold-of-an-edit-row-is-the-diff-then-the-result ()
  (neomoon-fences-test--diff-with
   (let ((body (neomoon-transcript-tools-body (neomoon-fences-test--diff-edit "b1" file "l5" "NEW") '((text . "updated")))))
     (should (string-match-p "\\`@@ -2,7 \\+2,7 @@\n" body))
     (should-not (string-match-p "old_string" body))
     (should (string-match-p "Result:\nupdated\n\\'" body)))
   (should (string-match-p "\\`file_path: /w/a\n"
                           (neomoon-transcript-tools-body '((id . "r") (tool . "Read") (input (file_path . "/w/a"))) nil)))))

(ert-deftest neomoon-fences-diff-visit-goes-to-the-line ()
  (neomoon-fences-test--diff-with
   (save-window-excursion
     (with-temp-buffer
       (insert (neomoon-fences-diff-body (neomoon-fences-test--diff-edit "b1" file "l5" "NEW")))
       (goto-char (point-min))
       (search-forward "+NEW")
       (should (eq (keymap-lookup (get-text-property (1- (point)) 'keymap) "RET") #'neomoon-fences-diff-visit))
       (backward-char)
       (neomoon-fences-diff-visit)
       (should (equal (buffer-file-name) file))
       (should (= (line-number-at-pos) 5))
       (kill-buffer)))))


;;;; Code buttons

(defmacro neomoon-fences-test--buttons-with (&rest body)
  "Run BODY with the fence function as `neomoon-transcript-inline' sets it, then the wrapper.
`said' collects (ROLE TEXT) of the answers; `press' presses the button
LABEL of the drawn string TEXT; `seen' is TEXT as a reader sees it."
  (declare (indent 0))
  `(let ((neomoon-md-fence-function #'neomoon-transcript-inline-fence) (kill-ring nil) said)
     (neomoon-fences--buttons-hook)
     (cl-letf (((symbol-function 'neomoon-widget-answer) (lambda (role text) (push (list role text) said))))
       (cl-flet ((press (text label)
                   (with-temp-buffer
                     (insert text)
                     (goto-char (point-min))
                     (search-forward label)
                     (backward-char 1)
                     (neomoon-widget-press)))
                 (seen (text) (neomoon-test-visible text)))
         ,@body))))

(ert-deftest neomoon-fences-buttons-copy-is-under-every-code-block ()
  (neomoon-fences-test--buttons-with
    (let ((drawn (neomoon-md-render "before\n```sh\nls -l\ncd x\n```\nafter")))
      (should (equal (seen drawn) "before\nls -l\ncd x\n Copy \nafter"))
      (press drawn "Copy")
      (should (equal (car kill-ring) "ls -l\ncd x")))
    ;; no language, and no Eval outside a reply or for another language
    (should (equal (seen (neomoon-md-render "```\nx\n```")) "x\n Copy"))
    (should (equal (seen (neomoon-md-render "```elisp\n(+ 1 2)\n```")) "(+ 1 2)\n Copy"))
    (let ((neomoon-widget-context '("manager" . "u1")))
      (should (equal (seen (neomoon-md-render "```python\nx\n```")) "x\n Copy")))
    ;; an empty block has nothing to copy
    (should (equal (seen (neomoon-md-render "a\n```\n```\nb")) "a\nb"))))

(ert-deftest neomoon-fences-buttons-eval-runs-on-the-second-press-and-tells-the-session ()
  (neomoon-fences-test--buttons-with
    (defvar neomoon-fences-test--buttons-ran nil)
    (setq neomoon-fences-test--buttons-ran nil)
    (let* ((code "(setq neomoon-fences-test--buttons-ran (+ 40 2))")
           (hash (substring (secure-hash 'sha1 code) 0 8))
           (drawn (let ((neomoon-widget-context '("manager" . "u1")))
                    (neomoon-md-render (format "```elisp\n%s\n```" code)))))
      (should (equal (seen drawn) (concat code "\n Copy   Eval")))
      (with-temp-buffer
        (insert drawn)
        (goto-char (point-min))
        (search-forward "Eval")
        (backward-char 1)
        (neomoon-widget-press)
        (should-not neomoon-fences-test--buttons-ran)
        (should-not said)
        (neomoon-widget-press))
      (should (eql neomoon-fences-test--buttons-ran 42))
      (should (equal said `(("manager" ,(format "[eval %s => 42]" hash))))))
    ;; an error is told, not thrown
    (neomoon-fences-buttons-eval "manager" "(car 1")
    (should (string-match-p "\\`\\[eval [0-9a-f]\\{8\\} error: " (cadr (car said))))))

(ert-deftest neomoon-fences-buttons-leave-components-alone-and-join-other-buttons ()
  (neomoon-fences-test--buttons-with
    ;; a widget block is drawn by neomoon-transcript-inline: not code, no Copy
    (should-not (string-match-p "Copy" (seen (neomoon-md-render "```widgetry\n(buttons (a \"A\"))\n```"))))
    ;; the host terminal's wrapper, put on before or after, keeps its button
    (neomoon-services-term-hook-fence)
    (should (string-match-p "neom doctor\n *Run on host +Copy"
                            (seen (neomoon-md-render "```nu\nneom doctor\n```"))))
    (neomoon-fences--buttons-hook)
    (should (string-match-p "neom doctor\n *Run on host +Copy"
                            (seen (neomoon-md-render "```nu\nneom doctor\n```"))))
    (should (equal (seen (neomoon-md-render "```nu\ncd x\nls\n```")) "cd x\nls\n Copy"))
    ;; hooking twice draws one row
    (neomoon-fences--buttons-hook)
    (should (= 1 (cl-count ?C (seen (neomoon-md-render "```\nx\n```")))))))


;;;; Code format

(defconst neomoon-fences-test--format-long
  (concat "(let ((alpha (list 1 2 3 4 5 6)) (beta \"a string with  spaces\"))"
          " (dolist (x alpha) (message \"%s %s\" x beta)) (+ 1 2))"))

(defun neomoon-fences-test--format-forms (text)
  "All forms read from TEXT."
  (let ((pos 0) forms)
    (condition-case nil
        (while t (let ((r (read-from-string text pos))) (push (car r) forms) (setq pos (cdr r))))
      (end-of-file nil))
    (nreverse forms)))

(defmacro neomoon-fences-test--format-with (&rest body)
  "Run BODY with an empty cache."
  (declare (indent 0))
  `(let ((neomoon-fences--format-cache (make-hash-table :test #'equal))) ,@body))

(ert-deftest neomoon-fences-format-long-elisp-breaks-and-reads-back-the-same ()
  (neomoon-fences-test--format-with
    (let ((out (neomoon-fences-format "elisp" neomoon-fences-test--format-long 60)))
      (should (> (length (split-string out "\n" t)) 3))
      (dolist (l (split-string out "\n")) (should (<= (length l) 60)))
      (should (equal (neomoon-fences-test--format-forms out)
                     (neomoon-fences-test--format-forms neomoon-fences-test--format-long))))
    ;; what fits stays as written
    (should-not (neomoon-fences-format "elisp" neomoon-fences-test--format-long 200))
    (should-not (neomoon-fences-format "emacs-lisp" "(a)" 60))))

(ert-deftest neomoon-fences-format-what-does-not-read-and-other-languages-stay ()
  (neomoon-fences-test--format-with
    (should-not (neomoon-fences-format "elisp" "(unbalanced (very long line of text here that" 20))
    (should-not (neomoon-fences-format "json" "{broken" 20))
    (should-not (neomoon-fences-format "sh" "echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; ls" 20))
    (let ((neomoon-fences-format-max 10))
      (should-not (neomoon-fences-format "elisp" neomoon-fences-test--format-long 20)))))

(ert-deftest neomoon-fences-format-comments-are-only-indented-again ()
  (neomoon-fences-test--format-with
    (should (equal (neomoon-fences-format "elisp" "(when x\n;; note\n(foo))" 20) "(when x\n  ;; note\n  (foo))"))
    (should-not (neomoon-fences-format "elisp" "(when x\n  ;; note\n  (foo))" 20))))

(ert-deftest neomoon-fences-format-json-is-pretty-printed ()
  (neomoon-fences-test--format-with
    (let ((out (neomoon-fences-format "json" "{\"a\": [1, 2, 3], \"b\": {\"c\": null}}" 20)))
      (should (string-search "\n  \"a\"" out))
      (should (equal (json-parse-string out :object-type 'alist)
                     '((a . [1 2 3]) (b . ((c . :null)))))))))

(ert-deftest neomoon-fences-format-the-table-is-emptied-when-it-is-full ()
  (neomoon-fences-test--format-with
    (let ((neomoon-fences-format-cache-max 3))
      (dotimes (i 5) (neomoon-fences-format "elisp" (format "(a %d)" i) 60))
      (should (<= (hash-table-count neomoon-fences--format-cache) 3)))))

(ert-deftest neomoon-fences-format-draws-the-formatted-text-and-copy-keeps-the-written-one ()
  (neomoon-fences-test--format-with
    (let ((neomoon-md-fence-function #'neomoon-transcript-inline-fence) (kill-ring nil))
      (neomoon-fences--buttons-hook)
      (neomoon-fences--format-hook)
      (let* ((md (format "```elisp\n%s\n```" neomoon-fences-test--format-long))
             (drawn (neomoon-md-render md))
             (lines (split-string (neomoon-test-visible drawn) "\n")))
        (should (> (length lines) 3))
        (should (equal (car (last lines)) " Copy"))
        (dolist (l lines) (should (<= (length l) 78)))
        (with-temp-buffer
          (insert drawn)
          (goto-char (point-min))
          (search-forward "Copy")
          (backward-char 1)
          (neomoon-widget-press))
        (should (equal (car kill-ring) neomoon-fences-test--format-long))
        ;; hooked again in the other order, the buttons are still outside
        (neomoon-fences--format-hook)
        (neomoon-fences--buttons-hook)
        (should (equal (neomoon-test-visible (neomoon-md-render md)) (neomoon-test-visible drawn))))
      ;; short code is drawn as before
      (should (equal (neomoon-test-visible (neomoon-md-render "```elisp\n(a)\n```")) "(a)\n Copy")))))


;;;; Mermaid

(defun neomoon-fences-test--mermaid-wait (pred)
  "Wait up to 5 s until PRED holds."
  (let ((end (+ (float-time) 5)))
    (while (and (not (funcall pred)) (< (float-time) end))
      (accept-process-output nil 0.05) (sit-for 0.05))))

(defmacro neomoon-fences-test--mermaid-with (cmd &rest body)
  "Run BODY with the renderer argv CMD, an empty root and no state."
  (declare (indent 1))
  `(let* ((neomoon-root (make-temp-file "nmmer" t)) (neomoon-transport 'local)
          (neomoon-fences-mermaid-command ,cmd) (neomoon-fences--mermaid-running 0)
          (neomoon-fences--mermaid-state (make-hash-table :test #'equal))
          (neomoon-widget-context '("r" . "m1")) (neomoon-md-fence-function nil)
          (neomoon-fences-test--mermaid-draws 0))
     (add-function :around neomoon-md-fence-function #'neomoon-fences--mermaid-fence)
     (cl-letf (((symbol-function 'neomoon-fences--mermaid-redraw) (lambda () (cl-incf neomoon-fences-test--mermaid-draws))))
       (unwind-protect (progn ,@body) (delete-directory neomoon-root t)))))

(defvar neomoon-fences-test--mermaid-draws 0 "Redraws asked for.")

(defconst neomoon-fences-test--mermaid-text "```mermaid\ngraph TD\nA-->B\n```")

(ert-deftest neomoon-fences-mermaid-draws-code-first-then-the-image ()
  (neomoon-fences-test--mermaid-with '("sh" "-c" "cp \"$4\" \"$6\"" "x")
    (should (string-match-p "graph TD" (neomoon-md-render neomoon-fences-test--mermaid-text)))
    (neomoon-fences-test--mermaid-wait (lambda () (> neomoon-fences-test--mermaid-draws 0)))
    (let* ((s (neomoon-md-render neomoon-fences-test--mermaid-text)) (at (string-match " \nmermaid" s)))
      (should at)
      (should (eq (car (get-text-property at 'display s)) 'image))
      (should (eq (plist-get (cdr (get-text-property at 'display s)) :type) 'svg)))))

(ert-deftest neomoon-fences-mermaid-a-failure-stays-code-with_the_reason-and-is-not-retried ()
  (neomoon-fences-test--mermaid-with '("sh" "-c" "echo bad syntax >&2; exit 3" "x")
    (neomoon-md-render neomoon-fences-test--mermaid-text)
    (neomoon-fences-test--mermaid-wait (lambda () (> neomoon-fences-test--mermaid-draws 0)))
    (let ((s (neomoon-md-render neomoon-fences-test--mermaid-text)))
      (should (string-match-p "graph TD" s))
      (should (string-match-p "diagram not drawn: bad syntax" s)))
    (should (= neomoon-fences--mermaid-running 0))))

(ert-deftest neomoon-fences-mermaid-the-block-state-changes-when-the-job-ends ()
  (neomoon-fences-test--mermaid-with '("sh" "-c" "cp \"$4\" \"$6\"" "x")
    (let ((block `((text . ,neomoon-fences-test--mermaid-text))) before)
      (neomoon-md-render neomoon-fences-test--mermaid-text)
      (setq before (neomoon-fences--mermaid-state-of "r" block))
      (neomoon-fences-test--mermaid-wait (lambda () (> neomoon-fences-test--mermaid-draws 0)))
      (should-not (equal before (neomoon-fences--mermaid-state-of "r" block))))))

(ert-deftest neomoon-fences-mermaid-other-fences-and-huge-sources-are-left-alone ()
  (neomoon-fences-test--mermaid-with '("false")
    (should-not (neomoon-fences--mermaid-draw (make-string (1+ neomoon-fences-mermaid-max) ?a)))
    (should (string-match-p "echo" (neomoon-md-render "```sh\necho\n```")))))

(provide 'neomoon-fences-test)
;;; neomoon-fences-test.el ends here
