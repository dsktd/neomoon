;;; neomoon-command.el --- A shell command as text to read: laid out, each language in its colours -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; `neomoon-command-text' gives a command as it is shown.  The code inside it, a string after `-c' or
;; a here-document, is taken out first and stands as one character of `neomoon-command--marks' while
;; the shell around it is laid out (shfmt) and coloured; then each piece goes back in, unquoted, laid
;; out (Python: ruff) and coloured as what it is.  A command that is only `bash -c STRING' is shown
;; as the STRING.  What cannot be read stays as it was written: nothing is ever left out.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(declare-function treesit-language-available-p "treesit.c")


;;;; Languages

(defconst neomoon-command--languages
  '(("python3?" python "py") ("bash\\|sh\\|zsh" sh "sh" "bash") ("nu" nu "nu") ("node" js "js" "mjs")
    (nil elisp "el") (nil json "json") (nil toml "toml") (nil nix "nix") (nil rust "rs"))
  "Each (PROGRAM LANGUAGE EXTENSION...); PROGRAM runs code given it, a regexp.")

(defconst neomoon-command--modes
  '((python python-mode) (sh sh-mode) (nu nushell-ts-mode . nu) (js js-mode) (elisp emacs-lisp-mode)
    (json js-json-mode) (toml conf-toml-mode) (nix nix-mode) (rust rust-ts-mode . rust))
  "Each (LANGUAGE MODE . GRAMMAR): the mode that colours it, and what that needs.")

(defun neomoon-command--colour (text language)
  "TEXT in the colours of LANGUAGE, or as it is where nothing here knows them."
  (pcase-let ((`(,mode . ,grammar) (alist-get language neomoon-command--modes)))
    (if (not (and mode (fboundp mode)
                  (or (not grammar) (and (fboundp 'treesit-language-available-p) (treesit-language-available-p grammar)))))
        text
      (with-current-buffer (get-buffer-create (format " *neomoon-command %s*" language))
        (unless (derived-mode-p mode) (let ((inhibit-message t)) (delay-mode-hooks (funcall mode))))
        (erase-buffer)
        (insert text)
        (ignore-errors (font-lock-ensure))
        (let ((pos (point-min)))
          (while (< pos (point-max))
            (let ((next (next-property-change pos nil (point-max))) (face (get-text-property pos 'face)))
              (set-text-properties pos next (and face (list 'face face)))
              (setq pos next))))
        (buffer-string)))))

(defconst neomoon-command--formatters
  '((sh "shfmt" "-ln" "bash" "-i" "2" "-ci" "-bn") (python "ruff" "format" "--isolated" "--line-length" "100" "-"))
  "Each (LANGUAGE PROGRAM ARGUMENT...), which lays out its standard input.")

(defun neomoon-command--format (text language)
  "TEXT laid out as LANGUAGE.
As it is where its formatter is absent or cannot read it."
  (pcase-let ((`(,program . ,args) (alist-get language neomoon-command--formatters)))
    (if (not (and program (executable-find program))) text
      (with-temp-buffer
        (insert text)
        (let ((default-directory "/"))
          (if (eql 0 (ignore-errors (apply #'call-process-region nil nil program t '(t nil) nil args)))
              (string-trim-right (buffer-string))
            text))))))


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

(defun neomoon-command--take ()
  "Take the code out of the command in this buffer, a mark in its place.
Return the pieces in order, each (LANGUAGE TEXT BLOCK), BLOCK non-nil for a
here-document."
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
           ((and fresh (let ((case-fold-search nil)) (looking-at neomoon-command--run-re)) (memq (char-after (match-end 0)) '(?' ?\")))
            (let ((language (neomoon-command--language-of (match-string-no-properties 1))) (beg (match-end 0)))
              (goto-char beg)
              (let* ((quote (string (char-after))) (text (neomoon-command--word)))
                (when (and text (not (string-blank-p text)))
                  (take beg (point) language text nil)
                  (goto-char beg) (insert quote) (forward-char) (insert quote)))))
           (t (forward-char))))))
    (nreverse pieces)))


;;;; Showing it

(defun neomoon-command--piece (language text)
  "The code TEXT of LANGUAGE as it is shown."
  (let ((text (string-trim text "\\(?:[ \t]*\n\\)+" "[ \t\n]+")))
    (if (eq language 'sh) (neomoon-command--shell text)
      (neomoon-command--colour (neomoon-command--format text language) language))))

(defun neomoon-command--shell (command)
  "The shell COMMAND as it is shown."
  (with-temp-buffer
    (insert command)
    (let ((pieces (neomoon-command--take)))
      (if (and (equal (length pieces) 1) (eq (caar pieces) 'sh)
               (string-match-p (format "\\`[ \t\n]*\\(?:/[a-z/]+/\\)?\\(?:ba\\|z\\)?sh +-l?c +['\"]%c['\"][ \t\n]*\\'" neomoon-command--marks)
                               (buffer-string)))
          (neomoon-command--piece 'sh (nth 1 (car pieces)))   ; the wrapper says nothing
        (let ((shell (neomoon-command--colour (neomoon-command--format (buffer-string) 'sh) 'sh)))
          (erase-buffer)
          (insert shell)
          (goto-char (point-min))
          (cl-loop for (language text block) in pieces for mark from neomoon-command--marks
                   do (let ((shown (neomoon-command--piece language text)))
                        (search-forward (string mark))
                        (delete-char -1)
                        (insert (if (or block (not (string-search "\n" shown))) shown (concat "\n" shown "\n")))))
          (buffer-string))))))

(defvar neomoon-command--cache (make-hash-table :test #'equal) "A command to its text as shown.")

(defun neomoon-command-text (command)
  "The shell COMMAND laid out and coloured, the code inside it too.
There is no last newline."
  (or (gethash command neomoon-command--cache)
      (let ((text (condition-case nil (neomoon-command--shell command) (error command))))
        (when (> (hash-table-count neomoon-command--cache) 200) (clrhash neomoon-command--cache))
        (puthash command text neomoon-command--cache))))

(provide 'neomoon-command)
;;; neomoon-command.el ends here
