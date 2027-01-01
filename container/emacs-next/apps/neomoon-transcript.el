;;; neomoon-transcript.el --- Reading a session: its rows, blocks, widgets, folds, search and catch-up -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; The view `transcript' (argument: a role) turns the blocks of the document
;; session/ROLE into keyed nodes (P1: it reads the replica and nothing else) in
;; three sections: the chat; Live, the widgets of a point (running work, a
;; waiting permission); the commands, newest first.  A small gap, where the
;; window rests, ends the chat; with something in Live it is two, `chat' above
;; it and `commands' below.  The timeline runs through them all.
;; Each block is its own node, so a delta redraws one node, with no timer and no
;; polling (P9); a section draws its `neomoon-transcript-viewport' nodes nearest
;; the middle.  What an agent writes in a reply is drawn here too: tool rows and
;; their folds, message components (status, result, choice, steps, compare,
;; progress), widget links and `widgetry' blocks whose answers are say ops, a
;; `more' fold and an inline image.  The search, the
;; modal keys and the catch-up reader of unread replies are apps of the same
;; package.  Terms: see neomoon.el.


;;;; Structure:

;; Four apps, one `neomoon-app' form each (:was names the ids of the three
;; smaller: `nm-modal', `nm-search', `catchup').  A reply is drawn through the
;; base functions `neomoon-md-link-function', `-fence-function' and
;; `-image-function', set at load, so the wrappers other packages add
;; at start go around them; the Marks section binds core's effects to the
;; view.  Sections: Tools, Blocks, Inline, Transcript,
;; Catch-up (the phone's reader of unread replies, on where
;; `neomoon-transcript-catchup' is), Modal, Search and Marks.  Settings:
;; `neomoon-transcript-viewport' (40 nodes), `-inline-image-max-height',
;; `-catchup', and the point `neomoon-transcript-tools-input-functions' (the
;; fold of a tool row's input).  A broken block or link: `neomoon-report'.
;; TAB opens a command row (S-TAB, and TAB elsewhere, go round the buttons on screen), za folds a command row or a `more' block, C-TAB all, ^ goes to the divider,
;; n and p step by command row, M-n and M-p by node, gg and G stop at the message you write (G G is the last command),
;; ]] and [[ step by node.  A window that scrolls within two screens of the
;; top draws more earlier nodes, else holds the next older turn (prefetch);
;; RET on those rows does it at once.  s searches the session, S its
;; past ones, M-j and M-k go by your own messages, / searches the buffer.

;;; Code:

(require 'cl-lib)
(require 'map)
(require 'seq)
(require 'subr-x)
(require 'url-util)
(require 'neomoon-live)
(require 'neomoon)
(require 'neomoon-view)
(require 'neomoon-link)
(require 'neomoon-core)
(require 'neomoon-frame)
(require 'neomoon-transcript-tokens)
(require 'neomoon-widget)
(require 'neomoon-command)


;;;; Customization

(defgroup neomoon-transcript nil "Reading a session."
  :group 'neomoon :prefix "neomoon-transcript-")      ; `neomoon' once neomoon.el has it (step 20)

(defcustom neomoon-transcript-catchup nil
  "Non-nil: a pill counts the unread replies, to read one a screen."
  :type 'boolean :group 'neomoon-transcript)
(defconst neomoon-transcript-viewport 40
  "How many nodes of a transcript are drawn; the rest are one row.")
(defconst neomoon-transcript-inline-image-max-height 0.6
  "The share of the window's height an inline image may take.")
(defcustom neomoon-transcript-effect t
  "Non-nil: a command's text settles into its layout when it is complete."
  :type 'boolean :group 'neomoon-transcript)
(defcustom neomoon-transcript-colour-written nil
  "Non-nil: a command has its colours while it is still being written."
  :type 'boolean :group 'neomoon-transcript)


;;;; Tools
;; A settled tool call is one line; its input and result stay in the fold.

(defun neomoon-transcript-tools-str (input key)
  "The non-empty string at KEY in INPUT, or nil."
  (let ((v (alist-get key input))) (and (stringp v) (not (string-empty-p v)) v)))

(defun neomoon-transcript-tools-first-line (text &optional width)
  "The first non-blank line of TEXT, cut to WIDTH (default 100) columns."
  (truncate-string-to-width
   (or (seq-find (lambda (l) (not (string-blank-p l))) (split-string (or text "") "\n")) "")
   (or width 100) nil nil "…"))

(defun neomoon-transcript--tools-count (text)
  "The number of non-blank lines of TEXT."
  (length (split-string (string-trim-right (or text "")) "\n" t)))

(defun neomoon-transcript--tools-lines (s)
  "The number of lines of the string S, 0 when empty."
  (if (or (null s) (string-empty-p s)) 0 (length (split-string (string-trim-right s "\n+") "\n"))))

(defun neomoon-transcript--tools-join (&rest parts)
  "The non-nil PARTS joined by two spaces."
  (string-join (delq nil parts) "  "))

(defun neomoon-transcript-tools-label (name)
  "Tool NAME as shown: mcp__<server>__<tool> becomes \"<server> <tool>\"."
  (if (string-match "\\`mcp__\\(?:.*_\\)?\\([^_]+\\)__\\(.+\\)\\'" name)
      (concat (match-string 1 name) " " (match-string 2 name))
    name))

(defun neomoon-transcript--tools-plural (n unit)
  "N UNITs with an s unless N is one."
  (format "%d %s%s" n unit (if (= n 1) "" "s")))

;; Renderers: (NAME INPUT RESULT-TEXT CTX) to the text after the glyph, or nil.

(defun neomoon-transcript--tools-edit (name input _text _ctx)
  "File and +N −M of an Edit, MultiEdit or Write."
  (when-let* ((file (neomoon-transcript-tools-str input 'file_path)))
    (let ((edits (if (equal name "MultiEdit") (alist-get 'edits input) (list input))))
      (format "%s  +%d −%d" (file-name-nondirectory file)
              (cl-loop for e in edits sum (neomoon-transcript--tools-lines (or (alist-get 'new_string e)
                                                               (alist-get 'content e))))
              (cl-loop for e in edits sum (neomoon-transcript--tools-lines (alist-get 'old_string e)))))))

(defun neomoon-transcript--tools-agent (_name input _text _ctx)
  "Description and type of an Agent call."
  (when-let* ((d (neomoon-transcript-tools-str input 'description)))
    (concat d (and-let* ((type (neomoon-transcript-tools-str input 'subagent_type)))
                (concat " · " (neomoon-agent-type-name type))))))

(defun neomoon-transcript--tools-mcp (name input text _ctx)
  "server · tool, two scalar arguments and → the result's first line."
  (let* ((words (split-string (neomoon-transcript-tools-label name) " "))
         (args (seq-take (delq nil (mapcar (lambda (p) (and (or (stringp (cdr p)) (numberp (cdr p)))
                                                           (format "%s=%s" (car p)
                                                                   (neomoon-transcript-tools-first-line (format "%s" (cdr p)) 30))))
                                           input))
                         2)))
    (neomoon-transcript--tools-join (concat (car words) (and (cdr words) (concat " · " (string-join (cdr words) " "))))
                    (and args (string-join args " "))
                    (and text (not (string-blank-p text)) (concat "→ " (neomoon-transcript-tools-first-line text 30))))))

(defun neomoon-transcript--tools-read (_name input text _ctx)
  "The file and the lines A–B a Read covered."
  (when-let* ((file (neomoon-transcript-tools-str input 'file_path)))
    (let* ((offset (alist-get 'offset input)) (limit (alist-get 'limit input))
           (first (if (numberp offset) offset 1))
           (last (cond ((numberp limit) (+ first limit -1))
                       ((and text (not (numberp offset))) (neomoon-transcript--tools-count text)))))
      (neomoon-transcript--tools-join (file-name-nondirectory file)
                      (and (or last (numberp offset)) (format "lines %d–%s" first (or last "")))))))

(defun neomoon-transcript--tools-search (_name input text _ctx)
  "A Grep or Glob: pattern, in its path, → what it found."
  (when-let* ((pattern (neomoon-transcript-tools-str input 'pattern)))
    (neomoon-transcript--tools-join pattern
                    (and-let* ((path (neomoon-transcript-tools-str input 'path))) (concat "in " path))
                    (and text (concat "→ " (neomoon-transcript--tools-plural
                                            (if (string-match-p "\\`No \\(?:files\\|matches\\)" text)
                                                0 (neomoon-transcript--tools-count text))
                                            (if (equal (alist-get 'output_mode input) "content")
                                                "line" "file")))))))

(defun neomoon-transcript--tools-web (name input text _ctx)
  "A WebFetch (domain · prompt) or WebSearch (query → N results)."
  (if (equal name "WebFetch")
      (when-let* ((url (neomoon-transcript-tools-str input 'url)))
        (concat (if (string-match "\\`[a-z]+://\\([^/?#]+\\)" url) (match-string 1 url) url)
                (and-let* ((p (neomoon-transcript-tools-str input 'prompt))) (concat " · " (neomoon-transcript-tools-first-line p 50)))))
    (when-let* ((query (neomoon-transcript-tools-str input 'query)))
      (neomoon-transcript--tools-join query (and text (concat "→ " (neomoon-transcript--tools-plural
                                                    (1- (length (split-string text "\"title\""))) "result")))))))

(defun neomoon-transcript--tools-todo (_name input _text _ctx)
  "done/total of a TodoWrite and the item in progress."
  (when-let* ((todos (alist-get 'todos input)))
    (let ((cur (seq-find (lambda (x) (equal (alist-get 'status x) "in_progress")) todos)))
      (neomoon-transcript--tools-join (format "%d/%d todos"
                              (seq-count (lambda (x) (equal (alist-get 'status x) "completed")) todos)
                              (length todos))
                      (and cur (concat "· " (or (alist-get 'activeForm cur) (alist-get 'content cur))))))))

(defun neomoon-transcript--tools-message (_name input _text ctx)
  "A SendMessage: who it goes to, by description when known, and the summary."
  (when-let* ((to (neomoon-transcript-tools-str input 'to)))
    (concat (or (and (plist-get ctx :describe) (funcall (plist-get ctx :describe) to)) to)
            (and-let* ((s (neomoon-transcript-tools-str input 'summary))) (concat " · " s)))))

(defconst neomoon-transcript--tools-rows
  '(("Edit" "✎" neomoon-transcript--tools-edit) ("MultiEdit" "✎" neomoon-transcript--tools-edit) ("Write" "✎" neomoon-transcript--tools-edit)
    ("Agent" "▶" neomoon-transcript--tools-agent) ("Grep" "🔍" neomoon-transcript--tools-search) ("Glob" "🔍" neomoon-transcript--tools-search)
    ("WebFetch" "🌐" neomoon-transcript--tools-web) ("WebSearch" "🌐" neomoon-transcript--tools-web)
    ("TodoWrite" "☑" neomoon-transcript--tools-todo) ("Read" "📄" neomoon-transcript--tools-read)
    ("SendMessage" "✉" neomoon-transcript--tools-message) ("mcp__" "🧩" neomoon-transcript--tools-mcp))
  "Tool name (or the prefix mcp__) to (GLYPH RENDERER).")

;; Status and the line

(defun neomoon-transcript--tools-dot (tool result &optional turn asked)
  "How the call TOOL stands, as its mark on the timeline: (COLOUR FULL).
RESULT is its tool_result, TURN its turn's state; ASKED says that it waits for
the user's permission.  A ring is a call that has not ended."
  (cond ((eq (alist-get 'ok result) :false) '(:error t))
        ((and result (not (and (equal (alist-get 'tool tool) "Agent")
                               (string-prefix-p "Async agent launched" (or (alist-get 'text result) "")))))
         '(:ok t))
        (asked '(:pending t))
        ((or (equal turn "interrupted") (and (not result) (equal (alist-get 'state tool) "open"))) '(:muted nil))
        (t '(:agent nil))))

(defun neomoon-transcript--tools-line (glyph text &optional at)
  "A row: GLYPH, at column AT, and TEXT."
  (concat (neomoon-transcript-sign (propertize glyph 'face 'neomoon-tool) at) (propertize (neomoon-transcript-tools-first-line text) 'face 'neomoon-tool)))

(defun neomoon-transcript-tools-right (status)
  "STATUS, a string or nil, aligned to the right edge."
  (and (not (string-empty-p (or status "")))
       (concat (propertize " " 'display `(space :align-to (- right (,(1+ (string-width status)) . width))))
               status)))

(defun neomoon-transcript--tools-title (input)
  "The title of a command: its description, else the command line of INPUT."
  (or (neomoon-transcript-tools-str input 'description) (neomoon-command-title (alist-get 'command input))))

(defun neomoon-transcript--tools-chip (result)
  "The exit chip of the command's RESULT (✓, or ✗ and the exit code), or nil."
  (when result
    (let* ((failed (eq (alist-get 'ok result) :false))
           (text (or (alist-get 'text result) ""))
           (code (and failed (string-match "\\`Exit code \\([0-9]+\\)" text) (match-string 1 text))))
      (propertize (concat " " (neomoon-transcript-glyph (if failed :fail :ok)) (and code (concat " " code)))
                  'face (if failed 'neomoon-error 'neomoon-status-ok)))))

(defun neomoon-transcript--tools-elapsed (tool result)
  "The elapsed time of TOOL's call to its RESULT, aligned right, or nil."
  (let ((from (alist-get 'started tool)) (to (alist-get 'started result)))
    (and (numberp from) (numberp to)
         (neomoon-transcript-tools-right (propertize (let ((n (max 0 (round (- to from))))) (format "%d:%02d" (/ n 60) (% n 60)))
                                                     'face 'neomoon-time)))))

(defun neomoon-transcript-tools-row (tool result &optional ctx)
  "The settled row of the tool_use block TOOL.
RESULT is its tool_result block or nil; CTX a plist with :describe (a function
from an agent id to its description) and :at, the column the row starts at.
How the call went is its dot's to say (`neomoon-transcript--tools-dot')."
  (let* ((name (or (alist-get 'tool tool) "")) (input (alist-get 'input tool))
         (text (and result (not (eq (alist-get 'ok result) :false)) (alist-get 'text result)))
         (entry (or (assoc name neomoon-transcript--tools-rows)
                    (and (string-prefix-p "mcp__" name) (assoc "mcp__" neomoon-transcript--tools-rows))))
         (said (and entry (funcall (nth 2 entry) name input text ctx))))
    (cond
     ((and (equal name "Bash") (stringp (alist-get 'command input)))
      (concat (neomoon-transcript-sign (neomoon-transcript-command-sign (neomoon-command-kind (alist-get 'command input))) (plist-get ctx :at))
              (propertize (neomoon-transcript-tools-first-line (neomoon-transcript--tools-title input)) 'face 'neomoon-tool)
              (neomoon-transcript--tools-elapsed tool result)))
     (said (neomoon-transcript--tools-line (nth 1 entry) said (plist-get ctx :at)))
     (t (concat (neomoon-transcript-sign (propertize "⚙" 'face 'neomoon-tool) (plist-get ctx :at)) (propertize (neomoon-transcript-tools-label name) 'face 'neomoon-bold)
                (propertize (concat "  " (neomoon-transcript-tools-first-line
                                          (or (seq-some (lambda (k) (neomoon-transcript-tools-str input k))
                                                        '(description command file_path path pattern query url))
                                              (cdr (seq-find (lambda (p) (stringp (cdr p))) input)))))
                            'face 'neomoon-tool))))))

(defconst neomoon-transcript-output-cut 4000
  "The characters (the last) the session daemon keeps of a cut output.")

(defvar neomoon-transcript-tools-input-functions nil
  "A point: functions of a tool_use block, tried in order by the fold's body.
The first string returned is drawn in the fold in place of the input.")

(defun neomoon-transcript-tools-body (tool result &optional lines open)
  "What a row's fold shows: the input of TOOL, then RESULT cut to LINES.
LINES defaults to 20.  A command is laid out only when OPEN: many rows are
drawn, few are read."
  (let ((input (alist-get 'input tool)) (name (alist-get 'tool tool)) (n (or lines 20)))
    (concat
     (cond ((and (not (equal (alist-get 'state tool) "open"))   ; one never written to its end has no diff
                 (run-hook-with-args-until-success 'neomoon-transcript-tools-input-functions tool)))
           ((and (equal name "SendMessage") (neomoon-transcript-tools-str input 'message))
            (concat (neomoon-transcript-tools-str input 'message) "\n"))
           ((and (equal name "TodoWrite") (alist-get 'todos input))
            (mapconcat (lambda (x) (format "%s %s\n" (if (equal (alist-get 'status x) "completed") "☑" "☐")
                                           (alist-get 'content x)))
                       (alist-get 'todos input) ""))
           ((and open (equal name "Bash") (neomoon-transcript-tools-str input 'command))
            (concat (neomoon-command-text (alist-get 'command input)) "\n"
                    (and-let* ((limit (neomoon-command-limit (alist-get 'command input))))
                      (propertize (format "limit: %s\n" (neomoon-transcript--span (round limit))) 'face 'neomoon-time))
                    (mapconcat (lambda (p) (if (memq (car p) '(command description)) ""
                                             (propertize (format "%s: %s\n" (car p) (cdr p)) 'face 'neomoon-time)))
                               input "")))
           (t (mapconcat (lambda (p) (let ((v (cdr p)))
                                       (format "%s: %s\n" (car p) (if (stringp v) v (format "%S" v)))))
                         input "")))
     (if (not result) (propertize "(no result yet)\n" 'face 'neomoon-time)
       (let* ((all (split-string (or (alist-get 'text result) "") "\n")) (more (- (length all) n)))
         (concat (propertize "Result:\n" 'face (if (eq (alist-get 'ok result) :false) 'neomoon-error 'neomoon-tool))
                 (string-join (seq-take all n) "\n") "\n"
                 (and (> more 0)
                      (concat (propertize (format "%s %d more lines%s · " (neomoon-transcript-glyph :more) more
                                                  (if (eq (alist-get 'truncated result) t)
                                                      (format " (output cut at %d chars)" neomoon-transcript-output-cut) ""))
                                          'face 'neomoon-time)
                              (propertize "RET" 'face 'neomoon-link) (propertize " for all\n" 'face 'neomoon-time)))))))))


;;;; Blocks
;; Fenced message components an agent writes, each read as data and never evaluated.

(define-error 'neomoon-transcript-blocks-bad "A message component does not read")

(defconst neomoon-transcript-blocks-languages
  '(("status" . neomoon-transcript--blocks-status) ("result" . neomoon-transcript--blocks-result)
    ("choice" . neomoon-transcript--blocks-choice) ("steps" . neomoon-transcript--blocks-steps)
    ("compare" . neomoon-transcript--blocks-compare) ("progress" . neomoon-transcript--blocks-progress))
  "The fence languages this module draws, each with its function.")

(defconst neomoon-transcript--blocks-marks
  '((done "✓" neomoon-status-ok) (run "▸" neomoon-status-run) (queued "·" neomoon-time)
    (failed "✗" neomoon-error) (cal "▲" neomoon-bold))
  "Status state, its mark and its face.")

(defvar read-eval)

(defun neomoon-transcript-blocks-forms (body)
  "The sexps of BODY, read as data."
  (condition-case err
      (let ((read-eval nil) (pos 0) forms)
        (while (progn (setq pos (string-match "[^ \t\n]" body pos)) pos)
          (let ((r (read-from-string body pos)))
            (push (car r) forms) (setq pos (cdr r))))
        (nreverse forms))
    (error (signal 'neomoon-transcript-blocks-bad (list (error-message-string err))))))

(defun neomoon-transcript--blocks-str (x) "X as text." (if (stringp x) x (format "%s" x)))

(defun neomoon-transcript--blocks-status (forms)
  (mapconcat
   (lambda (f)
     (pcase-let* ((`(,state ,label . ,rest) (if (consp f) f (signal 'neomoon-transcript-blocks-bad (list f))))
                  (`(,mark ,face) (cdr (or (assq state neomoon-transcript--blocks-marks) (signal 'neomoon-transcript-blocks-bad (list state))))))
       (concat (propertize (concat mark " ") 'face face) (neomoon-transcript--blocks-str label)
               (and rest (propertize (concat "  " (neomoon-transcript--blocks-str (car rest))) 'face 'neomoon-time)))))
   forms "\n"))

(defun neomoon-transcript--blocks-result (forms)
  (pcase forms
    (`((result ,title . ,items))
     (concat (propertize (neomoon-transcript--blocks-str title) 'face 'neomoon-bold)
             (mapconcat (lambda (i) (format "\n  %s  %s" (propertize (neomoon-transcript--blocks-str (car i)) 'face 'neomoon-time)
                                            (neomoon-transcript--blocks-str (cadr i))))
                        items "")))
    (_ (signal 'neomoon-transcript-blocks-bad forms))))

(defun neomoon-transcript--blocks-choice (forms)
  (pcase forms
    (`((choice ,question . ,rest))
     (let* ((opts (seq-filter #'consp rest)) (ids (mapcar (lambda (o) (neomoon-transcript--blocks-str (car o))) opts))
            (plist (seq-remove #'consp rest))
            (pick (plist-get plist :pick))
            (why (plist-get plist :why)))
       (unless opts (signal 'neomoon-transcript-blocks-bad (list "no options")))
       (concat (propertize (neomoon-transcript--blocks-str question) 'face 'neomoon-bold) "\n"
               (mapconcat (lambda (o)
                            (concat (neomoon-transcript--click (neomoon-transcript--blocks-str (cadr o)) (neomoon-transcript--blocks-str (car o)) ids)
                                    (and (equal pick (car o)) (propertize " ★" 'face 'neomoon-status-ok))))
                          opts " ")
               (and why (propertize (format "\n  recommended: %s" (neomoon-transcript--blocks-str why)) 'face 'neomoon-time)))))
    (_ (signal 'neomoon-transcript-blocks-bad forms))))

(defun neomoon-transcript--blocks-steps (forms)
  (pcase forms
    (`((steps . ,items))
     (string-join
      (cl-loop for (cmd note) in items for n from 1
               collect (let ((cmd (neomoon-transcript--blocks-str cmd)))
                         (concat (format "%d. " n) (propertize cmd 'face 'neomoon-code) " "
                                 (neomoon-widget-button "Copy" 'secondary (lambda () (kill-new cmd) (message "Copied")))
                                 (and note (propertize (concat "  " (neomoon-transcript--blocks-str note)) 'face 'neomoon-time)))))
      "\n"))
    (_ (signal 'neomoon-transcript-blocks-bad forms))))

(defun neomoon-transcript--blocks-compare (forms)
  (pcase forms
    (`((compare . ,rest))
     (let* ((rows (mapcar (lambda (r) (mapcar #'neomoon-transcript--blocks-str r)) (seq-filter #'consp rest)))
            (hl (plist-get (seq-remove #'consp rest) :hl))
            (widths (apply #'cl-mapcar (lambda (&rest c) (apply #'max (mapcar #'string-width c))) rows)))
       (unless rows (signal 'neomoon-transcript-blocks-bad (list "no rows")))
       (string-join
        (cl-loop for r in rows for i from 1
                 collect (propertize (string-join (cl-mapcar (lambda (c w) (concat c (make-string (- w (string-width c)) ?\s)))
                                                             r widths)
                                                  " │ ")
                                     'face (if (or (= i 1) (eql i hl)) 'neomoon-bold 'neomoon-table)))
        "\n")))
    (_ (signal 'neomoon-transcript-blocks-bad forms))))

(defun neomoon-transcript--blocks-progress (body)
  "BODY, lines of LABEL DONE/TOTAL [state], as bars on one scale."
  (let ((rows (mapcar (lambda (l)
                        (unless (string-match "\\`\\(.+?\\) +\\([0-9]+\\)/\\([0-9]+\\)\\(?: +\\(.*\\)\\)?\\'" l)
                          (signal 'neomoon-transcript-blocks-bad (list l)))
                        (list (match-string 1 l) (string-to-number (match-string 2 l))
                              (string-to-number (match-string 3 l)) (match-string 4 l)))
                      (split-string body "\n" t "[ \t]+"))))
    (mapconcat (lambda (r)
                 (let* ((total (max 1 (nth 2 r))) (n (round (* 10.0 (min total (nth 1 r))) total)))
                   (format "%s %s %d/%d %s" (propertize (concat (make-string n ?▰) (make-string (- 10 n) ?▱)) 'face 'neomoon-status-ok)
                           (car r) (nth 1 r) (nth 2 r) (propertize (or (nth 3 r) "") 'face 'neomoon-time))))
               rows "\n")))

(defun neomoon-transcript-blocks-render (lang body)
  "The drawn component of the fence LANG with BODY, or nil when LANG is not one.
Signals `neomoon-transcript-blocks-bad' when the block does not read."
  (when-let* ((draw (cdr (assoc lang neomoon-transcript-blocks-languages))))
    (funcall draw (if (equal lang "progress") body
                    (or (neomoon-transcript-blocks-forms body) (signal 'neomoon-transcript-blocks-bad (list "empty")))))))


;;;; Inline
;; Widget links, fenced widget blocks, folds and images in a reply.

(defvar neomoon-transcript--answer-tables nil
  "Per role (ROLE BLOCKS . TABLE).
It is kept while its blocks are the same list.  A view of several agents asks
for one and then another, message by message.")

(defun neomoon-transcript--answers (role uuid)
  "What the user answered for the widgets of message UUID.
An alist of id and value.
It is read from the user blocks of ROLE's session, `[clicked ID on UUID]'
and `[set A=1 B=2 on UUID]', so the answered state outlives a redraw (P1)."
  (when-let* ((blocks (neomoon-get (concat "session/" role) 'blocks)))
    (let ((memo (cdr (assoc role neomoon-transcript--answer-tables))))
      (unless (eq blocks (car memo))
        (setq memo (cons blocks (neomoon-transcript--answer-table blocks)))
        (setf (alist-get role neomoon-transcript--answer-tables nil nil #'equal) memo))
      (gethash uuid (cdr memo)))))

(defun neomoon-transcript--answer-table (blocks)
  "A table from message uuid to its answers, read from the user blocks BLOCKS."
  (let ((table (make-hash-table :test #'equal)))
    (dolist (b blocks)
      (when (equal (alist-get 'type b) "user")
        (let ((text (or (alist-get 'text b) "")) (pos 0))
          (while (string-match "\\[\\(clicked\\|set\\) \\([^]]*?\\) on \\([^] ]+\\)\\]" text pos)
            (let ((set (equal (match-string 1 text) "set")) (body (match-string 2 text))
                  (uuid (match-string 3 text)))
              (setq pos (match-end 0))
              (if (not set) (push (cons body t) (gethash uuid table))
                (dolist (kv (split-string body " " t))
                  (when (string-match "\\`\\([^=]+\\)=\\(.*\\)" kv)
                    (push (cons (match-string 1 kv) (match-string 2 kv))
                          (gethash uuid table))))))))))
    (maphash (lambda (k v) (puthash k (nreverse v) table)) table)
    table))

(defun neomoon-transcript--click-sent-p (uuid id)
  "Non-nil when the click ID on message UUID was taken in the last 10 minutes.
An op still at its place, pending or refused, is the button's to show."
  (let* ((place (format "click %s/%s" uuid id)) (at (gethash place neomoon-widget--answered)))
    (and at (< (- (float-time) at) 600) (not (neomoon-op-at place)))))

(defun neomoon-transcript--click (label id &optional group confirm)
  "A button for the message being drawn that answers `[clicked ID on UUID]'.
Once any widget of GROUP (default: ID) is answered every one is inert, and the
one chosen is marked; while its op is pending it is dim, once refused it says
why.  Without a message it only shows.  CONFIRM, `hold' or
`drag', makes it ask for that gesture, and its label says so."
  (pcase-let* ((`(,role . ,uuid) neomoon-widget-context)
               (done (and uuid (neomoon-transcript--answers role uuid)))
               (place (format "click %s/%s" uuid id))
               (text (and uuid (format "[clicked %s on %s] neomoon:click/%s?state=done" id uuid id))))
    (cond ((null uuid) (neomoon-widget-button label 'disabled nil))
          ((assoc id done) (neomoon-widget-button (concat "✓ " label) 'chip-on nil))
          ((seq-some (lambda (g) (assoc g done)) (or group (list id))) (neomoon-widget-button label 'disabled nil))
          ;; taken, but a busy session shows the answer only at its next turn: pressed again till then (12-24)
          ((neomoon-transcript--click-sent-p uuid id) (neomoon-widget-button (concat "… " label) 'disabled nil))
          ((seq-some (lambda (g) (neomoon-transcript--click-sent-p uuid g)) group) (neomoon-widget-button label 'disabled nil))
          (t (neomoon-widget-op-button
              place
              (concat (pcase confirm ('hold "◉ Hold: ") ('drag "◂ Drag: ")) label)
              (if confirm 'danger 'secondary)
              ;; the drawing this came from may be older than the press before it
              (lambda () (unless (neomoon-transcript--click-sent-p uuid id) (neomoon-widget-answer role text place)))
              :confirm confirm
              :help (pcase confirm ('hold "Hold to confirm, or RET twice")
                      ('drag "Drag left to confirm, or RET twice")))))))

(defvar neomoon-transcript--inline-seen (make-hash-table :test #'equal) "Broken things already signalled.")

(defconst neomoon-transcript--inline-link-re
  (concat "\\`[a-z]+:\\(click\\|meter\\|slider\\|toggle\\|selector\\|chips\\|checks\\|link\\|secret\\)"
          "\\(?:/\\([^?]*\\)\\)?\\(?:\\?\\(.*\\)\\)?\\'")
  "A widget link: a scheme, the type, an id as the path, arguments.")

(defconst neomoon-transcript--inline-id-re "\\`[A-Za-z0-9_.-]\\{1,64\\}\\'" "What a widget id may look like.")

(defun neomoon-transcript--inline-signal (kind detail)
  "Pass DETAIL of a broken KIND to the hook, once."
  (unless (gethash (cons kind detail) neomoon-transcript--inline-seen)
    (puthash (cons kind detail) t neomoon-transcript--inline-seen)
    (let ((neomoon-report-where (and (cdr neomoon-widget-context) (list (current-buffer) (cdr neomoon-widget-context)))))
      (neomoon-report 'unhandled kind detail))))

(defun neomoon-transcript--inline-failed (what source reason)
  "SOURCE shown as code with REASON, for the broken WHAT."
  (neomoon-transcript--inline-signal what reason)
  (concat (propertize source 'face 'neomoon-code) "\n" (propertize (format "⚠ %s not drawn: %s" what reason) 'face 'neomoon-error)))

(defun neomoon-transcript--inline-number (s) (and (stringp s) (string-match-p "\\`-?[0-9]+\\(?:\\.[0-9]+\\)?\\'" s) (string-to-number s)))
(defun neomoon-transcript--inline-list (s) (and (stringp s) (split-string s "," t " ")))

;; Specs: plists (:type :id :label :value :on :min :max :choices :url :items :parts) from a link or a form

(defun neomoon-transcript--inline-link-spec (label url)
  "The spec of the widget link URL with LABEL, or nil when URL is no widget link."
  (when (string-match neomoon-transcript--inline-link-re url)
    (let* ((type (intern (match-string 1 url))) (path (match-string 2 url))
           (args (url-parse-query-string (or (match-string 3 url) "")))
           (arg (lambda (k) (cadr (assoc k args)))) (id (or path (funcall arg "id") (symbol-name type))))
      (list :type type :id id :label (truncate-string-to-width (string-trim label) 60)
            :url (let ((u (funcall arg "url"))) (and u (string-match-p "\\`\\(?:https?://\\|ftp://\\|mailto:\\)[^ \t\n]+\\'" u) u))
            :on (member (funcall arg "on") '("1" "true" "yes" "on")) :min (neomoon-transcript--inline-number (funcall arg "min"))
            :max (neomoon-transcript--inline-number (funcall arg "max"))
            :value (if (memq type '(chips checks)) (neomoon-transcript--inline-list (funcall arg "value"))
                     (or (neomoon-transcript--inline-number (funcall arg "value")) (funcall arg "choice")))
            :choices (neomoon-transcript--inline-list (funcall arg "choices"))
            :confirm (neomoon-transcript--inline-confirm (funcall arg "confirm"))))))

(defun neomoon-transcript--inline-confirm (s)
  "The confirm kind S names, `hold' or `drag', or nil for a plain click."
  (car (member (and s (intern-soft s)) '(hold drag))))

;; A row of a checklist, table or ranking is (KEY CELLS ON)
(defun neomoon-transcript--inline-rows (type rows)
  "The ROWS of a TYPE of widget, each (ID \"Title\" \"more\"... :on t), as items."
  (unless rows (error "a %s needs rows" type))
  (let ((items (mapcar (lambda (row)
                         (let* ((cell (lambda (x) (or (stringp x) (numberp x))))
                                (row (pcase row (`(row ,(and (pred symbolp) (pred (not keywordp))) . ,_) (cdr row)) (_ row)))   ; (row ID "Title")
                                (cells (and (proper-list-p row) (seq-take-while cell (cdr row)))))
                           (unless cells (error "a %s row is (ID \"Title\" \"detail\" :on t), not %S" type row))
                           (list (neomoon-transcript--inline-id (car row)) (mapcar (lambda (c) (format "%s" c)) cells)
                                 (plist-get (seq-drop-while cell (cdr row)) :on))))
                       rows)))
    (neomoon-transcript--inline-distinct (mapcar #'car items))
    items))

(defun neomoon-transcript--inline-id (id)
  "ID as text, or an error when it is none."
  (let ((id (format "%s" id)))
    (if (string-match-p neomoon-transcript--inline-id-re id) id (error "bad id %S" id))))

(defun neomoon-transcript--inline-distinct (ids)
  "An error when one of IDS is there twice."
  (unless (equal ids (seq-uniq ids)) (error "an id is there twice in %S" ids)))

(defun neomoon-transcript--inline-form-spec (form)
  "The spec of FORM, such as (toggle ID \"Label\" :on t), or an error."
  (pcase form
    (`(,(and type (or 'toggle 'slider 'meter 'selector 'chips 'checks)) ,id ,label . ,rest)
     (let* ((plist (seq-drop-while #'stringp rest)) (choices (seq-take-while #'stringp rest)))
       (list :type type :id (format "%s" id) :label (format "%s" label) :on (plist-get plist :on)
             :min (plist-get plist :min) :max (plist-get plist :max)
             :value (let ((v (or (plist-get plist :value) (plist-get plist :choice))))
                      (if (and (memq type '(chips checks)) (not (listp v))) (list v) v))
             :choices choices)))
    (`(,(and type (or 'checklist 'table 'ranking)) ,id ,label . ,rest)
     (let* ((one (eq (cadr (memq :pick rest)) 'one))   ; anywhere among the rows
            (rest (seq-remove (lambda (x) (memq x '(:pick one))) rest))
            ;; the columns' names, if there are any: without them it is drawn as a checklist
            (head (and (eq type 'table) (consp (car rest)) (seq-every-p #'stringp (car rest)) (pop rest)))
            (items (neomoon-transcript--inline-rows type rest)))
       (list :type type :id (format "%s" id) :label (format "%s" label) :items items :head head :one one
             :value (mapcar #'car (if (eq type 'ranking) items (seq-filter (lambda (i) (nth 2 i)) items))))))
    (`(text ,id ,label . ,rest)
     (list :type 'text :id (format "%s" id) :label (format "%s" label) :hint (and (stringp (car rest)) (pop rest))
           :value (format "%s" (or (plist-get rest :value) ""))))
    (`(form ,id ,label . ,forms)
     (let ((parts (mapcar #'neomoon-transcript--inline-form-spec forms)))
       (unless parts (error "a form needs widgets"))
       (dolist (part parts)
         (when (memq (plist-get part :type) '(form secret countdown meter))
           (error "a form cannot hold a %s" (plist-get part :type))))
       (neomoon-transcript--inline-distinct
        (mapcar (lambda (part) (neomoon-transcript--inline-id (plist-get part :id))) parts))
       (list :type 'form :id (format "%s" id) :label (format "%s" label) :parts parts)))
    (`(secret ,id ,label) (list :type 'secret :id (format "%s" id) :label (format "%s" label)))
    (`(countdown ,id ,label . ,plist)
     (list :type 'countdown :id (format "%s" id) :label (format "%s" label)
           :until (if (numberp (plist-get plist :until)) (plist-get plist :until)
                    (error "countdown needs :until"))))
    (_ (error "unknown form %S" form))))

;; A secret: its text goes from the minibuffer into a file and nowhere else

(defvar neomoon-transcript-secrets-dir "/run/claude-secrets/"
  "The inbox of the secrets typed here: the editor writes it, the Manager reads it.
No other role has it, nor a remote editor; bin/claude-secret takes from it.")

(defun neomoon-transcript--secret-save (id)
  "Ask for the secret ID, hidden, and put it into the inbox; nil when left empty."
  (let ((text (neomoon-read-secret (format "%s (hidden, only %s can read it): " id (neomoon-role-name "manager")))))
    (unwind-protect
        (unless (string-empty-p text)
          (neomoon-file-write (expand-file-name id neomoon-transcript-secrets-dir) text #o600))
      (clear-string text))))

(defun neomoon-transcript--secret (spec uuid answered)
  "The button that asks for the secret of SPEC in message UUID.
With ANSWERED it is there already.  The role hears the name of the
secret, never its text."
  (let* ((id (plist-get spec :id)) (role (car neomoon-widget-context)) (place (format "set %s/%s" uuid id)))
    (unless (string-match-p "\\`[a-z0-9-]\\{1,40\\}\\'" id) (error "bad secret name %S" id))
    (concat (propertize (concat (plist-get spec :label) " ") 'face 'neomoon-time)
            (cond (answered (neomoon-widget-button "✓ saved" 'disabled nil))
                  ((not (file-writable-p neomoon-transcript-secrets-dir)) (neomoon-widget-button "only in the desktop's editor" 'disabled nil))
                  (t (neomoon-widget-op-button
                      place "Enter secret…" 'primary
                      (lambda ()
                        (when (neomoon-transcript--secret-save id)
                          (neomoon-widget-answer role (format "[set %s=saved on %s] neomoon:secret?id=%s&value=saved&state=done" id uuid id) place)))
                      :help (format "Typed hidden, kept as %s, never sent to the chat" id)))))))

;; Drawing

(defun neomoon-transcript--inline-current (spec uuid)
  "The value of SPEC now.
The answer if there is one, else what the user set, else its start."
  (let* ((id (plist-get spec :id)) (answered (assoc id (neomoon-transcript--answers (car neomoon-widget-context) uuid))))
    (cond ((eq (plist-get spec :type) 'text)   ; an answer has no spaces: what was typed here is better
           (or (neomoon-widget-value uuid id) (and answered (string-replace "_" " " (cdr answered))) (plist-get spec :value)))
          (answered (cdr answered))
          (t (neomoon-widget-value uuid id (pcase (plist-get spec :type)
                                        ('toggle (if (plist-get spec :on) "on" "off"))
                                        ((or 'slider 'meter) (or (plist-get spec :value) (plist-get spec :min) 0))
                                        ('selector (or (plist-get spec :value) (car (plist-get spec :choices))))
                                        (_ (mapconcat #'identity (plist-get spec :value) ","))))))))

(defun neomoon-transcript--inline-pick (spec uuid new)
  "A function that makes NEW the value of SPEC's widget."
  (lambda () (neomoon-widget-set uuid (plist-get spec :id) new)))

(defun neomoon-transcript--inline-draw-value (spec uuid answered &optional gap)
  "The label and value of SPEC, as chips and buttons; inert when ANSWERED.
GAP is between the two, a space by default."
  (let* ((type (plist-get spec :type)) (v (neomoon-transcript--inline-current spec uuid)) (label (plist-get spec :label))
         (act (lambda (new) (and (not answered) (neomoon-transcript--inline-pick spec uuid new)))))
    (concat
     (propertize label 'face 'neomoon-time) (or gap (propertize " " 'face 'neomoon-time))
     (pcase type
       ('toggle (neomoon-widget-button (if (equal v "on") "☑ on" "☐ off") (if (equal v "on") 'chip-on 'chip)
                                  (funcall act (if (equal v "on") "off" "on"))))
       ('meter (let ((lo (or (plist-get spec :min) 0)) (hi (or (plist-get spec :max) 1)))
                 (let ((n (if (numberp v) v (string-to-number v))))
                   (format "%s %g" (make-string (max 0 (min 10 (round (* 10 (/ (- n lo) (max 1e-9 (float (- hi lo)))))))) ?▰) n))))
       ('slider (let* ((lo (or (plist-get spec :min) 0)) (hi (or (plist-get spec :max) 100))
                       (n (if (numberp v) v (string-to-number v))) (step (/ (- hi lo) 10.0)))
                  (concat (neomoon-widget-button "−" 'chip (funcall act (max lo (- n step)))) (format " %g " n)
                          (neomoon-widget-button "+" 'chip (funcall act (min hi (+ n step)))))))
       ((or 'selector 'chips)
        (mapconcat (lambda (c) (neomoon-widget-button c (if (equal c v) 'chip-on 'chip) (funcall act c)))
                   (plist-get spec :choices) " "))
       ('text (neomoon-widget-button
               (if (string-empty-p v) (concat "✎ " (or (plist-get spec :hint) "type here")) v) (if (string-empty-p v) 'chip 'chip-on)
               (and (not answered)
                    (lambda () (neomoon-widget-set uuid (plist-get spec :id)
                                                   (string-trim (replace-regexp-in-string "[\n\t]+" " " (read-string (concat label ": ") v))))))
               :help "Type it in the minibuffer"))
       ('checks
        (let ((have (neomoon-transcript--inline-list v)))
          (mapconcat (lambda (c) (neomoon-widget-button c (if (member c have) 'chip-on 'chip)
                                                   (funcall act (string-join (if (member c have) (remove c have) (append have (list c))) ","))))
                     (plist-get spec :choices) " ")))))))

(defun neomoon-transcript--inline-have (spec uuid)
  "The keys of SPEC's rows that are picked now; of a ranking all, in its order."
  (let ((keys (mapcar #'car (plist-get spec :items)))
        (have (neomoon-transcript--inline-list (neomoon-transcript--inline-current spec uuid))))
    (if (eq (plist-get spec :type) 'ranking)
        (seq-uniq (append (seq-filter (lambda (k) (member k keys)) have) keys))
      (seq-filter (lambda (k) (member k have)) keys))))

(defun neomoon-transcript--inline-row (head detail indent)
  "HEAD with DETAIL beside it, or below it at INDENT where both do not fit.
A plate's rows end at its side, so a long one is broken here."
  (cond ((null detail) head)
        ((or (eq (bound-and-true-p neomoon-region-shape) 'narrow) (<= (+ (string-width head) 2 (string-width detail)) neomoon-md-room))
         (concat head (propertize (concat "  " detail) 'face 'neomoon-time)))
        (t (mapconcat #'identity
                      (cons head (mapcar (lambda (l) (propertize (concat (make-string indent ?\s) l) 'face 'neomoon-time))
                                         (neomoon-md--wrap detail (max 8 (- neomoon-md-room indent)))))
                      "\n"))))

(defun neomoon-transcript--inline-draw-rows (spec uuid answered)
  "The rows of SPEC, a checklist or table; inert when ANSWERED."
  (let* ((items (plist-get spec :items)) (keys (mapcar #'car items)) (have (neomoon-transcript--inline-have spec uuid))
         (one (plist-get spec :one)) (head (plist-get spec :head))
         (widths (and head (neomoon-md--widths
                            (cl-loop for i below (length head) collect
                                     (cl-loop for cells in (cons head (mapcar #'cadr items)) maximize (string-width (or (nth i cells) ""))))
                            (- neomoon-md-room 2 (* 2 (length head))))))
         (fit (lambda (cells) (cl-loop for w in widths for i from 0
                                       collect (truncate-string-to-width (or (nth i cells) "") w nil ?\s "…"))))
         (pick (lambda (new) (and (not answered) (neomoon-transcript--inline-pick spec uuid (string-join new ","))))))
    (string-join
     (append
      ;; the first column has the text's font, as its buttons do, and the others the small one
      (and head (let ((names (funcall fit head)))
                  (list (concat (propertize (concat "   " (car names) " ") 'face 'shadow)
                                (propertize (concat " " (string-join (cdr names) "  ")) 'face 'neomoon-time)))))
      (mapcar (pcase-lambda (`(,key ,cells ,_))
                (let* ((on (member key have)) (cells (if head (funcall fit cells) cells))
                       (button (neomoon-widget-button
                                (concat (if one (if on "● " "○ ") (if on "☑ " "☐ ")) (car cells)) (if on 'chip-on 'chip)
                                (funcall pick (if one (and (not on) (list key))
                                                (seq-filter (lambda (k) (if (equal k key) (not on) (member k have))) keys)))))
                       (more (and (cdr cells) (string-join (cdr cells) "  "))))
                  (if head (concat button (and more (propertize (concat " " more) 'face 'neomoon-time)))
                    (neomoon-transcript--inline-row button more 3))))
              items)
      (and (not answered) (not one)
           (let ((all (equal have keys)))
             (list (neomoon-widget-button (if all "Untick all" "Tick all") 'chip (funcall pick (if all nil keys)))))))
     "\n")))

(defun neomoon-transcript--inline-draw-ranking (spec uuid answered)
  "The rows of SPEC in order, with ▲ and ▼; inert when ANSWERED."
  (let* ((have (neomoon-transcript--inline-have spec uuid)) (last (1- (length have)))
         (swap (lambda (i j) (and (not answered) (<= 0 (min i j)) (<= (max i j) last)
                                  (let ((new (copy-sequence have)))
                                    (cl-rotatef (nth i new) (nth j new))
                                    (neomoon-transcript--inline-pick spec uuid (string-join new ",")))))))
    (cl-loop for key in have for i from 0
             for (title detail) = (cadr (assoc key (plist-get spec :items)))
             for up = (funcall swap i (1- i)) for down = (funcall swap i (1+ i))
             collect (neomoon-transcript--inline-row
                      (concat (neomoon-widget-button "▲" (if up 'chip 'disabled) up) (neomoon-widget-button "▼" (if down 'chip 'disabled) down)
                              (format " %d. %s" (1+ i) title))
                      detail 7)
             into rows finally return (string-join rows "\n"))))

(defun neomoon-transcript--inline-items (spec uuid answered)
  "The rows of SPEC, a checklist, table or ranking, without its title.
Inert when ANSWERED."
  (if (eq (plist-get spec :type) 'ranking) (neomoon-transcript--inline-draw-ranking spec uuid answered)
    (neomoon-transcript--inline-draw-rows spec uuid answered)))

(defun neomoon-transcript--inline-result (spec uuid)
  "The value of SPEC in message UUID as an answer has it: no spaces."
  (let ((v (neomoon-transcript--inline-current spec uuid)))
    (pcase (plist-get spec :type)
      ((or 'checklist 'table 'ranking) (string-join (or (neomoon-transcript--inline-have spec uuid) '("none")) ","))
      ('text (truncate-string-to-width (replace-regexp-in-string "[][ \t\n]+" "_" v) 80))
      (_ (neomoon-transcript--inline-text v)))))

(defun neomoon-transcript--inline-send (spec uuid answered)
  "The button that sends SPEC of message UUID as one answer; spent when ANSWERED.
A typed text follows the answer in full, on a line of its own."
  (if answered (neomoon-widget-button "✓ sent" 'disabled nil)
    (let* ((type (plist-get spec :type)) (id (plist-get spec :id)) (role (car neomoon-widget-context)) (place (format "set %s/%s" uuid id))
           (parts (or (plist-get spec :parts) (list spec))) (items (plist-get spec :items))
           (values (mapcar (lambda (part) (cons (plist-get part :id) (neomoon-transcript--inline-result part uuid))) parts))
           (typed (cl-loop for part in parts for text = (and (eq (plist-get part :type) 'text) (neomoon-transcript--inline-current part uuid))
                           unless (member text '(nil "")) concat (format "\n%s: %s" (plist-get part :id) text)))
           (have (and items (neomoon-transcript--inline-have spec uuid)))
           (label (cond ((memq type '(ranking form)) "Send") ((null items) "Send") ((null have) "Send none")
                        ((plist-get spec :one) "Send") (t (format "Send %d of %d" (length have) (length items))))))
      (if (and (eq type 'text) (string-empty-p typed)) (neomoon-widget-button label 'disabled nil)
        (neomoon-widget-op-button
         place label 'primary
         (lambda ()
           (neomoon-widget-answer
            role (concat (format "[set %s on %s] neomoon:%s?id=%s" (mapconcat (lambda (v) (format "%s=%s" (car v) (cdr v))) values " ") uuid
                                 (if (memq type '(checklist table)) 'checks type) id)
                         (and (not (eq type 'form)) (concat "&value=" (url-hexify-string (cdar values)))) "&state=done" typed)
            place)))))))

(defconst neomoon-transcript--cap 6 "Pixels of the row at each end of a plate: how round it is.")

(defconst neomoon-transcript--plate-look '(:cap 10 :gap 7 :pad 2 :inset 2 :label 18)
  "How a plate in a message is laid out.
The pixels of its round ends and between its rows, the columns inside its sides
and right of it, and the most a label's column takes: a longer one has its row.")

(defun neomoon-transcript--inline-plate (text)
  "TEXT, lines of a message, on a round plate; a band on a phone or without images."
  (let* ((tint (neomoon-transcript-tint-of 'live)) (lines (split-string text "\n")))
    (if (or (eq (bound-and-true-p neomoon-region-shape) 'narrow) (not (neomoon-widget-svg-p)))
        (let ((text (concat " " (string-join lines "\n "))))
          (add-face-text-property 0 (length text) tint t text)
          (put-text-property (1- (length text)) (length text) 'neomoon-plate 'flat text)
          text)
      (pcase-let* ((`(:cap ,cap :gap ,gap :pad ,pad :inset ,inset . ,_) neomoon-transcript--plate-look)
                   (ground (neomoon-transcript-ground tint)) (end `(space :align-to (- right ,inset)))
                   (low (lambda (px text) (propertize text 'neomoon-plate px)))
                   (between (concat "\n" (funcall low gap (propertize "\u00a0" 'display end 'face (neomoon-transcript-cap-face tint))) "\n")))
        (concat (funcall low cap (neomoon-widget-cap 'top cap tint inset)) "\n"
                (mapconcat (lambda (line)
                             (let ((row (concat (make-string pad ?\s) line (propertize " " 'display end))))
                               (add-face-text-property 0 (length row) neomoon-transcript-flat nil row)
                               (add-face-text-property 0 (length row) ground t row)
                               row))
                           lines between)
                "\n" (funcall low cap (neomoon-widget-cap 'bottom cap tint inset)))))))

(defun neomoon-transcript--inline-said (spec uuid)
  "The value of SPEC in message UUID, answered, as plain text."
  (let ((v (neomoon-transcript--inline-current spec uuid)))
    (cond ((plist-get spec :items)
           (or (mapconcat (lambda (key) (car (cadr (assoc key (plist-get spec :items))))) (neomoon-transcript--inline-have spec uuid) ", ") ""))
          ((numberp v) (format "%g" v))
          ((equal v "") "–")
          (t (string-replace "," ", " v)))))

(defun neomoon-transcript--inline-card (spec uuid answered draw)
  "The widget SPEC of message UUID on a plate: its title, what DRAW gives, Send.
DRAW is called with the room there is inside.  Send is at the right, beside a
last row of Tick all; ANSWERED, the last row says that it was sent."
  (let* ((pad (plist-get neomoon-transcript--plate-look :pad)) (edge (+ pad (plist-get neomoon-transcript--plate-look :inset)))
         (neomoon-md-room (- neomoon-md-room pad edge)) (title (plist-get spec :label)) (body (funcall draw))
         (send (if answered (propertize "✓ sent" 'face 'neomoon-status-ok) (neomoon-transcript--inline-send spec uuid nil)))
         (last (car (last (split-string body "\n")))))
    (neomoon-transcript--inline-plate
     (concat (propertize (if (eq (bound-and-true-p neomoon-region-shape) 'narrow) title (string-join (neomoon-md--wrap title neomoon-md-room) "\n"))
                         'face (if answered 'shadow 'neomoon-bold))
             "\n" body
             (if (and (or answered (and (memq (plist-get spec :type) '(checklist table)) (not (plist-get spec :one))))
                      (<=(+ (string-width last) 2 (string-width send)) neomoon-md-room))
                 "" "\n")
             (propertize " " 'display `(space :align-to (- right (,(+ edge (string-width send)) . width)))) send))))

(defun neomoon-transcript--inline-draw-form (spec uuid answered)
  "The parts of the form SPEC of message UUID, their labels in one column.
ANSWERED, it is what was answered, in plain text."
  (let* ((parts (plist-get spec :parts)) (label (lambda (part) (plist-get part :label)))
         (col (neomoon-transcript-token :cols (if (eq (bound-and-true-p neomoon-region-shape) 'narrow) :text :speaker)))
         (named (if answered parts (seq-remove (lambda (p) (plist-get p :items)) parts)))
         (pad (plist-get neomoon-transcript--plate-look :pad))
         ;; a label is three quarters as wide as the text
         (widths (mapcar (lambda (p) (ceiling (* 0.75 (string-width (funcall label p))))) named))
         (at (+ col pad 3 (apply #'max 0 (seq-filter (lambda (w) (<= w (plist-get neomoon-transcript--plate-look :label))) widths))))
         (gap (concat " " (propertize " " 'display `(space :align-to (,at . width))))))
    (mapconcat (lambda (part)
                 (let ((name (propertize (funcall label part) 'face 'neomoon-time)))
                   (cond (answered (concat name gap (neomoon-transcript--inline-said part uuid)))
                         ((plist-get part :items) (concat name "\n" (neomoon-transcript--inline-items part uuid nil)))
                         (t (neomoon-transcript--inline-draw-value part uuid nil gap)))))
               parts "\n")))

(defun neomoon-transcript--inline-text (v)
  "V as the text of an answer: numbers short, no spaces."
  (replace-regexp-in-string " " "_" (if (numberp v) (format "%g" v) (format "%s" v))))

(defun neomoon-transcript--inline-group ()
  "The ids of the click links of the line being drawn: one answer settles them all."
  (let ((pos 0) ids)
    (while (string-match "\\<[a-z]+:click/\\([A-Za-z0-9_.-]+\\)" (or neomoon-md-line "") pos)
      (push (match-string 1 neomoon-md-line) ids)
      (setq pos (match-end 0)))
    (nreverse ids)))

(defun neomoon-transcript--inline-draw (spec)
  "The string of the widget SPEC, in the message being drawn."
  (let* ((uuid (cdr neomoon-widget-context)) (type (plist-get spec :type)) (id (plist-get spec :id))
         ;; a form is answered by its widgets
         (key (if (eq type 'form) (plist-get (car (plist-get spec :parts)) :id) id))
         (answered (and uuid (assoc key (neomoon-transcript--answers (car neomoon-widget-context) uuid)))))
    (cond ((not (string-match-p neomoon-transcript--inline-id-re id)) (error "bad id %S" id))
          ((eq type 'link)
           (let ((url (or (plist-get spec :url) (error "no web url"))))
             (neomoon-widget-button (plist-get spec :label) 'secondary (lambda () (browse-url url)) :help url)))
          ((eq type 'countdown) (neomoon-countdown (plist-get spec :label) (plist-get spec :until)))
          ((eq type 'click) (neomoon-transcript--click (plist-get spec :label) id (neomoon-transcript--inline-group)
                                             (plist-get spec :confirm)))
          ((null uuid) (propertize (plist-get spec :label) 'face 'neomoon-link))
          ((eq type 'secret) (neomoon-transcript--secret spec uuid answered))
          ((or (eq type 'form) (plist-get spec :items))
           (neomoon-transcript--inline-card
            spec uuid (and answered t)
            (lambda () (funcall (if (eq type 'form) #'neomoon-transcript--inline-draw-form #'neomoon-transcript--inline-items) spec uuid (and answered t)))))
          (t (concat (neomoon-transcript--inline-draw-value spec uuid (and answered t)) " " (neomoon-transcript--inline-send spec uuid answered))))))

(defun neomoon-transcript-inline-link (label url)
  "The widget string of the link LABEL to URL, or nil when it is not a widget link."
  (let ((spec (neomoon-transcript--inline-link-spec label url)))
    (when spec
      (condition-case err (neomoon-transcript--inline-draw spec)
        (error (neomoon-transcript--inline-signal 'link (format "%s: %s" url (error-message-string err)))
               (propertize label 'face 'neomoon-error 'help-echo (error-message-string err)))))))

(defun neomoon-transcript--inline-form (body)
  "The widgets of a `widgetry' fence BODY.
A row of buttons, or value widgets, one per line."
  (mapconcat
   (lambda (form)
     (pcase form
       (`(buttons . ,rest)
        (let* ((items (seq-filter #'consp rest))
               (all (plist-get (seq-remove #'consp rest) :confirm))
               (ids (mapcar (lambda (i) (format "%s" (car i))) items)))
          (mapconcat (lambda (i) (neomoon-transcript--click (format "%s" (cadr i)) (format "%s" (car i)) ids
                                                  (neomoon-transcript--inline-confirm
                                                   (format "%s" (or (plist-get (cddr i) :confirm) all)))))
                     items " ")))
       (_ (neomoon-transcript--inline-draw (neomoon-transcript--inline-form-spec form)))))
   (neomoon-transcript-blocks-forms (neomoon-transcript--inline-confirm-sugar body)) "\n"))

(defun neomoon-transcript--inline-confirm-sugar (code)
  "CODE with each `?confirm=hold' (or drag) written as `:confirm hold'."
  (replace-regexp-in-string "\\(?:^\\|[ \t\n]\\)\\?confirm=\\(hold\\|drag\\)\\_>"
                            " :confirm \\1" code))

;; Repair: a `widgetry' block that does not read is written again by the haiku service.  The answer is
;; kept beside the transcript, whose record stays as it is, and drawn in place of the block; what the
;; check refuses is never drawn.

(declare-function neomoon-heal--active-p "neomoon-live")

(defconst neomoon-transcript--repair-rules
  "You repair one broken widget block of a chat. Below is the syntax, then come the block and the parser's error.
Answer with the corrected block only: no code fence, no comment.
Keep every id and every quoted text exactly as it is written. Add none, drop none, reword none.
Keep every :confirm with its value on the same id. Choose the widget that means the same as what was written.
A block may hold several forms, one after the other.
What a form cannot hold (buttons, a secret) goes after the form as a form of its own.
One pick from rows with explanations is a table with :pick one, which needs no column names.
If it cannot be corrected without a new id or a new text, answer only: IMPOSSIBLE

"
  "What the model is told; the widgets' syntax follows it.")

(defconst neomoon-transcript--repair-words
  '("buttons" "checklist" "table" "ranking" "text" "form" "toggle" "slider" "meter" "selector" "checks" "countdown" "secret" ":pick" "one")
  "The bare words a repair may add.")

(defconst neomoon-transcript--repair-string-re "\"\\(?:[^\"\\]\\|\\\\\\(?:.\\|\n\\)\\)*\"" "A quoted text.")
(defconst neomoon-transcript--repair-keep 200 "Stored repairs kept, the newest.")

(defvar neomoon-transcript--repairs nil
  "The blocks without a stored repair, a table by key.
A value is `run', `failed' or `other' (for the slot in use to ask).")

(defun neomoon-transcript--repair-state (key &optional state)
  "The state of the repair KEY; with STATE, set it."
  (unless neomoon-transcript--repairs (setq neomoon-transcript--repairs (make-hash-table :test #'equal)))
  (if state (puthash key state neomoon-transcript--repairs) (gethash key neomoon-transcript--repairs)))

(defun neomoon-transcript--repair-all (re text)
  "Every match of RE in TEXT."
  (let ((pos 0) out)
    (while (string-match re text pos) (push (match-string 0 text) out) (setq pos (match-end 0)))
    (nreverse out)))

(defun neomoon-transcript--repair-marks (bare)
  "What BARE, a block with its texts blanked, sets on each id, as sorted lines.
First comes the count of its confirms, for one that is on no single id."
  (let ((pos 0) out)
    (while (string-match "\\([A-Za-z0-9_.-]+\\)[ \t\n]+\"\"\\([^()]*\\)" bare pos)
      (setq pos (match-end 0))
      (let ((id (match-string 1 bare)) (rest (match-string 2 bare)))
        ;; only what a widget knows: a keyword that does not exist, such as :single, is what a repair takes away
        (dolist (set (neomoon-transcript--repair-all ":\\(?:confirm\\|on\\|value\\|choice\\|min\\|max\\|until\\)[ \t\n]+[^ \t\n:]+" rest))
          (push (concat id " " (string-join (split-string set) " ")) out))))
    (cons (length (neomoon-transcript--repair-all ":confirm\\_>" bare)) (sort out #'string<))))

(defun neomoon-transcript--inline-unread (body)
  "Why the `widgetry' BODY does not read, or nil.
Without a message nothing is drawn: what is left are the errors of the text."
  (let ((neomoon-widget-context nil))
    (condition-case err (progn (neomoon-transcript--inline-form body) nil)
      (error (if (eq (car err) 'neomoon-transcript-blocks-bad) (format "%s" (cdr err)) (error-message-string err))))))

(defun neomoon-transcript--repair-refused (old new)
  "Why the block NEW is no repair of OLD, or nil when it is one.
It reads, has the same quoted texts (a lost row would lose its title), adds no
word that is not a widget's, and sets the same on the same ids."
  (let* ((re neomoon-transcript--repair-string-re)
         (old (neomoon-transcript--inline-confirm-sugar old)) (new (neomoon-transcript--inline-confirm-sugar new))
         (bare (lambda (s) (replace-regexp-in-string re "\"\"" s t t)))
         (words (lambda (s) (neomoon-transcript--repair-all ":?[A-Za-z0-9_.-]+" (funcall bare s))))
         (texts (lambda (s) (remove "\"\"" (neomoon-transcript--repair-all re s)))))
    (cond ((string-blank-p new) "it is empty")
          ((neomoon-transcript--inline-unread new))
          ((seq-difference (funcall texts new) (funcall texts old)) "it has a text that was not there")
          ((seq-difference (funcall texts old) (funcall texts new)) "a text is missing")
          ((seq-difference (funcall words new) (append neomoon-transcript--repair-words (funcall words old)))
           "it has a word that was not there")
          ((not (equal (neomoon-transcript--repair-marks (funcall bare old)) (neomoon-transcript--repair-marks (funcall bare new))))
           "a :confirm, :on or value is not as it was"))))

(defun neomoon-transcript--repair-system ()
  "The rules and the widgets' syntax, from the skill the sessions read."
  (let ((text (neomoon-source-text (expand-file-name "../channels/neomoon/skills/transcript-widgets/SKILL.md" neomoon-dir))))
    (concat neomoon-transcript--repair-rules
            (substring text (string-search "## Buttons" text) (string-search "## Answers" text)))))

(defun neomoon-transcript--haiku (system prompt callback)
  "Ask the haiku service PROMPT under SYSTEM; CALLBACK gets its text, or nil.
Never waits; no answer within 25 seconds is none."
  (let* (parts (name (list 'neomoon-haiku prompt))
         (done (lambda (proc)
                 (when callback
                   (neomoon-sched-cancel name)
                   (let ((reply (decode-coding-string (apply #'concat (nreverse parts)) 'utf-8-unix)))   ; keeps the \r\n
                     (funcall (prog1 callback (setq callback nil))
                              (ignore-errors
                                (alist-get 'text (neomoon-state-decode (substring reply (+ 4 (string-search "\r\n\r\n" reply))))))))
                   (when proc (delete-process proc))))))
    (condition-case nil
        (let ((body (encode-coding-string (json-serialize `((system . ,system) (prompt . ,prompt))) 'utf-8))
              (proc (make-network-process
                     :name "neomoon-haiku" :family 'local :service (neomoon-service-file "haiku/sock") :coding 'binary :noquery t
                     :filter (lambda (_ s) (push s parts))
                     :sentinel (lambda (p _) (unless (process-live-p p) (funcall done p))))))
          (neomoon-defer (lambda () (funcall done proc)) 25 name)
          (process-send-string
           proc (concat (format "POST / HTTP/1.0\r\nHost: haiku\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n" (length body))
                        body)))
      (error (funcall done nil)))))

(neomoon-source-define "widget-repairs" (lambda () (neomoon-service-file "emacs/widget-repairs.json")) #'neomoon-source-json)

(defun neomoon-transcript--repair-redraw ()
  "Draw the transcripts again when idle: a block's repair changed."
  (dolist (buf (neomoon-view-buffers))
    (when (eq (neomoon-view-name buf) 'transcript) (neomoon-view-mark-dirty buf)))
  (neomoon-idle #'neomoon-view-flush 'neomoon-transcript-repair))

(defun neomoon-transcript--repair-store (key why text)
  "Keep TEXT as the repair KEY of a block that failed with WHY, and log it."
  (let* ((id (intern key))
         (all (cons `(,id (text . ,text) (error . ,why) (at . ,(floor (float-time))))
                    (seq-remove (lambda (c) (eq (car c) id)) (neomoon-get "widget-repairs"))))
         (all (seq-take all neomoon-transcript--repair-keep)))   ; the newest is first
    (neomoon-file-write (neomoon-service-file "emacs/widget-repairs.json") (json-serialize all))
    (neomoon-source-read "widget-repairs")
    (remhash key neomoon-transcript--repairs)
    (neomoon-report 'warning 'widget-repair (format "repaired: %s (%s)" why key))))

(defun neomoon-transcript--repair-ask (key body why &optional last)
  "Ask for the repair KEY of BODY, which fails with WHY.
LAST is what the first try said, (TEXT . WHY-REFUSED): there is no third."
  (neomoon-transcript--haiku
   (neomoon-transcript--repair-system)
   (concat (format "Block:\n%s\n\nError: %s" body why)
           (and (car last) (format "\n\nYour last answer:\n%s\n\nIts error: %s" (car last) (cdr last))))
   (lambda (text)
     (let* ((text (and text (string-trim text))) (refused (if text (neomoon-transcript--repair-refused body text) "no answer")))
       (cond ((not refused) (neomoon-transcript--repair-store key why text))
             ((or last (equal text "IMPOSSIBLE")) (neomoon-transcript--repair-state key 'failed))
             (t (neomoon-transcript--repair-ask key body why (cons text refused))))
       (neomoon-transcript--repair-redraw)))))

(defun neomoon-transcript--repair-start (key body why)
  "Ask for the repair KEY of BODY, which fails with WHY, unless one is stored.
Only the slot the user uses asks, one block at a time."
  (unless (assoc "widget-repairs" neomoon-source--watches) (neomoon-source-watch "widget-repairs"))
  (cond ((neomoon-get "widget-repairs" (intern key)) (neomoon-transcript--repair-redraw))
        ((not (neomoon-heal--active-p)) (neomoon-transcript--repair-state key 'other) (neomoon-transcript--repair-redraw))
        ((and neomoon-transcript--repairs (memq 'run (hash-table-values neomoon-transcript--repairs)))
         (neomoon-defer (lambda () (neomoon-transcript--repair-start key body why)) 1 (list 'neomoon-transcript-repair key)))
        (t (neomoon-transcript--repair-state key 'run) (neomoon-transcript--repair-ask key body why))))

(defun neomoon-transcript--drawn-block ()
  "The block of the message being drawn, or nil."
  (pcase-let ((`(,role . ,uuid) neomoon-widget-context))
    (seq-find (lambda (b) (equal (alist-get 'id b) uuid)) (neomoon-get (concat "session/" role) 'blocks))))

(defun neomoon-transcript--repair-draw (body)
  "What stands for the `widgetry' BODY that failed in the message being drawn.
Its stored repair, or a dim line while one is made; nil when there is none.
A remote client draws what the desktop stored and never asks."
  (when-let* ((uuid (cdr neomoon-widget-context)) (why (neomoon-transcript--inline-unread body)))
    (let* ((key (format "%s/%s" uuid (substring (md5 body) 0 10))) (state (neomoon-transcript--repair-state key))
           (block (neomoon-transcript--drawn-block))
           (repair (neomoon-get "widget-repairs" (intern key) 'text)))
      (cond (repair (neomoon-transcript--inline-form repair))
            ((or (not (neomoon-can 'files)) (eq state 'failed)) nil)
            (t (unless (or (eq state 'run) (equal (alist-get 'state block) "open")
                           (and (eq state 'other) (not (neomoon-heal--active-p))))   ; the slot in use tells if it fails
                 (neomoon-defer (lambda () (neomoon-transcript--repair-start key body why)) 0 (list 'neomoon-transcript-repair key)))
               (propertize "repairing…" 'face 'neomoon-time))))))

(defun neomoon-transcript--repair-of (uuid)
  "What is known of the repairs in the message UUID, for its node's data."
  (let ((mine (lambda (key) (string-prefix-p (concat uuid "/") (format "%s" key)))))
    (append (seq-filter (lambda (c) (funcall mine (car c))) (neomoon-get "widget-repairs"))
            (and neomoon-transcript--repairs
                 (cl-loop for key being the hash-keys of neomoon-transcript--repairs using (hash-values state)
                          when (funcall mine key) collect (cons key state))))))

;; Folds the agent writes, and images

(defun neomoon-transcript--fold-redraw (key)
  "Draw the node that holds the fold KEY again, it alone.
A whole draw for each TAB is felt in a long chat, so the view does not read
ui/folds: who changes one draws it."
  (dolist (buf (neomoon-view-buffers))
    (with-current-buffer buf
      (when (eq (neomoon-view-name) 'transcript)
        (pcase-dolist (`(,id ,data . ,_) (copy-sequence neomoon-view--cells))
          (pcase data
            ((and `(widget neomoon-transcript--draw-running ,item . ,rest)
                  (guard (eq (neomoon-transcript--running-fold (plist-get item :id)) key)))
             (neomoon-view-node-update id `(widget neomoon-transcript--draw-running
                                         ,(plist-put (copy-sequence item) :whole (alist-get key (neomoon-get "ui/folds"))) ,@rest)))
            (`(space . ,_)   ; below them, so they are drawn
             (neomoon-view-node-update id (cons 'space (cl-loop for (_ now) in (seq-take-while (lambda (c) (not (equal (car c) id)))
                                                                                         (member (neomoon-view-cell "rule:running") neomoon-view--cells))
                                                                collect now))))
            ((and `(text ,b ,at (,room . ,_) . ,rest) (guard (string-prefix-p (concat id "/") (symbol-name key))))
             (neomoon-view-node-update id `(text ,b ,at (,room . ,(neomoon-transcript-inline-state neomoon-view-arg b)) ,@rest)))))))))

(defun neomoon-transcript-inline-fold-toggle (key)
  "Open the fold KEY, a symbol of ui/folds, or close it again."
  (let ((folds (neomoon-get "ui/folds")))
    (neomoon-ui-set "folds" (if (alist-get key folds) (assq-delete-all key (copy-sequence folds))
                         (cons (cons key t) folds))))
  (neomoon-transcript--fold-redraw key))

(defun neomoon-transcript--inline-more (body)
  "The ```more block BODY as a fold of the message being drawn.
Without a message it is the text, dim."
  (let* ((uuid (cdr neomoon-widget-context))
         (key (and uuid (intern (format "%s/%s" uuid (substring (md5 body) 0 10)))))
         (open (or (null key) (alist-get key (neomoon-get "ui/folds"))))
         (text (and open (replace-regexp-in-string "^" "  " (neomoon-md-render (string-trim body)))))
         (row (and key (concat (neomoon-widget-button (if open "⌄ more" "› more") 'chip
                                                 (lambda () (neomoon-transcript-inline-fold-toggle key)))
                               (and (not open) (propertize (format "  %d lines" (length (split-string (string-trim body) "\n")))
                                                           'face 'neomoon-time)))))
         (drawn (concat row (and row text "\n") text)))
    (when text (add-face-text-property (- (length drawn) (length text)) (length drawn) 'neomoon-time t drawn))
    (when key (put-text-property 0 (length drawn) 'neomoon-fold key drawn))
    drawn))

(defconst neomoon-transcript--inline-image-types
  '(("png" . png) ("jpg" . jpeg) ("jpeg" . jpeg) ("webp" . webp) ("gif" . gif) ("svg" . svg))
  "The file extensions drawn inline, with their image types.")

(defun neomoon-transcript--inline-image-type (path)
  "The image type of the file PATH by its extension, or nil."
  (cdr (assoc (downcase (or (file-name-extension path) "")) neomoon-transcript--inline-image-types)))

(defun neomoon-transcript--inline-image-path (target)
  "The path of the image TARGET names, else nil.
TARGET is an absolute path or an open?path= link, to a file of a known type.
A role in 2.0's sandbox has another home: its folder of the same name is
`neomoon-root'."
  (when-let* ((path (cond ((string-prefix-p "/" target) target)
                          ((string-match "\\`[a-z]+:open\\?\\(?:[^#]*&\\)?path=\\([^&#]+\\)" target)
                           (url-unhex-string (match-string 1 target)))))
              ((string-prefix-p "/" path))
              ((neomoon-transcript--inline-image-type path)))
    (if (string-match (format "\\`/[^/]+/[^/]+/%s/" (regexp-quote (file-name-nondirectory neomoon-root))) path)
        (expand-file-name (substring path (match-end 0)) neomoon-root)
      path)))

(defvar neomoon-transcript-picture-function nil
  "What gets a reply's picture where the host's files are not here.
A function of (ROLE BLOCK TARGET EXT DONE), TARGET as BLOCK has it and EXT
its file's extension: it returns the file when it is held here; else nil, and
calls DONE later, never before it returns, with the file or nil.")

(defvar neomoon-transcript--pictures (make-hash-table :test #'equal)
  "By (UUID . TARGET), a fetched picture: its file, `loading' or when it failed.")

(defun neomoon-transcript--picture (target path)
  "The picture TARGET, the host's PATH, of the message being drawn.
Its file, `loading', or nil: it failed, and a draw after 60 s asks again."
  (when-let* ((neomoon-transcript-picture-function) ((image-type-available-p (neomoon-transcript--inline-image-type path)))
              (block (neomoon-transcript--drawn-block)))
    (let* ((uuid (cdr neomoon-widget-context)) (key (cons uuid target)) (state (gethash key neomoon-transcript--pictures)))
      (unless (pcase state ('loading t) ((pred stringp) (file-exists-p state)) ((pred numberp) (< (- (float-time) state) 60)))
        (setq state (or (funcall neomoon-transcript-picture-function (car neomoon-widget-context) block target (downcase (file-name-extension path))
                                 (lambda (file)
                                   (puthash key (or file (float-time)) neomoon-transcript--pictures)
                                   (neomoon-transcript--fold-redraw (intern (concat uuid "/picture")))))
                        'loading))
        (puthash key state neomoon-transcript--pictures))
      (and (not (numberp state)) state))))

(defun neomoon-transcript--inline-image-file (target)
  "The file of the image TARGET names, `loading' while it is fetched, else nil.
Where the host's files are it is a readable one under `neomoon-root', by its
true name."
  (when-let* ((path (neomoon-transcript--inline-image-path target)))
    (if (not (neomoon-can 'files)) (neomoon-transcript--picture target path)
      (when-let* (((file-regular-p path)) ((file-readable-p path))
                  (file (file-truename path))
                  ((file-in-directory-p file (file-truename neomoon-root))))
        file))))

(defun neomoon-transcript--image-rows (image frame)
  "IMAGE as text lines on FRAME, each a slice of it about a line high.
Point and the window so move through a picture as through text.  One whose
size is not known here is no higher than a line."
  (let* ((line (frame-char-height frame))
         (up (or (ignore-errors (aref (font-info (face-font 'default frame) frame) 8)) (* 0.8 line)))
         ;; A row is a pixel or more higher than its margin's text, which so never makes it higher
         ;; than its slice (a gap), whatever way the ascent, a whole percentage, is rounded.
         (image (append image (list :ascent (round (* 100 (+ up 0.5)) (1+ line)))))
         (size (ignore-errors (image-size image t frame)))
         (rows (max 1 (/ (or (cdr size) 0) (1+ line))))
         (edge (lambda (row) (/ (* row (cdr size)) rows))))
    (mapconcat (lambda (row)      ; not a space: a message's blank ends are dropped
                 (propertize "\u00a0" 'display
                             (if size `((slice 0 ,(funcall edge row) ,(car size) ,(- (funcall edge (1+ row)) (funcall edge row))) ,image)
                               (cons 'image (plist-put (copy-sequence (cdr image)) :max-height line)))))
               (number-sequence 0 (1- rows)) (propertize "\n" 'line-height t))))

(defun neomoon-transcript-inline-image (caption target)
  "The picture TARGET over CAPTION, in a reply; nil when it is not drawn."
  (when-let* (((car neomoon-widget-context)) (file (neomoon-transcript--inline-image-file target)))
    (if (eq file 'loading) (propertize (string-trim-left (concat caption " (loading picture)")) 'face 'neomoon-time)
      (neomoon-transcript--image-over caption file))))

(defun neomoon-transcript--image-over (caption file)
  "The picture FILE over CAPTION, no larger than the windows that show it."
  (let* ((windows (neomoon-widget-readers))
         (frame (if windows (window-frame (car windows)) (or (seq-find #'display-graphic-p (frame-list)) (selected-frame))))
         (size (lambda (of-window of-frame)
                 (if windows (apply #'min (mapcar (lambda (w) (funcall of-window w t)) windows))
                   (funcall of-frame frame))))
         (margin (* (neomoon-transcript-token :cols :speaker) (frame-char-width frame))))
    (concat (propertize
             (neomoon-transcript--image-rows
              (list 'image :file file
                    :type (neomoon-transcript--inline-image-type file)
                    :max-width (max 50 (- (funcall size #'window-body-width #'frame-pixel-width) margin 16))
                    :max-height (max 50 (round (* neomoon-transcript-inline-image-max-height
                                                  (funcall size #'window-body-height #'frame-pixel-height)))))
              frame)
             'neomoon-image file 'help-echo file)
            "\n" (propertize caption 'face 'neomoon-time))))

(defun neomoon-transcript-inline-image-open ()
  "Open the file of the inline image at point, full size.
The image itself takes no click: so large a target is hit by accident."
  (interactive)
  (pop-to-buffer (find-file-noselect (or (get-text-property (point) 'neomoon-image) (user-error "No image here")))))

(defun neomoon-transcript-inline-fence (lang body)
  "The drawn fence LANG with BODY, or nil.
It draws a message component, a widget block, a fold, or code in its colours."
  (if (not (or (assoc lang neomoon-transcript-blocks-languages) (member lang '("widgetry" "more"))))
      (when-let* (((not (string-blank-p lang))) (code (neomoon-command-code lang body)))
        (mapconcat (lambda (l) (add-face-text-property 0 (length l) 'neomoon-code t l) l) (split-string code "\n") "\n"))
    (condition-case err
        (pcase lang ("widgetry" (condition-case err (neomoon-transcript--inline-form body)
                                 (error (or (neomoon-transcript--repair-draw body) (signal (car err) (cdr err)))))) ("more" (neomoon-transcript--inline-more body))
               (_ (neomoon-transcript-blocks-render lang body)))
      (error (neomoon-transcript--inline-failed lang (format "```%s\n%s\n```" lang body)
                                (if (eq (car err) 'neomoon-transcript-blocks-bad) (format "%s" (cdr err)) (error-message-string err)))))))

(defvar neomoon-transcript--inline-widget-text (make-hash-table :test #'eq :weakness 'key)
  "Whether a text string holds a widget, an image or a fenced block, by itself.
A delta rebuilds only the path it changes, so the other blocks' strings are the
same objects at the next flush and are not scanned again.")

(defun neomoon-transcript--inline-widget-text-p (text)
  "Non-nil when TEXT holds a widget link, an image or a fenced block."
  (let ((hit (gethash text neomoon-transcript--inline-widget-text 'unseen)))
    (if (not (eq hit 'unseen)) hit
      (puthash text (and (string-match-p "!\\[\\|[a-z]+:\\(?:click\\|meter\\|slider\\|toggle\\|selector\\|chips\\|checks\\|link\\)\\|^[ \t]*```[a-z]" text) t)
               neomoon-transcript--inline-widget-text))))

(defun neomoon-transcript--clicks (uuid)
  "What became of the clicks on message UUID: (PLACE . STATE) of each under way,
refused or taken."
  (let ((prefix (format "click %s/" uuid)) out)
    (dolist (r (neomoon-get "ui/ops"))
      (when (string-prefix-p prefix (or (alist-get 'place r) ""))
        (push (list (alist-get 'place r) (alist-get 'state r) (alist-get 'error r)) out)))
    (maphash (lambda (place _)
               (when (and (string-prefix-p prefix place) (neomoon-transcript--click-sent-p uuid (substring place (length prefix))))
                 (push (list place 'taken) out)))
             neomoon-widget--answered)
    out))

(defun neomoon-transcript-inline-state (role block)
  "What the drawing of BLOCK depends on beyond itself, or nil.
That is its answers, its clicks on their way, its set values, folds, repairs
and fetched pictures.
The transcript keeps it in the node's data, so an answer redraws the node (P9)."
  (let ((text (alist-get 'text block)))
    (when (and (stringp text) (neomoon-transcript--inline-widget-text-p text))
      (let ((uuid (alist-get 'id block)))
        (list (neomoon-transcript--answers role uuid) (neomoon-transcript--clicks uuid)
              (seq-filter (lambda (c) (equal (car (car c)) uuid)) (neomoon-get "ui/widgets"))
              (seq-filter (lambda (c) (string-prefix-p (concat uuid "/") (symbol-name (car c))))
                          (neomoon-get "ui/folds"))
              (neomoon-transcript--repair-of uuid)
              (cl-loop for key being the hash-keys of neomoon-transcript--pictures using (hash-values state)
                       when (equal (car key) uuid) collect state))))))

;; The base of the drawing: the wrappers other packages add at start go around these, so they
;; are set when the file loads.
(setq neomoon-md-link-function #'neomoon-transcript-inline-link neomoon-md-fence-function #'neomoon-transcript-inline-fence
      neomoon-md-image-function #'neomoon-transcript-inline-image)


;;;; Transcript
;; The view: a session's blocks as nodes.

(defconst neomoon-transcript--mark-re
  "\\`[ \t\n]*<!--[ \t]*\\(?:\\(status\\)\\|expands[ \t]+[-[:alnum:]]+#[0-9]+\\)[ \t]*-->[ \t]*\n?"
  "A reply's first line that is not drawn: `<!-- status -->', group 1, or
`<!-- expands UUID#N -->' of an old expand answer, which nothing asks for
any more.")

(defconst neomoon-transcript--mark-half-re "\\`[ \t\n]*<\\(?:!\\(?:-\\(?:-[^>]*\\)?\\)?\\)?\\'"
  "The start of a reply that streams, its first line not yet whole.")

(defconst neomoon-transcript--compact-re "\\(?:\\`\\|\n\\)[ \t\n]*<!-- compact:[^\n]*[ \t\n]*\\'"
  "A reply's last line that is not drawn: the session asks for its compaction.")

(defun neomoon-transcript--unmarked (text open)
  "TEXT without its mark lines, nor the half of the first while the reply is OPEN."
  (replace-regexp-in-string
   neomoon-transcript--compact-re ""
   (replace-regexp-in-string (if (and open (string-match-p neomoon-transcript--mark-half-re text))
                                 neomoon-transcript--mark-half-re neomoon-transcript--mark-re)
                             "" text)))

(defun neomoon-transcript--status-p (b)
  "Whether the reply B only tells a status: its first line is `<!-- status -->'.
One that streams may still become one while that line is not whole."
  (let ((text (or (alist-get 'text b) "")))
    (or (and (string-match neomoon-transcript--mark-re text) (match-beginning 1) t)
        (and (equal (alist-get 'state b) "open") (string-match-p neomoon-transcript--mark-half-re text)))))

(defvar-local neomoon-transcript-limit nil "How many nodes this buffer draws.")

(defun neomoon-transcript--here ()
  "Point as it looks: in a fold's hidden text it is on what follows that.
The end of a folded row is drawn on the arrow of the next one."
  (let ((next (if (invisible-p (point)) (next-single-char-property-change (point) 'invisible) (point))))
    (if (= next (point-max)) (point) next)))

(defun neomoon-transcript--row ()
  "The key of the node point is on, as it looks, or nil."
  (neomoon-view-key-at (neomoon-transcript--here)))

(defun neomoon-transcript--middle ()
  "Where the window rests: the rule above the commands, at the chat's end."
  (or (neomoon-view-pos "rule") (point-max)))

(defun neomoon-transcript-middle ()
  "Go to the chat's end, where the window rests and what arrives is seen."
  (interactive)
  (goto-char (neomoon-transcript--middle)))

(defun neomoon-transcript--input ()
  "The text of the message you write in this chat, (BEG . END), or nil.
A card, under any message, is no place that gg and G stop at."
  (when-let* (((not (neomoon-view-cell "compose:foot"))) (beg (neomoon-view-pos "compose")))
    (cons beg (1- (next-single-property-change beg 'neomoon-node nil (point-max))))))

(defun neomoon-transcript-top ()
  "Below the message you write go to its last line, else to the chat's start (gg).
With no message here it is the chat's bar that is gone to from below: it opens
Live, and is the middle with Live empty.  From the commands' bar, where the
window then rests, it is the start of the chat."
  (interactive)
  (let* ((mid (neomoon-transcript--middle)) (input (cdr (neomoon-transcript--input)))
         (stop (or input (neomoon-view-pos "rule:chat") mid)))
    (goto-char (if (and (> (point) stop) (or input (/= (point) mid))) stop (point-min)))))

(defun neomoon-transcript-bottom ()
  "Above the message you write go to its first line, else to the buffer's end (G).
With no message here it is the chat's end that is gone to from above.  So G G
always reaches the very bottom, the last command."
  (interactive)
  (let ((stop (or (car (neomoon-transcript--input)) (neomoon-transcript--middle))))
    (goto-char (if (< (point) stop) stop (point-max)))))

(defun neomoon-transcript-pairs (blocks agents)
  "A table from the id of each tool_use block of BLOCKS to its tool_result block."
  (let ((pairs (make-hash-table :test #'equal)) (by-use (make-hash-table :test #'equal))
        (parents (make-hash-table :test #'equal)) pending)
    ;; one table, not a scan of AGENTS per result: the first agent of an id wins
    (dolist (a agents)
      (unless (gethash (alist-get 'id a) parents)
        (puthash (alist-get 'id a) (list (alist-get 'parent_block a)) parents)))
    (dolist (b blocks)
      (unless (alist-get 'agent b)
        (pcase (alist-get 'type b)
          ("tool_use" (let ((use (alist-get 'use_id b)))
                        (if (and use (not (string-empty-p use)))
                            (puthash use (alist-get 'id b) by-use)
                          (setq pending (append pending (list (alist-get 'id b)))))))
          ("tool_result"
           (let* ((use (alist-get 'tool_use b))
                  (own (gethash use by-use))
                  (parent (car (gethash use parents)))
                  (target (cond (own) ((member parent pending) parent) (t (car pending)))))
             (when target (puthash target b pairs) (setq pending (delete target pending))))))))
    pairs))

(defun neomoon-transcript--agents-described (blocks pairs)
  "A table from each agent id an Agent call's result names to its description.
One pass over BLOCKS; the first call to name an id wins."
  (let ((table (make-hash-table :test #'equal)))
    (dolist (b blocks table)
      (when-let* (((equal (alist-get 'tool b) "Agent")) (r (gethash (alist-get 'id b) pairs))
                  (text (alist-get 'text r)) ((stringp text))
                  ((string-match "agentId: \\([^ \t\n()]+\\)" text)))
        (unless (gethash (match-string 1 text) table)
          (puthash (match-string 1 text) (neomoon-transcript-tools-str (alist-get 'input b) 'description) table))))))

(defun neomoon-transcript--used (pairs)
  "The ids of the result blocks in PAIRS, as a table."
  (let ((set (make-hash-table :test #'equal)))
    (maphash (lambda (_ r) (puthash (alist-get 'id r) t set)) pairs)
    set))

(defun neomoon-transcript--caller (blocks pairs)
  "A function that gives the data of the row of a call of BLOCKS.
It takes the block and its turn's state; PAIRS has the results."
  (let (described)
    (lambda (b state)
      (let ((to (neomoon-transcript-tools-str (alist-get 'input b) 'to)))
        (when (and to (not described)) (setq described (neomoon-transcript--agents-described blocks pairs)))
        `(tool ,b ,(gethash (alist-get 'id b) pairs) ,state ,(and to (gethash to described)))))))

(defun neomoon-transcript--click-p (b)
  "Non-nil when the user block or say op B is only a widget click or set event.
The texts typed into a widget, `ID: text' lines after its link, are part of it."
  (string-match-p (concat "\\`\\[\\(?:clicked\\|set\\) [^]]* on [^]]*\\]\\(?:\\(?:[ \t\n]\\|neomoon:[^ \t\n]*\\)*"
                          "\\| neomoon:[^ \t\n]+\\(?:\n[A-Za-z0-9_.-]+: [^\n]*\\)+\\)\\'")
                  (string-trim (or (alist-get 'text b) ""))))   ; a channel's text comes between newlines

(defconst neomoon-transcript-compacted "Context compacted" "The session's note where its context was compacted.")

(defconst neomoon-transcript-restarted "Session restarted"
  "The session's note where its process started.
The message that opens the process is no block.")

(defun neomoon-transcript--restarted-p (b)
  "Whether the block B is the note of a start."
  (and (equal (alist-get 'type b) "note") (equal (alist-get 'text b) neomoon-transcript-restarted)))

(defun neomoon-transcript--ready-p (b &optional half)
  "Whether the reply B is only the \"ready\" a start asks for.
With HALF its beginning counts too, while it streams."
  (let ((text (downcase (string-trim (or (alist-get 'text b) "") nil "[ \t\n.!]+"))))
    (if (and half (equal (alist-get 'state b) "open")) (string-prefix-p text "ready") (equal text "ready"))))

(defun neomoon-transcript--blank-p (b)
  "Whether the reply B has nothing to draw, such as a mark line alone.
One that has just begun is not: its row is there for the first word."
  (let ((text (or (alist-get 'text b) "")) (open (equal (alist-get 'state b) "open")))
    (and (not (and open (string-empty-p text))) (string-blank-p (neomoon-transcript--unmarked text open)))))

(defconst neomoon-transcript-said '(user text peer) "The kinds that are messages: yours, a reply, another agent's.")

(defun neomoon-transcript--kinds (blocks used)
  "The kind of each of BLOCKS, USED as in `neomoon-transcript--kind'.
It is `ready' for a reply that is not drawn: the \"ready\" after a start, and
one that is blank.  It is still a reply the read mark can be on."
  (let (opened)
    (mapcar (lambda (b)
              (let ((kind (neomoon-transcript--kind b used)))
                (prog1 (if (and (eq kind 'text) (or (and opened (neomoon-transcript--ready-p b t)) (neomoon-transcript--blank-p b))) 'ready kind)
                  (when (memq kind '(user text divider)) (setq opened (neomoon-transcript--restarted-p b))))))
            blocks)))

(defun neomoon-transcript--kind (b used)
  "How B is drawn, or nil when it is not.
One of `user', `text', `peer', `aside', `tool', `note' and `divider'.
USED is the table of result blocks a tool row took."
  (unless (or (alist-get 'agent b) (gethash (alist-get 'id b) used))
    (pcase (alist-get 'type b)
      ;; the /compact that asks for a compaction is sent as the user; the divider says it (the user, 12-28)
      ("user" (and (not (neomoon-transcript--click-p b)) (not (string-match-p "\\`/compact\\_>" (or (alist-get 'text b) ""))) 'user))
      ("text" 'text) ("peer" 'peer) ("tool_use" 'tool) ("divider" 'divider)
      ((and "note" (guard (member (alist-get 'text b) (list neomoon-transcript-compacted neomoon-transcript-restarted)))) 'divider)
      ;; claude gives a longer remark before a command as thinking, in short: it was said to you (the user, 12-30)
      ("thinking" (and (not (string-blank-p (or (alist-get 'text b) ""))) 'aside))
      ((or "note" "tool_result")
       (and (not (string-empty-p (or (alist-get 'text b) ""))) 'note)))))

(defun neomoon-transcript--taken (blocks)
  "BLOCKS, `queued' off a user block that a later user block or turn follows."
  (let ((turn (alist-get 'turn (car (last blocks)))) later)
    (nreverse (mapcar (lambda (b)
                        (prog1 (if (and (alist-get 'queued b) (or later (not (equal (alist-get 'turn b) turn))))
                                   (assq-delete-all 'queued (copy-sequence b)) b)
                          (when (and (equal (alist-get 'type b) "user") (not (alist-get 'queued b))) (setq later t))))
                      (reverse blocks)))))

;; What one agent says to another is a `peer' block of the session that got it, and only of that: the
;; chat of the one that sent it draws the same block.
(defvar neomoon-transcript--peers nil
  "Per agent (ROLE OLDER BLOCKS . PEERS): what other agents said to it.
It is kept while its lists are the same, as `neomoon-transcript--texts'.")

(defun neomoon-transcript--peer (b)
  "The `peer' block B, with the agent that wrote a note of another host as `from'."
  (pcase-let ((`(,from . ,text) (neomoon-role-of-note (alist-get 'from b) (or (alist-get 'text b) ""))))
    (if (equal from (alist-get 'from b)) b `((from . ,from) (text . ,text) ,@b))))

(defun neomoon-transcript--peers (role)
  "What ROLE got from other agents, oldest first: blocks with ROLE as `to'."
  (let* ((key (concat "session/" role)) (lists (list (neomoon-get key 'older) (neomoon-get key 'blocks)))
         (memo (assoc role neomoon-transcript--peers)))
    (if (and memo (cl-every #'eq lists (cdr memo))) (nthcdr 3 memo)
      (let ((peers (cl-loop for b in (neomoon-transcript--held key)
                            when (equal (alist-get 'type b) "peer") collect (cons (cons 'to role) (neomoon-transcript--peer b)))))
        (setf (alist-get role neomoon-transcript--peers nil nil #'equal) (append lists peers))
        peers))))

(defun neomoon-transcript--sent (role)
  "What ROLE, an agent of this host, said to the others of it, oldest first."
  (unless (neomoon-role-host role)
    (sort (cl-loop for to in (neomoon-view-args 'transcript) unless (neomoon-role-host to)
                   append (seq-filter (lambda (b) (and (equal (alist-get 'from b) role) (alist-get 'started b))) (neomoon-transcript--peers to)))
          (lambda (a b) (< (alist-get 'started a) (alist-get 'started b))))))

(defun neomoon-transcript--with-sent (role blocks)
  "BLOCKS of ROLE's session with what it sent among them, by when each started.
What is older than all of them is left out."
  (let* ((sent (neomoon-transcript--sent role)) (first (and sent (seq-some (lambda (b) (alist-get 'started b)) blocks))))
    (if (not first) blocks
      (setq sent (seq-drop-while (lambda (b) (< (alist-get 'started b) first)) sent))
      (append (cl-loop for b in blocks for at = (alist-get 'started b)
                       append (cl-loop while (and at sent (< (alist-get 'started (car sent)) at)) collect (pop sent))
                       collect b)
              sent))))

(defvar-local neomoon-transcript--sent-drawn nil "What `neomoon-transcript--sent' gave when this chat was last marked for it.")

(defun neomoon-transcript--follow ()
  "Before the views draw: draw a chat again when its agent's words reached another.
The chat does not read the other sessions: each delta of one would draw it."
  (dolist (buf (neomoon-view-buffers))
    (with-current-buffer buf
      (when (eq (neomoon-view-name) 'transcript)
        (let ((sent (neomoon-transcript--sent (car (neomoon-transcript--talks)))))
          (unless (equal sent neomoon-transcript--sent-drawn)
            (setq neomoon-transcript--sent-drawn sent)
            (neomoon-view-mark-dirty)))))))

(add-hook 'neomoon-state-flush-hook #'neomoon-transcript--follow -50)

(defvar neomoon-transcript-middle-functions nil
  "A point: functions of a role that return widgets for the middle of its
transcript, each (KEY widget DRAW DATA); DRAW is called with DATA and the role.
One whose symbol has the property `neomoon-transcript-several' can do so for
several agents at once: that is a function of those that show and of all, and
returns (KEY ROLE widget DRAW DATA), a KEY no two of them share.")

(defun neomoon-transcript--several (on all)
  "The widgets for the middle of a view of the agents ON, of ALL there are."
  (cl-loop for f in neomoon-transcript-middle-functions
           for several = (and (symbolp f) (get f 'neomoon-transcript-several))
           when several append (funcall several on all)))

(defvar neomoon-transcript-input-functions nil
  "Functions of a role that give the nodes to write in, the last of the chat.")

(defvar-local neomoon-transcript--earlier-note nil "The earlier-turns row's note: loading, or why not.")

;; New since you looked (B1, 12-14, task 549): the session's read mark, `session.read', which its
;; owner keeps for every editor, phone and host, is the last reply read; the replies after it are
;; the unread span, drawn on the gutter.  The reader's point moves the mark
;; (`neomoon-transcript--read'), and a reply that arrives under the user's eyes
;; (`neomoon-transcript--arrived'); what is merely on screen does not.
(defun neomoon-transcript--after (texts marker)
  "The text blocks in TEXTS after MARKER, oldest first: a tail of TEXTS, no copy.
Every one counts (the user, 12-18): a read one never follows an unread one.
A MARKER not in TEXTS is older than all of them, as its owner has it: a reply
comes before its mark, and the owner's journal drops the oldest."
  (let ((at texts))   ; a plain loop, faster than a keyed search: the role tabs ask at every flush
    (while (and at (not (equal marker (alist-get 'id (car at))))) (setq at (cdr at)))
    (if at (cdr at) texts)))

(defun neomoon-transcript--new (texts marker)
  "The unread blocks in TEXTS, those after MARKER from the first that is no status.
A status reply starts no unread span, but one inside a span stays in it; the
\"ready\" of a start and a blank reply are never unread."
  (seq-drop-while #'neomoon-transcript--status-p
                  (seq-remove (lambda (b) (or (neomoon-transcript--ready-p b) (neomoon-transcript--blank-p b)))
                              (neomoon-transcript--after texts marker))))

(defun neomoon-transcript--first-mark (role)
  "Give ROLE its first mark, its newest reply, when it has none."
  (unless (neomoon-transcript--catchup-marker role)
    (neomoon-transcript--catchup-mark role)))

(defun neomoon-transcript--unread (role)
  "(MARKER . UNREAD) for ROLE: the last read reply and the ids of the replies after it.
With no marker none is unread."
  (neomoon-transcript--first-mark role)
  (cons (neomoon-transcript--catchup-marker role) (mapcar (lambda (b) (alist-get 'id b)) (neomoon-transcript-catchup-unread role))))

;; A view of several agents is read as a chat is, each agent for itself.  Its name has the properties
;; `neomoon-transcript-talks', a function that gives its agents, those that are off too, and
;; `neomoon-transcript-unread-more', one that shows the next that has unread replies and gives the
;; key of its first.  A reply's node there is ROLE/ID.
(defun neomoon-transcript--talks ()
  "The agents whose replies are read in this view, nil in one that has none."
  (if (eq (neomoon-view-name) 'transcript) (list (car (split-string neomoon-view-arg)))
    (and-let* ((talks (get (neomoon-view-name) 'neomoon-transcript-talks))) (funcall talks))))

(defun neomoon-transcript--reply-key (role id)
  "The key here of the node of ROLE's reply ID."
  (if (eq (neomoon-view-name) 'transcript) id (concat role "/" id)))

(defun neomoon-transcript--reply (key)
  "(ROLE . ID) of the reply whose node here is KEY."
  (if (eq (neomoon-view-name) 'transcript) (cons (car (neomoon-transcript--talks)) key)
    (let ((i (string-search "/" key))) (cons (substring key 0 i) (substring key (1+ i))))))

(defun neomoon-transcript--unread-keys (&optional role)
  "The keys of the unread replies of this view, or of ROLE's in it, oldest first."
  (let ((keys (nth 2 (neomoon-transcript--bare (nth 1 (cl-find 'unread neomoon-view--cells :key (lambda (c) (car-safe (neomoon-transcript--bare (nth 1 c))))))))))
    (if role (seq-filter (lambda (key) (equal role (car (neomoon-transcript--reply key)))) keys) keys)))

(defun neomoon-transcript--shown (window)
  "Unread replies in a buffer switched to in the selected WINDOW: point goes to
the marker row, the old point pushed on the mark ring.  A redraw is no switch.
What came while it was hidden is drawn first: the view's own hook runs later."
  (with-current-buffer (window-buffer window) (neomoon-view--shown window))
  (when (with-current-buffer (window-buffer window) (neomoon-view-cell "blocked")) (neomoon-transcript--blocked-arm))
  (when-let* (((eq window (selected-window))) (buf (window-buffer window)) ((buffer-local-value 'neomoon-view--cells buf))
              (at (with-current-buffer buf (neomoon-view-pos "unread"))))
    (with-current-buffer buf (goto-char (window-point window)) (push-mark) (goto-char at))
    (set-window-point window at)))

(defvar-local neomoon-transcript--left nil
  "The reply that gU left unread: point reads it only once it has been elsewhere.")

(defun neomoon-transcript--read ()
  "After a command: point on the first unread chat reply, not in Live, reads it.
One at a time (the user, 12-18): a reply is read only when the one before it
is, so point far ahead marks nothing.  Of several agents it is the first of the
one whose message point is on."
  (unless (equal neomoon-transcript--left (neomoon-view-key-at (point))) (setq neomoon-transcript--left nil))
  (when-let* (((not neomoon-transcript--left)) ((eq (window-buffer) (current-buffer)))
              (keys (neomoon-transcript--unread-keys (neomoon-transcript--role (neomoon-view-key-at (point))))) (at (neomoon-view-pos (car keys)))
              ((<= at (point) (1- (or (and (cdr keys) (neomoon-view-pos (cadr keys))) (neomoon-view-pos "rule:chat") (neomoon-transcript--middle))))))
    (neomoon-transcript--mark-to (car keys))))

(defun neomoon-transcript--mark-to (key)
  "Mark the reply whose node here is KEY read, and those of its agent before it."
  (pcase-let ((`(,role . ,id) (neomoon-transcript--reply key))) (neomoon-transcript--catchup-mark role id)))

(defvar-local neomoon-transcript--judgements nil
  "Per agent (ROLE TEXTS . ID): the text blocks seen last by
`neomoon-transcript--arrived', and the newest complete reply in them.")

(declare-function neomoon-talk-compose-role "neomoon-talk" (buffer))

(defun neomoon-transcript--arrivals (role)
  "The ids of the replies of ROLE completed since the last call, never an open one.
None at the first ones held: what a session loads with did not just arrive."
  (let ((texts (neomoon-transcript--catchup-texts role)) (was (cdr (assoc role neomoon-transcript--judgements))))
    (unless (eq texts (car was))
      (let* ((done (cl-loop for b in texts unless (equal (alist-get 'state b) "open") collect (alist-get 'id b)))
             (new (and (cdr was) (cdr (member (cdr was) done)))))
        (setf (alist-get role neomoon-transcript--judgements nil nil #'equal) (cons texts (or (car (last done)) (cdr was))))
        new))))

(defun neomoon-transcript--watched (role)
  "The window of this transcript of ROLE the user is at, or nil.
It is the selected one, or ROLE's compose box is, and its frame is not without
the focus, nor the daemon's own."
  (let* ((selected (selected-window)) (frame (window-frame selected)))
    (and (frame-focus-state frame)   ; `unknown', a terminal that cannot tell, counts
         (not (neomoon-widget-nobodys-p frame))
         (cond ((eq (window-buffer selected) (current-buffer)) selected)
               ((and (fboundp 'neomoon-talk-compose-role) (equal (neomoon-talk-compose-role (window-buffer selected)) role))
                (get-buffer-window (current-buffer) frame))))))

(defun neomoon-transcript--visible-p (pos window)
  "Whether POS is in WINDOW as the next redisplay shows it, this buffer just drawn.
A draw can push point, resting on the chat's end, below the window: redisplay
then puts it on the last line (`scroll-conservatively').  There only the lines
from POS to point are laid out: asking for a position lays out the whole window,
inside the flush (117 ms on 2027-01-01)."
  (let ((point (window-point window)))
    (if (= point (neomoon-transcript--middle))
        (and (<= (window-start window) pos point)
             (< (count-screen-lines pos point nil window) (1- (window-body-height window))))
      (and (pos-visible-in-window-p point window) (pos-visible-in-window-p pos window)))))

(defun neomoon-transcript--end-visible-p (id window)
  "Whether the last line of the reply whose node is ID is visible in WINDOW."
  (when-let* ((beg (neomoon-view-pos id)))
    (neomoon-transcript--visible-p (1- (next-single-property-change beg 'neomoon-node nil (point-max))) window)))

(defun neomoon-transcript--arrived ()
  "After a flush drew: replies that came complete under the user's eyes are read.
Each is judged once, when it completes, also in a hidden buffer: one missed
stays unread, as does one of an agent that is off.  As with point, none is read
before the one before it."
  (dolist (buf (neomoon-view-buffers))
    (with-current-buffer buf
      (when (and (eq (neomoon-view-name) 'transcript) (neomoon-transcript--wide-p))
        (neomoon-defer #'neomoon-transcript--shrink-all 1 'neomoon-transcript-shrink))
      (unless (and neomoon-view--dirty (get-buffer-window buf t))   ; not drawn yet
        (dolist (role (neomoon-transcript--talks))
          (when-let* ((new (neomoon-transcript--arrivals role))
                      (window (neomoon-transcript--watched role)))
            (let (read)
              (cl-loop for b in (neomoon-transcript-catchup-unread role)
                       for id = (alist-get 'id b)
                       while (and (member id new) (neomoon-transcript--end-visible-p (neomoon-transcript--reply-key role id) window))
                       do (setq read id))
              (when read (neomoon-transcript--catchup-mark role read)))))))))

(defun neomoon-transcript-unread-step (n)
  "Go to the Nth next unread message or the marker row, back if N is negative."
  (interactive "p")
  (let ((starts (cl-loop for p = (point-min) then (next-single-property-change p 'neomoon-unread) while p
                         when (and (get-text-property p 'neomoon-unread)
                                   (or (= p (point-min)) (not (equal (get-text-property p 'neomoon-unread) (get-text-property (1- p) 'neomoon-unread)))))
                         collect p)))
    (dotimes (_ (abs n))
      (when-let* ((to (if (> n 0) (seq-find (lambda (p) (> p (point))) starts) (car (last (seq-filter (lambda (p) (< p (point))) starts))))))
        (goto-char to)))))

(defun neomoon-transcript--unread-drawn ()
  "The unread replies drawn here, oldest first, each (POS . KEY)."
  (cl-loop for key in (neomoon-transcript--unread-keys) for pos = (neomoon-view-pos key) when pos collect (cons pos key)))

(defun neomoon-transcript-unread-next ()
  "gu: go to the next unread reply, after the last to the first.
Of several agents the next one that is off and has some is shown before that."
  (interactive)
  (let ((all (neomoon-transcript--unread-drawn)))
    (goto-char (or (car (seq-find (lambda (u) (> (car u) (point))) all))
                   (and-let* ((more (get (neomoon-view-name) 'neomoon-transcript-unread-more)) (key (funcall more))) (neomoon-view-pos key))
                   (caar all) (user-error "Nothing unread")))))

(defun neomoon-transcript-unread-clear ()
  "gU: mark the replies above the one at point read, of each agent that shows.
From the message you write it is all of them."
  (interactive)
  (let* ((here (neomoon-view-key-at (point)))
         (above (seq-take-while (lambda (u) (and (<= (car u) (point)) (not (equal (cdr u) here)))) (neomoon-transcript--unread-drawn))))
    (unless above (user-error "Nothing unread above"))
    (setq neomoon-transcript--left here)
    ;; the last of each agent, which marks those before it
    (mapc #'neomoon-transcript--mark-to
          (seq-uniq (nreverse (mapcar #'cdr above)) (lambda (a b) (equal (car (neomoon-transcript--reply a)) (car (neomoon-transcript--reply b))))))))

(defun neomoon-transcript--held (key)
  "The blocks of session KEY: those of earlier epochs, a divider, the current."
  (let ((older (neomoon-get key 'older)))
    (append older (and older `(((id . "divider:now") (type . "divider"))))
            (neomoon-get key 'blocks))))

(defun neomoon-transcript--reader-first ()
  "The key of the first message drawn here, for a window that reads above the
chat's end; nil when none does."
  (when-let* ((rule (neomoon-view-pos "rule"))
              ((seq-some (lambda (w) (< (window-point w) rule)) (get-buffer-window-list nil nil t))))
    (car (seq-find (lambda (c) (memq (car-safe (nth 1 c)) neomoon-transcript-said)) neomoon-view--cells))))

(defconst neomoon-transcript-done-secs 4
  "Seconds a finished command keeps its place, marked, before it folds.")

(defvar-local neomoon-transcript--ran nil
  "The commands drawn as running here, by id: t, or when each was seen to end.")

(defvar-local neomoon-transcript--kept nil
  "The finished commands here that only a reader's point in them keeps open.")

(defvar-local neomoon-transcript--written nil
  "The commands here that settle, by id: `open' while written, `complete' (to
be played) or `played'.")

(defun neomoon-transcript--settles (id)
  "Have the row of the command ID settle where it is drawn next."
  (when (and neomoon-transcript-effect (neomoon-fx-available-p) (not neomoon-reduced-motion))
    (puthash id 'complete (or neomoon-transcript--written (setq neomoon-transcript--written (make-hash-table :test #'equal))))))

(defun neomoon-transcript--read-in-p (key)
  "Whether the point of someone who reads here is in the node KEY."
  (seq-some (lambda (w) (equal key (neomoon-view-key-at (window-point w)))) (neomoon-widget-readers)))

(defun neomoon-transcript--runs-p (node)
  "Whether NODE, a (KEY . DATA), is a call that is written, runs or just ended.
One that ended stays while point is in it.  Not an agent's: Live has that."
  (pcase (cdr node)
    (`(tool ,b ,result ,turn . ,_)
     (and (not (member (alist-get 'tool b) '("Agent" "Task")))
          (let* ((ran (or neomoon-transcript--ran (setq neomoon-transcript--ran (make-hash-table :test #'equal))))
                 (key (car node)) (at (gethash key ran)))
            (cond ((not result) (and (equal turn "running") (puthash key t ran)))
                  ((not at) nil)   ; it ended before it was seen
                  ((< (- (float-time) (if (numberp at) at (puthash key (float-time) ran))) neomoon-transcript-done-secs))
                  ((neomoon-transcript--read-in-p key) (cl-pushnew key neomoon-transcript--kept :test #'equal) t)
                  (t (remhash key ran) nil)))))))

(defun neomoon-transcript--leave ()
  "After a command: a finished one that point has left folds."
  (when (seq-some (lambda (key) (not (neomoon-transcript--read-in-p key))) neomoon-transcript--kept)
    (setq neomoon-transcript--kept nil)
    (neomoon-transcript--done-fold)))

(defun neomoon-transcript--done-fold ()
  "Draw the transcripts again whose finished commands had their time."
  (let (left)
    (dolist (buf (neomoon-view-buffers))
      (with-current-buffer buf
        (when (seq-some (lambda (c) (pcase (neomoon-transcript--bare (nth 1 c))
                                      (`(widget neomoon-transcript--draw-running ,item . ,_)
                                       (and (plist-get item :result) (not (member (car c) neomoon-transcript--kept))))))
                        neomoon-view--cells)
          (if (not (get-buffer-window buf t)) (neomoon-view-mark-dirty)   ; drawn when it is shown
            (setq left t)
            (setq neomoon-view--dirty 'now)))))
    (when left
      (neomoon-view-flush)
      ;; one that ended later has time left
      (neomoon-defer #'neomoon-transcript--done-fold 1 'neomoon-transcript-done))))

(defun neomoon-transcript--note-written (id b)
  "Note whether the command ID, the block B, is still written or now complete."
  (when (equal (alist-get 'tool b) "Bash")
    (let ((written (or neomoon-transcript--written (setq neomoon-transcript--written (make-hash-table :test #'equal)))))
      (cond ((equal (alist-get 'state b) "open") (puthash id 'open written))
            ((eq (gethash id written) 'open) (or (neomoon-transcript--settles id) (remhash id written)))))))

(defun neomoon-transcript--running-nodes (nodes asks)
  "The commands NODES, run or just ended, a gap above each.
They are on the ground of the history; bold, open and their dot set them apart.
ASKS are the session's permissions."
  (cl-loop for node in nodes
           for gap = "rule:running" then (concat "rule:" (car node))
           do (neomoon-transcript--note-written (car node) (nth 2 node))
           collect (list gap 'rule "chat")
           collect (list (car node) 'widget #'neomoon-transcript--draw-running
                         (list :kind 'shell :id (car node) :block (nth 2 node) :result (nth 3 node)
                               :asked (and (seq-some (lambda (p) (and (equal (alist-get 'state p) "asked")
                                                                      (equal (alist-get 'input p) (alist-get 'input (nth 2 node)))))
                                                     asks)
                                           t)
                               :whole (alist-get (neomoon-transcript--running-fold (car node)) (neomoon-get "ui/folds"))))))

(defconst neomoon-transcript-running-lines 20 "The most lines a running command shows, until TAB on it shows the rest.")

(defvar-local neomoon-transcript--space nil
  "The most (GAPS . ROWS) the running commands took here since a turn began.")

(defun neomoon-transcript--space-data (running busy)
  "The data of the node \"space\", below the nodes RUNNING, or nil for none.
It holds what the commands took, for the next ones, while one is there or BUSY:
an agent that shows is in a turn."
  (unless (or running busy) (setq neomoon-transcript--space nil))
  (and (or running neomoon-transcript--space) (cons 'space (mapcar (lambda (n) (neomoon-transcript--bare (cdr n))) running))))

(defun neomoon-transcript--draw-space (data _role)
  "Blank rows for what the running commands, right above, took before.
So what is below them does not go up when one folds.  DATA is (space . NODES),
the data of those drawn now.  Gaps are counted apart: they are lower."
  (let* ((window (get-buffer-window nil t)) (end (point)) (beg end) (gaps (cl-count 'rule (cdr data) :key #'car)))
    (dolist (_ (cdr data)) (setq beg (previous-single-property-change beg 'neomoon-node nil (point-min))))
    (let ((rows (- (if window (count-screen-lines beg end nil window) (count-lines beg end)) gaps)))
      (pcase-let ((`(,held-gaps . ,held-rows) (or neomoon-transcript--space '(0 . 0))))
        ;; no more than one cut command and its line for the rest: a page of blanks would push the chat away
        (setq neomoon-transcript--space (cons (max gaps held-gaps) (max (min rows (1+ neomoon-transcript-running-lines)) held-rows))))
      (concat (apply #'concat (make-list (- (car neomoon-transcript--space) gaps) (neomoon-transcript--draw-rule nil nil)))
              (propertize (make-string (max 0 (- (cdr neomoon-transcript--space) rows)) ?\n) 'line-prefix (neomoon-transcript-live-margin))))))

(defun neomoon-transcript--running-fold (id)
  "The fold of the command ID while it runs: done, it is folded again."
  (intern (concat id "/running")))

(defun neomoon-transcript--text-data (role b at lead &optional span)
  "The data of the node of ROLE's reply B; AT, LEAD and SPAN as drawn.
What the drawing reads elsewhere is in it, so that a change draws it again."
  `(text ,b ,at ,(cons (neomoon-transcript--table-room b) (neomoon-transcript-inline-state role b)) ,lead ,span))

(defun neomoon-transcript--peer-data (role b at lead span to)
  "The data of the node of B, what another agent said to ROLE or ROLE to another.
AT, LEAD and SPAN are as drawn; TO is who got it.  An agent of another host
knows the others there by their bare names, and those here by this host's."
  (let* ((from (alist-get 'from b)) (host (neomoon-role-host role)) (at-host (neomoon-role-host from)))
    `(peer ,b ,at ,(neomoon-transcript--table-room b) ,lead ,span
           ,(cond ((and host (not at-host)) (concat host ":" from))
                  ((and at-host (equal at-host (neomoon-get "ui/hosts" 'self))) (neomoon-role-key from))
                  (t from))
           ,to)))

(defun neomoon-transcript--turn-p (role)
  "Whether ROLE's session is in a turn."
  (member (neomoon-get (concat "session/" role) 'session 'state) '("running" "waiting")))

(defun neomoon-transcript--busy-p (role)
  "Whether ROLE's session is in a turn, compacts or tries to reach the API."
  (pcase-let (((map trouble compacting) (neomoon-get (concat "session/" role) 'session)))
    (or (neomoon-transcript--turn-p role) (and trouble (not (alist-get 'ended trouble))) (> (or compacting 0) 0))))

(defun neomoon-transcript--op-waits-p (r)
  "Whether the op R is a message that a busy session has still to take."
  (and (equal (alist-get 'op r) "say") (not (eq (alist-get 'state r) 'failed)) (not (or (alist-get 'error r) (alist-get 'taken r)))))

(defun neomoon-transcript--nodes (role)
  "The nodes (KEY . DATA) of ROLE's transcript, in three sections: the chat,
oldest first, queued ops; Live, the widgets of
`neomoon-transcript-middle-functions' between the gaps `chat' and
`commands', or one gap when there are none; the commands, newest first.
The window rests on the rule keyed \"rule\", the last before the commands.
Each section draws its `neomoon-transcript-viewport' blocks nearest the middle
and a row for the rest; only those get data, so a flush costs the window."
  (let* ((key (concat "session/" role)) (blocks (neomoon-transcript--with-sent role (neomoon-transcript--taken (neomoon-transcript--held key)))) (turns (neomoon-get key 'turns))
         (pairs (neomoon-transcript-pairs blocks (neomoon-get key 'agents)))
         (kinds (neomoon-transcript--kinds blocks (neomoon-transcript--used pairs)))
         (limit (or neomoon-transcript-limit neomoon-transcript-viewport))
         (talks (cl-count-if (lambda (k) (memq k neomoon-transcript-said)) kinds))
         (rows (cl-count-if (lambda (k) (memq k '(tool note))) kinds))
         (unread (neomoon-transcript--unread role))
         (marker (car unread)) (unread (cdr unread)) span
         ;; what arrives does not push out the messages of a window that reads above, nor the first
         ;; unread one: without its row point can read none (task 20)
         (keep (and (> talks limit) (delq nil (list (neomoon-transcript--reader-first) (car unread)))))
         (first (and keep (cl-loop with n = 0 for b in blocks for k in kinds
                                   when (memq k neomoon-transcript-said) do (if (member (alist-get 'id b) keep) (cl-return n) (cl-incf n)))))
         (hidden (cons (min (max 0 (- talks limit)) (or first talks)) (max 0 (- rows limit))))
         (by-turn (make-hash-table :test #'equal))
         (seen (cons 0 0)) (call (neomoon-transcript--caller blocks pairs)) prev clock chat commands waiting)
    (dolist (x turns) (unless (gethash (alist-get 'id x) by-turn) (puthash (alist-get 'id x) x by-turn)))
    (cl-loop
     for b in blocks for kind in kinds unless (memq kind '(nil ready)) do
     (let* ((b (if (eq kind 'peer) (neomoon-transcript--peer b) b)) (id (alist-get 'id b)) (talk (memq kind neomoon-transcript-said))
            (shown (cond (talk (> (cl-incf (car seen)) (car hidden)))
                         ((eq kind 'aside) (>= (car seen) (car hidden)))   ; with the messages around it
                         (t (> (cl-incf (cdr seen)) (cdr hidden)))))
            (turn (and shown (gethash (alist-get 'turn b) by-turn))) (started (or (and (eq kind 'peer) (alist-get 'started b)) (alist-get 'started turn)))
            (who (if (eq kind 'peer) (list (alist-get 'from b) (alist-get 'to b)) kind))
            (time (neomoon-transcript--clock started))   ; a run names its speaker once, and a time only when it changes
            (at (and talk shown time (not (equal time clock)) started)) (lead (and talk (cond ((equal who prev) 'more) (prev 'gap) (t 'name)))))
       (when shown
         (when (and (equal id (car unread)) (eq kind 'text)) (setq span t) (push (cons "unread" `(unread ,(length unread) ,unread)) chat))
         (when (equal id (car (last unread))) (setq span nil))   ; your messages in the span are barred too (12-15)
         (push (cons id (pcase kind
                          ('user `(user ,b ,at ,lead ,(and span 'bar)))
                          ('text (neomoon-transcript--text-data role b at lead (cond ((equal id marker) (and unread 'read)) ((member id unread) 'bar))))
                          ('peer (neomoon-transcript--peer-data role b at lead (and span 'bar) (or (alist-get 'to b) role)))
                          ('tool (funcall call b (alist-get 'state turn)))
                          ('aside `(aside ,b ,(and span 'bar)))
                          ('divider `(divider ,b))
                          ('note `(note ,b))))
               (cond ((alist-get 'queued b) waiting) ((or talk (memq kind '(aside divider))) chat) (t commands))))
       (when (and talk shown) (setq prev who clock (if at time clock)))))
    (append (and-let* ((id (neomoon-shim-earlier-id key))) (list (cons "earlier" `(earlier ,id ,neomoon-transcript--earlier-note))))
            (and (> (car hidden) 0) (list (cons "more" `(more ,(car hidden) chat))))
            (nreverse chat)
            (let* ((busy (neomoon-transcript--busy-p role))
                   (ops (seq-remove #'neomoon-transcript--click-p (neomoon-op-list role)))
                   (waits (lambda (r) (and busy (neomoon-transcript--op-waits-p r))))
                   (info (and (or busy (neomoon-get key 'session 'trouble))   ; always, a message waiting or not (the user, 12-24)
                              (neomoon-transcript--blocked role (or waiting (seq-some waits ops)))))
                   ;; what waits behind the turn; a click shows on its widget
                   (rows (mapcar (lambda (r) (cons (concat "op:" (alist-get 'id r)) `(op ,r ,(and (funcall waits r) t)))) ops))
                   (behind (lambda (row) (and busy (not (alist-get 'taken (nth 2 row)))))))
              ;; from the past to what you write (the user, 12-25 and 12-26): what the session has of yours, what it
              ;; does now, your messages behind that, and the box
              (append (seq-remove behind rows)
                      ;; there when idle too, blank: nothing moves as a turn starts or ends
                      (and (neomoon-get key 'session) (list (cons "blocked" `(blocked ,info))))
                      (nreverse waiting)
                      (seq-filter behind rows)
                      (mapcan (lambda (f) (copy-sequence (funcall f role))) neomoon-transcript-input-functions)))
            ;; what runs is right below what you write; done, it goes to the commands (the user, 12-26)
            (let* ((running (neomoon-transcript--running-nodes (seq-filter #'neomoon-transcript--runs-p commands) (neomoon-get key 'permissions)))
                   (space (neomoon-transcript--space-data running (neomoon-transcript--turn-p role))))
              (append running (and space (list (cons "space" space)))))
            (if-let* ((live (mapcan(lambda (f) (copy-sequence (funcall f role))) neomoon-transcript-middle-functions)))
                (append (list (cons "rule:chat" '(rule "chat"))) live (list (cons "rule" '(rule "commands"))))
              (list (cons "rule" '(rule))))
            (seq-remove #'neomoon-transcript--runs-p commands)
            (and (> (cdr hidden) 0) (list (cons "more:commands" `(more ,(cdr hidden) commands)))))))

;;;; Log
;; The dense log: each entry has its time, a dot on the timeline gutter, a speaker and
;; its text.  Every colour, column and glyph is a token (neomoon-transcript-tokens.el);
;; the section's tint is under every piece, the margin too, which a face on the text
;; does not reach.

(defun neomoon-transcript--at (col)
  "A gap to column COL."
  (propertize " " 'display `(space :align-to (,col . width)) 'face (neomoon-transcript-face 'gap nil t)))

(defvar neomoon-transcript--joined nil "The colour of the gutter line of a message that has the card under it.")

;; the new-since-you-looked bar (B1, 12-14): the gutter glyph of an unread message's lines
(defvar neomoon-transcript--bar nil "The glyph that replaces the gutter line while an unread message is drawn.")

(defvar neomoon-transcript--receiver nil
  "The name that is drawn left of the mark, or nil.
`neomoon-transcript--receiver-of' gives it.")

(defun neomoon-transcript--set-left (name)
  "NAME, set to end left of the line."
  (concat (neomoon-transcript--at (- (neomoon-transcript-token :cols :time) 1 (neomoon-transcript--name-width name))) name))

(defun neomoon-transcript--prefix (colour col &optional time mark name)
  "The margin of a line: TIME, the gutter with MARK in COLOUR (a bare rule
without one), then NAME, and the text from column COL."
  (concat (propertize (if (and time (> (neomoon-transcript-token :cols :time) 0)) (concat " " time) "") 'face (neomoon-transcript-face 'time nil t))
          (and mark neomoon-transcript--receiver (neomoon-transcript--set-left neomoon-transcript--receiver))
          (neomoon-transcript--at (neomoon-transcript-token :cols :time))
          (cond (mark (if (get-text-property 0 'face mark) mark (propertize mark 'face (neomoon-transcript-face 'dot colour t))))
                (neomoon-transcript--bar (propertize neomoon-transcript--bar 'face (neomoon-transcript-face 'dot (neomoon-transcript-colour :new) t)))
                (t (propertize (neomoon-transcript-glyph :gutter) 'face (neomoon-transcript-face (if neomoon-transcript--joined 'dot 'gutter) neomoon-transcript--joined t))))
          (neomoon-transcript--at (neomoon-transcript-token :cols :dot))
          (cond ((and name (get-text-property 0 'face (concat name " "))) name)   ; one with its own colours
                (name (propertize (truncate-string-to-width name (neomoon-transcript-token :cols :name) nil nil "…")
                                  'face (neomoon-transcript-face 'speaker colour t))))
          (neomoon-transcript--at col)))

(defun neomoon-transcript--hang (text colour col)
  "Wrap each line of TEXT, whose text is at column COL, to below its own words.
Those start after its indentation and its bullet, number or quote bar."
  (let ((pos 0) end)
    (while (setq end (string-search "\n" text pos))
      (string-match "^ *\\(?:[•▎*+-] +\\|[0-9]+[.)] +\\)?" text pos)
      (let ((hang (min 8 (- (match-end 0) pos))))   ; deep code keeps room on a phone
        (when (and (> hang 0) (not (get-text-property pos 'display text)))
          (put-text-property pos end 'wrap-prefix (neomoon-transcript--prefix colour (+ col hang)) text)))
      (setq pos (1+ end)))))

(defun neomoon-transcript--low-margin (col &optional px)
  "The margin of a plate's end, up to column COL: the timeline goes through it.
It is PX pixels high, `neomoon-transcript--cap' by default.  Its line has the
colour of what joins a message to the card under it, if any."
  (let* ((bare (neomoon-transcript-cap-face)) (gap (lambda (col) (propertize " " 'display `(space :align-to ,col) 'face bare))))
    (concat (funcall gap (neomoon-transcript-token :cols :time))
            (propertize (neomoon-widget-gutter nil nil (or px neomoon-transcript--cap) neomoon-transcript--joined) 'face bare) (funcall gap col))))

(defun neomoon-transcript--plates (text col)
  "Give the ends of the plates in TEXT, at column COL, their margin and newline.
The newline came with the message, and a margin is as high as a line."
  (let ((pos 0) low)
    (while (setq pos (text-property-not-all pos (length text) 'neomoon-plate nil text))
      (let ((end (1+ (string-search "\n" text pos))))
        (if (eq (get-text-property pos 'neomoon-plate text) 'flat)
            (put-text-property (1- end) end 'face (neomoon-transcript-tint-of 'live) text)
          (setq low (neomoon-transcript--low-margin col (get-text-property pos 'neomoon-plate text)))
          (put-text-property (1- end) end 'face (neomoon-transcript-cap-face) text)
          (add-text-properties pos end (list 'line-prefix low 'wrap-prefix low) text))
        (setq pos end)))))

(defun neomoon-transcript-logged (text colour &optional time mark name col)
  "TEXT, whole lines, as a log entry: TIME, MARK (a dot) in COLOUR and NAME on
its first line, the gutter and column COL (the text's, or the speaker's after
a name) on the others, wrapped ones too; a message's blank ends are dropped
and its list items wrap to below their own text."
  (let* ((text (if name (concat (string-trim text "\\(?:[ \t]*\n\\)+" "\\(?:\n[ \t]*\\)+") "\n") text))
         ;; the name is not on a plate's end, which is a few pixels high
         (text (if (and name (get-text-property 0 'neomoon-plate text)) (concat "\n" text) text))
         (head (string-join (delq nil (list (and (not (equal name "")) name) time)) " "))   ; no time column on a phone: it follows the name
         (narrow (and name (eq neomoon-region-shape 'narrow)))   ; a phone: the name on a line of its own (12-13)
         (col (if narrow (neomoon-transcript-token :cols :text) (or col (neomoon-transcript-token :cols :text))))
         (narrow (and narrow (not (string-empty-p head))))
         (text (if narrow (concat (propertize "\n" 'line-prefix (neomoon-transcript--prefix colour col nil mark head)) text) text))
         (end (min (length text) (1+ (or (string-search "\n" text) (length text)))))
         (rest (neomoon-transcript--prefix colour col)))
    (when narrow (setq time nil mark nil))
    (add-text-properties (if narrow end 0) end (list 'line-prefix (if (or time mark name) (neomoon-transcript--prefix colour col time mark name) rest)
                                     'wrap-prefix rest)
                         text)
    (add-text-properties end (length text) (list 'line-prefix rest 'wrap-prefix rest) text)
    (when name (neomoon-transcript--hang text colour col) (neomoon-transcript--plates text col))
    text))

(defun neomoon-transcript--clock (started)
  "The clock time of STARTED, an epoch, or nil."
  (and started (format-time-string "%H:%M" started)))

(defun neomoon-transcript-divider (label)
  "A row that splits two sections: LABEL and a rule across."
  (let ((rule (neomoon-transcript-face 'rule)))
    (concat (propertize " " 'display `(space :align-to (,(1+ (max 7 (1- (neomoon-transcript-token :cols :text)))) . width)) 'face rule)
            (propertize (concat label " ") 'face (neomoon-transcript-face 'time))
            (propertize " " 'display '(space :align-to (- right (1))) 'face rule)
            "\n")))


;;;; Elements
;; Each kind of element the transcript draws is registered with its section, its renderer
;; and the board of the design that shows it; a node of a kind that is not registered fails
;; to draw (a test enumerates them), so the code cannot drift from the design unnoticed.

(defvar neomoon-transcript-kinds nil
  "The registered kinds: each (KIND :section S :draw FN :board REF).
S is `chat', `live', `commands' or `compose' (the message you write), or a
function of the node's data that returns one; FN draws the data and the role;
REF names the design's board.")

(defun neomoon-transcript-register (kind section board draw)
  "Register the element KIND in SECTION, drawn by DRAW, on design board BOARD."
  (setf (alist-get kind neomoon-transcript-kinds) (list :section section :board board :draw draw)))

(defun neomoon-transcript--kind-of (data)
  "The registered entry (KIND . PLIST) of the node DATA; else an error.
A widget is found by its renderer."
  (or (if (eq (car-safe data) 'widget)
          (seq-find (lambda (e) (eq (plist-get (cdr e) :draw) (nth 1 data))) neomoon-transcript-kinds)
        (assq (car-safe data) neomoon-transcript-kinds))
      (error "Unregistered transcript element: %S" (car-safe data))))

(defun neomoon-transcript--section (data)
  "The section a node of DATA is in, as it is registered."
  (let ((s (plist-get (cdr (neomoon-transcript--kind-of data)) :section)))
    (if (functionp s) (funcall s data) s)))

(defun neomoon-transcript--said (text colour at lead name &optional span mark)
  "TEXT as a message of NAME in COLOUR, with its time AT (an epoch or nil).
LEAD is `name' for the first message, `gap' where the speaker changes and
`more' for the next of the same speaker, which has no name; the last two
have a blank line before them.
SPAN is `read' (the last read message, a hollow dot) or `bar' (new); MARK,
when given, is the gutter's instead."
  (concat (and (memq lead '(gap more))
               (propertize "\n" 'line-prefix (let (neomoon-transcript--joined) (neomoon-transcript--prefix nil (neomoon-transcript-token :cols :text)))))
          (neomoon-transcript-logged text colour (neomoon-transcript--clock at)
                                     (cond (mark) ((eq span 'read) (neomoon-transcript-glyph :read)) ((or at (memq lead '(name gap))) (neomoon-transcript-glyph :dot)))
                                     (if (memq lead '(name gap)) name "") (neomoon-transcript-token :cols :speaker))))

(defun neomoon-transcript--name (role &optional room)
  "The name of ROLE in its colour, cut to ROOM, its column by default."
  (propertize (truncate-string-to-width (neomoon-role-name role) (or room (neomoon-transcript-token :cols :name)) nil nil t)
              'face (neomoon-transcript-face 'speaker (neomoon-role-colour role) t)))

(defun neomoon-transcript--receiver-of (to)
  "The name of the role TO for left of the line, or nil on a phone, which has no
room there."
  (let ((room (- (neomoon-transcript-token :cols :time) 8)))   ; after the time
    (and (> room 0) (neomoon-transcript--name to room))))

(defun neomoon-transcript--from-to (from to)
  "The name on a message of the role FROM to the role TO.
It is that of FROM, who speaks: TO is left of the line (the user, 12-31, for
agents alone).  On a phone it is `TO ‹ FROM'."
  (if (neomoon-transcript--receiver-of to) (neomoon-transcript--name from)
    (concat (neomoon-transcript--name to) " " (neomoon-transcript--sign-to to :to) " " (neomoon-transcript--name from))))

(defun neomoon-transcript--sign-to (to glyph)
  "GLYPH, a token, as the mark of a message to the role TO: in its colour."
  (propertize (neomoon-transcript-glyph glyph) 'face (neomoon-transcript-face 'dot (neomoon-role-colour to) t)))

(defconst neomoon-transcript--about-re "^\\[about [^\n]+: \"[^\"\n]*\"\\]$" "A line of `neomoon-transcript-about'.")

(defun neomoon-transcript-about (whose at text)
  "The line before your words that says which message they are about.
It is WHOSE, was said AT (an epoch or nil) and begins as TEXT does."
  (let* ((text (replace-regexp-in-string neomoon-transcript--about-re "" (neomoon-transcript--unmarked text nil)))
         (words (string-replace "\"" "'" (string-join (split-string text) " ")))
         (day (if (and at (equal (format-time-string "%F" at) (format-time-string "%F"))) "%H:%M" "%F %H:%M")))
    (format "[about %s%s: \"%s\"]" whose (if at (format-time-string (concat ", " day) at) "") (truncate-string-to-width words 60 nil nil "…"))))

(defun neomoon-transcript--you-said (text)
  "TEXT of yours, small where it says which message it is about."
  (replace-regexp-in-string neomoon-transcript--about-re (lambda (s) (propertize s 'face (neomoon-transcript-face 'note))) (or text "") t t))

(defun neomoon-transcript--draw-user (data role)
  "Your message to ROLE.
Where the last of DATA is `to' its dot has the colour of ROLE (the user, 12-31)."
  (pcase-let ((`(,_ ,b ,at ,lead ,span ,to) data))
    (let ((neomoon-transcript--bar (and span (neomoon-transcript-glyph :new-bar))))
      (neomoon-transcript--said (neomoon-transcript--you-said (alist-get 'text b))
                              (neomoon-transcript-colour :you) at lead "You" nil
                              (if (alist-get 'queued b) (neomoon-transcript-busy-mark) (and to (or at (memq lead '(name gap))) (neomoon-transcript--sign-to role :dot)))))))

(defun neomoon-transcript-hold (text)
  "TEXT of a reply that streams, cut before a `[' that is not whole yet.
A `[' at a word boundary is whole at the `]' that matches it, or at the `)'
when `(' follows that; a newline ends it as it is, so only the last line
counts.  Never inside a fence or backticks."
  (let* ((i (if-let* ((nl (cl-position ?\n text :from-end t))) (1+ nl) 0))
         (n (length text)) (at 0) (depth 0) fence tick start url)
    (while (string-match "^```" text at) (setq fence (not fence) at (match-end 0)))
    (while (and (not fence) (< i n))
      (let ((c (aref text i)))
        (cond
         (url (when (eq c ?\)) (setq start nil url nil)))
         ((eq c ?`) (setq tick (not tick)))
         (tick)
         ((eq c ?\[)
          (cond (start (cl-incf depth))
                ((or (= i 0) (string-match-p "[[:space:][:punct:]]" (string (aref text (1- i))))) (setq start i depth 1))))
         ((and start (eq c ?\]) (= 0 (cl-decf depth)) (< (1+ i) n))
          (if (eq (aref text (1+ i)) ?\() (setq url t) (setq start nil)))))
      (cl-incf i))
    (substring text 0 start)))

(defun neomoon-transcript--table-room (block)
  "The columns a table in BLOCK may use where this buffer shows, nil without one.
It is in the node's data, so that another width draws the table again."
  (when (string-match-p "^[ \t]*\\(?:|\\|(\\(?:table\\|checklist\\|ranking\\|form\\) \\)" (or (alist-get 'text block) ""))
    (let ((windows (neomoon-widget-readers)))
      (max 24 (- (if windows (apply #'min (mapcar #'window-max-chars-per-line windows)) 80)
                 (neomoon-transcript-token :cols :speaker) 1)))))

(defun neomoon-transcript--draw-text (data role)
  (pcase-let* ((`(,_ ,b ,at ,_state ,lead . ,span) data) (span (car span))
               (new (eq span 'bar))
               (text (let ((neomoon-transcript--bar (and new (neomoon-transcript-glyph :new-bar)))
                           (open (equal (alist-get 'state b) "open")) (said (or (alist-get 'text b) "")))
                       (neomoon-transcript--said
                        (concat (let ((neomoon-widget-context (cons role (alist-get 'id b)))
                                      (neomoon-md-room (or (neomoon-transcript--table-room b) neomoon-md-room)))
                                  (neomoon-md-render (neomoon-transcript--unmarked (if open (neomoon-transcript-hold said) said) open)))
                                "\n")
                        (neomoon-role-colour role) at lead (neomoon-role-name role) span))))   ; the bar just stops: a wrapped last line had no right closer (12-15)
    (when new (put-text-property 0 (length text) 'neomoon-unread (alist-get 'id b) text))
    text))

(defun neomoon-transcript--draw-peer (data _role)
  "What an agent said to another one, as a reply is drawn.
Who said it is the stored sender, whatever the text claims, and no widget in it
acts: a press would be your word.  It has an arrow for its dot, in the colour of
who got it, whose name is left of that, in a chat as in the timeline (the user,
12-31)."
  (pcase-let ((`(,_ ,b ,at ,room ,lead ,span ,from ,to) data))
    (let ((neomoon-transcript--bar (and span (neomoon-transcript-glyph :new-bar))) (neomoon-widget-context nil) (neomoon-md-room (or room neomoon-md-room))
          (neomoon-transcript--receiver (neomoon-transcript--receiver-of to)))
      (neomoon-transcript--said (concat (neomoon-md-render (or (alist-get 'text b) "")) "\n") (neomoon-role-colour from) at lead
                                (neomoon-transcript--from-to from to)
                                nil (and (or at (memq lead '(name gap)))
                                         (neomoon-transcript--sign-to to (if neomoon-transcript--receiver :to :dot)))))))

(defun neomoon-transcript--draw-aside (data _role)
  "What the role said before a command, muted: claude gives only its gist."
  (let ((neomoon-transcript--bar (and (nth 2 data) (neomoon-transcript-glyph :new-bar))))
    (neomoon-transcript-logged (propertize (concat (string-trim (alist-get 'text (nth 1 data))) "\n") 'face (neomoon-transcript-face 'note))
                               (neomoon-transcript-colour :muted) nil nil nil (neomoon-transcript-token :cols :speaker))))

(defun neomoon-transcript--draw-unread (data _role)
  "The marker row of the unread span, on the gutter."
  (let* ((c (neomoon-transcript-colour :new)) (n (nth 1 data)) (narrow (= 0 (neomoon-transcript-token :cols :time)))
         (row (concat (propertize (if narrow "" (format "%d new" n)) 'face (cons 'bold (neomoon-transcript-face 'dot c t)))
                      (neomoon-transcript--at (neomoon-transcript-token :cols :time))
                      (propertize (neomoon-transcript-glyph :new-cap) 'face (neomoon-transcript-face 'dot c t))
                      (neomoon-transcript--at (neomoon-transcript-token :cols :dot))
                      (propertize (concat (and narrow (format "%d new · " n)) "seen to here · gu jumps · gU clears\n")
                                  'face (neomoon-transcript-face 'note)))))
    (put-text-property 0 (length row) 'neomoon-unread 'marker row)
    row))

(defun neomoon-transcript--draw-running (item _role)
  "The call of ITEM, in bold: its row, or a shell command itself.
That is cut unless :whole.  One still being written shows as far as it came,
with an ellipsis.  The busy row says what it is for and how long it runs.
One that just ended is not bold; the dot says how it stands."
  (let* ((at (neomoon-transcript-token :cols :text)) (b (plist-get item :block)) (input (alist-get 'input b)) (result (plist-get item :result)) (written (and (not result) (equal (alist-get 'state b) "open")))
         (command (and (equal (alist-get 'tool b) "Bash") (or (neomoon-transcript-tools-str input 'command) "")))
         ;; half a command is no work for a formatter: it gets its colours at most, below
         (lines (split-string (cond ((not command) (neomoon-transcript-tools-row b result (list :at at)))
                                    (written command)
                                    (t (neomoon-command-text command)))
                              "\n"))
         (whole (plist-get item :whole))
         (more (- (length lines) neomoon-transcript-running-lines)) 
         (rest (concat (neomoon-transcript-live-margin) (neomoon-transcript-sign-gap at neomoon-transcript-tint)))
         (code (string-join (if whole lines (seq-take lines neomoon-transcript-running-lines)) "\n"))
         (code (cond ((not (and command written)) code)
                     (neomoon-transcript-colour-written (neomoon-command-draft code))   ; only what shows: it is drawn at each word
                     (t (substring-no-properties code)))))
    (if result (neomoon-defer #'neomoon-transcript--done-fold neomoon-transcript-done-secs 'neomoon-transcript-done)
      (add-face-text-property 0 (length code) 'bold t code))
    (let ((text (concat (and command (neomoon-transcript-sign (neomoon-transcript-command-sign (neomoon-command-kind command)) at))
                        code (and written (concat " " (propertize (neomoon-transcript-glyph :busy) 'face (neomoon-transcript-face 'note))))
                        "\n"
                        (and (> more 0) (propertize (if whole "TAB for less\n" (format "%s %d more lines · TAB for all\n" (neomoon-transcript-glyph :more) more))
                                                    'face (neomoon-transcript-face 'note))))))
      (add-text-properties 0 (length text) (list 'neomoon-fold (neomoon-transcript--running-fold (plist-get item :id)) 'line-prefix rest 'wrap-prefix rest) text)
      (put-text-property 0 (1+ (string-search "\n" text)) 'line-prefix
                         (apply #'neomoon-transcript-live-margin nil (neomoon-transcript--tools-dot b result nil (plist-get item :asked))) text)
      text)))

(defun neomoon-transcript--draw-tool (data _role)
  "A command row, folded unless ui/folds says it is open: its body is in the
buffer, invisible, so a toggle is a property change and not a redraw.
Its fold is its block's id, or what DATA has last: ids repeat between sessions."
  (pcase-let* ((`(,_ ,b ,result ,turn ,desc . ,fold) data)
               (id (intern (or (car fold) (alist-get 'id b)))) (open (alist-get id (neomoon-get "ui/folds")))
               (dot (apply #'neomoon-widget-gutter (neomoon-transcript--tools-dot b result turn))))
    (neomoon-transcript-logged
     (concat (neomoon-transcript-tools-row b result (list :describe (lambda (_) desc) :at (neomoon-transcript-token :cols :text))) "\n"
             (propertize (mapconcat (lambda (l) (if (equal l "") l (concat "   " l)))   ; by line: a regexp loses the first letter's face
                                    (split-string (neomoon-transcript-tools-body b result nil open) "\n") "\n")
                         'neomoon-fold-body id 'invisible (unless open 'neomoon-transcript-fold)))
     (neomoon-transcript-colour :muted) nil dot)))   ; the one a running command has: the font's is bigger (the user, 12-26)

(defun neomoon-transcript--note (b)
  "The row of the note or orphan result block B.
A sign and its text are in the columns of the commands'."
  (let* ((text (alist-get 'text b)) 
         (signed (lambda (sign text) (concat (neomoon-transcript-sign sign (neomoon-transcript-token :cols :text)) text)))
         (row (if (equal (alist-get 'type b) "tool_result") (funcall signed "↳" (neomoon-transcript-tools-first-line text))
                (funcall (if neomoon-transcript-owner (apply-partially signed " ") #'copy-sequence)   ; whose it is
                         (if (string-match "<agent-message from=\"\\([^\"]*\\)\"" text)
                             (concat "Hand-off: from " (match-string 1 text))
                           (concat "Note: " (neomoon-transcript-tools-first-line
                                             (replace-regexp-in-string "</?system-reminder>" "" text))))))))
    (add-face-text-property 0 (length row) 'neomoon-note t row)   ; a name keeps its colour
    row))

(defun neomoon-transcript--draw-note (data _role)
  (neomoon-transcript-logged (concat (neomoon-transcript--note (nth 1 data)) "\n") (neomoon-transcript-colour :muted)))

;;;; Cancelling an unsent message (the gutter glyph)
;; The mark of a pending or queued message is a cancel button: under point or
;; the mouse it is a cross, x or d d or a click cancels it, u brings it back.
;; On a phone a tap arms it and a second tap within 3 s cancels.

(defvar neomoon-transcript--cancelled nil "The records cancelled, the last first (u undoes).")
(defvar-local neomoon-transcript--hot nil "The id of the op whose mark shows the cross.")
(defvar-local neomoon-transcript--armed nil "The id of the op a tap armed, or nil.")

(put 'neomoon-transcript-cancel-click 'neomoon-click t)
(defvar neomoon-transcript-cancel-map (define-keymap "<mouse-1>" #'neomoon-transcript-cancel-click)
  "The keymap of a cancellable message's mark.")

(defun neomoon-transcript--cancel-mark (id key &optional busy)
  "The mark of the unsent op ID: the glyph KEY, a cancel button.
BUSY: the activity mark instead, the message waits for a busy session."
  (propertize (if busy (neomoon-transcript-busy-mark) (neomoon-transcript-glyph key)) 'neomoon-cancel id 'keymap neomoon-transcript-cancel-map
              'mouse-face 'neomoon-hover 'pointer 'hand 'help-echo "Cancel this message"))

(defun neomoon-transcript--cancellable (text id)
  "TEXT, the drawn op ID, with its mark's cross kept for point to show."
  (let* ((cold (get-text-property 0 'line-prefix text)) (i (text-property-any 0 (length cold) 'neomoon-cancel id cold))
         (end (or (next-single-property-change 0 'line-prefix text) (length text))))
    (when i
      (let ((props (copy-sequence (text-properties-at i cold))))
        (setq props (plist-put props 'face (neomoon-transcript-face 'dot (neomoon-transcript-colour :error) t)))
        (add-text-properties 0 end (list 'neomoon-prefix-cold cold
                                         'neomoon-prefix-hot (concat (substring cold 0 i) (apply #'propertize (if (display-graphic-p) "×" "x") props)
                                                                     (substring cold (1+ i))))
                             text)))
    (add-text-properties 0 (length text) (list 'neomoon-op id) text)
    text))

(defun neomoon-transcript--op-at ()
  "The id of the unsent op under point, or nil."
  (get-text-property (point) 'neomoon-op))

(defun neomoon-transcript--show-cross (id on)
  "Show the cross (ON) or the glyph on the mark of op ID."
  (when-let* ((at (neomoon-view-pos (concat "op:" id))) ((get-text-property at 'neomoon-prefix-cold)))
    (with-silent-modifications
      (put-text-property at (or (next-single-property-change at 'neomoon-prefix-cold) (point-max)) 'line-prefix
                         (get-text-property at (if on 'neomoon-prefix-hot 'neomoon-prefix-cold))))))

(defun neomoon-transcript--cross ()
  "After a command: the op under point (or the armed one) shows its cross."
  (let ((want (or neomoon-transcript--armed (neomoon-transcript--op-at))))
    (unless (equal want neomoon-transcript--hot)
      (when neomoon-transcript--hot (neomoon-transcript--show-cross neomoon-transcript--hot nil))
      (when want (neomoon-transcript--show-cross want t))
      (setq neomoon-transcript--hot want))))

(defun neomoon-transcript-cancel (&optional id)
  "Cancel the unsent message under point (ID): keep its text in the kill ring.
The record is kept for `neomoon-transcript-uncancel'."
  (interactive)
  (let* ((id (or id (neomoon-transcript--op-at)))
         (rec (and id (seq-find (lambda (r) (equal (alist-get 'id r) id)) (neomoon-get "ui/ops")))))
    (if (not rec) (message "No unsent message here")
      (setq neomoon-transcript--armed nil)
      (let ((how (neomoon-op-discard id)))
        (unless (eq how 'late)   ; the session has it: the discard said so
          (push (if how (cons '(recalled . t) rec) rec) neomoon-transcript--cancelled)
          (when (alist-get 'text rec) (kill-new (alist-get 'text rec)))
          (when (or how (not (eq (alist-get 'state rec) 'queued))) (message "Cancelled; u undoes")))))))

(defun neomoon-transcript-uncancel ()
  "Put the message cancelled last back where it was; one taken back is sent again."
  (interactive)
  (if-let* ((rec (pop neomoon-transcript--cancelled)))
      (progn (if (alist-get 'recalled rec) (neomoon-op-again rec)
               (neomoon-ui-set "ops" (sort (cons rec (seq-remove (lambda (r) (equal (alist-get 'id r) (alist-get 'id rec))) (neomoon-get "ui/ops")))
                                         (lambda (a b) (< (alist-get 'at a 0) (alist-get 'at b 0))))))
             (message "Message restored"))
    (message "Nothing to undo")))

(defun neomoon-transcript-cancel-click (event)
  "A click on an unsent message's mark cancels it; on a phone the first tap arms."
  (interactive "e")
  (let ((posn (event-start event)))
    (with-current-buffer (window-buffer (posn-window posn))
      (goto-char (posn-point posn))
      (let ((id (neomoon-transcript--op-at)))
        (if (or (not id) (not (eq neomoon-region-shape 'narrow)) (equal id neomoon-transcript--armed))
            (neomoon-transcript-cancel id)
          (setq neomoon-transcript--armed id)
          (neomoon-transcript--cross)
          (message "Tap again to cancel")
          (let ((buf (current-buffer)))
            (neomoon-defer (lambda () (when (buffer-live-p buf)
                                        (with-current-buffer buf (setq neomoon-transcript--armed nil) (neomoon-transcript--cross))))
                           3 'neomoon-transcript-arm)))))))

(declare-function neomoon-talk-edit "neomoon-talk")

(defun neomoon-transcript--draw-op (data role)
  "The entry of the op record: what the user sent and has not seen arrive (P4).
Each offers Edit, which takes it back into the message you write (an op that is
no message: Discard); a failed one says why and offers Retry.  One the session
is taking (a late Edit) offers nothing and no longer waits.  A message
for a busy role wears the activity mark, DATA's third element; what it
waits for is the busy row above (`neomoon-transcript--draw-blocked').  The dot
has the colour of ROLE when the fourth is `to'."
  (let* ((r (nth 1 data)) (id (alist-get 'id r)) (err (alist-get 'error r)) (failed (eq (alist-get 'state r) 'failed))
         (taken (and (alist-get 'taken r) (not failed))) (queued (eq (alist-get 'state r) 'queued)) (say (equal (alist-get 'op r) "say"))
         (note (cond (failed (format "✗ not sent: %s" err))
                     ((or taken queued) nil)
                     ((alist-get 'late r) "… no answer yet")
                     (err (format "… waiting: %s" err)))))
    (funcall
     (if taken (lambda (text _) text) #'neomoon-transcript--cancellable)
     (neomoon-transcript-logged
     (concat (propertize (if say (alist-get 'text r)
                           (string-join (delq nil (list (alist-get 'op r) (alist-get 'permission r))) " "))
                         'face (and (not (or failed taken)) (neomoon-transcript-face 'pending)))
             (if note (concat "\n" (propertize note 'face (if failed 'neomoon-error 'neomoon-pending))) "") "  "
             (and failed (concat (neomoon-widget-button "Retry" 'primary (lambda () (neomoon-op-retry id))) " "))
             (cond (taken "")
                   (say (neomoon-widget-button "Edit" 'secondary (lambda () (neomoon-talk-edit id))))
                   (t (neomoon-widget-button "Discard" 'danger (lambda () (neomoon-op-discard id)))))
             "\n")
     (neomoon-transcript-colour :you) nil
     (if taken (if (nth 3 data) (neomoon-transcript--sign-to role :dot) (neomoon-transcript-glyph :dot)) (neomoon-transcript--cancel-mark id (if queued :queued :pending) (nth 2 data))) "You"
     (neomoon-transcript-token :cols :speaker))
     id)))

;;;; What a busy session does, and a waiting message is blocked on
;; One row at the end of the chat while a session is busy: the call that runs and how long it has.
;; It is one line, blank when idle unless the API could not be reached, so that the text above stays
;; still (the user, 12-24).  Your messages that wait are below it, and below them the way to send them
;; now.  Only what the session document says: no start, no time; no timeout passed, no limit.  The
;; elapsed time ticks by one named job that draws this row alone, while a window shows it.

(defun neomoon-transcript--span (secs)
  "SECS as 8s, 1m05s or 1h02m."
  (cond ((< secs 60) (format "%ds" secs))
        ((< secs 3600) (format "%dm%02ds" (/ secs 60) (% secs 60)))
        (t (format "%dh%02dm" (/ secs 3600) (/ (% secs 3600) 60)))))

(defun neomoon-transcript--blocked-call (input tool)
  "What the call of TOOL with INPUT is, in one line."
  (neomoon-transcript-tools-first-line
   (or (alist-get 'description input) (and-let* ((c (neomoon-transcript-tools-str input 'command))) (neomoon-command-title c))
       (and-let* ((f (alist-get 'file_path input))) (concat tool " " (file-name-nondirectory f)))
       tool)))

(defconst neomoon-transcript-retry-text "The connection to the API is back. Go on with what my last message asked."
  "What Retry says after a turn that could not reach the API, as the session's
broker does by itself (`RESEND' in its session/trouble.rs).")

(defconst neomoon-transcript-retry-most 3 "How often the broker sends that by itself (`SENDS_MAX' there).")

(defun neomoon-transcript--trouble (trouble)
  "The (KIND WHAT . MORE) of the row for TROUBLE, the document's record.
KIND is the chip's.  MORE has :retry when the user can send again, and :stuck
when nothing goes on without the user."
  (pcase-let* (((map kind status attempt max ended sends) trouble)
               (answers (if status (format "the API answers %s" status) "the API does not answer"))
               (`(,chip ,what ,again)
                (pcase kind
                  ("dns" '(offline "no DNS" "sends again when it is back"))
                  ("route" '(offline "no route to the API" "sends again when it is back"))
                  ("api" (list 'api-down answers "sends it later"))
                  ("limit" '(limit "the usage limit is reached"))
                  ("auth" '(signed-out "sign in again"))
                  (_ (list 'api-error (if status answers "no answer from the API")))))
               (spent (>= (or sends 0) neomoon-transcript-retry-most)))
    (if (not ended) (list chip (format "%s, retry %s of %s" what attempt max))
      (list chip (cond ((not again) what)
                       (spent (format "%s, not back after %d tries" what sends))
                       (t (concat what ", " again)))
            :retry (not (eq chip 'signed-out)) :stuck (or spent (not again))))))

(defconst neomoon-transcript-compact-secs 45
  "The seconds a compaction is taken to last.
Claude Code tells no progress.  15 of them, of 132k to 590k tokens, took 33
to 51 s, the large ones hardly longer (measured 2026-12-28).")

(defun neomoon-transcript-compact-guess (since)
  "How far a compaction that began at SINCE is, by the clock: a bar and \"~40%\".
It stops at 95: only the session knows when it is done."
  (let ((percent (max 0 (min 95 (floor (* 100 (- (float-time) since)) neomoon-transcript-compact-secs)))))
    (concat (neomoon-widget-bar percent 100) (propertize (format " ~%d%%" percent) 'face 'neomoon-time))))

(defun neomoon-transcript--blocked (role &optional wait)
  "What ROLE is busy with or waits for, or nil when nothing runs.
A plist for `neomoon-transcript--draw-blocked'; WAIT is whether a message
of the user's waits."
  (let* ((key (concat "session/" role)) (state (neomoon-get key 'session 'state))
         (compacting (neomoon-get key 'session 'compacting)) (trouble (neomoon-get key 'session 'trouble)) (ended (alist-get 'ended trouble))
         (turn (seq-find (lambda (x) (equal (alist-get 'state x) "running")) (reverse (neomoon-get key 'turns))))
         (blocks (and turn (seq-filter (lambda (b) (equal (alist-get 'turn b) (alist-get 'id turn))) (neomoon-get key 'blocks))))
         (done (let ((set (make-hash-table :test #'equal)))
                 (dolist (b blocks set)
                   (when (equal (alist-get 'type b) "tool_result") (puthash (alist-get 'tool_use b) t set)))))
         (calls (seq-filter (lambda (b) (and (equal (alist-get 'type b) "tool_use") (not (alist-get 'agent b))
                                             (not (equal (alist-get 'state b) "open")) (not (gethash (alist-get 'use_id b) done))))
                            blocks))
         (ask (seq-find (lambda (p) (equal (alist-get 'state p) "asked")) (neomoon-get key 'permissions)))
         (last (car (last (seq-remove (lambda (b) (alist-get 'agent b)) blocks))))
         (now (float-time))
         (secs (lambda (since) (and (numberp since) (> since 0) (max 0 (floor (- now since)))))))
    (cl-flet ((info (kind what since &rest more)
                (append (list :kind kind :what what :secs (funcall secs since) :wait (and wait t)
                              :room (neomoon-widget-room))
                        more)))
      (cond
       ((and trouble (not ended) (not ask))
        (pcase-let ((`(,kind ,what) (neomoon-transcript--trouble trouble))) (info kind what (alist-get 'since trouble))))
       ((and (numberp compacting) (> compacting 0)) (info 'compacting "the context" compacting :since compacting))
       ((not (member state '("running" "waiting")))
        ;; no elapsed time: an idle session must not tick for as long as an outage lasts
        (when ended
          (pcase-let ((`(,kind ,what . ,more) (neomoon-transcript--trouble trouble)))
            (when (seq-some (lambda (r) (and (equal (alist-get 'op r) "say") (not (eq (alist-get 'state r) 'failed)))) (neomoon-op-list role))
              (setq more (plist-put more :retry nil)))   ; a message is on its way already
            (apply #'info kind what nil more))))
       (ask (info 'you (neomoon-transcript--blocked-call (alist-get 'input ask) (alist-get 'tool ask)) (alist-get 'at ask)))
       (calls
        (let* ((b (car calls)) (input (alist-get 'input b)) (tool (alist-get 'tool b))
               (agent (member tool '("Agent" "Task"))) (timeout (alist-get 'timeout input))
               (own (and (equal tool "Bash") (neomoon-transcript-tools-str input 'command) (neomoon-command-limit (alist-get 'command input))))
               (step (and agent (car (last (seq-filter (lambda (x) (and (equal (alist-get 'agent x) (alist-get 'use_id b))
                                                                        (equal (alist-get 'type x) "tool_use")))
                                                       blocks))))))
          (info (if agent 'agent 'tool) (neomoon-transcript--blocked-call input tool) (alist-get 'started b)
                :limit (let ((all (delq nil (list own (and (numberp timeout) (> timeout 0) (round timeout 1000))))))
                          (and all (round (apply #'min all))))
                :step (and step (neomoon-transcript--blocked-call (alist-get 'input step) (alist-get 'tool step)))
                :more (length (cdr calls)))))
       ((and (equal (alist-get 'type last) "thinking") (equal (alist-get 'state last) "open"))
        (info 'thinking "" (alist-get 'started last)))
       ;; a call being written: the start of its input is there, its row below has it
       ((and (equal (alist-get 'type last) "tool_use") (equal (alist-get 'state last) "open"))
        (info 'busy (pcase (alist-get 'tool last)
                      ("Bash" "writing a command")
                      ((or "Write" "Edit") (concat "writing " (if-let* ((f (neomoon-transcript-tools-str (alist-get 'input last) 'file_path)))
                                                                  (file-name-nondirectory f) "a file")))
                      (tool (format "writing a call of %s" tool)))
              (alist-get 'started last)))
       (turn (info 'busy "the turn" (alist-get 'started turn)))))))

(defun neomoon-transcript--blocked-chip (kind stuck)
  "The chip of a session that is KIND; STUCK when nothing goes on by itself."
  (neomoon-widget-chip (pcase kind ('api-down "API down") ('api-error "API error") ('signed-out "signed out") (_ (symbol-name kind)))
                       (pcase kind ('tool :command) ((or 'agent 'thinking) :agent) ('busy :muted) (_ (if stuck :error :pending)))))

(defun neomoon-transcript--draw-blocked (data role)
  "The row of what ROLE is busy with, under its last words.
DATA holds the plist of `neomoon-transcript--blocked', nil when ROLE is idle.
Always one line, blank when idle.
What keeps claude from the API stays then
too, with a button to try again."
  (pcase-let* ((info (nth 1 data))
               ((map :kind :what :secs :since :limit :step :more :room :retry :stuck) info)
               (what (if step (concat what " " (neomoon-transcript-glyph :step) " " step) what))
               (width (max 16 (- (or room 80) (neomoon-transcript-token :cols :speaker))))
               (dim (lambda (text) (propertize text 'face (neomoon-transcript-face 'note))))
               (chip (and kind (neomoon-transcript--blocked-chip kind stuck)))
               (tail (concat (and secs (concat "  " (neomoon-transcript--span secs)))
                             (and since (concat " " (neomoon-transcript-compact-guess since)))
                             (and more (> more 0) (funcall dim (format " · +%d more" more)))
                             (and limit secs (not (eq neomoon-region-shape 'narrow))
                                  (concat (funcall dim (format " · limit %s " (string-remove-suffix "00s" (neomoon-transcript--span limit))))
                                          (neomoon-widget-bar secs limit)))
                             (and retry (concat " " (neomoon-widget-button "Retry" 'primary
                                                                            (lambda () (neomoon-op-say role neomoon-transcript-retry-text))))))))
    (neomoon-transcript-logged
     (if (not kind) "\n"
       (concat chip " " (truncate-string-to-width what (max 8 (- width (string-width chip) (string-width tail) 1)) nil nil "…") tail "\n"))
     (neomoon-transcript-colour :busy) nil nil nil (neomoon-transcript-token :cols :speaker))))

(defun neomoon-transcript--blocked-seen-p ()
  "Whether a visible window shows part of this buffer's blocked row."
  (when-let* ((beg (neomoon-view-pos "blocked")))
    (let ((end (next-single-property-change beg 'neomoon-node nil (point-max))))
      (seq-some (lambda (w) (or (pos-visible-in-window-p beg w t) (pos-visible-in-window-p (1- end) w t)))
                (get-buffer-window-list nil nil 'visible)))))

(defun neomoon-transcript--blocked-arm ()
  "Queue the next tick of the elapsed time."
  (neomoon-defer #'neomoon-transcript--blocked-tick 1 'neomoon-transcript-blocked))

(defun neomoon-transcript--blocked-now (data)
  "The blocked row DATA as it is now: (DATA . COUNTS), or nil when idle."
  (when-let* ((info (neomoon-transcript--blocked (car (split-string neomoon-view-arg)) (plist-get (nth 1 data) :wait))))
    (cons `(blocked ,info) (plist-get info :secs))))

;; what a view with such a row has it from; COUNTS: time passes in it
(put 'transcript 'neomoon-transcript-blocked #'neomoon-transcript--blocked-now)

(defun neomoon-transcript--blocked-tick ()
  "Draw the blocked row again where a window shows it.
While one does, queue the next tick."
  (dolist (buf (neomoon-view-buffers))
    (with-current-buffer buf
      (when-let* ((now (get (neomoon-view-name) 'neomoon-transcript-blocked)) (cell (neomoon-view-cell "blocked"))
                  ((neomoon-transcript--blocked-seen-p)))
        (pcase (funcall now (nth 1 cell))
          (`(,data . ,counts)
           (neomoon-view-node-update "blocked" data)
           (when counts (neomoon-transcript--blocked-arm))))))))

(defun neomoon-transcript--draw-divider (data role)
  "What happened to the session is a quiet dot on the timeline (the user, 12-28)."
  (let ((b (nth 1 data)) (name (neomoon-role-name role)))
    (if (not (equal (alist-get 'type b) "note")) (neomoon-transcript-divider "earlier session")
      (neomoon-transcript-logged
       (propertize (if (neomoon-transcript--restarted-p b) (format "%s restarted\n" name)
                     (format "compacted: %s has a summary of what is above\n" name))
                   'face (neomoon-transcript-face 'note))
       (neomoon-transcript-colour :muted) nil (neomoon-transcript-glyph :dot)))))

(defun neomoon-transcript--draw-more (data _role)
  (neomoon-transcript-logged (propertize (format "%s %d earlier nodes\n" (neomoon-transcript-glyph :more) (nth 1 data))
                                         'face (neomoon-transcript-face 'note))
                             (neomoon-transcript-colour :muted)))

(defun neomoon-transcript--draw-earlier (data _role)
  (neomoon-transcript-logged
   (concat (neomoon-widget-button (format "%s earlier turns" (neomoon-transcript-glyph :more)) 'primary #'neomoon-transcript-earlier)
           (propertize (concat " " (nth 2 data) "\n") 'face (neomoon-transcript-face 'note)))
   (neomoon-transcript-colour :muted)))

(defun neomoon-transcript--draw-rule (_data _role)
  "A small gap that only the timeline crosses (the user, 12-25 and 12-26)."
  (let ((gutter (neomoon-widget-gutter nil nil 12)) (small (if (neomoon-widget-svg-p) (neomoon-transcript-cap-face) 'neomoon-time)))
    (when (neomoon-widget-svg-p) (setq gutter (propertize gutter 'face small)))
    (propertize "\n" 'face small
                'line-prefix (concat (propertize " " 'display `(space :align-to ,(neomoon-transcript-token :cols :time)) 'face small) gutter))))

(let ((board "7 Combined"))
  (neomoon-transcript-register 'rule (lambda (data) (if (equal (nth 1 data) "chat") 'chat 'commands))
                               (concat board ": section dividers") #'neomoon-transcript--draw-rule)
  (neomoon-transcript-register 'user 'chat (concat board ": chat entry, user") #'neomoon-transcript--draw-user)
  (neomoon-transcript-register 'unread 'chat (concat board ": new since you looked") #'neomoon-transcript--draw-unread)
  (neomoon-transcript-register 'text 'chat (concat board ": chat entry, role") #'neomoon-transcript--draw-text)
  (neomoon-transcript-register 'peer 'chat (concat board ": chat entry, role") #'neomoon-transcript--draw-peer)
  (neomoon-transcript-register 'aside 'chat (concat board ": chat entry, said before a command") #'neomoon-transcript--draw-aside)
  (neomoon-transcript-register 'op 'chat(concat board ": chat entry, sending") #'neomoon-transcript--draw-op)
  (neomoon-transcript-register 'blocked 'chat (concat board ": blocked on") #'neomoon-transcript--draw-blocked)
  (neomoon-transcript-register 'more (lambda (data) (nth 2 data)) (concat board ": earlier nodes") #'neomoon-transcript--draw-more)
  (neomoon-transcript-register 'earlier 'chat (concat board ": earlier turns") #'neomoon-transcript--draw-earlier)
  (neomoon-transcript-register 'running 'commands (concat board ": running command") #'neomoon-transcript--draw-running)
  (neomoon-transcript-register 'space 'commands (concat board ": space of the running commands") #'neomoon-transcript--draw-space)
  (neomoon-transcript-register 'tool 'commands (concat board ": command row") #'neomoon-transcript--draw-tool)
  (neomoon-transcript-register 'divider 'chat (concat board ": earlier session divider") #'neomoon-transcript--draw-divider)
  (neomoon-transcript-register 'note 'commands (concat board ": command row, note") #'neomoon-transcript--draw-note))

(defvar neomoon-transcript--plated nil "Whether the item of Live being drawn is on a plate.")

(defun neomoon-transcript-live-margin (&optional time &rest mark)
  "The margin of a line in Live: TIME, the timeline with MARK, up to the text.
MARK is of `neomoon-widget-gutter'.  A plate starts right of the timeline."
  (let* ((text (neomoon-transcript-token :cols :text)) (tint neomoon-transcript-tint) (bare (and (not neomoon-transcript--plated) tint))
         (gutter (apply #'neomoon-widget-gutter mark))
         (gap (lambda (col face) (propertize " " 'display `(space :align-to ,col) 'face face))))
    (when bare (add-face-text-property 0 (length gutter) bare t gutter))
    (concat (and time (propertize (format "%6s" time) 'face (cons 'neomoon-time (and bare (list bare)))))
            (funcall gap (neomoon-transcript-token :cols :time) bare) gutter (funcall gap (1- text) bare) (funcall gap text tint))))

(defun neomoon-transcript--plate (text data)
  "TEXT, the tinted lines of an item of Live, on its task's plate.
Its corners are round.  DATA is the item's plist: a task's first item has
:first, its last one :last, and :gap when another plate comes below it."
  (let* ((tint neomoon-transcript-tint) (bare (neomoon-transcript-cap-face)) (col (neomoon-transcript-token :cols :text))
         (cap (lambda (edge)
                (concat (neomoon-transcript--low-margin (1- col)) (neomoon-widget-cap edge neomoon-transcript--cap tint) (propertize "\n" 'face bare)))))
    (concat (and (plist-get data :first) (funcall cap 'top)) text (and (plist-get data :last) (funcall cap 'bottom))
            (and (plist-get data :gap)
                 (concat (neomoon-transcript--low-margin (1- col) (plist-get neomoon-transcript--plate-look :gap)) (propertize "\n" 'face bare))))))

(defun neomoon-transcript--draw (data role)
  "The text of the node DATA of ROLE's transcript, on its section's tint.
In Live each task is a plate, :alt ones in the other tint, and the counts
above them have none; on a phone, or without images, they are bands.
A message whose data ends in (joined . ROLE) has the card to ROLE under it."
  (let* ((entry (neomoon-transcript--kind-of data)) (item (and (eq (car data) 'widget) (nth 2 data)))
         (plates (and item (not (eq neomoon-region-shape 'narrow)) (neomoon-widget-svg-p)))
         (neomoon-transcript-tint (unless (and plates (eq (plist-get item :kind) 'summary))
                                    (neomoon-transcript-tint-of (if (plist-get item :alt) 'live-alt (neomoon-transcript--section data)))))
         (neomoon-transcript--plated (and plates (plist-get item :task)))
         (neomoon-transcript--joined (pcase (car (last data)) (`(joined . ,to) (neomoon-role-colour to))))
         (text (funcall (plist-get (cdr entry) :draw) (or item data) role)))
    (when (and (eq (car data) 'blocked) (plist-get (nth 1 data) :secs)) (neomoon-transcript--blocked-arm))
    (when neomoon-transcript-tint (add-face-text-property 0 (length text) neomoon-transcript-tint t text))
    (if neomoon-transcript--plated (neomoon-transcript--plate text item) text)))

(defun neomoon-transcript-more ()
  "Show more of the earlier nodes."
  (interactive)
  (setq neomoon-transcript-limit (+ (or neomoon-transcript-limit neomoon-transcript-viewport) neomoon-transcript-viewport))
  (neomoon-view-render))

(defun neomoon-transcript--earlier-done (held id)
  "Turn ID's reply added HELD blocks, or none: draw again (each window stays
on its node, `neomoon-view-render')."
  (setq neomoon-transcript--earlier-note (unless held (format "turn %s is not available" id)))
  ;; HELD counts every block, tool results and agents too, which are never drawn: widen by a screenful at most
  (when held (setq neomoon-transcript-limit (+ (min held neomoon-transcript-viewport) (or neomoon-transcript-limit neomoon-transcript-viewport))))
  (neomoon-view-render))

;; The reader never meets a hard top edge: a window that scrolls within two screens of the
;; buffer's start widens the limit, or once all held blocks are drawn asks for the older turn.
(defun neomoon-transcript--near-p (window)
  "Whether WINDOW starts within `neomoon-transcript-viewport' nodes of the middle.
A view without one rests at its end."
  (let ((at (lambda (key) (cl-position key neomoon-view--cells :key #'car :test #'equal))))
    (when-let* ((start (funcall at (neomoon-view-key-at (window-start window)))) (rule (or (funcall at "rule") (length neomoon-view--cells))))
      (<= (abs (- start rule)) neomoon-transcript-viewport))))

(defconst neomoon-transcript-hidden-keep 600
  "Seconds a transcript no window shows keeps what was drawn for its reader.")

(defvar-local neomoon-transcript--hidden-at nil "Since when no window of the user's shows this, or nil.")

(defun neomoon-transcript--wide-p ()
  "Whether more than four viewports are drawn."
  (> (or neomoon-transcript-limit 0) (* 4 neomoon-transcript-viewport)))

(defun neomoon-transcript--shrink ()
  "Draw two viewports again when more than four are drawn and nobody reads there.
A reader who went far back left every node she passed: 1777 of them made one
flush 8.6 s (12-24).  Two and four, so that the prefetch does not undo it.
Hidden, by a tab switch say, it keeps her place for
`neomoon-transcript-hidden-keep'."
  (when (neomoon-transcript--wide-p)
    (let ((readers (neomoon-widget-readers)) (now (float-time)))
      (setq neomoon-transcript--hidden-at (if readers nil (or neomoon-transcript--hidden-at now)))
      (when (if readers (seq-every-p #'neomoon-transcript--near-p readers)
              (>= (- now neomoon-transcript--hidden-at) neomoon-transcript-hidden-keep))
        (setq neomoon-transcript-limit (* 2 neomoon-transcript-viewport))
        (neomoon-view-render)))))

(defun neomoon-transcript--shrink-all ()
  "Shrink every transcript that can be: one nobody scrolls has no other cue."
  (dolist (buf (neomoon-view-buffers))
    (with-current-buffer buf (when (eq (neomoon-view-name) 'transcript) (neomoon-transcript--shrink)))))

(defun neomoon-transcript--prefetch (buf)
  "Show more above, when a window of BUF starts within two screens of its top.
Else let go of what was drawn for a reader who has come back."
  (when (and (buffer-live-p buf) (not (equal (buffer-local-value 'neomoon-transcript--earlier-note buf) "loading")))   ; a fetch in flight draws again itself
    (with-current-buffer buf
      ;; text lines, not screen lines: a newline scan, where `vertical-motion' laid out two screens
      (if (seq-some (lambda (w) (save-excursion (goto-char (window-start w)) (forward-line (- (* 2 (window-body-height w)))) (bobp)))
                    (neomoon-widget-readers))
          (cond ((neomoon-view-cell "more") (neomoon-transcript-more))
                ((not neomoon-transcript--earlier-note) (neomoon-transcript-earlier)))
        (neomoon-transcript--shrink)))))

(defun neomoon-transcript--scrolled (win _start)
  "Queue the prefetch for WIN's buffer when a row above has more; no real work."
  (let ((buf (window-buffer win)))
    (when (with-current-buffer buf (neomoon-view-cell "blocked")) (neomoon-transcript--blocked-arm))
    (when (with-current-buffer buf (or neomoon-transcript-limit (neomoon-view-cell "more") (neomoon-view-cell "earlier")))
      (neomoon-defer (lambda () (neomoon-transcript--prefetch buf)) 0.1 'neomoon-transcript-prefetch))))

(defun neomoon-transcript-earlier ()
  "Ask the session for the newest earlier turn not held, and hold it."
  (interactive)
  (let ((buf (current-buffer)) (id (neomoon-shim-earlier-id (concat "session/" neomoon-view-arg))))
    (when (and id (not (equal neomoon-transcript--earlier-note "loading")))
      (setq neomoon-transcript--earlier-note "loading")
      (neomoon-view-render)
      (neomoon-shim-earlier neomoon-view-arg id (lambda (held) (when (buffer-live-p buf)
                                                            (with-current-buffer buf (neomoon-transcript--earlier-done held id))))))))

(defun neomoon-transcript--bare (data)
  "DATA of a node without the role that a view of several agents has before it."
  (if (or (null (car-safe data)) (stringp (car data))) (cdr-safe data) data))

(defun neomoon-transcript--data (id)
  "The data of the node ID here, as in a transcript of one agent, or nil."
  (neomoon-transcript--bare (nth 1 (neomoon-view-cell id))))

(defun neomoon-transcript--role (id)
  "The role whose node ID is here: the node's own, else the view's."
  (let ((data (nth 1 (neomoon-view-cell id))))
    (if (stringp (car-safe data)) (car data) (car (split-string (or neomoon-view-arg ""))))))

(defun neomoon-transcript--more-p (id)
  "Whether the node ID is a row for the blocks a section does not draw."
  (eq (car (neomoon-transcript--data id)) 'more))

(defun neomoon-transcript--spans (prop)
  "The runs of the text property PROP in this buffer: (ID BEG END)."
  (let ((p (point-min)) runs)
    (while (< p (point-max))
      (let ((v (get-text-property p prop)) (e (next-single-property-change p prop nil (point-max))))
        (when v (push (list v p e) runs))
        (setq p e)))
    runs))

(defun neomoon-transcript-fold-set (ids open)
  "Open (OPEN) or fold the command rows IDS, symbols, or every drawn one (t).
ui/folds remembers it; the bodies change in place, with no redraw."
  (let ((ids (if (eq ids t) (mapcar #'car (neomoon-transcript--spans 'neomoon-fold-body)) ids)))
    (neomoon-ui-set "folds" (append (and open (mapcar (lambda (i) (cons i t)) ids))
                                    (seq-remove (lambda (c) (memq (car c) ids)) (neomoon-get "ui/folds"))))
    (with-silent-modifications
      (dolist (r (neomoon-transcript--spans 'neomoon-fold-body))
        (when (memq (car r) ids) (put-text-property (nth 1 r) (nth 2 r) 'invisible (unless open 'neomoon-transcript-fold)))))
    (mapc #'neomoon-transcript--shell-redraw ids)))

(defun neomoon-transcript--shell-redraw (id)
  "Draw the toggled row ID again when it is a command's.
Only an open one is laid out."
  (pcase (neomoon-view-cell (symbol-name id))
    ((and cell `(,key ,data . ,_) (guard (eq (car-safe (neomoon-transcript--bare data)) 'tool)))
     (when (equal (alist-get 'tool (nth 1 (neomoon-transcript--bare data))) "Bash")
       (setf (nth 1 cell) 'neomoon-view-stale)
       (neomoon-view-node-update key data)))))

(defun neomoon-transcript-tab ()
  "TAB: show the whole command of the row at point, or fold it again.
Elsewhere above the commands go to the next button on screen; among them it
only folds (the user, 12-26)."
  (interactive)
  (pcase (neomoon-transcript--data (neomoon-transcript--row))
    ((or `(,(or 'tool 'more) . ,_) `(widget neomoon-transcript--draw-running . ,_)) (neomoon-transcript-fold))
    ((guard (when-let* ((rule (neomoon-view-pos "rule"))) (> (point) rule))) (message "Nothing to open here"))
    (_ (neomoon-transcript-button-next))))

(defun neomoon-transcript-fold ()
  "za: open the command row at point or fold it again; the ```more fold likewise.
RET on the earlier row shows more."
  (interactive)
  (let ((id (neomoon-transcript--row)) (fold (get-text-property (neomoon-transcript--here) 'neomoon-fold)))
    (cond ((neomoon-transcript--more-p id) (neomoon-transcript-more))
          ((equal id "earlier") (neomoon-transcript-earlier))
          (fold (neomoon-transcript-inline-fold-toggle fold))
          ((eq (car (neomoon-transcript--data id)) 'tool)
           (neomoon-transcript-fold-set (list (intern id)) (not (alist-get (intern id) (neomoon-get "ui/folds")))))
          (id (neomoon-transcript-inline-fold-toggle (intern id))))))

(defun neomoon-transcript-fold-all ()
  "C-TAB: fold every command row, or open them all when none is open."
  (interactive)
  (neomoon-transcript-fold-set t (not (seq-some (lambda (r) (not (get-text-property (nth 1 r) 'invisible)))
                                                (neomoon-transcript--spans 'neomoon-fold-body)))))

;; Off the command rows TAB goes round what can be pressed on screen (the user, 12-24).  It is a scroll command for
;; `neomoon-scroll-margin-keep': a window that moved under it would show other buttons, without end.
(defun neomoon-transcript--buttons ()
  "Where the buttons that show in the selected window start, in order."
  (let ((pos (window-start)) (end (window-end nil t)) found)
    (while (< pos end)
      (when (and (neomoon-widget-at pos) (not (invisible-p pos))) (push pos found))
      (setq pos (next-single-char-property-change pos 'neomoon-widget nil end)))
    (nreverse found)))

(defun neomoon-transcript-button-next (&optional count)
  "TAB: go to the next button on screen, after the last to the first.
With COUNT negative go back."
  (interactive "p")
  (let* ((buttons (or (neomoon-transcript--buttons) (user-error "No button on screen")))
         (back (< (or count 1) 0))
         (next (if back (cl-find-if (lambda (p) (< p (point))) buttons :from-end t)
                 (cl-find-if (lambda (p) (> p (point))) buttons))))
    (goto-char (or next (if back (car (last buttons)) (car buttons))))))

(defun neomoon-transcript-button-previous ()
  "S-TAB: go to the button before point on screen, before the first to the last."
  (interactive)
  (neomoon-transcript-button-next -1))

(put 'neomoon-transcript-tab 'scroll-command t)
(put 'neomoon-transcript-button-next 'scroll-command t)
(put 'neomoon-transcript-button-previous 'scroll-command t)

(defun neomoon-transcript-fold-parent ()
  "^: go to the commands' rule."
  (interactive)
  (goto-char (or (neomoon-view-pos "rule") (user-error "No parent"))))

(defun neomoon-transcript--command-p ()
  "Whether the node at point is a command row."
  (eq (car (neomoon-transcript--data (neomoon-transcript--row))) 'tool))

(defun neomoon-transcript-command-next (&optional count)
  "n: go to the next command row, COUNT times (back if < 0).
Above the commands it is the next search match."
  (interactive "p")
  (let ((data (neomoon-transcript--data (neomoon-transcript--row))) (n (or count 1)))
    (if (not (and data (eq (neomoon-transcript--section data) 'commands)))
        (if (> n 0) (neomoon-transcript-modal-search-next) (neomoon-transcript-modal-search-previous))
      (dotimes (_ (abs n))
        (let ((start (point)) last)
          (while (and (not (eql last (point))) (setq last (point))
                      (progn (neomoon-view-node-next (if (> n 0) 1 -1)) (/= (point) last))
                      (not (neomoon-transcript--command-p))))
          (unless (and (/= (point) start) (neomoon-transcript--command-p))
            (goto-char start) (user-error "No more commands")))))))

(defun neomoon-transcript-command-previous (&optional count)
  "p: go to the previous command row, COUNT times."
  (interactive "p")
  (neomoon-transcript-command-next (- (or count 1))))

;; Level 3: a command's whole output, read-only, beside the transcript.

(defconst neomoon-transcript-output-error-re "FAILED\\|[Ee]rror\\|✗\\|panicked\\|Traceback"
  "The lines ]e and [e stop at.")

(defvar-local neomoon-transcript-output--from nil "The (BUFFER . ROW-ID) the output was opened from.")
(defvar-local neomoon-transcript-output--info nil "(START LINES CUT): where the output starts, its line count, and the
characters kept if the session cut it.")

(defun neomoon-transcript-output--search (forward)
  "Go to the next (FORWARD) or previous line that matches the error regexp."
  (let ((from (point)) (start (car neomoon-transcript-output--info)))
    (if (if forward (progn (end-of-line) (re-search-forward neomoon-transcript-output-error-re nil t))
          (progn (beginning-of-line) (and (> (point) start) (re-search-backward neomoon-transcript-output-error-re start t))))
        (beginning-of-line)
      (goto-char from) (user-error "No more errors"))))

(defun neomoon-transcript-output-next-error () "]e: the next line that looks like an error." (interactive) (neomoon-transcript-output--search t))
(defun neomoon-transcript-output-previous-error () "[e: the previous line that looks like an error." (interactive) (neomoon-transcript-output--search nil))
(defun neomoon-transcript-output-repeat (&optional back) "n: the next match of the last search; N (BACK): the previous." (interactive) (neomoon-transcript--modal-repeat (not back)))
(defun neomoon-transcript-output-repeat-back () "N: the previous match of the last search." (interactive) (neomoon-transcript-output-repeat t))

(defun neomoon-transcript-output-quit ()
  "q: close the output and go back to its row in the transcript."
  (interactive)
  (pcase-let ((`(,buf . ,id) neomoon-transcript-output--from))
    (quit-window t)
    (when (buffer-live-p buf)
      (if-let* ((w (get-buffer-window buf))) (select-window w) (switch-to-buffer buf))
      (when-let* ((pos (with-current-buffer buf (neomoon-view-pos id)))) (goto-char pos)))))

(defvar-keymap neomoon-transcript-output-mode-map
  :parent special-mode-map
  "/" #'isearch-forward "n" #'neomoon-transcript-output-repeat "N" #'neomoon-transcript-output-repeat-back
  "] e" #'neomoon-transcript-output-next-error "[ e" #'neomoon-transcript-output-previous-error "q" #'neomoon-transcript-output-quit)

(declare-function evil-define-key* "evil-core")
(with-eval-after-load 'evil
  (evil-define-key* '(normal motion) neomoon-transcript-output-mode-map
    "/" #'isearch-forward "n" #'neomoon-transcript-output-repeat "N" #'neomoon-transcript-output-repeat-back
    "]e" #'neomoon-transcript-output-next-error "[e" #'neomoon-transcript-output-previous-error "q" #'neomoon-transcript-output-quit))

(defun neomoon-transcript-output--footer ()
  "The mode line: the keys, and where point is in the whole output."
  (pcase-let ((`(,start ,lines ,cut) neomoon-transcript-output--info))
    (propertize (format "/ search  n N next  ]e next error  q back to the row   line %d of %d · whole output, read-only%s"
                        (max 1 (- (line-number-at-pos) (1- (line-number-at-pos start)))) lines
                        (if cut (format " · the session cut the start (%d chars kept)" cut) ""))
                'face 'neomoon-time)))

(define-derived-mode neomoon-transcript-output-mode special-mode "Output"
  "A command's whole output, read-only; the keys are on its footer."
  (setq-local mode-line-format '(:eval (neomoon-transcript-output--footer))))

(defun neomoon-transcript-output--lines (text)
  "The number of lines of the output TEXT."
  (length (split-string (string-remove-suffix "\n" text) "\n")))

(defun neomoon-transcript-output--whole (buf answer)
  "Put ANSWER, (TEXT CAPPED) from the owner, in BUF in place of the cut output.
Point, in the buffer and in each window on it, stays on the same line counted
from the end (the cut kept the end); at the start it stays at the start."
  (when (and answer (buffer-live-p buf))
    (with-current-buffer buf
      (let* ((start (car neomoon-transcript-output--info)) (wins (get-buffer-window-list buf nil t))
             (back (mapcar (lambda (p) (and (> p start) (- (line-number-at-pos (point-max)) (line-number-at-pos p))))
                           (cons (point) (mapcar #'window-point wins))))
             (inhibit-read-only t))
        (delete-region start (point-max))
        (goto-char start)
        (insert (car answer))
        (setq neomoon-transcript-output--info (list start (neomoon-transcript-output--lines (car answer)) (and (cadr answer) (length (car answer)))))
        (cl-mapc (lambda (n w)
                   (let ((pos (if n (save-excursion (goto-char (point-max)) (forward-line (- n)) (point)) start)))
                     (if w (set-window-point w pos) (goto-char pos))))
                 back (cons nil wins))))))

(defun neomoon-transcript-output-open (tool result row from)
  "Show the whole output of the command TOOL, with RESULT, in a side window.
ROW is its row's id in the transcript buffer FROM, where q returns.  An
output the session cut is shown cut at once and asked of the owner whole
\(`neomoon-shim-result'); when it comes it takes the cut text's place, else
the cut text stays."
  (let ((buf (get-buffer-create (format "*nm:output %s*" row)))
        (command (or (alist-get 'command (alist-get 'input tool)) ""))
        (cut (eq (alist-get 'truncated result) t)))
    (with-current-buffer buf
      (neomoon-transcript-output-mode)
      (let ((inhibit-read-only t) (text (or (alist-get 'text result) "")))
        (erase-buffer)
        (insert (let ((neomoon-command-wait t)) (neomoon-command-text command)) "\n")
        (setq neomoon-transcript-output--info (list (point) (neomoon-transcript-output--lines text) (and cut neomoon-transcript-output-cut))
              neomoon-transcript-output--from (cons from row)
              display-line-numbers-offset (- (1- (line-number-at-pos)))
              header-line-format (concat (neomoon-transcript-command-sign (neomoon-command-kind command)) " "
                                         (propertize (neomoon-transcript-tools-first-line (neomoon-transcript--tools-title (alist-get 'input tool))) 'face 'neomoon-tool)
                                         (neomoon-transcript--tools-chip result)
                                         (neomoon-transcript--tools-elapsed tool result)))
        (insert text))
      (display-line-numbers-mode 1)
      (goto-char (car neomoon-transcript-output--info)))
    (select-window (display-buffer buf '(display-buffer-in-side-window (side . right) (slot . 1) (window-width . 0.45))))
    (when-let* ((role (and cut (with-current-buffer from (neomoon-transcript--role row)))) (id (alist-get 'tool_use result)))
      (neomoon-shim-result role id (lambda (answer) (neomoon-transcript-output--whole buf answer))))
    buf))

(declare-function neomoon-board-live-open "neomoon-board" (&optional event))

(defun neomoon-transcript-modal-enter ()
  "RET: press the button or link at point; on a command row show its output.
On a Live agent row open the agent's detail; else open or fold the row."
  (interactive)
  (let* ((id (neomoon-transcript--row)) (data (neomoon-transcript--data id)))
    (cond ((neomoon-widget-at) (neomoon-widget-press))   ; evil's RET comes here, over the button's own keymap
          ((get-text-property (point) 'neomoon-url) (neomoon-md-open-link))
          ((button-at (point)) (push-button))
          ((get-text-property (point) 'neomoon-detail) (neomoon-board-live-open))   ; a Live agent row
          ((and (eq (car-safe data) 'tool) (equal (alist-get 'tool (nth 1 data)) "Bash") (nth 2 data))
           (neomoon-transcript-output-open (nth 1 data) (nth 2 data) id (current-buffer)))
          (t (neomoon-transcript-fold)))))

;; its header is the role's name alone
(put 'transcript 'neomoon-view-bare-title t)

(neomoon-defview transcript
  :reads (lambda (role) (append (mapcar (lambda (seg) (list (concat "session/" role) seg)) '(blocks older turns agents todos session permissions usage)) ; not stream
                                (list (list (concat "ui/shim/" role)) (list "ui/shape") (list "ui/ops") (list "ui/widgets") (list "role-colours") (list "widget-repairs") (list "tasks") (list "tracker"))))
  :nodes #'neomoon-transcript--nodes
  :draw #'neomoon-transcript--draw
  :keys (define-keymap "TAB" #'neomoon-transcript-tab "<backtab>" #'neomoon-transcript-button-previous
                       "z a" #'neomoon-transcript-fold "C-<tab>" #'neomoon-transcript-fold-all "^" #'neomoon-transcript-fold-parent
                       "M-n" #'neomoon-view-node-next "M-p" #'neomoon-view-node-prev
                       "RET" #'neomoon-transcript-modal-enter "<" #'neomoon-transcript-more
                       "] ]" #'neomoon-view-node-next "[ [" #'neomoon-view-node-prev
                       "g g" #'neomoon-transcript-top "G" #'neomoon-transcript-bottom
                       "] u" #'neomoon-transcript-unread-step "[ u" (lambda () (interactive) (neomoon-transcript-unread-step -1))
                       "g u" #'neomoon-transcript-unread-next "g U" #'neomoon-transcript-unread-clear "C-c C-k" #'neomoon-transcript-cancel "C-c u" #'neomoon-transcript-uncancel)
  :anchor "rule"
  :args (lambda () (cl-loop for k in (neomoon-state-keys)
                            when (string-prefix-p "session/" k) collect (substring k 8))))

;; evil's motion state owns the ] and [ prefixes (]] is a section motion), gg and G, so
;; evil gets the keys as bindings of its states on the same map.
(declare-function evil-define-key* "evil-core")
(with-eval-after-load 'evil
  (evil-define-key* '(normal motion) (neomoon-view-keymap 'transcript)
    "]]" #'neomoon-view-node-next "[[" #'neomoon-view-node-prev "gg" #'neomoon-transcript-top "G" #'neomoon-transcript-bottom
    "]u" #'neomoon-transcript-unread-step "[u" (lambda () (interactive) (neomoon-transcript-unread-step -1))
    "gu" #'neomoon-transcript-unread-next "gU" #'neomoon-transcript-unread-clear
    (kbd "TAB") #'neomoon-transcript-tab (kbd "<backtab>") #'neomoon-transcript-button-previous
    "za" #'neomoon-transcript-fold (kbd "<C-tab>") #'neomoon-transcript-fold-all "^" #'neomoon-transcript-fold-parent
    "n" #'neomoon-transcript-command-next "p" #'neomoon-transcript-command-previous
    (kbd "M-n") #'neomoon-view-node-next (kbd "M-p") #'neomoon-view-node-prev
    "x" #'neomoon-transcript-cancel "dd" #'neomoon-transcript-cancel "u" #'neomoon-transcript-uncancel))

(defun neomoon-transcript--look ()
  "Make this view's buffer look and scroll like a transcript.
No mode line; its tints and rules reach the window's edges."
  (let ((fringe (if (eq neomoon-region-shape 'narrow) 0 1)))   ; without one Neomacs puts a `\\' on wrapped rows
    ;; no `scroll-margin', here or anywhere: see `neomoon-scroll-margin' (12-13)
    (setq-local mode-line-format nil left-margin-width 0 right-margin-width 0 left-fringe-width fringe right-fringe-width fringe word-wrap t truncate-lines nil
                fringe-indicator-alist (cons '(continuation nil nil) fringe-indicator-alist)) ; no wrap arrows (12-13)
    (add-hook 'neomoon-scroll-functions #'neomoon-transcript--scrolled nil t)
    ;; Neomacs scrolls natively only with this hook empty; evil's jump list and the pointer fix
    ;; are not needed to read (12-17)
    (setq-local pre-command-hook nil)
    (dolist (w (get-buffer-window-list nil nil t)) (set-window-margins w 0 0) (set-window-fringes w fringe fringe))))

(defun neomoon-transcript-open (role)
  "The buffer showing ROLE's transcript.
Point is at the middle when it is at the start, as in a new one."
  (let ((buf (neomoon-view-open 'transcript role)))
    (with-current-buffer buf
      (neomoon-transcript--look)
      (add-to-invisibility-spec 'neomoon-transcript-fold)
      (add-hook 'post-command-hook #'neomoon-transcript--read nil t)
      (add-hook 'post-command-hook #'neomoon-transcript--cross nil t)
      (add-hook 'post-command-hook #'neomoon-transcript--leave nil t)
      (add-hook 'window-buffer-change-functions #'neomoon-transcript--shown nil t)
      (when (bobp) (goto-char (neomoon-transcript--middle)))
      (neomoon-transcript--judge)
      (add-hook 'after-make-frame-functions #'neomoon-transcript-icons-look))
    buf))

(defun neomoon-transcript--judge ()
  "From now on judge the replies that come into this view."
  (unless neomoon-transcript--judgements (mapc #'neomoon-transcript--arrivals (neomoon-transcript--talks)))
  (add-hook 'neomoon-state-flush-hook #'neomoon-transcript--arrived 50))   ; after the views drew

(neomoon-api-define "transcript refresh" "Draw a transcript buffer again from nothing (the first one, or BUFFER)."
    ((buffer string) (turns int))
  (ignore turns)
  (let ((buf (or (and buffer (get-buffer buffer))
                 (seq-find (lambda (b) (string-prefix-p "*nm:transcript" (buffer-name b))) (neomoon-view-buffers))
                 (neomoon-api-fail 'invalid "no transcript"))))
    (with-current-buffer buf (neomoon-view-clear))
    (buffer-name buf)))


;;;; Catch-up
;; The unread replies of a session, one a screen.

(defvar neomoon-roles)

(defvar neomoon-transcript--texts nil
  "Per role (ROLE OLDER BLOCKS . TEXTS): its text blocks, kept while its
lists are the same.  A delta builds new lists (core's `neomoon-state--put'),
so `eq' says nothing changed.")

(defun neomoon-transcript--catchup-texts (role)
  "The text blocks of ROLE's session, earlier epochs too, oldest first.
Filtered again only when the session's blocks changed: the role tabs ask
every flush."
  (let* ((key (concat "session/" role)) (older (neomoon-get key 'older)) (blocks (neomoon-get key 'blocks))
         (memo (assoc role neomoon-transcript--texts)))
    (if (and memo (eq (nth 1 memo) older) (eq (nth 2 memo) blocks)) (nthcdr 3 memo)
      (let ((texts (seq-filter (lambda (b) (and (equal (alist-get 'type b) "text") (not (alist-get 'agent b))))
                               (neomoon-transcript--held key))))
        (setq neomoon-transcript--texts (cons (cl-list* role older blocks texts)
                                         (assoc-delete-all role neomoon-transcript--texts)))
        texts))))

(defun neomoon-transcript--catchup-marker (role)
  "The id of the newest reply of ROLE that was read, on any screen, or nil."
  (neomoon-shim-read-mark role))

(defun neomoon-transcript--catchup-mark (role &optional id)
  "Move the read mark of ROLE forward to the reply ID, default its newest.
Never back: an ID not after the mark changes nothing, so a caller with a stale
view (drawn before the mark moved) cannot unread a reply.
Nor does one not held."
  (let* ((ids (mapcar (lambda (b) (alist-get 'id b)) (neomoon-transcript--catchup-texts role)))
         (id (or id (car (last ids)))) (at (cl-position id ids :test #'equal)))
    (when (and at (> at (or (cl-position (neomoon-transcript--catchup-marker role) ids :test #'equal) -1)))
      (neomoon-shim-read role id))))

(defvar neomoon-transcript--unreads nil
  "Per role (ROLE TEXTS MARKER . UNREAD).
It is kept while its texts and its mark are the same.")

(defun neomoon-transcript-catchup-unread (role)
  "The unread replies of ROLE, oldest first; none unmarked."
  (when-let* ((marker (neomoon-transcript--catchup-marker role)))
    (let ((texts (neomoon-transcript--catchup-texts role)) (memo (cdr (assoc role neomoon-transcript--unreads))))
      (if (and memo (eq texts (car memo)) (equal marker (cadr memo))) (cddr memo)
        (let ((unread (neomoon-transcript--new texts marker)))
          (setf (alist-get role neomoon-transcript--unreads nil nil #'equal) (cl-list* texts marker unread))
          unread)))))

(defun neomoon-transcript-catchup-count (role)
  "How many replies of ROLE are unread."
  (length (neomoon-transcript-catchup-unread role)))

(defun neomoon-transcript-catchup-open (role)
  "Start reading the unread replies of ROLE from the first, in the main region."
  (neomoon-ui-set "catchup" `((role . ,role) (index . 0)
                         (ids . ,(mapcar (lambda (b) (alist-get 'id b)) (neomoon-transcript-catchup-unread role)))))
  (neomoon-region-pin 'main 'catchup role)
  (neomoon-region-show 'main))

(defun neomoon-transcript-catchup-step (delta)
  "Show the reply DELTA places on; say so at either end."
  (let* ((doc (neomoon-get "ui/catchup")) (j (+ (alist-get 'index doc) delta)))
    (cond ((< j 0) (message "This is the first one"))
          ((>= j (length (alist-get 'ids doc))) (message "That is the last one"))
          (t (neomoon-ui-set "catchup" (cons (cons 'index j) (assq-delete-all 'index (copy-alist doc))))))))

(defun neomoon-transcript-catchup-done ()
  "Mark everything read up to the newest reply and give the main region back."
  (let ((role (neomoon-get "ui/catchup" 'role)))
    (when role (neomoon-transcript--catchup-mark role))
    (neomoon-ui-set "catchup" nil)
    (neomoon-region-pin 'main nil)))

(defun neomoon-transcript-catchup-swipe (direction)
  "Step for a swipe DIRECTION, `left' or `right'.
Left past the last reply is Done."
  (let ((doc (neomoon-get "ui/catchup")))
    (cond ((null doc))
          ((eq direction 'right) (neomoon-transcript-catchup-step -1))
          ((>= (1+ (alist-get 'index doc)) (length (alist-get 'ids doc)))
           (neomoon-transcript-catchup-done))
          (t (neomoon-transcript-catchup-step 1)))))

(defun neomoon-transcript--catchup-nodes (role)
  "The controls, the reply being read, the controls again."
  (let* ((doc (neomoon-get "ui/catchup")) (ids (alist-get 'ids doc)) (i (or (alist-get 'index doc) 0))
         (block (seq-find (lambda (b) (equal (alist-get 'id b) (nth i ids)))
                          (neomoon-transcript--catchup-texts role))))
    (if (null ids) (list (cons "none" '(none)))
      (list (cons "top" (list 'bar i (length ids)))
            (cons "reply" (list 'reply block))
            (cons "bottom" (list 'bar i (length ids)))))))

(defun neomoon-transcript--catchup-draw (data role)
  "The text of the node DATA of ROLE's catch-up."
  (pcase data
    ('(none) (concat (propertize "Nothing new to catch up on.\n\n" 'face 'neomoon-time)
                     (neomoon-widget-button "Back" 'primary #'neomoon-transcript-catchup-done) "\n"))
    (`(bar ,i ,n)
     (let ((more (< (1+ i) n)))
       (concat (neomoon-widget-button "Prev" 'secondary (lambda () (neomoon-transcript-catchup-step -1)))
               (propertize (format "  %d of %d  " (1+ i) n) 'face 'neomoon-title)
               (neomoon-widget-button "Next" (if more 'primary 'secondary) (lambda () (neomoon-transcript-catchup-step 1)))
               "  " (neomoon-widget-button "Done" (if more 'secondary 'primary) #'neomoon-transcript-catchup-done) "\n\n")))
    (`(reply ,block)
     (if block (neomoon-transcript--draw (list 'text block nil nil nil) role)
       (propertize "This reply is no longer held.\n\n" 'face 'neomoon-time)))))

(neomoon-defview catchup
  :reads (lambda (role) (list (list "ui/catchup") (list (concat "session/" role) 'blocks) (list (concat "session/" role) 'older)))
  :nodes #'neomoon-transcript--catchup-nodes
  :draw #'neomoon-transcript--catchup-draw)

(defun neomoon-transcript-catchup-pill ()
  "\"N new\" for the first role with unread replies; not while read or on the phone."
  (let ((role (seq-find (lambda (r) (> (neomoon-transcript-catchup-count r) 0)) neomoon-roles)))
    (and role (not (neomoon-get "ui/catchup")) (not (eq neomoon-region-shape 'narrow))
         (neomoon-region-tap (format " %d new " (neomoon-transcript-catchup-count role))
                        (lambda () (neomoon-transcript-catchup-open role)) 'neomoon-button-on))))

(defun neomoon-transcript-catchup-follow (role)
  "Count the unread replies of ROLE: its first reply that comes sets a mark."
  (when neomoon-transcript-catchup
    (neomoon-subscribe (list (concat "session/" role)) (lambda (_) (neomoon-transcript--first-mark role)))))

(defun neomoon-transcript--catchup-start ()
  "Count every role's unread replies and offer the pill, where catch-up is on."
  (when neomoon-transcript-catchup
    (mapc #'neomoon-transcript-catchup-follow neomoon-roles)
    (neomoon-region-strip-add #'neomoon-transcript-catchup-pill)))


;;;; Modal
;; Leave, enter, search and select in a transcript.

(declare-function evil-define-key* "evil-core")

(defun neomoon-transcript--modal-fold-at ()
  "The fold key of the row at point, a symbol, or nil."
  (let ((id (neomoon-transcript--row)))
    (or (get-text-property (neomoon-transcript--here) 'neomoon-fold)
        (and id (not (neomoon-transcript--more-p id)) (intern id)))))

(defun neomoon-transcript--modal-node-start ()
  "Where the node at point starts, or nil."
  (let ((id (neomoon-transcript--row))) (and id (neomoon-view-pos id))))

(defun neomoon-transcript-modal-leave ()
  "Drop the region, else fold the open row, else go to its node's start.
Already there, or off any node, it does nothing: ESC at rest is not an error."
  (interactive)
  (let ((fold (neomoon-transcript--modal-fold-at)) (start (neomoon-transcript--modal-node-start)))
    (cond ((region-active-p) (deactivate-mark))
          ((and fold (alist-get fold (neomoon-get "ui/folds")))
           (neomoon-transcript-fold)
           (when start (goto-char start)))
          ((and start (/= start (point))) (goto-char start)))))

(defun neomoon-transcript--modal-repeat (forward)
  "Go to the next match of the last search, FORWARD or back."
  (let* ((rx (and isearch-regexp regexp-search-ring t))
         (query (or (car (if rx regexp-search-ring search-ring))
                    (user-error "No search yet")))
         (case-fold-search t)
         (from (point)))
    (if forward
        (progn
          (when (< (point) (point-max)) (forward-char))
          (unless (if rx (re-search-forward query nil t) (search-forward query nil t))
            (goto-char from) (user-error "No more \"%s\"" query))
          (goto-char (match-beginning 0)))
      (unless (if rx (re-search-backward query nil t) (search-backward query nil t))
        (goto-char from) (user-error "No more \"%s\"" query)))))

(defun neomoon-transcript-modal-search-next ()
  "Go to the next match of the last search, the way that search went."
  (interactive)
  (neomoon-transcript--modal-repeat isearch-forward))

(defun neomoon-transcript-modal-search-previous ()
  "Go to the next match of the last search, against the way it went."
  (interactive)
  (neomoon-transcript--modal-repeat (not isearch-forward)))

(defun neomoon-transcript-modal-select ()
  "Start a selection at point: the region, by character."
  (interactive)
  (push-mark (point) t t))

(defun neomoon-transcript-modal-select-line ()
  "Select the line at point; moving extends the region."
  (interactive)
  (push-mark (line-beginning-position) t t)
  (goto-char (line-end-position)))

(defun neomoon-transcript-modal-copy ()
  "Copy the region and drop it."
  (interactive)
  (unless (region-active-p) (user-error "No selection"))
  (kill-ring-save (region-beginning) (region-end))
  (message "Copied"))

(defun neomoon-transcript--modal-prompt-p ()
  "Whether the node at point is a message the user wrote."
  (eq (car (neomoon-transcript--data (neomoon-transcript--row))) 'user))

(defun neomoon-transcript-modal-next-prompt (&optional count)
  "Go to the start of the user's next own message, COUNT times (back if < 0)."
  (interactive "p")
  (let* ((n (or count 1)) (dir (if (> n 0) 1 -1)) (start (point)))
    (dotimes (_ (abs n))
      (let ((from (point)) (last -1))
        (while (and (/= (point) last) (progn (setq last (point)) t)
                    (progn (neomoon-view-node-next dir) (/= (point) last))
                    (not (neomoon-transcript--modal-prompt-p))))
        (unless (and (/= (point) from) (neomoon-transcript--modal-prompt-p))
          (goto-char start)
          (user-error "No more messages"))))))

(defun neomoon-transcript-modal-previous-prompt (&optional count)
  "Go to the start of the user's previous own message, COUNT times."
  (interactive "p")
  (neomoon-transcript-modal-next-prompt (- (or count 1))))

(defun neomoon-transcript--modal-keys (&rest _)
  "Bind the keys of the transcript view: leave, enter, search, select, copy."
  (let ((map (neomoon-view-keymap 'transcript)))
    (keymap-set map "M-j" #'neomoon-transcript-modal-next-prompt)
    (keymap-set map "M-k" #'neomoon-transcript-modal-previous-prompt)
    (keymap-set map "<escape>" #'neomoon-transcript-modal-leave)
    (keymap-set map "RET" #'neomoon-transcript-modal-enter)
    (keymap-set map "/" #'isearch-backward)   ; up through the chat: point is mostly at its end
    (keymap-set map "?" #'isearch-forward)
    (keymap-set map "n" #'neomoon-transcript-command-next)
    (keymap-set map "p" #'neomoon-transcript-command-previous)
    (keymap-set map "N" #'neomoon-transcript-modal-search-previous)
    (keymap-set map "v" #'neomoon-transcript-modal-select)
    (keymap-set map "V" #'neomoon-transcript-modal-select-line)
    (keymap-set map "y" #'neomoon-transcript-modal-copy)
    (with-eval-after-load 'evil
      (evil-define-key* '(normal motion) map
        "/" 'evil-search-backward "?" 'evil-search-forward
        [escape] #'neomoon-transcript-modal-leave (kbd "RET") #'neomoon-transcript-modal-enter))))


;;;; Search
;; Search a session's blocks and go to the hit; find a past session.

(defun neomoon-transcript--search-strings (value)
  "Every string inside VALUE, a decoded JSON value."
  (cond ((stringp value) (list value))
        ((consp value) (append (neomoon-transcript--search-strings (car value)) (neomoon-transcript--search-strings (cdr value))))))

(defun neomoon-transcript--search-snippet (text query)
  "The words of TEXT around its first match of QUERY, on one line; nil without one."
  (let ((at (string-search (downcase query) (downcase text))))
    (and at (replace-regexp-in-string
             "[ \t\n]+" " "
             (concat (and (> at 30) "…") (substring text (max 0 (- at 30)) at)
                     (propertize (substring text at (+ at (length query))) 'face 'neomoon-bold)
                     (substring text (+ at (length query)) (min (length text) (+ at (length query) 50))))))))

(defun neomoon-transcript--search-blocks (role)
  "The blocks held of ROLE's session, oldest first, subagents' left out.
So are dividers and blocks of a kind this editor does not know.
Each is a plist: :key (the node of the transcript), :fold (the tool row to
open, or nil), :who, :time, :strings (its texts), :size (the characters of a
result held only in part) and :after (how many come after it)."
  (let* ((key (concat "session/" role)) (blocks (neomoon-transcript--held key))
         (started (mapcar (lambda (turn) (cons (alist-get 'id turn) (alist-get 'started turn)))
                          (neomoon-get key 'turns)))
         (owner (make-hash-table :test #'equal)) (after (length blocks)) found)
    (maphash (lambda (tool result) (puthash (alist-get 'id result) tool owner))
             (neomoon-transcript-pairs blocks (neomoon-get key 'agents)))
    (dolist (b blocks)
      (cl-decf after)
      (let* ((type (alist-get 'type b)) (id (alist-get 'id b)) (tool (gethash id owner))
             (node (or tool id)))
        (when (and (not (alist-get 'agent b))
                   (member type '("user" "text" "peer" "thinking" "tool_use" "tool_result" "note")))
          (push (list :key node :fold (and (or tool (equal type "tool_use")) node) :after after :size (alist-get 'size b)
                      :time (alist-get (alist-get 'turn b) started nil nil #'equal)
                      :strings (cons (or (alist-get 'text b) "") (neomoon-transcript--search-strings (alist-get 'input b)))
                      :who (pcase type
                             ("user" "You") ("text" (neomoon-role-name role)) ("peer" (neomoon-role-name (alist-get 'from (neomoon-transcript--peer b))))
                             ("tool_use" (neomoon-transcript-tools-label (or (alist-get 'tool b) "tool")))
                             ("tool_result" (if tool "result" "note")) (_ "note")))
                found))))
    (nreverse found)))

(defun neomoon-transcript-search-hits (role query)
  "The blocks of `neomoon-transcript--search-blocks' that hold QUERY, one per node.
Each has its :snippet around the match."
  (let (hits)
    (unless (string-empty-p query)
      (dolist (b (neomoon-transcript--search-blocks role))
        (when-let* (((not (equal (plist-get b :key) (plist-get (car hits) :key))))
                    (snippet (seq-some (lambda (s) (neomoon-transcript--search-snippet s query)) (plist-get b :strings))))
          (push (append (list :snippet snippet) b) hits))))
    (nreverse hits)))

(defun neomoon-transcript-search-show (role hit query)
  "Show HIT of the search hits for QUERY in ROLE's transcript, point on it."
  (pop-to-buffer (neomoon-transcript-open role))
  (setq neomoon-transcript-limit (max (or neomoon-transcript-limit neomoon-transcript-viewport)
                                  (1+ (plist-get hit :after))))
  (neomoon-view-render)
  (when-let* ((fold (plist-get hit :fold))) (neomoon-transcript-fold-set (list (intern fold)) t))
  (goto-char (or (neomoon-view-pos (plist-get hit :key)) (user-error "That block is not drawn")))
  (let ((case-fold-search t)
        (end (or (next-single-property-change (point) 'neomoon-node) (point-max))))
    (when (search-forward query end t) (goto-char (match-beginning 0)))))

(defun neomoon-transcript--search-line (hit n)
  "The line that offers HIT, the Nth, for choosing."
  (format "%3d  %s  %-10s %s" n
          (if (plist-get hit :time) (format-time-string "%H:%M" (plist-get hit :time)) "     ")
          (plist-get hit :who) (plist-get hit :snippet)))

(defun neomoon-transcript--search-role ()
  "The role of this transcript, else the focused one, else the first."
  (or (and (derived-mode-p 'neomoon-view-mode) (eq (neomoon-view-name) 'transcript)
           neomoon-view-arg)
      (neomoon-get "ui/focus" 'role) (car (neomoon-view-args 'transcript))
      (user-error "No session to search")))

(defun neomoon-transcript-search (query)
  "Search the session of this transcript (else the focused role) for QUERY.
One hit is shown at once; more are offered in order, oldest first."
  (interactive (list (read-string "Search the transcript: ")))
  (let* ((role (neomoon-transcript--search-role))
         (hits (neomoon-transcript-search-hits role query))
         (lines (let ((n 0)) (mapcar (lambda (h) (cons (neomoon-transcript--search-line h (cl-incf n)) h)) hits))))
    (cond ((null hits) (message "No match for %s" query))
          ((null (cdr hits)) (neomoon-transcript-search-show role (car hits) query))
          (t (let ((pick (completing-read
                          (format "%d matches: " (length hits))
                          (lambda (string pred action)
                            (if (eq action 'metadata) '(metadata (display-sort-function . identity))
                              (complete-with-action action lines string pred)))
                          nil t)))
               (neomoon-transcript-search-show role (cdr (assoc pick lines)) query))))))

;; Every line at once, narrowed as one types (the user, 12-26: ripgrep for transcripts)

(defun neomoon-transcript--rg-lines (roles)
  "The lines of the transcripts of ROLES, (LINE ROLE BLOCK TEXT), newest first.
LINE names the role when there are several; its number keeps equal ones apart."
  (let ((n 0) lines)
    (dolist (role roles)
      (let ((name (and (cdr roles) (propertize (format "%-9s " (neomoon-role-name role)) 'face 'neomoon-bold))))
        (dolist (b (neomoon-transcript--search-blocks role))
          (dolist (s (plist-get b :strings))
            (dolist (text (split-string s "\n" t "[ \t\r]+"))
              (push (list (concat (propertize (format "%5d " (cl-incf n)) 'face 'neomoon-time) name
                                  (propertize (format "%s %-8s " (if (plist-get b :time) (format-time-string "%H:%M" (plist-get b :time)) "     ")
                                                      (plist-get b :who))
                                              'face 'neomoon-time)
                                  (truncate-string-to-width text 300))
                          role b text)
                    lines))))))
    (if (cdr roles) (seq-sort-by (lambda (l) (or (plist-get (nth 2 l) :time) 0)) #'> lines) lines)))

(defun neomoon-transcript--rg-needle (text)
  "The longest piece of TEXT without Markdown's marks, which are not drawn."
  (car (seq-sort-by #'length #'> (split-string text "[]*_`|<>()#[]+" t "[ \t]+"))))

(defun neomoon-transcript--rg (prompt roles)
  "Ask with PROMPT for a line of the transcripts of ROLES and go to it."
  (let* ((lines (or (neomoon-transcript--rg-lines roles) (user-error "No text to search")))
         ;; the editor holds the last turns of a session and those fetched since
         (cut (seq-some (lambda (r) (neomoon-shim-earlier-id (concat "session/" r))) roles))
         (pick (completing-read (format "%s%s: " prompt (if cut " (older turns are not loaded)" ""))
                                (lambda (string pred action)
                                  (if (eq action 'metadata) '(metadata (display-sort-function . identity) (cycle-sort-function . identity))
                                    (complete-with-action action lines string pred)))
                                nil t)))
    (pcase-let ((`(,role ,block ,text) (cdr (assoc pick lines))))
      (unless role (user-error "No line chosen"))
      (neomoon-focus-set role)
      (neomoon-transcript-search-show role block (or (neomoon-transcript--rg-needle text) text)))))

(defun neomoon-transcript-rg ()
  "Go to a line of this transcript, narrowed as you type."
  (interactive)
  (let ((role (neomoon-transcript--search-role)))
    (neomoon-transcript--rg (format "%s's transcript" (neomoon-role-name role)) (list role))))

(declare-function neomoon-board-session-roles "neomoon-board")
(defun neomoon-transcript-rg-all ()
  "Go to a line of any tab's transcript, narrowed as you type."
  (interactive)
  (neomoon-transcript--rg "All transcripts" (neomoon-board-session-roles)))

;; Past sessions

(defun neomoon-transcript-search-sessions-fetch (role)
  "Ask ROLE's owner for its list of past sessions, into sessions/ROLE.
The link is closed again when the list is here.  An owner that serves
none, or one that does not answer in two seconds, is an error that says so."
  (let ((socket (neomoon-sessions-socket role)))
    (unless (neomoon-can 'files)
      (user-error "Past sessions are not available %s: the gateway does not relay them"
                  (neomoon-transport-where)))
    (unless (file-exists-p socket)
      (user-error "The owner of %s serves no list of past sessions" role))
    (unless (neomoon-source-fetch (concat "sessions/" role) socket)
      (user-error "The owner of %s did not answer with its past sessions" role))))

(defun neomoon-transcript--search-session-line (s)
  "The line that offers the session S: its last change, size, title and id."
  (let ((ended (alist-get 'ended s)) (bytes (or (alist-get 'bytes s) 0)))
    (format "%s  %6.1f MB  %s%s  %s"
            (if ended (format-time-string "%F %R" ended) "                ")
            (/ bytes 1048576.0) (if (eq (alist-get 'current s) t) "(current) " "")
            (let ((title (or (alist-get 'title s) "")))
              (if (string-empty-p title) "(no words of yours)" title))
            (substring (alist-get 'id s) 0 (min 8 (length (alist-get 'id s)))))))

(defun neomoon-transcript-search-sessions-hits (role query)
  "The sessions of sessions/ROLE whose line holds QUERY, newest first.
Each is (LINE . SESSION); an empty QUERY gives them all."
  (let ((sessions (mapcar #'cdr (neomoon-get (concat "sessions/" role) 'sessions))))
    (cl-loop for s in (sort sessions (lambda (a b) (> (or (alist-get 'ended a) 0)
                                                      (or (alist-get 'ended b) 0))))
             for line = (neomoon-transcript--search-session-line s)
             when (string-search (downcase query) (downcase (concat line " " (alist-get 'id s))))
             collect (cons line s))))

(defun neomoon-transcript-search-sessions (query)
  "Search the past sessions of this transcript's role for QUERY.
QUERY is matched against each session's first words, date and id; an empty
one lists them all.  The id of the chosen session goes to the kill ring."
  (interactive (list (read-string "Search past sessions (empty: all): ")))
  (let ((role (neomoon-transcript--search-role)))
    (neomoon-transcript-search-sessions-fetch role)
    (let* ((hits (neomoon-transcript-search-sessions-hits role query))
           (pick (cond ((null hits) nil)
                       ((null (cdr hits)) (car hits))
                       (t (assoc (completing-read
                                  (format "%d sessions: " (length hits))
                                  (lambda (string pred action)
                                    (if (eq action 'metadata)
                                        '(metadata (display-sort-function . identity))
                                      (complete-with-action action hits string pred)))
                                  nil t)
                                 hits)))))
      (if (null pick) (message "No past session of %s matches %s" role query)
        (kill-new (alist-get 'id (cdr pick)))
        (message "%s (id copied)" (car pick))))))

(defun neomoon-transcript--search-keys (&rest _)
  "Bind s and S in the transcript view to the searches."
  (keymap-set (neomoon-view-keymap 'transcript) "s" #'neomoon-transcript-search)
  (keymap-set (neomoon-view-keymap 'transcript) "S" #'neomoon-transcript-search-sessions))


;;;; Marks
;; The effects of a transcript: core's marks, bound to the view.

(defvar neomoon-transcript--asked (make-hash-table :test #'equal) "Open permission asks last seen, by role.")

;; What a command goes through when its text is complete.  The frame has the new layout already; the
;; shader starts it without colour, as it was written, and lets the colour in.
(neomoon-fx-defkind 'settle "    w = 0.0;
    if (x >= 0.0 && x < 1.0) {
      let e = 1.0 - (1.0 - x) * (1.0 - x);
      let r = (1.0 - e) * 3.0 * s;
      let o = p + vec2<f32>((1.0 - e) * 10.0 * s, 0.0);
      px = (shot(o) * 2.0 + shot(o + vec2<f32>(r, 0.0)) + shot(o - vec2<f32>(r, 0.0)) + shot(o + vec2<f32>(0.0, r)) + shot(o - vec2<f32>(0.0, r))) / 6.0;
      px = mix(grey(px), px, e);
    }\n")

(defun neomoon-transcript--fx (buf)
  "The marks a transcript wants: a caret on the reply being written and an LED
on its head (accent running, warn asked, bad link down).
A delta glows the node it grew; a new ask pulses the head."
  (let* ((role neomoon-view-arg) (key (concat "session/" role)) (blocks (neomoon-get key 'blocks))
         (state (neomoon-get key 'session 'state)) (link (alist-get 'state (neomoon-get (concat "ui/shim/" role))))
         (asked (cl-count "asked" (neomoon-get key 'permissions) :key (lambda (p) (alist-get 'state p)) :test #'equal))
         (open (and (equal state "running")
                    (cl-find-if (lambda (b) (and (equal (alist-get 'type b) "text") (equal (alist-get 'state b) "open")
                                                 (not (alist-get 'agent b))))
                                blocks :from-end t)))
         (led(cond ((and link (not (member (format "%s" link) '("live" "terminal")))) 'bad) ((> asked 0) 'warn) ((equal state "running") 'accent))))
    (when (and open (member (alist-get 'id open) neomoon-view-drawn))
      (neomoon-fx-mark (list 'ink role) 'glow (list buf (alist-get 'id open) 'node) (neomoon-fx-rgb 'accent) :strength 0.12 :duration 0.8 :restart t))
    (when (> asked (gethash role neomoon-transcript--asked 0))
      (neomoon-fx-mark (list 'ask role) 'pulse (list buf "rule" 'node) (neomoon-fx-rgb 'warn) :duration 1.2))
    (puthash role asked neomoon-transcript--asked)
    (when neomoon-transcript--written
      (maphash (lambda (id at)
                 (when (and (eq at 'complete) (neomoon-view-pos id))
                   (neomoon-fx-mark (list 'neomoon-transcript-effect id) 'settle (list buf id 'node) (neomoon-fx-rgb 'accent)
                                    :duration 0.4 :restart t)
                   (puthash id 'played neomoon-transcript--written)))
               neomoon-transcript--written))
    (append (and open (list (list (list 'caret role) 'caret (alist-get 'id open) 'end (neomoon-fx-rgb 'accent))))
            (and led (list (list (list 'led role) 'led "rule" 'line (neomoon-fx-rgb led)))))))

(neomoon-fx-bind 'transcript #'neomoon-transcript--fx)
(dolist (b (buffer-list)) (when (eq (neomoon-view-name b) 'transcript) (with-current-buffer b (neomoon-transcript-open (car (split-string neomoon-view-arg)))))) ; reload: hooks

;;;; Apps
;; One form per feature; :was is its id before the rename.

(neomoon-app neomoon-transcript
  :offers (neomoon-transcript-tools-input-functions neomoon-transcript-middle-functions neomoon-transcript-input-functions))
(neomoon-app neomoon-transcript-modal :was nm-modal
  :points ((neomoon-setup-hook . neomoon-transcript--modal-keys)))
(neomoon-app neomoon-transcript-search :was nm-search
  :commands ((neomoon-transcript-search "/" "view") (neomoon-transcript-search-sessions "p" "view"))
  :points ((neomoon-setup-hook . neomoon-transcript--search-keys)))
(neomoon-app neomoon-transcript-catchup :was catchup
  :points ((neomoon-start-hook . neomoon-transcript--catchup-start)))
(provide 'neomoon-transcript)
;;; neomoon-transcript.el ends here
