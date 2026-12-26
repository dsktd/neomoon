;;; neomoon-sed.el --- The edits a sed script makes, as a diff -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: tools
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; `neomoon-sed-diff' draws what a script says it changes: a substitution as its old and new text, a
;; deletion, inserted lines; where, and how often, is on the hunk's header.  difftastic marks the
;; changed tokens in the edited file's language (neomoon-difft).  The file itself is not read: it has
;; changed since.  A pattern that is no plain text stays a pattern.  A script with anything else in it
;; (groups, labels, the hold space) gives nil and is shown as it was written.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(declare-function neomoon-difft-fragment "neomoon-difft")

(defun neomoon-sed--until (delimiter)
  "Move over the text from point to DELIMITER and that; the text, or nil."
  (let ((beg (point)) set)
    (while (not (or (eobp) (and (not set) (eq (char-after) delimiter))))
      (cond ((eq (char-after) ?\\) (forward-char))
            ((and (not set) (eq (char-after) ?\[)) (setq set t) (when (looking-at "\\[^?\\]") (goto-char (1- (match-end 0)))))
            ((and set (eq (char-after) ?\])) (setq set nil)))
      (unless (eobp) (forward-char)))
    (unless (eobp)
      (prog1 (buffer-substring-no-properties beg (point)) (forward-char)))))

(defun neomoon-sed--where ()
  "Move over the address at point; its text, empty when there is none."
  (let ((beg (point)))
    (while (cond ((looking-at "[0-9]+\\(?:~[0-9]+\\)?\\|\\$") (goto-char (match-end 0)))
                 ((eq (char-after) ?/) (forward-char) (and (neomoon-sed--until ?/) (progn (skip-chars-forward "IM") t))))
      (when (looking-at " *, *\\([+~]\\)?") (goto-char (match-end 0))))
    (skip-chars-forward " ")
    (skip-chars-forward "!")
    (string-trim (buffer-substring-no-properties beg (point)))))

(defun neomoon-sed--plain (pattern delimiter extended)
  "The text the regexp PATTERN stands for, or nil when it matches others too.
DELIMITER is the character around it; EXTENDED says that it is of sed -E."
  (let ((i 0) (n (length pattern)) out bad)
    (while (and (< i n) (not bad))
      (let* ((c (aref pattern i)) (next (and (< (1+ i) n) (aref pattern (1+ i)))))
        (cond ((and (eq c ?\\) next)
               (cond ((eq next ?n) (push ?\n out))
                     ((eq next ?t) (push ?\t out))
                     ((or (eq next delimiter) (memq next (append ".*[]^$/\\\"'`-" (and extended "(){}+?|") nil))) (push next out))
                     (t (setq bad t)))
               (cl-incf i))
              ((or (memq c '(?* ?\[)) (and (eq c ?.) (eq next ?*)) (and extended (memq c (append "(){}+?|" nil)))) (setq bad t))
              (t (push c out))))
      (cl-incf i))
    (and (not bad) (apply #'string (nreverse out)))))

(defun neomoon-sed--new (text delimiter old)
  "The replacement TEXT as it is written into the file.
OLD, what was matched when that is known, is in the place of each &."
  (let ((case-fold-search nil))
    (replace-regexp-in-string
     "\\\\\\(?:.\\|\n\\)\\|&"
     (lambda (m) (cond ((equal m "&") (or old m))
                       ((equal m "\\n") "\n") ((equal m "\\t") "\t")
                       ((or (eq (aref m 1) delimiter) (memq (aref m 1) '(?& ?/ ?\\ ?\n))) (substring m 1))
                       (t m)))
     text t t)))

(defun neomoon-sed--substitution (where extended)
  "Read the substitution at point, after its s; WHERE is its address."
  (let* ((delimiter (char-after)) (pattern (progn (forward-char) (neomoon-sed--until delimiter)))
         (new (and pattern (neomoon-sed--until delimiter))))
    (when (and new (not (string-empty-p pattern)) (looking-at "[gIip0-9]*"))
      (goto-char (match-end 0))
      (let* ((flags (match-string-no-properties 0)) (from (string-prefix-p "^" pattern)) (to (string-match-p "\\(?:\\`\\|[^\\]\\)\\$\\'" pattern))
             (core (substring pattern (if from 1 0) (if (and to (> (length pattern) (if from 1 0))) -1 nil)))
             (old (neomoon-sed--plain core delimiter extended)))
        ;; an anchor alone, or one of a pattern, stays in it
        (when (or (not old) (string-empty-p old)) (setq core pattern from nil to nil old nil))
        (list (string-join (delete "" (list where (if from "^" "") (if to "$" "") flags)) " ")
              (or old core) (neomoon-sed--new new delimiter old))))))

(defun neomoon-sed--edits (script extended)
  "The edits of SCRIPT, each (WHERE OLD NEW), or nil when it has others.
OLD is nil when lines are added, NEW when they go.  EXTENDED is for sed -E."
  (with-temp-buffer
    (insert script)
    (goto-char (point-min))
    (let ((case-fold-search nil) edits bad)
      (while (progn (skip-chars-forward " \t\n;") (not (or bad (eobp))))
        (let* ((where (neomoon-sed--where)) (command (char-after))
               (edit (progn
                       (unless (eobp) (forward-char))
                       (pcase command
                         (?s (neomoon-sed--substitution where extended))
                         (?d (if (string-match "\\`/\\(\\(?:[^/\\]\\|\\\\.\\)+\\)/\\'" where)
                                 (list "" (or (neomoon-sed--plain (match-string 1 where) ?/ extended) (match-string 1 where)) nil)
                               (and (not (string-empty-p where)) (list where "…" nil))))
                         ((or ?a ?i ?c)
                          (when (looking-at "[ \t]*\\(?:\\\\\n?\\)?\\(\\(?:[^\\\n]\\|\\\\\\(?:.\\|\n\\)\\)*\\)")
                            (goto-char (match-end 0))
                            (list (concat (pcase command (?a "after ") (?i "before ") (_ "")) (if (string-empty-p where) "each line" where))
                                  (and (eq command ?c) "…") (neomoon-sed--new (match-string-no-properties 1) ?\\ "&"))))))))
          (if (and edit (looking-at "[ \t]*\\(?:[;\n]\\|\\'\\)")) (push edit edits) (setq bad t))))
      (and (not bad) (nreverse edits)))))

(defun neomoon-sed--rows (text mark face ranges)
  "TEXT as lines of a diff, each after MARK, in FACE.
RANGES gives the changed columns of a line, by its number."
  (cl-loop for line in (split-string text "\n") for k from 0
           concat (let ((row (concat (propertize (concat mark line) 'face face) (propertize "\n" 'face face))))
                    (pcase-dolist (`(,from . ,to) (and ranges (funcall ranges k)))
                      (add-face-text-property (1+ from) (1+ to) (if (equal mark "-") 'neomoon-difft-removed 'neomoon-difft-added) nil row))
                    row)))

(defun neomoon-sed-diff (script file extended)
  "The edits of the sed SCRIPT to FILE as lines of a diff, or nil.
EXTENDED says that it is run with -E."
  (cl-loop for (where old new) in (neomoon-sed--edits script extended)
           concat (let ((marks (and old new (not (equal old "…")) (fboundp 'neomoon-difft-fragment) (neomoon-difft-fragment (or file "a.txt") old new))))
                    (concat (if (string-empty-p where) "" (propertize (format "@@ %s @@\n" where) 'face 'diff-hunk-header))
                            (and old (neomoon-sed--rows old "-" 'diff-removed (and marks (lambda (k) (gethash (list 0 'old k) marks)))))
                            (and new (not (and old (string-empty-p new)))
                                 (neomoon-sed--rows new "+" 'diff-added (and marks (lambda (k) (gethash (list 0 'new k) marks)))))))
           into text
           finally return (and (not (string-empty-p text)) text)))

(provide 'neomoon-sed)
;;; neomoon-sed.el ends here
