;;; neomoon-command.el --- A shell command as text to read: laid out, each language in its colours -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; `neomoon-command-text' gives a command as it is shown.  The code inside it, a string after `-c' or
;; a here-document, is taken out first and stands as one character of `neomoon-command--marks' while
;; the shell around it is laid out (shfmt) and coloured; then each piece goes back in, unquoted, laid
;; out (Python: ruff) and coloured as what it is.  A command that only gives code to its program,
;; `bash -c STRING' or `python3 - <<EOF', is shown as the code: its sign has the language.  A `timeout' around the whole command is no part of it but its limit
;; (`neomoon-command-limit'); the script of a `sed -i' is a diff below its line (neomoon-sed); one inside it is shown as "≤60s", a display over the real text.  What
;; cannot be read stays as it was written.  `on HOST COMMAND' runs on another of the user's hosts:
;; the name of the host stands before the command.
;;
;; What is a command, an option or a program that runs another command is read off the parse
;; (tree-sitter).  Without the grammar, as on the phone, there are only the colours of the mode.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'neomoon-sed)
(declare-function treesit-language-available-p "treesit.c")
(declare-function treesit-node-child "treesit.c")
(declare-function treesit-node-child-by-field-name "treesit.c")
(declare-function treesit-node-children "treesit")
(declare-function treesit-node-end "treesit.c")
(declare-function treesit-node-field-name "treesit")
(declare-function treesit-node-start "treesit.c")
(declare-function treesit-node-text "treesit")
(declare-function treesit-node-type "treesit.c")
(declare-function treesit-parser-create "treesit.c")
(declare-function treesit-parser-root-node "treesit.c")
(declare-function treesit-query-capture "treesit.c")
(declare-function treesit-query-compile "treesit.c")


;;;; Languages

(defconst neomoon-command--languages
  '(("python3?" python "py" "python") ("bash\\|sh\\|zsh" sh "sh" "bash" "shell") ("nu" nu "nu" "nushell")
    ("node" js "js" "mjs" "javascript") (nil elisp "el" "elisp" "emacs-lisp") (nil json "json") (nil toml "toml")
    (nil nix "nix") (nil rust "rs" "rust"))
  "Each (PROGRAM LANGUAGE NAME...); PROGRAM runs code given it, a regexp.
The NAMEs are those of its files' ends and of its code blocks.")

(defconst neomoon-command--modes
  '((python (python-ts-mode . python) (python-mode)) (sh (bash-ts-mode . bash) (sh-mode)) (nu (nushell-ts-mode . nu))
    (js (js-mode)) (elisp (emacs-lisp-mode)) (json (json-ts-mode . json) (js-json-mode)) (rust (rust-ts-mode . rust))
    (toml (toml-ts-mode . toml) (conf-toml-mode)) (nix (nix-ts-mode . nix) (nix-mode)))
  "Each (LANGUAGE (MODE . GRAMMAR)...): the modes that colour it, best first.")

(defvar treesit-font-lock-level)

(defun neomoon-command--mode (language)
  "The best mode for LANGUAGE that is here with its grammar, or nil."
  (car (seq-find (pcase-lambda (`(,mode . ,grammar))
                   (and (fboundp mode)
                        (or (not grammar) (and (fboundp 'treesit-language-available-p) (treesit-language-available-p grammar)))))
                 (alist-get language neomoon-command--modes))))

(defconst neomoon-command--runners
  '(("sudo" 0 "-u" "-g") ("env" 0 "-u" "-C") ("setsid" 0) ("nohup" 0) ("timeout" 1 "-k" "-s") ("on" 1))
  "Each (PROGRAM OPERANDS OPTION...) that runs the command after its own words.
OPERANDS words of its own come before that command; an OPTION takes a value.")

(defun neomoon-command--root (language)
  "The parse of this buffer as LANGUAGE, nil where its grammar is not here."
  (and (fboundp 'treesit-language-available-p) (treesit-language-available-p language) (require 'treesit nil t)
       (treesit-parser-root-node (treesit-parser-create language))))

(defconst neomoon-command--queries (make-hash-table :test #'equal) "Each query to itself compiled.")

(defun neomoon-command--nodes (language query)
  "The nodes that QUERY finds in this buffer, by its parse as LANGUAGE."
  (when-let* ((root (neomoon-command--root language)))
    (treesit-query-capture root (with-memoization (gethash query neomoon-command--queries) (treesit-query-compile language query))
                           nil nil t)))

(defun neomoon-command--run-by (words)
  "The words of the command that the command of WORDS runs, or nil."
  (when-let* ((runner (assoc (treesit-node-text (pop words) t) neomoon-command--runners)))
    (let ((operands (cadr runner)) found)
      (while (and words (not found))
        (let ((text (treesit-node-text (car words) t)))
          (cond ((member text (cddr runner)) (pop words))
                ((or (string-prefix-p "-" text) (and (equal (car runner) "env") (string-search "=" text))))
                ((> operands 0) (cl-decf operands))
                (t (setq found words))))
        (pop words))
      found)))

(defun neomoon-command--commands ()
  "The commands of the shell in this buffer, by its parse: each its words' nodes.
One that another runs, as `sudo' does, is there too."
  (cl-loop for command in (neomoon-command--nodes 'bash '((command) @c))
           append (cl-loop for words = (seq-filter (lambda (n) (member (treesit-node-field-name n) '("name" "argument")))
                                                   (treesit-node-children command t))
                           then (neomoon-command--run-by words)
                           while words collect words)))

(defun neomoon-command--face (node face)
  "Give the text of NODE the FACE if it has none."
  (unless (get-text-property (treesit-node-start node) 'face)
    (put-text-property (treesit-node-start node) (treesit-node-end node) 'face face)))

(defun neomoon-command--colour-option (word)
  "Colour the node WORD if it is an option, up to its value."
  (let* ((word (if (equal (treesit-node-type word) "concatenation") (treesit-node-child word 0) word))
         (text (treesit-node-text word t)) (beg (treesit-node-start word)))
    (when (and (equal (treesit-node-type word) "word") (string-prefix-p "-" text)
               (let ((letter (string-remove-prefix "-" (substring text 1))))
                 (and (not (string-empty-p letter)) (eq (char-syntax (aref letter 0)) ?w) (not (cl-digit-char-p (aref letter 0))))))
      (put-text-property beg (+ beg (or (string-search "=" text) (length text))) 'face 'font-lock-constant-face))))

(defun neomoon-command--colour-words (language)
  "Colour what the mode of LANGUAGE left plain in this buffer, by its parse."
  (pcase language
    ('sh (dolist (words (neomoon-command--commands))
           (when (equal (treesit-node-type (car words)) "word") (neomoon-command--face (car words) 'font-lock-function-call-face))
           (mapc #'neomoon-command--colour-option (cdr words)))
         (mapc #'neomoon-command--colour-option
               (neomoon-command--nodes 'bash '((declaration_command (word) @o) (unset_command (word) @o))))
         (dolist (test (neomoon-command--nodes 'bash '((test_operator) @o))) (neomoon-command--face test 'font-lock-constant-face))
         (dolist (word (neomoon-command--nodes 'bash '("until" @k))) (neomoon-command--face word 'font-lock-keyword-face)))
    ('nu (dolist (flag (neomoon-command--nodes 'nu '((short_flag) @o (long_flag) @o)))
           (put-text-property (treesit-node-start flag) (treesit-node-end (or (treesit-node-child-by-field-name flag "name") flag))
                              'face 'font-lock-constant-face))
         (dolist (word (neomoon-command--nodes 'nu '((where_command "where" @c)))) (neomoon-command--face word 'font-lock-function-call-face)))))

(defun neomoon-command--colour (text language)
  "TEXT in the colours of LANGUAGE, or as it is where nothing here knows them."
  (let ((mode (neomoon-command--mode language)))
    (if (not mode) text
      (with-current-buffer (get-buffer-create (format " *neomoon-command %s*" language))
        (unless (derived-mode-p mode)
          (let ((inhibit-message t) (treesit-font-lock-level 4)) (delay-mode-hooks (funcall mode))))
        (erase-buffer)
        (insert text)
        (ignore-errors (font-lock-ensure))
        (let ((pos (point-min)))
          (while (< pos (point-max))
            (let ((next (next-property-change pos nil (point-max))) (face (get-text-property pos 'face)))
              (set-text-properties pos next (and face (list 'face face)))
              (setq pos next))))
        (neomoon-command--colour-words language)
        (buffer-string)))))

(defconst neomoon-command--formatters
  '((sh "shfmt" "-ln" "bash" "-i" "2" "-ci" "-bn") (python "ruff" "format" "--quiet" "--isolated" "--line-length" "100" "-"))
  "Each (LANGUAGE PROGRAM ARGUMENT...), which lays out its standard input.")

(defun neomoon-command--nu-skip ()
  "Move over the Nushell string, comment or brackets at point, else a character."
  (cl-flet ((until (end)
              (while (not (or (eobp) (looking-at end))) (neomoon-command--nu-skip))
              (unless (eobp) (forward-char))))
    (cond ((looking-at "r\\(#+\\)'") (goto-char (match-end 0)) (search-forward (concat "'" (match-string 1)) nil 'end))
          ((looking-at "\\$?\\([\"'`]\\)")
           (let ((quote (string-to-char (match-string 1))) (filled (eq (char-after) ?$)))
             (goto-char (match-end 0))
             (while (not (or (eobp) (eq (char-after) quote)))
               (cond ((and (eq quote ?\") (eq (char-after) ?\\)) (forward-char (min 2 (- (point-max) (point)))))
                     ((and filled (eq (char-after) ?\()) (neomoon-command--nu-skip))
                     (t (forward-char))))
             (unless (eobp) (forward-char))))
          ((and (eq (char-after) ?#) (or (bobp) (memq (char-before) '(?\s ?\t ?\n)))) (end-of-line))
          ((eq (char-after) ?\() (forward-char) (until ")"))
          ((eq (char-after) ?\[) (forward-char) (until "]"))
          ((eq (char-after) ?{) (forward-char) (until "}"))
          ((not (eobp)) (forward-char)))))

(defconst neomoon-command--width 100 "The columns a line of code is laid out for.")

(defun neomoon-command--format-nu (text)
  "The Nushell TEXT with each statement on its own line.
One that is too wide has each step of its pipeline on its own."
  (with-temp-buffer
    (insert text)
    (goto-char (point-min))
    (let ((beg (copy-marker (point))) pipes)
      (cl-flet ((end-statement ()
                  (when (> (- (point) beg) neomoon-command--width)
                    (save-excursion (dolist (p pipes) (goto-char p) (delete-horizontal-space) (insert "\n"))))
                  (setq pipes nil)))
        (while (not (eobp))
          (cond ((and (eq (char-after) ?\;) (not (looking-at ";[ \t\n]*\\'")))
                 (end-statement)
                 (delete-char 1) (delete-horizontal-space)
                 (unless (eq (char-after) ?\n) (insert "\n"))
                 (set-marker beg (point)))
                ((eq (char-after) ?\n) (end-statement) (forward-char) (set-marker beg (point)))
                ((looking-at "| ") (push (copy-marker (point)) pipes) (forward-char))
                (t (neomoon-command--nu-skip))))
        (end-statement)))
    (buffer-string)))

(defvar neomoon-command-wait nil
  "Non-nil to wait for a formatter: for one command that somebody asked for.
A draw never waits (the user's typing would): it shows the text as it was
written, and is done again for the rows that the formatter's answer changes.")

(defconst neomoon-command--jobs-max 2 "Formatters that may run at once.")
(defvar neomoon-command--jobs nil "The (LANGUAGE . TEXT) being laid out or still to be, the oldest first.")
(defvar neomoon-command--running 0 "How many of `neomoon-command--jobs' run: the first ones.")
(defvar neomoon-command--waits nil "The jobs that the text being made waits for.")

(defun neomoon-command--format (text language)
  "TEXT laid out as LANGUAGE.
As it is where its formatter is absent, cannot read it or has yet to answer."
  (let ((program (car (alist-get language neomoon-command--formatters))) (job (cons language text)))
    (cond ((eq language 'nu) (neomoon-command--format-nu text))
          ((not (and program (executable-find program))) text)
          ((neomoon-command--kept (cons 'laid-out job)))
          (neomoon-command-wait
           (let (answer)
             (neomoon-command--lay-out job (lambda (laid) (setq answer laid)))
             (while (not answer) (accept-process-output nil 0.01))
             (neomoon-command--keep (cons 'laid-out job) (lambda () answer))))
          (t (push job neomoon-command--waits)
             (unless (member job neomoon-command--jobs)
               (setq neomoon-command--jobs (append neomoon-command--jobs (list job)))
               (neomoon-defer #'neomoon-command--pump 0 'neomoon-command))
             text))))

(defun neomoon-command--lay-out (job callback)
  "Run the formatter of JOB; CALLBACK gets its text laid out, or as it was."
  (pcase-let* ((`(,language . ,text) job) (default-directory "/")
               (coding-system-for-read 'utf-8-unix) (coding-system-for-write 'utf-8-unix)
               (proc (neomoon-proc-run (alist-get language neomoon-command--formatters)
                                       (lambda (code out) (funcall callback (if (eq code 0) (string-trim-right out) text))) 5)))
    (ignore-errors (process-send-string proc text) (process-send-eof proc))))   ; gone already: the callback knows

(defun neomoon-command--pump ()
  "Start the formatters there is room for."
  (while (and (< neomoon-command--running neomoon-command--jobs-max) (nth neomoon-command--running neomoon-command--jobs))
    (let ((job (nth neomoon-command--running neomoon-command--jobs)))
      (cl-incf neomoon-command--running)
      (neomoon-command--lay-out job (lambda (text) (neomoon-command--laid-out job text))))))

(defun neomoon-command--laid-out (job text)
  "Keep TEXT, the answer for JOB, draw the rows that wait for it, go on."
  (cl-decf neomoon-command--running)
  (setq neomoon-command--jobs (remove job neomoon-command--jobs))
  (neomoon-command--keep (cons 'laid-out job) (lambda () text))
  (dolist (buf (neomoon-view-buffers))
    (with-current-buffer buf
      (let ((pos (point-min)))
        (while (< pos (point-max))
          (when (member job (get-text-property pos 'neomoon-command-waits))
            (when-let* ((cell (neomoon-view-cell (neomoon-view-key-at pos)))) (setf (nth 1 cell) 'neomoon-view-stale))
            (neomoon-view-mark-dirty))
          (setq pos (next-single-property-change pos 'neomoon-command-waits nil (point-max)))))))
  (neomoon-defer #'neomoon-view-flush 0 'neomoon-command-draw)
  (neomoon-command--pump))


;;;; Reading the shell

(defconst neomoon-command--marks #xE000 "The first character that stands for a piece of code.")

(defun neomoon-command--paren ()
  "Move over the command substitution at point."
  (forward-char 2)
  (let ((depth 1))
    (while (and (> depth 0) (not (eobp)))
      (pcase (char-after)
        ((or ?' ?\") (neomoon-command--string))
        (?\\ (forward-char (min 2 (- (point-max) (point)))))
        (c (cond ((eq c ?\() (cl-incf depth)) ((eq c ?\)) (cl-decf depth)))
           (forward-char))))))

(defun neomoon-command--string ()
  "Move over the quoted string at point; what it says, nil when it has no end."
  (let ((quote (char-after)) (beg (1+ (point))) out done)
    (forward-char)
    (if (eq quote ?')
        (if (search-forward "'" nil t) (buffer-substring-no-properties beg (1- (point)))
          (goto-char (point-max)) nil)
      (while (not (or done (eobp)))
        (cond ((eq (char-after) ?\") (forward-char) (setq done t))
              ((looking-at "\\\\\\([$`\"\\\\]\\)") (push (match-string-no-properties 1) out) (goto-char (match-end 0)))
              ((looking-at "\\\\\n") (goto-char (match-end 0)))
              ((looking-at "\\$(")
               (let ((from (point))) (neomoon-command--paren) (push (buffer-substring-no-properties from (point)) out)))
              ((looking-at "[^\"\\\\$]+\\|[$\\\\]") (push (match-string-no-properties 0) out) (goto-char (match-end 0)))))
      (and done (string-join (nreverse out))))))

(defun neomoon-command--word ()
  "Move over the word at point, strings side by side; what it says, or nil."
  (let (out bad)
    (while (cond ((memq (char-after) '(?' ?\")) (let ((s (neomoon-command--string))) (if s (push s out) (setq bad t))) t)
                 ((looking-at "\\\\\\(.\\)") (push (match-string-no-properties 1) out) (goto-char (match-end 0)) t)
                 ((looking-at "\\$'") (setq bad t) nil)
                 ((looking-at "[^] \t\n;|&()<>'\"\\\\]") (push (match-string-no-properties 0) out) (goto-char (match-end 0)) t)))
    (and (not bad) (string-join (nreverse out)))))

(defconst neomoon-command--run-re
  (concat "\\(" (mapconcat (lambda (l) (car l)) (seq-filter #'car neomoon-command--languages) "\\|") "\\)"
          "\\(?: +\\(?:-[A-Za-z-]+\\|pipefail\\)\\)*? +-\\(?:[A-Za-z]*c\\|e\\) +")
  "Matches a program that runs the string after it as code.")

(defun neomoon-command--language-of (program)
  "The language of the code PROGRAM runs."
  (cadr (seq-find (lambda (l) (and (car l) (string-match-p (format "\\`\\(?:%s\\)\\'" (car l)) program))) neomoon-command--languages)))

(defun neomoon-command--document-language ()
  "The language of the here-document that starts at point, nil when unknown.
The file it is written to says it, or the program that reads it as code."
  (let* ((beg (save-excursion (skip-chars-backward "^;|&\n") (point)))
         (end (save-excursion (skip-chars-forward "^;|&\n") (point)))
         (before (buffer-substring-no-properties beg (point))) (part (buffer-substring-no-properties beg end)))
    (cond ((string-match "\\(?:>\\|\\_<tee\\(?: -a\\)?\\) *['\"]?[^ '\"\n]*\\.\\([a-z]+\\)\\_>" part)
           (let ((ext (match-string 1 part))) (cadr (seq-find (lambda (l) (member ext (cddr l))) neomoon-command--languages))))
          ((string-match "\\(?:\\`\\|[ /(]\\)\\([a-z0-9]+\\)\\(?: +-[A-Za-z]+\\)*\\(?: +-\\(?: .*\\)?\\)? *\\'" before)
           (neomoon-command--language-of (match-string 1 before))))))

(defconst neomoon-command--sed-re "sed\\(?1:\\(?: +-\\(?:[A-Za-z][^ \n'\"]*\\|-[a-z][-a-z]*\\(?:=[^ \n'\"]+\\)?\\)\\)+\\) +"
  "Matches a sed with its options, up to its script.")

(defun neomoon-command--sed (take)
  "Move over the options of the sed at point; TAKE its scripts if it edits files."
  (let* ((options (match-string-no-properties 1)) (extended (string-match-p " -[a-z]*[Er]" options)) (more t))
    (goto-char (match-end 0))
    (when (and (string-match-p " -\\(?:[nErsz]*i\\|-in-place\\)" options) (not (string-match-p " -\\(?:[A-Za-z]*f\\|-file\\)" options)))
      (while more
        (let* ((beg (point)) (script (neomoon-command--word)) (end (point))
               ;; the file says the language
               (file (save-excursion (and (re-search-forward "\\.[a-z]+\\_>" (save-excursion (skip-chars-forward "^;|&\n") (point)) t)
                                          (concat "a" (match-string-no-properties 0)))))
               (diff (and script (not (string-empty-p script)) (neomoon-sed-diff script file extended))))
          (when diff (funcall take beg end 'sed diff 'below))
          (setq more (and (looking-at " +-e +") (goto-char (match-end 0)))))))))

(defun neomoon-command--take ()
  "Take the code out of the command in this buffer, a mark in its place.
Return the pieces in order, each (LANGUAGE TEXT BLOCK), BLOCK non-nil for a
here-document and `below' for what is shown under the command's line."
  (let (pieces documents)
    (cl-flet ((take (beg end language text block)
                (delete-region beg end)
                (goto-char beg)
                (insert (+ neomoon-command--marks (length pieces)))
                (push (list language text block) pieces)))
      (goto-char (point-min))
      (while (not (eobp))
        (let ((fresh (or (bobp) (memq (char-before) '(?\s ?\t ?\n ?\; ?| ?& ?\( ?/ ?`)))))
          (cond
           ((memq (char-after) '(?' ?\")) (neomoon-command--string))
           ((eq (char-after) ?\\) (forward-char (min 2 (- (point-max) (point)))))
           ((and fresh (eq (char-after) ?#)) (end-of-line))
           ((looking-at "<<<") (forward-char 3))
           ((looking-at "<<\\(-?\\) *['\"\\\\]?\\([A-Za-z_][A-Za-z0-9_]*\\)['\"]?")
            (let ((next (match-end 0)) (tag (match-string-no-properties 2)))
              (setq documents (append documents (list (cons tag (neomoon-command--document-language)))))
              (goto-char next)))
           ((and documents (eq (char-after) ?\n))
            (forward-char)
            (pcase-dolist (`(,tag . ,language) documents)
              (let ((beg (point)))
                (if (not (re-search-forward (format "^\t*%s$" (regexp-quote tag)) nil t)) (goto-char (point-max))
                  (let ((end (copy-marker (line-beginning-position))))
                    (when (and language (< beg (1- end)))
                      (take beg (1- end) language (buffer-substring-no-properties beg (1- end)) t))
                    (goto-char end) (end-of-line)
                    (unless (eobp) (forward-char))
                    (set-marker end nil)))))
            (setq documents nil)
            (unless (or (eobp) (bobp)) (backward-char)))
           ((and fresh (let ((case-fold-search nil)) (looking-at neomoon-command--sed-re))) (neomoon-command--sed #'take))
           ((and fresh (let ((case-fold-search nil)) (looking-at neomoon-command--run-re)) (memq (char-after (match-end 0)) '(?' ?\")))
            (let ((language (neomoon-command--language-of (match-string-no-properties 1))) (beg (match-end 0)))
              (goto-char beg)
              (let* ((quote (string (char-after))) (text (neomoon-command--word)))
                (when (and text (not (string-blank-p text)))
                  (take beg (point) language text nil)
                  (goto-char beg) (insert quote) (forward-char) (insert quote)))))
           (t (forward-char))))))
    (nreverse pieces)))


;;;; Limits

(defconst neomoon-command--timeout-re
  "timeout\\(?: +\\(?:-[ks] *[^ \n]+\\|--?[a-z][a-z-]*\\(?:=[^ \n]+\\)?\\)\\)* +\\(?1:[0-9.]+\\)\\(?2:[smhd]?\\)\\(?: +\\|\\'\\)"
  "Matches `timeout' with its options; its groups are the time and the unit.")

(defun neomoon-command--simple-p (&optional pipes)
  "Whether one command alone goes from point to the end of the buffer.
With PIPES what it prints may go through others."
  (let ((ends (if pipes "[;&\n]\\|||" "[;|&\n]")) tag stop)
    (while (not (or stop (eobp)))
      (cond ((memq (char-after) '(?' ?\")) (neomoon-command--string))
            ((eq (char-after) ?\\) (forward-char (min 2 (- (point-max) (point)))))
            ((looking-at "\\$(") (neomoon-command--paren))
            ((looking-at "[<>]&\\|&>\\|<<<") (goto-char (match-end 0)))
            ((looking-at "<<-? *['\"\\\\]?\\([A-Za-z_][A-Za-z0-9_]*\\)['\"]?") (setq tag (match-string-no-properties 1)) (goto-char (match-end 0)))
            ((and tag (eq (char-after) ?\n))
             (unless (re-search-forward (format "^\t*%s$" (regexp-quote tag)) nil t) (setq stop t))
             (setq tag nil))
            ((looking-at "[ \t\n]+\\'") (goto-char (point-max)))
            ((looking-at ends) (setq stop t))
            (t (forward-char))))
    (not stop)))

(defun neomoon-command--take-limit ()
  "Take a `timeout' around the whole command out of this buffer; its seconds."
  (goto-char (point-min))
  (skip-chars-forward " \t\n")
  (let ((beg (point)))
    (when (looking-at neomoon-command--timeout-re)
      (let ((end (match-end 0))
            (secs (* (string-to-number (match-string 1)) (pcase (match-string 2) ("m" 60) ("h" 3600) ("d" 86400) (_ 1)))))
        (goto-char end)
        (when (and (not (eobp)) (> secs 0) (neomoon-command--simple-p))
          (delete-region beg end)
          secs)))))

;;;; Showing it

(defun neomoon-command--piece (language text)
  "The code TEXT of LANGUAGE as it is shown."
  (let ((text (string-trim text "\\(?:[ \t]*\n\\)+" "[ \t\n]+")))
    (if (eq language 'sh) (neomoon-command--shell text)
      (neomoon-command--colour (neomoon-command--format text language) language))))

(defconst neomoon-command--host-re "on +\\(?4:[a-z0-9][a-z0-9-]*\\) +"
  "Matches the start of a command that runs on another host, in group 4.")

(defconst neomoon-command--dir-re "cd +\\(?5:\"[^\"$`\\\n]+\"\\|'[^'\n]+'\\|[^- \t\n;|&()<>'\"\\$`*?{[][^ \t\n;|&()<>'\"\\$`*?{[]*\\) *&& *"
  "Matches a `cd' to a plain directory, in group 5, for the command after it.")

(defun neomoon-command--dir-label (dir)
  "The properties that show a `cd' to DIR, a word of the shell, as its folder."
  (let ((dir (string-trim dir "['\"]" "['\"]")))
    (list 'display (concat (abbreviate-file-name dir) " ▸ ") 'face 'neomoon-time 'help-echo (format "Runs in %s" dir))))

(defconst neomoon-command--store-re"\\`/nix/store/[a-z0-9]\\{32\\}-\\(?:.*/\\)?\\([^/]+\\)\\'"
  "Matches a program by its path in the Nix store, its name in group 1.")

(defun neomoon-command--show-runners ()
  "Show in the coloured shell of this buffer what stands around a command.
Each `timeout' is shown as its time, each `on HOST' as the host's name, a
`cd DIR &&' that starts a line as the folder, and a program of the Nix store
as its name alone."
  (dolist (words (neomoon-command--commands))
    (goto-char (treesit-node-start (car words)))
    (pcase (treesit-node-text (car words) t)
      ((and path (pred (string-match neomoon-command--store-re)))
       (add-text-properties (point) (treesit-node-end (car words)) (list 'display (match-string 1 path) 'help-echo path)))
      ("timeout" (when (looking-at neomoon-command--timeout-re)
                   (add-text-properties (point) (match-end 0)
                                        (list 'display (concat "≤" (match-string-no-properties 1)
                                                               (if (equal (match-string 2) "") "s" (match-string-no-properties 2)) " ")
                                              'face 'neomoon-time))))
      ("cd" (when (and (save-excursion (skip-chars-backward " \t") (bolp)) (looking-at neomoon-command--dir-re))
              (add-text-properties (point) (match-end 0) (neomoon-command--dir-label (match-string-no-properties 5)))))
      ("on" (when (looking-at neomoon-command--host-re)
              (add-text-properties (point) (match-end 0)
                                   (list 'display (concat (match-string-no-properties 4) " ▸ ")
                                         'face '(:inherit font-lock-type-face :weight bold)
                                         'help-echo (format "Ran on the host %s" (match-string-no-properties 4)))))))))

(defun neomoon-command--shell (command &optional whole)
  "The shell COMMAND as it is shown.
WHOLE says it is all there is: what is only around it is taken off."
  (with-temp-buffer
    (insert command)
    (let* ((pieces (neomoon-command--take)) (limit (and whole (neomoon-command--take-limit)))
           (text (neomoon-command--shown pieces whole)))
      (when limit
        (put-text-property 0 (length text) 'neomoon-command-limit (min limit (or (get-text-property 0 'neomoon-command-limit text) limit)) text))
      text)))

(defun neomoon-command--bare-p (pieces)
  "Whether the shell in this buffer only gives the one of PIECES to its program.
A shell with options of its own is not that: they change what the code does."
  (and (length= pieces 1)
       (string-match-p
        (format (if (eq (caar pieces) 'sh) "%s\\(?:ba\\|z\\)?sh +-l?c +['\"]%c['\"]%s"
                  "%s\\(?:python3?\\|nu\\|node\\)\\(?: +-[A-Za-z-]*\\)*\\(?: +['\"]%2$c['\"]%3$s\\| *<<[^\n]*\n%2$c\n[^\n]*[ \t\n]*\\'\\)")
                "\\`[ \t\n]*\\(?:/[a-z/]+/\\)?" neomoon-command--marks "\\(?: +2>&1\\)?[ \t\n]*\\'")
        (buffer-string))))

(defun neomoon-command--shown (pieces whole)
  "This buffer's shell with PIECES back in; WHOLE as `neomoon-command--shell'."
  (if (and whole (neomoon-command--bare-p pieces))
      (pcase-let ((`(,language ,text . ,_) (car pieces)))
        (if (eq language 'sh) (neomoon-command--shell (string-trim text) t) (neomoon-command--piece language text)))
    (let ((shell (neomoon-command--colour (neomoon-command--format (buffer-string) 'sh) 'sh)))
      (erase-buffer)
      (insert shell)
      (neomoon-command--show-runners)
      (goto-char (point-min))
      (cl-loop for (language text block) in pieces for mark from neomoon-command--marks
               if (eq block 'below)
               do (progn (search-forward (string mark))
                         (delete-char -1)
                         (insert (propertize "…" 'face 'neomoon-time))
                         (save-excursion
                           (end-of-line)
                           (while (get-text-property (min (1+ (point)) (point-max)) 'neomoon-command-below) (forward-line) (end-of-line))
                           (insert "\n" (propertize (string-remove-suffix "\n" text) 'neomoon-command-below t))))
               else
               do (let ((shown (neomoon-command--piece language text)))
                    (search-forward (string mark))
                    (delete-char -1)
                    (insert (if (or block (not (string-search "\n" shown))) shown (concat "\n" shown "\n")))))
      (buffer-string))))

(defvar neomoon-command--shown nil "What was shown lately: a command, or (LANGUAGE . CODE), to its text.")
(defvar neomoon-command--shown-before nil "The same, of the time before that.")
(setq neomoon-command--shown (make-hash-table :test #'equal)   ; new with each load of this file
      neomoon-command--shown-before (make-hash-table :test #'equal))

(defun neomoon-command--kept (key)
  "The text kept for KEY, or nil."
  (or (gethash key neomoon-command--shown) (gethash key neomoon-command--shown-before)))

(defun neomoon-command--keep (key make)
  "The text KEY is shown as: the one kept, else what the function MAKE returns.
The last 500 to 1000 looked at are kept; the others are unlikely to be opened.
One that waits for a formatter is not: its text says which."
  (or (gethash key neomoon-command--shown)
      (let* ((neomoon-command--waits nil) (text (or (neomoon-command--kept key) (funcall make))))
        (if neomoon-command--waits (propertize text 'neomoon-command-waits neomoon-command--waits)
          (when (>= (hash-table-count neomoon-command--shown) 500)
            (setq neomoon-command--shown-before neomoon-command--shown
                  neomoon-command--shown (make-hash-table :test #'equal)))
          (puthash key text neomoon-command--shown)))))

(defun neomoon-command-text (command)
  "The shell COMMAND laid out and coloured, the code inside it too.
There is no last newline."
  (neomoon-difft-painted (neomoon-command--keep command (lambda () (condition-case nil (neomoon-command--shell command t) (error command))))))

(defun neomoon-command-title (command)
  "COMMAND as it is written, a `cd' it starts with shown as its folder."
  (let ((text (copy-sequence command)))
    (when (string-match (concat "\\`" neomoon-command--dir-re) text)
      (add-text-properties 0 (match-end 0) (neomoon-command--dir-label (match-string 5 text)) text))
    text))

(defun neomoon-command-draft (command)
  "The shell COMMAND, still being written, in its colours only.
Half a command cannot be laid out, and its lines stay where they are.
It is not kept: the next moment it is another."
  (condition-case nil (neomoon-command--colour (substring-no-properties command) 'sh) (error command)))

(defun neomoon-command-language (command)
  "The language COMMAND is in: `python' or `nu' when it only runs that, else `sh'."
  (with-temp-buffer
    (insert command)
    (goto-char (point-min))
    (or (and (looking-at (concat "[ \t\n]*\\(?:" neomoon-command--timeout-re "\\|env +\\|[A-Za-z_]+=[^ \n]* +\\)*\\(?:[^ \t\n;|&]*/\\)?"
                                 "\\(?3:python3?\\|nu\\)\\(?:[ \t\n]\\|\\'\\)"))
             (let ((language (neomoon-command--language-of (match-string-no-properties 3))))
               (goto-char (match-end 3))
               (and (neomoon-command--simple-p t) language)))
        'sh)))

(defconst neomoon-command--kinds
  '((git "git" "gh" "neom-land") (search "[ef]?grep" "u?grep" "rg" "ag" "find" "bfs" "fd" "locate" "which") (delete "rm" "rmdir")
    (read "cat" "bat" "head" "tail" "less" "ls" "tree" "wc" "stat" "file" "cut" "sort" "awk" "jq" "diff" "sed" "du" "df")
    (files "mkdir" "cp" "mv" "ln" "chmod" "touch" "tar" "unzip") (test "neom-ert" "neom-gate" "pytest" "shellcheck")
    (nix "nix" "nix-[a-z-]+" "nixfmt" "home-manager") (rust "cargo" "rustc" "rustfmt") (web "curl" "wget") (wait "sleep")
    (container "podman" "docker") (build "make" "just" "ninja" "npm" "go"))
  "What the first program of a command does: (KIND REGEXP...).")

(defconst neomoon-command--before-re
  (concat "\\(?:[ \t\n(]\\|" neomoon-command--timeout-re "\\|[A-Za-z_][A-Za-z0-9_]*=\\(?:\"[^\"]*\"\\|'[^']*'\\|[^ \n'\"]*\\)\\(?:[ \n;]\\|\\'\\)"
          "\\|\\(?:cd\\|set\\|export\\|mkdir -p\\)\\_>[^;&|\n]*\\(?:&&\\|[;\n]\\)"
          "\\|" neomoon-command--host-re
          "\\|\\(?:sudo\\|env\\|exec\\|time\\|command\\|nohup\\)\\_> +\\|nice\\(?: +-n *[0-9]+\\| +-[0-9]+\\)? +\\|[^ \n;&|]*neomoon-track\\(?: +--\\)? +\\)")
  "Matches what comes before the program a command is about.")

(defun neomoon-command-kind (command)
  "What COMMAND does, for its icon: a kind of `neomoon-command--kinds' by its
first program of weight, else its language (`neomoon-command-language')."
  (let ((language (neomoon-command-language command)))
    (if (not (eq language 'sh)) language
      (with-temp-buffer
        (insert command)
        (goto-char (point-min))
        (while (and (not (eobp)) (looking-at neomoon-command--before-re)) (goto-char (match-end 0)))
        (let ((case-fold-search nil) (program (and (looking-at "\\(?:[^ \t\n;|&]*/\\)?\\([^ \t\n;|&/]+\\)") (match-string 1))))
          (cond ((null program) 'sh)
                ((and (equal program "sed") (looking-at "[^\n;|&]*? \\(?:-[A-Za-z]*i\\|--in-place\\)")) 'edit)
                ((and (equal program "cargo") (looking-at "[^\n;|&]* \\(?:test\\|nextest\\)\\_>")) 'test)
                ((car (seq-find (lambda (k) (seq-some (lambda (re) (string-match-p (concat "\\`\\(?:" re "\\)\\'") program)) (cdr k)))
                                neomoon-command--kinds)))
                (t 'sh)))))))

(defun neomoon-command-code (name code)
  "CODE of a block named NAME in the colours of its language, as it is written.
Nil when the language is not known here."
  (when-let* ((language (cadr (seq-find (lambda (l) (member (car (split-string name)) (cddr l))) neomoon-command--languages)))
              ((neomoon-command--mode language)) (key (cons language code)))
    (neomoon-command--keep key (lambda () (neomoon-command--colour code language)))))

(defun neomoon-command-limit (command)
  "The seconds the `timeout' around the whole COMMAND gives it, or nil."
  (let ((text (neomoon-command-text command)))
    (and (not (string-empty-p text)) (get-text-property 0 'neomoon-command-limit text))))

(provide 'neomoon-command)
;;; neomoon-command.el ends here
