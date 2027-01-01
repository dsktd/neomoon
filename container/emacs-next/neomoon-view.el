;;; neomoon-view.el --- The palette, faces, Markdown text, the render core, widgets and the countdown -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; What goes into a buffer, and nothing that needs a window (that is
;; `neomoon-frame'): the look's palette and every face drawn from it (P12:
;; calm by default), Markdown as display strings, the render core that turns
;; documents into keyed nodes and redraws only the nodes that changed (P1,
;; P9), the widgets (every pressable thing, one click rule, P11) and the
;; countdown, text that counts down to a time.  A face carries no motion:
;; effects are `neomoon-fx' (P8).  Terms: see neomoon.el.


;;;; Structure:

;; Customization, Palette and faces, Layout (the speaker bar and the header
;; line), Text (Markdown), Views (`neomoon-defview'), Widgets and Countdown,
;; each using only what comes before it.  The palette is the desktop
;; facelift's colour for colour; tests/el-next/neomoon-view-test.el fails when
;; the two drift.  A view is a pure function from state paths to keyed nodes;
;; the flush (`neomoon-state-flush-hook') draws the dirty views that are on
;; screen, once, and a draw replaces, inserts or deletes only the nodes that
;; differ, so a streamed delta costs one node.  Views read the replica and
;; never a file.


;;;; Configuration:

;; `neomoon-theme-palette' (the facelift's colours by role), `neomoon-theme-oled'
;; (a pure black ground, on by default on the phone), `neomoon-reduced-motion'
;; (nothing moves: on with $NEOMOON_REDUCED_MOTION), `neomoon-md-emphasis'
;; (a hierarchy by face only, off) and `neomoon-widget-confirm-time' (3 seconds
;; a confirm button stays armed).  The points `neomoon-md-fence-function',
;; `neomoon-md-link-function' and `neomoon-md-image-function' are set by the
;; app that draws that kind of block.


;;;; Usage:

;; (neomoon-defview NAME :reads PATHS :nodes FN :draw FN :keys MAP :args FN :every SECS)
;; defines a view; `neomoon-view-open' shows it in a buffer.  `neomoon-md-render'
;; turns Markdown into one string.  `neomoon-widget-button' makes a pressable
;; string; a click or RET acts only where the text is a widget.

;;; Code:

(require 'cl-lib)
(require 'color)
(require 'subr-x)
(require 'neomoon-core)
(require 'neomoon-link)



;;;; Customization

(defcustom neomoon-reduced-motion (and (getenv "NEOMOON_REDUCED_MOTION") t)
  "Non-nil: nothing moves.  The one switch: no one-shot mark, no wisp.
On by default with $NEOMOON_REDUCED_MOTION set."
  :type 'boolean :group 'neomoon)

(defcustom neomoon-theme-oled nil
  "Non-nil: a pure black ground (#000000) for OLED; the phone sets it.
The old tree's `neomoon-facelift-oled'."
  :type 'boolean :group 'neomoon)

(defcustom neomoon-md-emphasis nil
  "Non-nil gives Markdown the emphasis hierarchy: faces only, the same text."
  :type 'boolean :group 'neomoon)

(defconst neomoon-widget-confirm-time 3 "Seconds a confirm button stays armed.")


;;;; Palette and faces

;; The palette is a customization of its own; every face takes its colours from it at compile time.

(eval-and-compile           ; the faces below take their colours at compile time
  (defcustom neomoon-theme-palette
    '((bg . "#14161a") (surf . "#1f2228") (line . "#2c3038") (text . "#e8eaed") (dim . "#a3a9b3")
      (you . "#d77ae8") (manager . "#4f8dff") (link . "#8ab4f8") (code . "#d6dae0")
      (done . "#8bd49c") (run . "#b9a2f2") (wait . "#d9c56a") (err . "#f4877f"))
    "The colours of the look, by role: the facelift's palette."
    :type '(alist :key-type symbol :value-type color) :group 'neomoon)

  (defconst neomoon-theme--aliases '((accent . manager) (calm . dim) (warn . wait) (bad . err))
    "Roles named by what they mean to an effect, as palette roles.")

  (defun neomoon-theme-color (role)
    "The palette colour of ROLE."
    (alist-get (alist-get role neomoon-theme--aliases role) neomoon-theme-palette)))

(defmacro neomoon-theme--defaces (&rest specs)
  "Define the faces of SPECS, each (NAME DOC . ATTRS); a palette role
symbol as a colour attribute is its colour."
  `(progn
     ,@(mapcar
        (lambda (s)
          (let ((attrs (cl-loop for (k v) on (cddr s) by #'cddr
                                append (list k (if (and (memq k '(:foreground :background))
                                                        (symbolp v))
                                                   (neomoon-theme-color v)
                                                 v)))))
            `(defface ,(car s) '((t ,@attrs)) ,(cadr s) :group 'neomoon)))
        specs)))

(neomoon-theme--defaces
 (neomoon-title "A view's heading line." :inherit bold :foreground dim)
 (neomoon-you "The name of the user's turn." :inherit bold :foreground you :height 0.85)
 (neomoon-name "The name of the assistant's reply." :inherit bold :foreground manager :height 0.85)
 (neomoon-time "Times, counts and statuses." :inherit shadow :height 0.75)
 (neomoon-tool "A tool row." :inherit (shadow fixed-pitch) :height 0.75)
 (neomoon-error "A failure." :foreground err)
 (neomoon-pending "Something sent and not yet acknowledged." :foreground wait)
 (neomoon-note "A note of the session." :inherit (italic shadow))
 (neomoon-code "Code, inline and in fences." :inherit fixed-pitch :background surf :foreground code)
 (neomoon-heading "A Markdown heading." :inherit bold :height 1.1)
 (neomoon-bold "Markdown strong text." :inherit bold)
 (neomoon-italic "Markdown emphasis." :inherit italic)
 (neomoon-quote "A Markdown quote." :inherit (italic shadow))
 (neomoon-link "A link." :foreground link :underline t)
 (neomoon-rule "A horizontal rule." :foreground line)
 (neomoon-table "A table's text; its lines are `neomoon-rule'." :inherit fixed-pitch :foreground text)
 (neomoon-button "A button: roles differ by colour, never by shape." :background line :foreground text :box (:line-width -1))
 (neomoon-hover "Under the mouse: a button or a tab." :background dim :foreground bg)
 (neomoon-button-primary "The one action a view is for: Send, Allow." :inherit neomoon-button :weight bold :foreground manager)
 (neomoon-button-danger "An action that loses something: Deny, Discard." :inherit neomoon-button :foreground err)
 (neomoon-button-on "A choice taken." :inherit neomoon-button :weight bold :underline t)
 (neomoon-button-off "A button that does nothing now." :inherit (neomoon-button shadow))
 (neomoon-status-ok "A finished step." :foreground done)
 (neomoon-status-run "A running step." :foreground run)
 (neomoon-header "A header line's title: its colour is the view's speaker's." :inherit bold :height 1.05))

;; A box's and an overline's colour are not resolved by `neomoon-theme--defaces'
;; (a client updating from an older bundle expands these with its own macro)
(defface neomoon-code-block
  `((t :inherit neomoon-code :extend t :box (:line-width (8 . 4) :color ,(neomoon-theme-color 'surf))))
  "A fenced code block: a card, unlike inline code." :group 'neomoon)


;;;; Layout

;; The speaker bar and the gap before a turn, the header line of a view, the ground and the colour of a role.

;;; Layout: the speaker bar and the gap before a turn

(defun neomoon-theme-bar (colour)
  "The margin of a turn: a 3 pixel bar in COLOUR, then a 10 pixel indent."
  (concat (propertize " " 'display '(space :width (3)) 'face `(:background ,colour))
          (propertize " " 'display '(space :width (10)))))

(defun neomoon-theme-header (title colour &optional note)
  "A header line: the bar in COLOUR, TITLE (or nil) in COLOUR, then NOTE."
  (concat (neomoon-theme-bar colour) (and title (propertize title 'face `(:inherit neomoon-header :foreground ,colour)))
          (and title note "  ") note))

(defun neomoon-role-colour (role)
  "The colour of ROLE (a key): the palette's for the manager, else the
registry's (the document role-colours) fitted to the dark ground as
15% text, else the dim grey."
  (or (and (equal (neomoon-role-key role) "manager") (neomoon-theme-color 'manager))
      (when-let* ((hex (if (neomoon-role-host role)
                           (and-let* ((rgb (alist-get 'colour (neomoon-role-info role)))) (apply #'format "#%02x%02x%02x" rgb))
                         (neomoon-get "role-colours" 'colours (intern role))))
                  (rgb (color-name-to-rgb hex)))
        (apply #'color-rgb-to-hex
               (append (color-blend rgb (color-name-to-rgb (neomoon-theme-color 'text)) 0.85) '(2))))
      (neomoon-theme-color 'dim)))


;;;; Text

;; Markdown as display strings: one propertized string, complete on any Emacs without overlays or timers.

(defvar neomoon-md-fence-function nil
  "A function of (LANG BODY) giving a fenced block's string, or nil.
Nil draws plain code.
The transcript's package sets it: components and widget blocks are drawn there.")

(defun neomoon-md-open-link ()
  "Open the web link at point in the browser; other targets are refused."
  (interactive)
  (let ((url (get-text-property (point) 'neomoon-url)))
    (if (and url (string-match-p "\\`https?://" url))
        (browse-url url)
      (user-error "No web link here"))))

(defvar neomoon-md-link-map
  (define-keymap "<mouse-1>" #'neomoon-md-open-link "RET" #'neomoon-md-open-link)
  "The keymap a link carries, over the view's own RET.")

(defvar neomoon-md-link-function nil
  "A function of (LABEL URL) giving a link's string, or nil.
Nil draws the plain link.
neomoon-transcript sets it: a widget link is drawn there.")

(defvar neomoon-md-image-function nil
  "A function of (CAPTION TARGET) giving an image's string, or nil.
Nil draws the dim line of `neomoon-md-image-line'.
neomoon-transcript sets it: a picture under the root is drawn there.")

(defconst neomoon-md--inline-re
  (concat "!\\[\\([^]\n]*\\)\\](\\([^) \t\n]+\\))\\|"
          "`\\([^`\n]+\\)`\\|\\*\\*\\([^*\n]+\\)\\*\\*\\|\\*\\([^* \n][^*\n]*\\)\\*"
          "\\|\\_<_\\([^_\n]+\\)_\\_>\\|\\[\\([^]\n]+\\)\\](\\([^)\n ]+\\))")
  "Inline spans: an image, code, strong, emphasis twice, and a link.")

(defconst neomoon-md--plain-re
  (concat "\\(\\(?:~\\|\\.\\.?\\)?\\(?:/[[:alnum:]_.+-]+\\)\\{2,\\}/?\\)"
          "\\|\\_<\\([0-9a-f]\\{7,40\\}\\|[0-9]\\{1,2\\}:[0-9]\\{2\\}\\)\\_>")
  "What emphasis finds in plain text: a file path, or a hash or a clock time.")

(defconst neomoon-md--status-faces
  '((?✓ . neomoon-status-ok) (?✅ . neomoon-status-ok) (?✗ . neomoon-error) (?❌ . neomoon-error) (?⚠ . neomoon-pending))
  "The face of a line that opens with each sign, under emphasis.")

(defun neomoon-md-image-line (caption target)
  "The dim line standing for the image CAPTION whose TARGET is not drawn."
  (propertize (if (string-empty-p caption) (format "image not reachable: %s" target)
                (format "%s (image not reachable: %s)" caption target))
              'face 'neomoon-time))

(defconst neomoon-md--url-re "https?://[^][ \t\n<>\"'`*]+"
  "A bare web address in plain text; `neomoon-md--url-end' trims its tail.")

(defun neomoon-md--url-end (text beg end)
  "The end of the address in TEXT from BEG to END.\nNo trailing .,;:!? and no unbalanced close parenthesis."
  (while (and (> end beg)
              (let ((c (aref text (1- end))))
                (or (memq c '(?. ?, ?\; ?: ?! ??))
                    (and (eq c ?\)) (> (cl-count ?\) text :start beg :end end)
                                        (cl-count ?\( text :start beg :end end))))))
    (setq end (1- end)))
  end)

(defun neomoon-md--link (label url)
  "LABEL as the web link to URL."
  (propertize label 'face 'neomoon-link 'neomoon-url url 'help-echo url 'keymap neomoon-md-link-map))

(defun neomoon-md-plain (text)
  "TEXT, which holds no span.
A bare web address is a link, as one in brackets is; under emphasis the
paths, hashes and times of the rest are faced."
  (let ((pos 0) out)
    (while (string-match neomoon-md--url-re text pos)
      (let* ((beg (match-beginning 0)) (end (neomoon-md--url-end text beg (match-end 0))))
        (push (neomoon-md--faced (substring text pos beg)) out)
        (push (neomoon-md--link (substring text beg end) (substring text beg end)) out)
        (setq pos end)))
    (if (not out) (neomoon-md--faced text)
      (apply #'concat (nreverse (cons (neomoon-md--faced (substring text pos)) out))))))

(defun neomoon-md--faced (text)
  "TEXT with its paths, hashes and times faced, under emphasis."
  (if (not neomoon-md-emphasis) text
    (let ((pos 0) (text (copy-sequence text)))
      (while (string-match neomoon-md--plain-re text pos)
        (setq pos (match-end 0))
        (cond ((match-beginning 1) (put-text-property (match-beginning 1) pos 'face 'neomoon-code text))
              ((string-match-p "[0-9]" (match-string 2 text))
               (put-text-property (match-beginning 2) pos 'face 'neomoon-time text))))
      text)))

(defun neomoon-md--status (text)
  "TEXT with its inline spans.
Under emphasis a line that opens with a sign has that sign's face."
  (let ((drawn (neomoon-md--inline text))
        (face (and neomoon-md-emphasis (not (string-empty-p text))
                   (alist-get (aref text 0) neomoon-md--status-faces))))
    (when face (add-face-text-property 0 (length drawn) face t drawn))
    drawn))

(defvar neomoon-md-line nil
  "The whole line whose inline spans are being drawn.
For `neomoon-md-link-function'.")

(defun neomoon-md--inline (text)
  "TEXT with its inline spans as faced text."
  (let ((pos 0) out (neomoon-md-line text))
    (while (string-match neomoon-md--inline-re text pos)
      (let ((caption (match-string 1 text)) (target (match-string 2 text))
            (code (match-string 3 text)) (strong (match-string 4 text))
            (em (or (match-string 5 text) (match-string 6 text)))
            (label (match-string 7 text)) (url (match-string 8 text)) (at (match-beginning 0)) (end (match-end 0)))
        (push (neomoon-md-plain (substring text pos at)) out)
        (push (cond (caption            ; a picture has a line of its own
                     (let ((img (or (and neomoon-md-image-function
                                         (save-match-data (funcall neomoon-md-image-function caption target)))
                                    (neomoon-md-image-line caption target))))
                       (concat (and (> at 0) "\n") img
                               (and (< end (length text))
                                    (not (string-suffix-p "\n" img)) "\n"))))
                    (code (propertize code 'face 'neomoon-code))
                    ((or strong em) (let ((s (neomoon-md-plain (or strong em)))) ; bare address: still a link
                                      (add-face-text-property 0 (length s) (if strong 'neomoon-bold 'neomoon-italic) t s) s))
                    ((and neomoon-md-link-function (save-match-data (funcall neomoon-md-link-function label url))))
                    (t (neomoon-md--link label url)))
              out)
        (setq pos end)))
    (apply #'concat (nreverse (cons (neomoon-md-plain (substring text pos)) out)))))

(defvar neomoon-md-room 78 "The columns a table may use; a view binds what its window has.")

(defun neomoon-md--cells (line)
  "The trimmed cells of the table LINE; a | in backticks or after a \\ is text."
  (let ((line (string-trim line "[ \t]*|?")) (i 0) (from 0) tick cells)
    (while (< i (length line))
      (pcase (aref line i)
        (?\\ (when (eq (and (< (1+ i) (length line)) (aref line (1+ i))) ?|)
               (setq line (concat (substring line 0 i) (substring line (1+ i))))))
        (?` (setq tick (and (not tick) (string-search "`" line (1+ i)))))
        (?| (unless tick (push (substring line from i) cells) (setq from (1+ i)))))
      (setq i (1+ i)))
    (unless (string-blank-p (substring line from)) (push (substring line from) cells))
    (mapcar #'string-trim (nreverse cells))))

(defun neomoon-md--wrap (text width)
  "TEXT as lines of at most WIDTH columns, broken at spaces, else anywhere."
  (let (out)
    (while (> (string-width text) width)
      (let* ((cut (max 1 (length (truncate-string-to-width text width))))
             (at (if (eq (aref text cut) ?\s) cut (cl-position ?\s text :end cut :from-end t)))
             (at (if (and at (> at 0)) at cut)))
        (push (string-trim-right (substring text 0 at)) out)
        (setq text (string-trim-left (substring text at)))))
    (nreverse (cons text out))))

(defun neomoon-md--widths (wants room)
  "The widths of columns that want WANTS columns, ROOM in all.
Narrow ones keep theirs, the wide ones share what is left."
  (let* ((left room) (n (length wants)) (got (make-vector n nil)))
    (cl-loop for (w . i) in (sort (cl-loop for w in wants for i from 0 collect (cons w i)) (lambda (a b) (< (car a) (car b))))
             for more downfrom n
             do (aset got i (min w (max 4 (/ left more)))) (cl-decf left (aref got i)))
    (append got nil)))

(defun neomoon-md--table (lines)
  "The table LINES as aligned rows within `neomoon-md-room'.
The header is strong with a rule under it; a cell too wide wraps in its
column, and then a rule parts all rows."
  (let* ((neomoon-md-emphasis nil)      ; its small times would move the columns
         (rows (cl-remove-if (lambda (c) (cl-every (lambda (x) (string-match-p "\\`:?-+:?\\'" x)) c))
                             (mapcar #'neomoon-md--cells lines)))
         (n (apply #'max 1 (mapcar #'length rows)))
         (rows (cl-loop for r in rows for head = t then nil collect
                        (cl-loop for i below n for c = (neomoon-md--inline (or (nth i r) ""))
                                 do (add-face-text-property 0 (length c) (if head '(neomoon-bold neomoon-table) 'neomoon-table) t c)
                                 collect c)))
         (wants (cl-loop for i below n collect (or (cl-loop for r in rows maximize (string-width (nth i r))) 0)))
         (widths (neomoon-md--widths wants (- neomoon-md-room (* 3 (1- n)))))
         (bar (propertize " │ " 'face '(neomoon-rule neomoon-table)))
         (rule (propertize (mapconcat (lambda (w) (make-string w ?─)) widths "─┼─") 'face '(neomoon-rule neomoon-table)))
         (wrapped (cl-some #'> wants widths)))
    (cl-loop for r in rows for i from 0
             for cells = (cl-mapcar #'neomoon-md--wrap r widths)
             when (or (= i 1) (and wrapped (> i 1))) collect rule
             append (cl-loop for k below (apply #'max (mapcar #'length cells)) collect
                             (mapconcat #'identity
                                        (cl-mapcar (lambda (c w) (let ((l (or (nth k c) "")))
                                                                   (concat l (propertize (make-string (max 0 (- w (string-width l))) ?\s) 'face 'neomoon-table))))
                                                   cells widths)
                                        bar)))))

(defun neomoon-md--line (line)
  "The block-level reading of one LINE that is not in a fence or a table."
  (cond ((string-match "\\`\\(#+\\) +\\(.*\\)" line)
         (let ((level (length (match-string 1 line))))
           (propertize (neomoon-md--inline (match-string 2 line))
                       'face (if (not neomoon-md-emphasis) 'neomoon-heading
                               `(:inherit neomoon-heading :height ,(pcase level (1 1.2) (2 1.1) (_ 1.0)))))))
        ((string-match-p "\\`\\(?:---+\\|\\*\\*\\*+\\|___+\\)[ \t]*\\'" line)
         (propertize (make-string 24 ?─) 'face 'neomoon-rule))
        ((string-match "\\`> ?\\(.*\\)" line)
         (propertize (concat "▎ " (neomoon-md--inline (match-string 1 line))) 'face 'neomoon-quote))
        ((string-match "\\`\\( *\\)[-*+] +\\(.*\\)" line)
         (concat (match-string 1 line) "• " (neomoon-md--status (match-string 2 line))))
        (t (neomoon-md--status line))))

(defun neomoon-md-render (text)
  "TEXT, Markdown, as a propertized string without a final newline."
  (let ((lines (split-string text "\n")) out)
    (while lines
      (let ((line (pop lines)))
        (cond ((string-match "\\`\\([ \t]*\\)```\\([A-Za-z]*\\)\\(?:[ \t]+\\([a-z][a-z-]*\\)\\)?" line)
               ;; ```sh later: a word after the language marks a block not to run now (the user, 12-14);
               ;; the fence functions get "sh later", which no Run on host or Eval takes
               (let* ((indent (length (match-string 1 line))) (intent (match-string 3 line))
                      (lang (concat (match-string 2 line) (and intent " ") intent)) body)
                 (when intent (push (propertize (format "◇ %s · not to run now" intent) 'face '(neomoon-pending bold)) out))
                 (while (and lines (not (string-match-p "\\`[ \t]*```" (car lines))))
                   (push (replace-regexp-in-string (format "\\`[ \t]\\{0,%d\\}" indent) "" (pop lines)) body))
                 (setq body (nreverse body))
                 ;; A fence still streaming has no closing line: shown as code until it does
                 (let ((drawn (and (pop lines) neomoon-md-fence-function
                                   (funcall neomoon-md-fence-function lang (string-join body "\n")))))
                   (if drawn (push drawn out)
                     (dolist (l body) (push (propertize l 'face 'neomoon-code-block) out))))))
              ((string-match-p "\\`[ \t]*|" line)
               (let (table)
                 (push line table)
                 (while (and lines (string-match-p "\\`[ \t]*|" (car lines))) (push (pop lines) table))
                 (dolist (row (or (neomoon-md--table (setq table (nreverse table))) table)) (push row out)))) ; no rows, a rule alone: as it is
              (t (push (neomoon-md--line line) out)))))
    (string-join (nreverse out) "\n")))


;;;; Views

;; A view is a pure function from state paths to keyed nodes (P1, P9).

(defvar neomoon-view--defs (make-hash-table :test #'eq) "The defined views, by name.")

(defvar neomoon-view--live nil "The view buffers that are open.")

(defvar neomoon-view-drawn nil "The keys of the nodes the last render of a buffer drew.")

(cl-defstruct (neomoon-view--def (:constructor neomoon-view--def-make)) name reads nodes draw keys args)

(defvar-local neomoon-view--at 0 "When this buffer was last drawn, a float time.")

(defvar-local neomoon-view--def nil "The definition this buffer shows.")

(defvar-local neomoon-view-arg nil "The argument this buffer was opened with.")

(defvar-local neomoon-view--cells nil "The nodes on screen, each (KEY DATA SERIAL).")

(defvar-local neomoon-view--dirty nil "Non-nil when a read path changed since the last draw.")

(defvar-local neomoon-view--subs nil "This buffer's subscriptions.")

(defvar-local neomoon-view--serial 0 "The last serial given to a drawn node.")

(defvar-local neomoon-view--starts nil "(TICK . TABLE): node serial starts, valid at buffer tick TICK.")

;; q hides the view's region and gr draws it again, in evil's normal and motion states as without
;; evil.  Evil's own q in normal state records a macro.
(declare-function neomoon-region-hide "neomoon-frame")
(declare-function evil-local-set-key "evil-core")
(declare-function evil-normalize-keymaps "evil-core")
(declare-function evil-set-initial-state "evil-core")

(defun neomoon-view-hide ()
  "Hide the region this view is in, or close its window; the buffer stays."
  (interactive)
  (if (window-parameter nil 'neomoon-region) (neomoon-region-hide) (quit-window)))

(defvar-keymap neomoon-view-mode-map :parent special-mode-map
  :doc "Keys of a view."
  "q" #'neomoon-view-hide "g r" #'revert-buffer)

(defun neomoon-view--evil-keys ()
  "Give this buffer q and gr in evil's normal and motion states."
  (when (bound-and-true-p evil-local-mode)
    (dolist (state '(normal motion))
      (evil-local-set-key state "q" #'neomoon-view-hide)
      (evil-local-set-key state "gr" #'revert-buffer))
    (evil-normalize-keymaps)))

(with-eval-after-load 'evil (evil-set-initial-state 'neomoon-view-mode 'normal))

(define-derived-mode neomoon-view-mode special-mode "nm"
  "Major mode of a view buffer."
  (setq header-line-format '(:eval (neomoon-view-header)))
  (setq-local revert-buffer-function (lambda (&rest _) (neomoon-view-clear))   ; else every file's
              nobreak-char-display nil)   ; those of a button look like its others
  (add-hook 'window-buffer-change-functions #'neomoon-view--shown nil t)
  (add-hook 'kill-buffer-hook #'neomoon-view--kill nil t)
  (buffer-disable-undo))   ; each redraw kept its old text in the undo list: 1.4M intervals in a day

(defun neomoon-view-untitled-p (name arg)
  "Whether another place says what the view NAME of ARG shows."
  (and-let* ((fn (get name 'neomoon-view-untitled))) (funcall fn arg)))

(defun neomoon-view-header ()
  "The header line of a view: its title, in its role's colour when its
argument names a role, else the accent, then a note.  Its symbol's
properties: `neomoon-view-bare-title' (only the role's name); as functions of
the argument, `neomoon-view-untitled' and `neomoon-view-note' (the note)."
  (let* ((name (if neomoon-view--def (symbol-name (neomoon-view--def-name neomoon-view--def)) (buffer-name)))
         (role (and neomoon-view-arg (car (split-string neomoon-view-arg))))
         (role (and role (neomoon-get "roles" (intern role)) role)))
    (neomoon-theme-header (cond ((neomoon-view-untitled-p (intern-soft name) neomoon-view-arg) nil)
                           ((and role (get (intern-soft name) 'neomoon-view-bare-title)) (neomoon-role-name role))
                           (role (format "%s · %s" (capitalize name) (neomoon-role-name role)))
                           (t (capitalize name)))
                     (if role (neomoon-role-colour role) (neomoon-theme-color 'accent))
                     (and-let* ((note (get (intern-soft name) 'neomoon-view-note))) (funcall note neomoon-view-arg)))))

(defun neomoon-view-define (name &rest props)
  "Define the view NAME from the keyword PROPS of `neomoon-defview'."
  ;; :every and :anchor live on the name, not in the struct: a live reload keeps the old structs (12-12)
  (dolist (k '(:every :anchor))
    (put name (intern (concat "neomoon-view-" (substring (symbol-name k) 1))) (plist-get props k)) (cl-remf props k))
  ;; the map stays the one the open buffers have, with the keys other apps put on it
  (when-let* ((keys (plist-get props :keys)) (old (gethash name neomoon-view--defs)) (map (neomoon-view--def-keys old)))
    (setq props (plist-put (copy-sequence props) :keys (neomoon-view--keys-into map keys))))
  (puthash name (apply #'neomoon-view--def-make :name name props) neomoon-view--defs))

(defun neomoon-view--keys-into (map keys)
  "MAP with the bindings of the keymap KEYS put into it.
Not into itself: a view can give the same map again, and that can be circular."
  (unless (eq map keys)
    (map-keymap (lambda (event binding)
                  (let ((was (lookup-key map (vector event))))
                    (if (and (keymapp binding) (keymapp was)) (neomoon-view--keys-into was binding)
                      (define-key map (vector event) binding))))
                keys))
  map)

(defun neomoon-view-use-keys ()
  "Give this buffer the keys of its view."
  (use-local-map (make-composed-keymap (delq nil (list (neomoon-view--def-keys neomoon-view--def))) neomoon-view-mode-map))
  (neomoon-view--evil-keys))

(defmacro neomoon-defview (name &rest props)
  "Define the view NAME; PROPS are :reads, :nodes, :draw, :keys, :args, :every,
the least seconds between two draws of a view that changes many times a second
(a change of a ui/ document, the user's own, draws at once), and :anchor, the key
of the node a window that rests on it stays on (default: the end)."
  (declare (indent 1))
  `(neomoon-view-define ',name ,@props))

(defun neomoon-view-names ()
  "The names of the defined views, sorted."
  (sort (hash-table-keys neomoon-view--defs) (lambda (a b) (string< (symbol-name a) (symbol-name b)))))

(defun neomoon-view-args (name)
  "The arguments view NAME can be opened with: its :args, or nil."
  (let ((fn (neomoon-view--def-args (gethash name neomoon-view--defs)))) (and fn (funcall fn))))

(defun neomoon-view-keymap (name)
  "The keymap of view NAME: where an app adds a key on that view's rows."
  (neomoon-view--def-keys (gethash name neomoon-view--defs)))

(defun neomoon-view--skip (cell)
  "Move point past CELL's text at point; an empty node (no serial) has none.
Anything else at point, CELL's text gone or elsewhere, means the buffer is out
of step with its cells (a draw cut short by a quit, 12-13): throw."
  (when-let* ((serial (nth 2 cell)))
    (unless (eq (get-text-property (point) 'neomoon-node) serial) (throw 'neomoon-view-desync t))
    (goto-char (or (next-single-property-change (point) 'neomoon-node) (point-max)))))

(defun neomoon-view--cut (cell)
  "Delete CELL's text at point."
  (let ((beg (point))) (neomoon-view--skip cell) (delete-region beg (point))))

(defun neomoon-view--put (node)
  "Draw NODE, (KEY . DATA), at point; its cell."
  (let ((text (funcall (neomoon-view--def-draw neomoon-view--def) (cdr node) neomoon-view-arg))
        (serial (cl-incf neomoon-view--serial)))
    (setq text (copy-sequence text))
    (add-text-properties 0 (length text) (list 'neomoon-node serial) text)
    (insert text)
    (push (car node) neomoon-view-drawn)
    (list (car node) (cdr node) (and (> (length text) 0) serial))))

(defun neomoon-view--reconcile (new)
  "Make the buffer show the nodes NEW; the cells now on screen."
  (let ((old neomoon-view--cells) cells)
    (goto-char (point-min))
    (dolist (n new)
      (when (and (assoc (car n) old) (not (equal (car n) (car (car old)))))
        (while (not (equal (car (car old)) (car n))) (neomoon-view--cut (pop old))))
      (if (not (equal (car (car old)) (car n)))
          (push (neomoon-view--put n) cells)
        (let ((o (pop old)))
          (if (equal (nth 1 o) (cdr n))
              (progn (neomoon-view--skip o) (push o cells))
            (neomoon-view--cut o)
            (push (neomoon-view--put n) cells)))))
    ;; what is left is the old nodes after the last and any text no cell owns
    (delete-region (point) (point-max))
    (nreverse cells)))

(defun neomoon-view--window-point (window pos)
  "`set-window-point' that moves no other window's point.
Neomacs moves the buffer's point too when WINDOW is the selected one of
another frame: the daemon's first frame, at the anchor, took the user's
along (12-24)."
  (if (eq window (selected-window)) (set-window-point window pos)
    (with-current-buffer (window-buffer window) (save-excursion (set-window-point window pos)))))

(defvar-local neomoon-view-draw-function #'funcall
  "Called with each function that changes this buffer's text to draw it.
A node the user edits in place keeps its undo across a draw by it.")

(defun neomoon-view-render ()
  "Bring this buffer up to date with the replica: draw the nodes that differ.
A window at the anchor (default: the end) stays there while it is on screen;
a scroll, even of pixels, leaves it.  Any other keeps start and point on the
node and offset they were at (or its start), or on the node above when theirs
is gone; a node that is gone and comes back
within a minute (a session filled again) gets back a window not moved since."
  (setq neomoon-view--dirty nil neomoon-view-drawn nil neomoon-view--at (float-time))
  (let* ((new (funcall (neomoon-view--def-nodes neomoon-view--def) neomoon-view-arg))
         (anchor (get (neomoon-view--def-name neomoon-view--def) 'neomoon-view-anchor))
         (at (lambda () (or (and anchor (neomoon-view-pos anchor)) (point-max))))
         (windows (get-buffer-window-list nil nil t))
         (spot (lambda (pos) (and-let* ((k (neomoon-view-key-at pos))) (cons k (- pos (previous-single-property-change (1+ pos) 'neomoon-node nil (point-min)))))))
         (back (lambda (s) (let ((p (and s (neomoon-view-pos (car s))))) (and p (min (point-max) (+ p (cdr s)))))))
         ;; a window follows the anchor while it is wholly on screen, or not yet redisplayed since it followed
         (still (lambda (w) (let ((s (window-parameter w 'neomoon-view-start))) (and (or (null s) (eql s (window-start w))) (zerop (window-vscroll w t))))))
         ;; (TIME LANDED START POINT) of a window whose node went, while it is still where that left it: LANDED
         ;; is (POINT . START), START nil when redisplay had to move it.  zz moves the start alone (12-26)
         (lost (lambda (w) (let ((l (window-parameter w 'neomoon-view-lost)))
                             (and l (< (- (float-time) (car l)) 60) (equal (car (nth 1 l)) (funcall spot (window-point w)))
                                  (or (null (cdr (nth 1 l))) (equal (cdr (nth 1 l)) (funcall spot (window-start w)))) l))))
         (ends (let ((p (funcall at))) (cl-loop for w in windows when (and (not (funcall lost w)) (= (window-point w) p) (or (pos-visible-in-window-p p w) (funcall still w))) collect w)))
         (keep (cl-loop for w in windows unless (memq w ends) collect   ; a cut node or an erase sent a reader to the top (12-13)
                        (cons w (or (cddr (funcall lost w))
                                    (list (funcall spot (window-start w)) (funcall spot (if (= (window-point w) (funcall at)) (window-start w) (window-point w))))))))
         ;; the rows above point, nearest first: one takes it when its own ends.  What follows it may be
         ;; the anchor, and a window there is held there (12-24)
         (above (cl-loop for w in windows for p = (window-point w) when (< p (funcall at)) collect
                         (cons w (cl-loop for c in (cdr (cl-member (neomoon-view-key-at p) (reverse neomoon-view--cells) :key #'car :test #'equal))
                                          when (nth 2 c) collect (car c)))))
         (inhibit-read-only t) (inhibit-modification-hooks t) cells)
    (funcall neomoon-view-draw-function
             (lambda ()
               (save-excursion
                 (setq neomoon-view--cells
                       (if (catch 'neomoon-view-desync (setq cells (neomoon-view--reconcile new)) nil)
                           (progn (erase-buffer) (setq neomoon-view--cells nil neomoon-view-drawn nil)
                                  (neomoon-view--reconcile new))
                         cells)))))
    (setq neomoon-view-drawn (nreverse neomoon-view-drawn))
    (dolist (w ends) (when (window-live-p w)   ; a draw can outlast a window
                       (neomoon-view--window-point w (funcall at)) (set-window-parameter w 'neomoon-view-start (window-start w))))
    (pcase-dolist (`(,w ,s ,p) keep)
      (when (window-live-p w)
        (let ((start (funcall back s)) (point (funcall back p)) (since (car (funcall lost w))))
          (when (and start (/= start (window-start w))) (set-window-start w start t))
          (when-let* ((to (or point (cl-some #'neomoon-view-pos (alist-get w above))))) (neomoon-view--window-point w to))
          (set-window-parameter w 'neomoon-view-lost
                                (and p (not point) (list (or since (float-time))
                                                      (cons (funcall spot (window-point w))
                                                            (and (pos-visible-in-window-p (window-point w) w) (funcall spot (window-start w))))
                                                      s p))))))))

(defun neomoon-view-node-update (key data)
  "Draw node KEY again with DATA, in place and alone.
Each window keeps its point and start, shifted when they follow the node."
  (when-let* ((cell (neomoon-view-cell key)) ((not (equal (nth 1 cell) data))) (beg (neomoon-view-pos key)))
    (let* ((end (next-single-property-change beg 'neomoon-node nil (point-max)))
           (at (cons (point) (mapcan (lambda (w) (list (window-start w) (window-point w))) (get-buffer-window-list nil nil t))))
           (inhibit-read-only t) (inhibit-modification-hooks t) neomoon-view-drawn
           (new (funcall neomoon-view-draw-function
                         (lambda () (save-excursion (goto-char beg) (delete-region beg end) (neomoon-view--put (cons key data))))))
           (to (save-excursion (goto-char beg) (neomoon-view--skip new) (point)))
           (moved (lambda (p) (cond ((< p beg) p) ((< p end) (min p (max beg (1- to)))) (t (+ p (- to end)))))))
      (setcdr cell (cdr new))
      (goto-char (funcall moved (pop at)))
      (dolist (w (get-buffer-window-list nil nil t))
        (set-window-start w (funcall moved (pop at)) t)
        (neomoon-view--window-point w (funcall moved (pop at)))))))

(defun neomoon-view-key-at (&optional pos)
  "The key of the node at POS (default point), or nil."
  (and-let* ((serial (get-text-property (or pos (point)) 'neomoon-node)))   ; no text of a node: not a node that drew nothing
    (car (cl-find serial neomoon-view--cells :key #'caddr))))

(defun neomoon-view-node-next (&optional count)
  "Go to the start of the next node, COUNT times (back when negative)."
  (interactive "p")
  (let ((back (< (or count 1) 0)))
    (dotimes (_ (abs (or count 1)))
      (let ((pos (if back
                     (let ((start (or (previous-single-property-change
                                       (min (1+ (point)) (point-max)) 'neomoon-node)
                                      (point-min))))
                       (and (> start (point-min))
                            (or (previous-single-property-change start 'neomoon-node)
                                (point-min))))
                   (next-single-property-change (point) 'neomoon-node))))
        (when pos (goto-char pos))))))

(defun neomoon-view-node-prev (&optional count)
  "Go to the start of the previous node, COUNT times."
  (interactive "p")
  (neomoon-view-node-next (- (or count 1))))

(defun neomoon-view-pos (key)
  "Where the node KEY starts in this buffer, or nil when it is not drawn."
  (when-let* ((serial (nth 2 (neomoon-view-cell key))))
    (unless (eq (car neomoon-view--starts) (buffer-modified-tick)) ; any edit moves text
      (let ((table (make-hash-table :test #'eq)))
        (cl-loop for pos = (point-min) then (next-single-property-change pos 'neomoon-node nil (point-max))
                 while (< pos (point-max))
                 do (when-let* ((s (get-text-property pos 'neomoon-node))) (puthash s pos table)))
        (setq neomoon-view--starts (cons (buffer-modified-tick) table))))
    (gethash serial (cdr neomoon-view--starts))))

(defun neomoon-view-drawn-at (buf) "When BUF last rendered." (buffer-local-value 'neomoon-view--at buf))

;; The one door to a view buffer's state for other files.
(defun neomoon-view-name (&optional buffer)
  "The name of the view BUFFER (default current) shows, or nil when it shows none."
  (with-current-buffer (or buffer (current-buffer))
    (and neomoon-view--def (neomoon-view--def-name neomoon-view--def))))

(defun neomoon-view-defined-p (name)
  "Non-nil when a view called NAME is defined."
  (and (gethash name neomoon-view--defs) t))

(defun neomoon-view-buffers ()
  "The open view buffers."
  (seq-filter #'buffer-live-p neomoon-view--live))

(defun neomoon-view-cell (key)
  "The cell (KEY DATA SERIAL) of the node KEY in this buffer, or nil."
  (assoc key neomoon-view--cells))

(defun neomoon-view-mark-dirty (&optional buffer)
  "Say that BUFFER (default current) must be drawn again."
  (with-current-buffer (or buffer (current-buffer)) (setq neomoon-view--dirty t)))

(defun neomoon-view--subscribe ()
  "Have this buffer drawn again when what its view reads changes, and only then."
  (mapc #'neomoon-unsubscribe neomoon-view--subs)
  (let ((buf (current-buffer)) (reads (neomoon-view--def-reads neomoon-view--def)))
    (setq neomoon-view--subs
          (mapcar (lambda (p) (neomoon-subscribe p (lambda (_) (when (buffer-live-p buf)
                                                            (with-current-buffer buf
                                                              (setq neomoon-view--dirty (if (string-prefix-p "ui/" (or (car p) "")) 'now
                                                                                      (or neomoon-view--dirty t))))))))
                  (if (functionp reads) (funcall reads neomoon-view-arg) reads)))))

(defun neomoon-view-redefine ()
  "Point every view buffer at the current definition of its view and mark it dirty."
  (dolist (buf (neomoon-view-buffers))
    (with-current-buffer buf
      (when-let* ((def (gethash (neomoon-view-name) neomoon-view--defs)))
        (setq neomoon-view--def def)
        (neomoon-view--subscribe)
        ;; an app that has its own keys here for now gives the view's back itself
        (when (eq (keymap-parent (or (current-local-map) (make-sparse-keymap))) neomoon-view-mode-map) (neomoon-view-use-keys)))
      (setq neomoon-view--dirty t))))

(defun neomoon-view-clear ()
  "Erase this buffer and draw it from nothing."
  (let ((inhibit-read-only t) (inhibit-modification-hooks t))
    (funcall neomoon-view-draw-function (lambda () (erase-buffer) (setq neomoon-view--cells nil) (neomoon-view-render)))))

(defun neomoon-view-redraw-all ()
  "Draw every node of every view again, in place, though its data is the same.
A hidden view is drawn when it is shown; windows keep their places."
  (dolist (buf (neomoon-view-buffers))
    (with-current-buffer buf
      (dolist (c neomoon-view--cells) (setf (nth 1 c) 'neomoon-view-stale))
      (setq neomoon-view--dirty 'now)))
  (neomoon-view-flush))

(defun neomoon-view--render-safe ()
  "Draw this buffer; one that cannot draw is a warning, not a failed flush or open."
  (let ((start (float-time))) (neomoon-guard 'neomoon-view (buffer-name) #'neomoon-view-render)
    (neomoon-sched-note (buffer-name) start)))   ; a stall names the view, not the flush of all

(defun neomoon-view-flush ()
  "Draw every dirty view that is on screen: once per `neomoon-state-flush'."
  (dolist (buf (copy-sequence neomoon-view--live))
    (if (not (buffer-live-p buf)) (setq neomoon-view--live (delq buf neomoon-view--live))
      (with-current-buffer buf
        (when (and neomoon-view--dirty (get-buffer-window buf t))
          ;; a view with :every waits until that has passed, unless the user's own ui/ state changed ('now)
          (if-let* (((not (eq neomoon-view--dirty 'now))) (every (get (neomoon-view--def-name neomoon-view--def) 'neomoon-view-every))
                    (wait (- (+ neomoon-view--at every) (float-time))) ((> wait 0)))
              (neomoon-defer #'neomoon-view-flush wait 'neomoon-view-flush)
            (neomoon-view--render-safe)))))))

(defun neomoon-view--shown (_)
  "Draw a view that changed while hidden, the moment it is shown."
  (when (and neomoon-view--dirty (get-buffer-window (current-buffer) t))
    (neomoon-view--render-safe)))

(defun neomoon-view--kill ()
  "Forget this buffer's subscriptions."
  (mapc #'neomoon-unsubscribe neomoon-view--subs)
  (setq neomoon-view--live (delq (current-buffer) neomoon-view--live)))

(defun neomoon-view-open (name &optional arg)
  "The buffer of view NAME for ARG, subscribed and drawn once when new."
  (let ((def (or (gethash name neomoon-view--defs) (error "No view %s" name)))
        (buf (get-buffer-create (format "*nm:%s%s*" name (if arg (concat " " arg) "")))))
    (with-current-buffer buf
      (unless (derived-mode-p 'neomoon-view-mode)
        (neomoon-view-mode)
        (setq neomoon-view--def def neomoon-view-arg arg)
        (neomoon-view-use-keys)
        (neomoon-view--subscribe)
        (push buf neomoon-view--live)
        (add-hook 'neomoon-state-flush-hook #'neomoon-view-flush)
        (neomoon-view--render-safe)))
    buf))

(neomoon-api-define "view refresh" "Draw the view BUFFER again from nothing (default: the first view open)."
    ((buffer string))
  (let ((buf (if buffer (or (get-buffer buffer) (neomoon-api-fail 'invalid "no buffer %s" buffer))
               (or (car neomoon-view--live) (neomoon-api-fail 'invalid "no view is open")))))
    (with-current-buffer buf (neomoon-view-clear))
    (buffer-name buf)))


;;;; Widgets

;; A button is a string with its action in a property (P11).

(defconst neomoon-widget--faces
  '((primary . neomoon-button-primary) (danger . neomoon-button-danger) (chip . neomoon-button)
    (chip-on . neomoon-button-on) (disabled . neomoon-button-off) (secondary . neomoon-button))
  "The face of each button role.")

(defvar neomoon-widget-map
  (define-keymap "<mouse-1>" #'neomoon-widget-press "RET" #'neomoon-widget-press)
  "The keymap every widget string carries.")

;; A button takes the whole press.  Without this the mouse's down starts evil's drag, which selects at any
;; movement and at a double click, from a place that a redraw meanwhile moved (the user, 12-28).

(defvar neomoon-widget--down nil "(ACTION . POSITION) of the button the mouse went down on.")

(defun neomoon-widget-down (event)
  "Hold the button under EVENT until the mouse is up; nothing is selected."
  (interactive "e")
  (deactivate-mark)
  (mouse-set-point event)
  (let ((from (event-start event)) (map (make-sparse-keymap)))
    (setq neomoon-widget--down (cons (neomoon-widget-at (posn-point from)) from))
    (dolist (key '([mouse-1] [double-mouse-1] [triple-mouse-1] [drag-mouse-1] [double-drag-mouse-1] [triple-drag-mouse-1]))
      (define-key map key #'neomoon-widget-up))
    (set-transient-map map)))

(defun neomoon-widget-up (event)
  "Press the button that is held, unless the mouse left its place by EVENT.
The place is the pixel's: the text under it may have moved since."
  (interactive "e")
  (let* ((from (cdr neomoon-widget--down)) (to (event-end event)) (a (posn-x-y from)) (b (posn-x-y to)))
    (when (and a b (eq (posn-window from) (posn-window to))
               (<= (max (abs (- (car a) (car b))) (abs (- (cdr a) (cdr b)))) double-click-fuzz))
      (with-current-buffer (window-buffer (posn-window from))
        (neomoon-widget-run (car neomoon-widget--down))))))

;; not in the defvar: a reload gives them to the map that drawn buttons hold
(dolist (key '([down-mouse-1] [double-down-mouse-1] [triple-down-mouse-1]))
  (define-key neomoon-widget-map key #'neomoon-widget-down))
(put 'neomoon-widget-down 'ignored-mouse-command t)   ; a finger that starts on a button still scrolls

;; A press that lasted is a selection that went nowhere, not a click (the user, 12-24).  The commands
;; with the property `neomoon-click' press something in the text; a hold button has its own gesture.

(defconst neomoon-click-max-time 0.3
  "Seconds a click on a button or link may last; a longer one only moves point.
nil: every click presses.  A phone's taps always do.")

(defvar neomoon-click--down nil "When mouse-1 went down, in milliseconds of the event clock, or nil.")

(defun neomoon-click-keep ()
  "Before a command: make a slow click on a button or link only move point."
  (when (mouse-event-p last-command-event)
    (let ((time (posn-timestamp (event-end last-command-event))))
      (cond ((memq 'down (event-modifiers last-command-event)) (setq neomoon-click--down time))
            ((and neomoon-click-max-time neomoon-click--down time (symbolp this-command) (get this-command 'neomoon-click)
                  (not (eq (bound-and-true-p neomoon-region-shape) 'narrow))
                  (> (- time neomoon-click--down) (* 1000 neomoon-click-max-time)))
             (setq this-command #'mouse-set-point))))))

(add-hook 'pre-command-hook #'neomoon-click-keep)
(put 'neomoon-widget-press 'neomoon-click t)
(put 'neomoon-widget-up 'neomoon-click t)
(put 'neomoon-md-open-link 'neomoon-click t)

(defvar neomoon-widget-confirm-maps nil
  "Alist of a confirm kind (`hold', `drag') and the keymap of its gesture.")

(defvar neomoon-widget--actions nil "The actions of the widgets that run now: one may wait at a prompt.")

(defun neomoon-widget-at (&optional pos)
  "The action of the widget at POS (default point), or nil."
  (get-text-property (or pos (point)) 'neomoon-widget))

(defun neomoon-widget--arm (action confirm)
  "ACTION, or when CONFIRM a function that runs it on the second press in time."
  (if (not confirm) action
    (let (armed)
      (lambda ()
        (if (and armed (< (- (float-time) armed) neomoon-widget-confirm-time))
            (progn (setq armed nil) (funcall action))
          (setq armed (float-time))
          (message "Press again to confirm"))))))

(defvar neomoon-widget-space ?\u00a0
  "The space in a button: no line wraps at it.  A plain one stayed behind alone.")

(cl-defun neomoon-widget-button (label role action &key help confirm)
  "LABEL as a button of ROLE (a key of `neomoon-widget--faces') running ACTION.
ACTION is a function of no arguments; nil, like the `disabled' role, makes
a button that shows and does nothing.  HELP is its tooltip; CONFIRM makes
the first press only arm it; `hold' or `drag' also asks for that gesture
of the mouse when `neomoon-widget-confirm-maps' has it."
  (let* ((face (or (cdr (assq role neomoon-widget--faces)) 'neomoon-button))
         (text (concat " " label " "))
         (text (if (< (string-width text) 40) (subst-char-in-string ?\s neomoon-widget-space (string-to-multibyte text)) text))
         (live (and action (not (eq role 'disabled))))
         (string (propertize text 'face face)))
    (when live
      (add-text-properties 0 (length string)
                           (list 'neomoon-widget (neomoon-widget--arm action confirm) 'neomoon-widget-act action
                                 'neomoon-widget-confirm confirm
                                 'keymap (or (alist-get confirm neomoon-widget-confirm-maps) neomoon-widget-map)
                                 'mouse-face 'neomoon-hover 'pointer 'hand)
                           string))
    (when help (put-text-property 0 (length string) 'help-echo help string))
    string))

(defconst neomoon-widget-repeat-gap 0.25 "Seconds within which the next press by key is the same key, still held.")

(defvar neomoon-widget--key-time 0 "When a key last pressed a widget, or repeated that.")

(defun neomoon-widget-press (&optional event)
  "Press the widget under the pointer or point; elsewhere only move point.
A key that is held presses once, not at each repeat: RET held on a button sent
six interrupts (12-26)."
  (interactive (list last-nonmenu-event))
  (let* ((posn (and (mouse-event-p event) (event-start event)))
         (window (and posn (posn-window posn)))
         (key (and event (not posn))))
    (unless (and key (eq last-command 'neomoon-widget-press)
                 (< (- (float-time) neomoon-widget--key-time) neomoon-widget-repeat-gap))
      (with-current-buffer (if (window-live-p window) (window-buffer window) (current-buffer))
        (when posn (goto-char (posn-point posn)))
        (neomoon-widget-run (neomoon-widget-at))))
    (when key (setq neomoon-widget--key-time (float-time)))))

(defun neomoon-widget-run (action)
  "Run ACTION, a widget's, unless it runs now; say why it did not or failed."
  (cond ((and action (memq action neomoon-widget--actions)) (message "Already pressed"))
        ((null action) (message "Nothing to press here"))
        (t (let ((neomoon-widget--actions (cons action neomoon-widget--actions)))
             (condition-case err (funcall action)
               (error (display-warning 'neomoon-widget (format "a press failed: %s"
                                                          (error-message-string err))
                                       :error)))))))

(defun neomoon-widget-value (uuid id &optional default)
  "The value of widget ID of message UUID in ui/widgets, or DEFAULT."
  (let ((cell (assoc (cons uuid id) (neomoon-get "ui/widgets"))))
    (if cell (cdr cell) default)))

(defun neomoon-widget-set (uuid id value)
  "Make VALUE the value of widget ID of message UUID."
  (neomoon-ui-set "widgets" (cons (cons (cons uuid id) value)
                             (seq-remove (lambda (c) (equal (car c) (cons uuid id)))
                                         (neomoon-get "ui/widgets")))))

(defun neomoon-widget--settled (rec)
  "Keep the value of an accepted op's `widget', (UUID ID VALUE)."
  (pcase (alist-get 'widget rec) (`(,uuid ,id ,value) (neomoon-widget-set uuid id value))))

(add-hook 'neomoon-op-settled-functions #'neomoon-widget--settled)

(defvar neomoon-widget-context nil
  "(ROLE . UUID) of the message being drawn, bound by the transcript, or nil.")

(defvar neomoon-widget--answered (make-hash-table :test #'equal) "PLACE to the time of its last answer.")

(defun neomoon-read-secret (prompt)
  "Read a text with PROMPT, hidden, that stays nowhere but in the value.
Neomacs's `read-passwd' alone leaves it in the minibuffer history, which is
saved to a file, and in the recent keys (12-24)."
  (let ((history-add-new-input nil))
    (unwind-protect (read-passwd prompt) (clear-this-command-keys))))

(defun neomoon-widget-answer (role text &optional place)
  "Send TEXT to ROLE's session as the user's answer, a say op: its id.
A GUARD: PLACE answered within 2 s, with no op left at it, is not sent again."
  (let ((last (and place (gethash place neomoon-widget--answered))))
    (unless (and last (< (- (float-time) last) 2) (not (neomoon-op-at place)))
      (when place (puthash place (float-time) neomoon-widget--answered))
      (neomoon-op-say role text place))))

(defun neomoon-widget-op-button (place label role action &rest keys)
  "The button LABEL of ROLE running ACTION, which makes an op at PLACE.
While that op is pending or queued it is dim and inert; once refused it is the
button as it was, with the reason after it (see `neomoon-op-at')."
  (let ((rec (neomoon-op-at place)))
    (if (and rec (not (eq (alist-get 'state rec) 'failed)))
        (neomoon-widget-button (concat "… " label) 'disabled nil)
      (concat (apply #'neomoon-widget-button label role
                     ;; a press drawn before the op was made does not make a second
                     (and action (lambda () (unless (memq (alist-get 'state (neomoon-op-at place)) '(pending queued)) (funcall action))))
                     keys)
              (and rec (propertize (format " ✗ %s" (alist-get 'error rec)) 'face 'neomoon-error))))))

(neomoon-api-define "ui click" "Press what mouse-1 would at LABEL or POSITION of BUFFER."
    ((buffer string :required t) (label string) (position int))
  (with-current-buffer (or (get-buffer buffer) (neomoon-api-fail 'invalid "no buffer %s" buffer))
    (goto-char (cond (position position)
                     (label (save-excursion (goto-char (point-min))
                                            (or (search-forward label nil t)
                                                (neomoon-api-fail 'invalid "no %s" label))
                                            (match-beginning 0)))
                     (t (neomoon-api-fail 'invalid "give a label or a position"))))
    (neomoon-widget-press)
    "pressed"))


;;;; Countdown

;; A string "Label · 9:42" that carries its label and time; one named job redraws each visible one.

(defvar neomoon-countdown-time-function #'float-time
  "Returns the time a countdown counts to.")

(defun neomoon-countdown--string (label until props)
  "`LABEL · 9:42' (`LABEL · now' in `success' at zero) to UNTIL, keeping PROPS."
  (let* ((left (max 0 (ceiling (- until (funcall neomoon-countdown-time-function)))))
         (s (format "%s · %s" label
                    (if (zerop left) "now" (format "%d:%02d" (/ left 60) (% left 60))))))
    (set-text-properties 0 (length s) props s)
    (put-text-property 0 (length s) 'neomoon-countdown (list label until) s)
    (when (zerop left) (add-face-text-property 0 (length s) 'success nil s))
    s))

(defun neomoon-countdown (label until)
  "The countdown string of LABEL to UNTIL (unix seconds), ticking in a window."
  (neomoon-defer #'neomoon-countdown--tick 1 'neomoon-countdown)
  (neomoon-countdown--string label until nil))

(defun neomoon-countdown--tick ()
  "Redraw the countdowns shown in a window; go on while one has time left."
  (let (live)
    (dolist (buf (delete-dups (mapcar #'window-buffer (window-list nil 'no))))
      (with-current-buffer buf
        (save-excursion
          (let ((pos (point-min)) (inhibit-read-only t) (inhibit-modification-hooks t))
            (while (setq pos (text-property-not-all pos (point-max) 'neomoon-countdown nil))
              (let* ((end (or (next-single-property-change pos 'neomoon-countdown) (point-max)))
                     (spec (get-text-property pos 'neomoon-countdown))
                     (new (neomoon-countdown--string (car spec) (cadr spec) (text-properties-at pos))))
                (unless (equal new (buffer-substring pos end))
                  (funcall neomoon-view-draw-function (lambda () (goto-char pos) (delete-region pos end) (insert new))))
                (when (< (funcall neomoon-countdown-time-function) (cadr spec)) (setq live t))
                (setq pos (+ pos (length new)))))))))
    (when live (neomoon-defer #'neomoon-countdown--tick 1 'neomoon-countdown))))

(provide 'neomoon-view)
;;; neomoon-view.el ends here
