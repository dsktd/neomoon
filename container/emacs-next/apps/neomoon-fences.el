;;; neomoon-fences.el --- Renderers of fences and tool folds: diff, buttons, format, mermaid -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; What a reply's fenced code block and an Edit row's fold are drawn as, each a
;; wrapper around `neomoon-md-fence-function' (or the point `neomoon-transcript-tools-input-functions')
;; that leaves alone what it does not know: a diff in place of the raw input of
;; an Edit, MultiEdit or Write call, its changed tokens marked once the fold is
;; open (neomoon-difft); Copy under every code block and Eval under
;; elisp (P2, P11); long elisp and JSON formatted to fit, never changing what
;; they say; a mermaid block rendered to an image in the background (P9).  Terms:
;; see neomoon.el.


;;;; Structure:

;; Four apps, one `neomoon-app' form each, so each switches off alone; :was names the
;; id it had (`nm-diff', `nm-code-buttons', `nm-code-format', `nm-mermaid'),
;; which `neomoon-apps-disabled' still takes.  The wrappers go on at `neomoon-start-hook'
;; and again at `neomoon-reload-functions', by depth: the buttons outermost (-90), then
;; the formatter (-80), then the diagram (-50), so a fence drawn as code by
;; another wrapper (the host terminal's Run on host) keeps it and gets the
;; buttons after it.  Diff and mermaid need host files, so a remote client
;; does not start them.


;;;; Configuration:

;; `neomoon-fences-mermaid-command' (`mmdr'), `-mermaid-jobs', `-mermaid-max',
;; `-mermaid-keep-days' and `-mermaid-keep': the cache of diagrams under the
;; root's .neomoon.  The old names of these still work.


;;;; Usage:

;; RET on a diff line visits the file at that line.  A ```commit fence is
;; neomoon-commit's, which draws with `neomoon-fences--diff-text'.  Copy is `kill-new' of the
;; code as written; Eval is pressed twice and tells the session `[eval HASH =>
;; RESULT]'.  `neomoon-fences-format' returns a fence's formatted text, or nil.

;;; Code:

(require 'cl-lib)
(require 'diff-mode)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'neomoon)
(require 'neomoon-transcript)
(require 'neomoon-view)
(require 'neomoon-core)
(require 'neomoon-difft)

(declare-function neomoon-edit-show-changes "neomoon-edit")


;;;; Customization

(defgroup neomoon-fences nil "How a fence and an Edit row are drawn."
  :group 'neomoon :prefix "neomoon-fences-")     ; `neomoon' once neomoon.el has it (step 20)

(defcustom neomoon-fences-mermaid-command '("mmdr" "-t" "dark")
  "The renderer's program and options; -i, -o and -e are added."
  :type '(repeat string) :group 'neomoon-fences)
(defcustom neomoon-fences-mermaid-jobs 2 "Renders that may run at once."
  :type 'natnum :group 'neomoon-fences)
(defcustom neomoon-fences-mermaid-max 20000 "Longer sources are left as code."
  :type 'natnum :group 'neomoon-fences)
(defcustom neomoon-fences-mermaid-keep-days 30 "Cached diagrams older than this many days are deleted."
  :type 'natnum :group 'neomoon-fences)
(defcustom neomoon-fences-mermaid-keep 200 "At most this many cached diagrams are kept, the newest."
  :type 'natnum :group 'neomoon-fences)


;;;; Diffs
;; An Edit, MultiEdit or Write row folds to a unified diff, built once per block.

(defconst neomoon-fences-diff-context 3 "Lines of context around a change.")
(defconst neomoon-fences-diff-file-limit 2000000 "Larger files are not read for context.")
(defconst neomoon-fences-diff-lcs-limit 250000
  "Largest product of line counts diffed line by line; beyond it all change.")
(defvar neomoon-fences--diff-cache (make-hash-table :test #'equal) "Diff bodies by block id.")

(defun neomoon-fences--diff-edits (name input)
  "The (OLD NEW) pairs of a call to tool NAME with INPUT; nil for other tools."
  (pcase name
    ("Edit" (list (list (alist-get 'old_string input) (alist-get 'new_string input))))
    ("MultiEdit" (mapcar (lambda (e) (list (alist-get 'old_string e) (alist-get 'new_string e)))
                         (alist-get 'edits input)))
    ("Write" (list (list "" (alist-get 'content input))))))

(defun neomoon-fences--diff-lines (text)
  "TEXT as a list of lines, nil when empty."
  (and (stringp text) (not (string-empty-p text))
       (split-string (string-remove-suffix "\n" text) "\n")))

(defun neomoon-fences--diff-ops (old new)
  "The line diff of the line lists OLD and NEW: a list of (MARK . TEXT).
MARK is \" \" for a common line, \"-\" removed, \"+\" added."
  (let* ((a (vconcat old)) (b (vconcat new)) (n (length a)) (m (length b)) (i 0) (j 0) ops)
    (if (> (* n m) neomoon-fences-diff-lcs-limit)
        (append (mapcar (lambda (l) (cons "-" l)) old) (mapcar (lambda (l) (cons "+" l)) new))
      ;; lcs[i][j]: the longest common subsequence of a[i..] and b[j..]
      (let ((lcs (make-vector (1+ n) nil)))
        (dotimes (k (1+ n)) (aset lcs k (make-vector (1+ m) 0)))
        (cl-loop for x from (1- n) downto 0 do
                 (cl-loop for y from (1- m) downto 0 do
                          (aset (aref lcs x) y
                                (if (equal (aref a x) (aref b y)) (1+ (aref (aref lcs (1+ x)) (1+ y)))
                                  (max (aref (aref lcs (1+ x)) y) (aref (aref lcs x) (1+ y)))))))
        (while (or (< i n) (< j m))
          (cond ((and (< i n) (< j m) (equal (aref a i) (aref b j)))
                 (push (cons " " (aref a i)) ops) (cl-incf i) (cl-incf j))
                ((and (< i n) (or (= j m) (>= (aref (aref lcs (1+ i)) j) (aref (aref lcs i) (1+ j)))))
                 (push (cons "-" (aref a i)) ops) (cl-incf i))
                (t (push (cons "+" (aref b j)) ops) (cl-incf j))))
        (nreverse ops)))))

(defun neomoon-fences--diff-file-lines (file)
  "The lines of FILE when it is readable and not too large, else nil."
  (and (stringp file) (file-readable-p file) (file-regular-p file)
       (< (file-attribute-size (file-attributes file)) neomoon-fences-diff-file-limit)
       (split-string (neomoon-source-text file) "\n")))

(defun neomoon-fences--diff-find (lines needle)
  "The index in LINES where the line list NEEDLE first starts, or nil."
  (cl-loop with n = (length needle)
           for rest on lines for i from 0
           when (equal (take n rest) needle) return i))

(defun neomoon-fences--diff-hunk (file-lines old new)
  "The hunk turning OLD into NEW, as (START . ROWS) of (MARK TEXT NEW-LINE [K]).
Context comes from FILE-LINES, the file after the edit, when it holds NEW.  K
is a changed line's place in OLD (removed) or NEW (added), from 0."
  (let* ((ops (neomoon-fences--diff-ops (neomoon-fences--diff-lines old) (neomoon-fences--diff-lines new)))
         (after (mapcar #'cdr (seq-remove (lambda (op) (equal (car op) "-")) ops)))
         (at (and after (neomoon-fences--diff-find file-lines after)))
         (before (and at (seq-subseq file-lines (max 0 (- at neomoon-fences-diff-context)) at)))
         (tail (and at (take neomoon-fences-diff-context (nthcdr (+ at (length after)) file-lines))))
         (start (1+ (- (or at 0) (length before)))) (line start) (i 0) (j 0) marked rows)
    (pcase-dolist (`(,mark . ,text) ops)
      (push (pcase mark
              ("-" (prog1 (list mark text i) (cl-incf i)))
              ("+" (prog1 (list mark text j) (cl-incf j)))
              (_ (cl-incf i) (cl-incf j) (list mark text nil)))
            marked))
    (pcase-dolist (`(,mark ,text ,k) (append (mapcar (lambda (l) (list " " l nil)) before)
                                             (nreverse marked)
                                             (mapcar (lambda (l) (list " " l nil)) tail)))
      (push (list mark text line k) rows)
      (unless (equal mark "-") (cl-incf line)))
    (cons start (nreverse rows))))

(defvar-keymap neomoon-fences-diff-map :doc "Keys on a diff line." "RET" #'neomoon-fences-diff-visit)

(defun neomoon-fences--diff-text (file hunk &optional key pair old-start)
  "HUNK of FILE as unified diff text; each line carries its new line number.
With KEY, a changed line also says which row of which PAIR of neomoon-difft it
is.  OLD-START is the hunk's first old line when it differs from the new."
  (pcase-let* ((`(,start . ,rows) hunk)
               (count (lambda (not) (seq-count (lambda (r) (not (equal (car r) not))) rows)))
               (line (lambda (text face at)
                       (propertize (concat text "\n") 'face face 'keymap neomoon-fences-diff-map
                                   'neomoon-fences-diff-line (cons file at)))))
    (concat (funcall line (format "@@ -%d,%d +%d,%d @@" (or old-start start) (funcall count "+") start (funcall count "-"))
                     'diff-hunk-header start)
            (mapconcat (pcase-lambda (`(,mark ,text ,at ,k))
                         (let ((out (funcall line (concat mark text)
                                             (pcase mark ("+" 'diff-added) ("-" 'diff-removed) (_ 'diff-context))
                                             at)))
                           (when (and key k)
                             (put-text-property 0 1 'neomoon-difft-row
                                                (list key pair (if (equal mark "-") 'old 'new) k) out))
                           out))
                       rows ""))))

(defun neomoon-fences--diff-pair (file old new old-text new-text at)
  "The pair neomoon-difft compares for the edit of FILE from OLD to NEW.
OLD-TEXT and NEW-TEXT are compared; the edit starts at position AT of both."
  (let ((head (substring new-text 0 at)))
    (list :name file :old old-text :new new-text
          :line (seq-count (lambda (c) (= c ?\n)) head)
          :column (- at (if-let* ((nl (string-match-p "\n[^\n]*\\'" head))) (1+ nl) 0))
          :old-lines (neomoon-fences--diff-lines old) :new-lines (neomoon-fences--diff-lines new))))

(defun neomoon-fences--diff-undone (file edits all)
  "The pairs of EDITS, each the whole FILE before and after it, or nil.
The edits are undone from the last on; ALL is replace_all.  An edit whose new
text is not in the file exactly once (at least once with ALL) gives nil."
  (when-let* (((and (file-readable-p file) (file-regular-p file)))
              ((<= (file-attribute-size (file-attributes file)) neomoon-difft-max))
              (text (neomoon-source-text file)))
    (let (pairs (ok t))
      (pcase-dolist (`(,old ,new) (reverse edits))
        (let* ((at (and ok (stringp old) (stringp new) (not (string-empty-p new)) (string-search new text)))
               (once (and at (or all (not (string-search new text (1+ at)))))))
          (if (not once) (setq ok nil)
            (let ((before (if all (string-replace new old text)
                            (concat (substring text 0 at) old (substring text (+ at (length new)))))))
              (push (neomoon-fences--diff-pair file old new before text at) pairs)
              (setq text before)))))
      (and ok pairs))))

(defun neomoon-fences--diff-pairs (file edits all)
  "What neomoon-difft compares for EDITS of FILE: whole files, else fragments."
  (or (neomoon-fences--diff-undone file edits all)
      (mapcar (pcase-lambda (`(,old ,new))
                (neomoon-fences--diff-pair file old new (or old "") (or new "") 0))
              edits)))

(defun neomoon-fences-magit-button (repository &optional rev file)
  "A button that shows a change in magit, or nil without the app neomoon-edit.
REPOSITORY, REV and FILE are those of `neomoon-edit-show-changes', which says
so when code editing is off."
  (when (fboundp 'neomoon-edit-show-changes)
    (neomoon-widget-button "Magit" 'secondary
                           (lambda () (neomoon-edit-show-changes repository rev file))
                           :help (if rev "Open this change in magit"
                                   "Open in magit what changed in this file since the last commit"))))

(defun neomoon-fences--diff-magit (file)
  "The row under the diff of FILE that opens it in magit, or an empty string."
  (let* ((root (and (file-name-absolute-p file) (not (file-remote-p file)) (file-exists-p file)
                    (locate-dominating-file file ".git")))
         (button (and root (neomoon-fences-magit-button root nil file))))
    (if button (concat button "\n") "")))

(defun neomoon-fences-diff-body (tool)
  "The diff of the tool_use block TOOL, or nil when it is no edit of a file."
  (let* ((input (alist-get 'input tool)) (file (alist-get 'file_path input))
         (edits (and (stringp file) (neomoon-fences--diff-edits (alist-get 'tool tool) input))))
    (when edits
      (let* ((id (alist-get 'id tool)) (all (eq (alist-get 'replace_all input) t))
             (body (with-memoization (gethash id neomoon-fences--diff-cache)
                     (let ((lines (neomoon-fences--diff-file-lines file)) (n -1))
                       (concat (and all (propertize "replace_all: every occurrence, first one shown\n" 'face 'neomoon-time))
                               (mapconcat (pcase-lambda (`(,old ,new))
                                            (neomoon-fences--diff-text
                                             file (neomoon-fences--diff-hunk lines old new) id (cl-incf n)))
                                          edits ""))))))
        ;; a Write is all added lines: nothing to mark
        (unless (or (equal (alist-get 'tool tool) "Write") (not (stringp id)) (> (length edits) 8))
          (neomoon-difft-offer id (lambda () (neomoon-fences--diff-pairs file edits all))))
        (concat (neomoon-difft-painted body) (neomoon-fences--diff-magit file))))))

(defun neomoon-fences-diff-visit ()
  "Visit the file of the diff line at point, at its line."
  (interactive)
  (pcase-let ((`(,file . ,line) (get-text-property (point) 'neomoon-fences-diff-line)))
    (unless file (user-error "Not on a diff line"))
    (unless (file-exists-p file) (user-error "%s is not there now" file))
    (pop-to-buffer (find-file-noselect file))
    (goto-char (point-min))
    (forward-line (1- line))))


;;;; Buttons
;; Copy under every code block, Eval under elisp of a session's own reply.

(defconst neomoon-fences-buttons-eval-languages '("elisp" "emacs-lisp")
  "The fence languages whose block gets Eval.")

(defun neomoon-fences--buttons-flat (text width)
  "TEXT on one line, cut to WIDTH characters."
  (truncate-string-to-width (replace-regexp-in-string "[\n\r]+" " " text) width nil nil "..."))

(defun neomoon-fences-buttons-run (code)
  "Evaluate CODE, lexically; (OK . TEXT), its printed value or the error."
  (condition-case err
      (let ((print-circle t))
        (cons t (prin1-to-string (eval (car (read-from-string (format "(progn %s\n)" code))) t))))
    (error (cons nil (error-message-string err)))))

(defun neomoon-fences-buttons-eval (role code)
  "Evaluate the block CODE here, show the outcome and tell ROLE's session."
  (let* ((hash (substring (secure-hash 'sha1 code) 0 8))
         (result (neomoon-fences-buttons-run code)) (ok (car result)))
    (message (if ok "=> %s" "error: %s") (neomoon-fences--buttons-flat (cdr result) 200))
    (neomoon-widget-answer role (format (if ok "[eval %s => %s]" "[eval %s error: %s]") hash
                                   (neomoon-fences--buttons-flat (cdr result) 120)))))

(defun neomoon-fences--buttons-row (lang code)
  "The buttons of the LANG block CODE."
  (let ((role (car neomoon-widget-context)))
    (concat (neomoon-widget-button "Copy" 'secondary
                              (lambda ()
                                (kill-new code)
                                (message "Copied %d lines" (length (split-string code "\n"))))
                              :help "Copy this block")
            (and role (member (downcase lang) neomoon-fences-buttons-eval-languages)
                 (concat " " (neomoon-widget-button "Eval" 'secondary
                                               (lambda () (neomoon-fences-buttons-eval role code))
                                               :confirm t
                                               :help "Evaluate this block in this Emacs (press twice)"))))))

(defun neomoon-fences--buttons-fence (draw lang body)
  "The fence LANG with BODY as DRAW gives it, with the buttons after code."
  (let ((drawn (and draw (funcall draw lang body))))
    (cond ((string-empty-p (string-trim body)) drawn)
          ((null drawn) (concat (propertize body 'face 'neomoon-code) "\n" (neomoon-fences--buttons-row lang body)))
          ((not (memq 'neomoon-code (ensure-list (get-text-property 0 'face drawn)))) drawn)
          ;; code that already ends in a button: the row goes on
          ((get-text-property (1- (length drawn)) 'neomoon-widget drawn)
           (concat drawn " " (neomoon-fences--buttons-row lang body)))
          (t (concat drawn "\n" (neomoon-fences--buttons-row lang body))))))

(defun neomoon-fences--buttons-hook (&rest _)
  "Put the buttons around the fence function, outermost, once."
  (remove-function neomoon-md-fence-function #'neomoon-fences--buttons-fence)
  (add-function :around neomoon-md-fence-function #'neomoon-fences--buttons-fence '((depth . -90))))


;;;; Formatting
;; Elisp read and printed again to fit, JSON pretty printed, comments kept.

(defconst neomoon-fences-format-max 20000 "Longer blocks are left as written.")
(defconst neomoon-fences-format-cache-max 300 "Results kept before the table is emptied.")
(defvar neomoon-fences--format-cache (make-hash-table :test #'equal)
  "The formatted text of a block, or nil, by (WIDTH LANGUAGE HASH).")
(defvar neomoon-fences--format-buffer nil "The hidden Emacs Lisp buffer the formatter works in.")
(defvar read-eval)

(defun neomoon-fences-format-width ()
  "The columns a code line may use where the current buffer is shown."
  (let ((window (get-buffer-window (current-buffer) t)))
    (max 30 (if window (- (window-max-chars-per-line window) 2) 78))))

(defun neomoon-fences--format-wide-p (code width)
  "Non-nil when a line of CODE is wider than WIDTH."
  (seq-some (lambda (l) (> (string-width l) width)) (split-string code "\n")))

(defun neomoon-fences--format-keep (head)
  "How many arguments of a form headed by HEAD stay on its first line."
  (cond ((not (symbolp head)) 0)
        ((eq (get head 'lisp-indent-function) 'defun) 2)
        (t 1)))

(defun neomoon-fences--format-insert (form width)
  "Insert FORM at point, breaking the lines that would pass WIDTH."
  (let ((one (prin1-to-string form)))
    (if (or (not (consp form)) (not (proper-list-p form))
            (and (<= (+ (current-column) (string-width one)) width) (not (string-search "\n" one))))
        (insert one)
      (let ((keep (neomoon-fences--format-keep (car form))) (n 0))
        (insert "(")
        (neomoon-fences--format-insert (car form) width)
        (dolist (arg (cdr form))
          (if (<= (cl-incf n) keep) (insert " ")
            (insert "\n")
            (lisp-indent-line))
          (neomoon-fences--format-insert arg width))
        (insert ")")))))

(defun neomoon-fences--format-work ()
  "The hidden formatting buffer, emptied and in Emacs Lisp mode."
  (unless (buffer-live-p neomoon-fences--format-buffer)
    (setq neomoon-fences--format-buffer (generate-new-buffer " *neomoon-code-format*"))
    (with-current-buffer neomoon-fences--format-buffer (delay-mode-hooks (emacs-lisp-mode))))
  (with-current-buffer neomoon-fences--format-buffer (erase-buffer))
  neomoon-fences--format-buffer)

(defun neomoon-fences--format-elisp (code width)
  "CODE, elisp, read and printed again within WIDTH; nil when unreadable."
  (let ((forms (condition-case nil
                   (with-temp-buffer
                     (insert code)
                     (goto-char (point-min))
                     (let (read-eval forms)
                       (while (progn (skip-chars-forward " \t\n") (not (eobp)))
                         (push (read (current-buffer)) forms))
                       (nreverse forms)))
                 (error nil))))
    (when forms
      (with-current-buffer (neomoon-fences--format-work)
        (let ((print-circle t) (print-length nil) (print-level nil) (print-escape-newlines nil)
              (print-quoted t) (first t) wide)
          (dolist (form forms)
            (unless first (insert (if wide "\n\n" "\n")))
            (let ((from (point)))
              (neomoon-fences--format-insert form width)
              (setq wide (> (count-lines from (point)) 1) first nil))))
        (buffer-string)))))

(defun neomoon-fences--format-indent (code)
  "CODE, elisp with comments, indented by Emacs Lisp mode."
  (with-current-buffer (neomoon-fences--format-work)
    (insert code)
    (condition-case nil (indent-region (point-min) (point-max)) (error nil))
    (buffer-string)))

(defun neomoon-fences--format-json (code)
  "CODE, JSON, pretty printed; nil when it does not parse."
  (condition-case nil
      (with-temp-buffer
        (insert code)
        (json-pretty-print-buffer)
        (and (> (buffer-size) 0) (string-trim-right (buffer-string))))
    (error nil)))

(defun neomoon-fences-format (language code &optional width)
  "CODE of a fence in LANGUAGE formatted for WIDTH, or nil to keep it.
WIDTH defaults to that of the window showing the current buffer."
  (let* ((lang (downcase language)) (width (or width (neomoon-fences-format-width)))
         (elisp (member lang '("elisp" "emacs-lisp"))))
    (when (and (or elisp (equal lang "json")) (<= (length code) neomoon-fences-format-max))
      (let* ((key (list width lang (secure-hash 'sha1 code)))
             (hit (gethash key neomoon-fences--format-cache 'none)))
        (if (not (eq hit 'none)) hit
          (when (>= (hash-table-count neomoon-fences--format-cache) neomoon-fences-format-cache-max)
            (clrhash neomoon-fences--format-cache))
          (puthash key
                   (let ((out (condition-case nil
                                  (cond ((and elisp (string-search ";" code)) (neomoon-fences--format-indent code))
                                        ((not (neomoon-fences--format-wide-p code width)) nil)
                                        (elisp (neomoon-fences--format-elisp code width))
                                        (t (neomoon-fences--format-json code)))
                                (error nil))))
                     (and out (not (equal out code)) out))
                   neomoon-fences--format-cache))))))

(defun neomoon-fences--format-fence (draw lang body)
  "The fence LANG as DRAW gives it for the formatted BODY, else that as code."
  (let ((new (neomoon-fences-format lang body)))
    (or (and draw (funcall draw lang (or new body)))
        (and new (propertize new 'face 'neomoon-code)))))

(defun neomoon-fences--format-hook (&rest _)
  "Put the formatter around the fence function, once, inside the buttons."
  (remove-function neomoon-md-fence-function #'neomoon-fences--format-fence)
  (add-function :around neomoon-md-fence-function #'neomoon-fences--format-fence '((depth . -80))))


;;;; Mermaid
;; A diagram rendered by `mmdr' under the root's cache; drawing never waits.

(defvar neomoon-fences--mermaid-pruned nil "Non-nil once the cache was pruned this session.")
(defvar neomoon-fences--mermaid-state (make-hash-table :test #'equal)
  "The state of a diagram by hash: `run', or the reason it failed.")
(defvar neomoon-fences--mermaid-running 0 "Renders in progress.")

(defun neomoon-fences--mermaid-hash (code)
  "The hash that names the diagram of CODE."
  (substring (secure-hash 'sha1 (concat (string-join neomoon-fences-mermaid-command " ") "\n" code)) 0 16))

(defun neomoon-fences--mermaid-file (hash &optional ext)
  "The cache file of diagram HASH, with extension EXT (default svg)."
  (neomoon-root-file (format ".neomoon/cache/diagrams/%s.%s" hash (or ext "svg"))))

(defun neomoon-fences--mermaid-redraw ()
  "Mark every open view dirty and draw it when idle."
  (mapc #'neomoon-view-mark-dirty (neomoon-view-buffers))
  (neomoon-idle #'neomoon-view-flush 'neomoon-fences-mermaid))

(defun neomoon-fences--mermaid-prune ()
  "Delete the cached files past `neomoon-fences-mermaid-keep-days' or
`neomoon-fences-mermaid-keep'."
  (let* ((dir (file-name-directory (neomoon-fences--mermaid-file "x")))
         (now (float-time))
         (files (sort (mapcar (lambda (f)
                                (cons f (float-time (file-attribute-modification-time
                                                     (file-attributes f)))))
                              (directory-files dir t "\\.\\(svg\\|mmd\\|tmp\\)\\'"))
                      (lambda (a b) (> (cdr a) (cdr b)))))
         (n 0))
    (dolist (f files)
      (when (or (> (- now (cdr f)) (* 86400 neomoon-fences-mermaid-keep-days))
                (> (setq n (1+ n)) neomoon-fences-mermaid-keep))
        (ignore-errors (delete-file (car f)))))))

(defun neomoon-fences--mermaid-done(hash code output)
  "Record the end of the job HASH: CODE is its exit status, OUTPUT its text."
  (cl-decf neomoon-fences--mermaid-running)
  (let ((out (neomoon-fences--mermaid-file hash)))
    (if (and (eq code 0) (file-regular-p (concat out ".tmp")))
        (progn (rename-file (concat out ".tmp") out t) (remhash hash neomoon-fences--mermaid-state))
      (ignore-errors (delete-file (concat out ".tmp")))
      (puthash hash (let ((l (car (split-string (string-trim output) "\n" t))))
                      (cond (l (truncate-string-to-width l 100))
                            ((symbolp code) (format "%s" code))
                            (t (format "exit %s" code))))
               neomoon-fences--mermaid-state)))
  (ignore-errors (delete-file (neomoon-fences--mermaid-file hash "mmd")))
  (neomoon-fences--mermaid-redraw))

(defun neomoon-fences--mermaid-start (hash code)
  "Render CODE as diagram HASH in the background, unless it is busy."
  (when (< neomoon-fences--mermaid-running neomoon-fences-mermaid-jobs)
    (condition-case nil
        (let ((out (neomoon-fences--mermaid-file hash)) (src (neomoon-fences--mermaid-file hash "mmd")))
          (unless neomoon-fences--mermaid-pruned
            (setq neomoon-fences--mermaid-pruned t)
            (ignore-errors (neomoon-fences--mermaid-prune)))
          (neomoon-file-write src code)
          (puthash hash 'run neomoon-fences--mermaid-state)
          (cl-incf neomoon-fences--mermaid-running)
          (neomoon-proc-run (append neomoon-fences-mermaid-command
                               (list "-e" "svg" "-i" src "-o" (concat out ".tmp")))
                       (lambda (status output) (neomoon-fences--mermaid-done hash status output))
                       10))
      (error (puthash hash "cannot write the cache" neomoon-fences--mermaid-state)))))

(defun neomoon-fences--mermaid-draw (code)
  "The diagram of CODE as a string, or nil to leave it as code."
  (let* ((hash (neomoon-fences--mermaid-hash code)) (state (gethash hash neomoon-fences--mermaid-state))
         (file (neomoon-fences--mermaid-file hash)))
    (cond ((> (length code) neomoon-fences-mermaid-max) nil)
          ((and (null state) (file-regular-p file))
           (neomoon-transcript-inline-image "mermaid" file))
          ((stringp state)
           (concat (propertize code 'face 'neomoon-code) "\n"
                   (propertize (format "⚠ diagram not drawn: %s" state) 'face 'neomoon-time)))
          ((null state)
           (neomoon-defer (lambda () (neomoon-fences--mermaid-start hash code)) 0.5 (list 'neomoon-fences-mermaid hash))
           nil))))

(defun neomoon-fences--mermaid-fence (draw lang body)
  "The mermaid fence BODY as a diagram, else what DRAW gives LANG and BODY."
  (or (and (equal lang "mermaid") (neomoon-fences--mermaid-draw body))
      (and draw (funcall draw lang body))))

(defun neomoon-fences--mermaid-state-of (_role block)
  "The states of the mermaid sources in the text of BLOCK, as a list."
  (let ((text (or (alist-get 'text block) "")) (pos 0) states)
    (while (string-match "^[ \t]*```mermaid[ \t]*\n\\(\\(?:.*\n\\)*?\\)[ \t]*```" text pos)
      (setq pos (match-end 0))
      (let ((hash (neomoon-fences--mermaid-hash (string-remove-suffix "\n" (match-string 1 text)))))
        (push (list hash (gethash hash neomoon-fences--mermaid-state)
                    (file-regular-p (neomoon-fences--mermaid-file hash)))
              states)))
    states))

(defun neomoon-fences--mermaid-state-advice (orig role block)
  "ORIG's state of BLOCK in ROLE's transcript, plus that of its diagrams."
  (let ((base (funcall orig role block)) (mine (neomoon-fences--mermaid-state-of role block)))
    (if mine (cons mine base) base)))

(defun neomoon-fences--mermaid-hook (&rest _)
  "Put the drawing around the fence function and the state, once."
  (remove-function neomoon-md-fence-function #'neomoon-fences--mermaid-fence)
  (add-function :around neomoon-md-fence-function #'neomoon-fences--mermaid-fence '((depth . -50)))
  (advice-add 'neomoon-transcript-inline-state :around #'neomoon-fences--mermaid-state-advice))


;;;; Apps
;; One form per feature; :was is its id before the rename, :aliases its old variables.

(neomoon-app neomoon-fences-diff :was nm-diff
  :needs (files "reads the edited file")
  :points ((neomoon-transcript-tools-input-functions . neomoon-fences-diff-body)
           (neomoon-setup-hook . neomoon-difft-watch)))
(neomoon-app neomoon-fences-buttons :was nm-code-buttons
  :points ((neomoon-setup-hook . neomoon-fences--buttons-hook)))
(neomoon-app neomoon-fences-format :was nm-code-format
  :points ((neomoon-setup-hook . neomoon-fences--format-hook)))
(neomoon-app neomoon-fences-mermaid :was nm-mermaid
  :needs (files "runs the renderer and keeps its diagrams on the host")
  :aliases ((nm-mermaid-command . neomoon-fences-mermaid-command)
            (nm-mermaid-jobs . neomoon-fences-mermaid-jobs) (nm-mermaid-max . neomoon-fences-mermaid-max)
            (nm-mermaid-keep-days . neomoon-fences-mermaid-keep-days)
            (nm-mermaid-keep . neomoon-fences-mermaid-keep))
  :points ((neomoon-setup-hook . neomoon-fences--mermaid-hook)))
(provide 'neomoon-fences)
;;; neomoon-fences.el ends here
