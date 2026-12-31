;;; neomoon-transcript-tokens.el --- The design tokens of the transcript (option 7) -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; Every colour, tint, column and glyph of the transcript's option 7 is here and
;; nowhere else (design/neomoon-next/TRANSCRIPT-OPTION7.md, the Penpot file "nm-next
;; transcript options", page "7 Combined").  A colour is a role of
;; `neomoon-theme-palette' or a mix of two (the tints); the transcript, the board's
;; middle and the inbox's card ask for a token by name and write no colour or face
;; attribute of their own: `bin/neomoon-next-check' refuses one in their code.  A
;; change of the look is an edit of this file and of the snapshots that show it.

;;; Code:

(require 'cl-lib)
(require 'neomoon-view)

(defconst neomoon-transcript-tokens
  '(:cols (:time 7 :dot 9 :text 9 :speaker 19 :name 9 :sign 3)
    :cols-narrow (:time 0 :dot 2 :text 2 :speaker 2 :name 16 :sign 3)
    :fold (:long 12 :folded 5)
    :glyph (:dot "●" :to "‹" :gutter "│" :agent "◆" :workflow "◆◆" :step "└" :command "$" :running "⋮"
            :ask "?" :pending "◌" :queued "∥" :busy "…" :more "⋯" :bar "▰" :bar-off "▱"
            :ok "✓" :fail "✗"
            :new-bar "┃" :new-cap "┏" :read "○" :wait "⏸")
    :colour (:you you :agent run :command wait :ask err :ok done :error err :muted dim :gutter line :pending wait :new wait :busy run :trait text)
    :tint (:live (surf bg 0.9) :live-alt (line bg 0.75) :card (err bg 0.14) :compose (you bg 0.12) :receiver 0.16))
  "The tokens of option 7: columns, folds, glyphs, palette roles, tints.
A tint: (ROLE BASE RATIO), ROLE mixed into BASE; chat and commands: none.
:receiver is the RATIO of a role's own colour, which no palette has.")

(defconst neomoon-transcript-tokens-several
  (plist-put (copy-sequence neomoon-transcript-tokens) :cols '(:time 14 :dot 16 :text 16 :speaker 26 :name 9 :sign 3))
  "The tokens where several agents are read together: left of the line has room
for who got a message.")

(defvar neomoon-region-shape)

(defun neomoon-transcript-token (group key)
  "The token KEY of GROUP, a keyword of `neomoon-transcript-tokens'.
In the narrow shape (a phone) the columns are :cols-narrow: text to the edge."
  (plist-get (plist-get neomoon-transcript-tokens
                        (if (and (eq group :cols) (eq (bound-and-true-p neomoon-region-shape) 'narrow)) :cols-narrow group))
             key))

(defun neomoon-transcript--name-width (name)
  "The columns NAME takes: names can be larger than the text."
  (let ((scale (if (display-graphic-p) (face-attribute 'neomoon-name :height) 1)))
    (ceiling (* (if (floatp scale) scale 1) (string-width name)))))

(defun neomoon-transcript-glyph (key) "The glyph KEY." (neomoon-transcript-token :glyph key))

(defun neomoon-transcript-colour (key)
  "The palette colour of the token KEY."
  (neomoon-theme-color (neomoon-transcript-token :colour key)))

(defun neomoon-transcript-mix (a b ratio)
  "The colour A, a role of the palette or a hex, mixed with the palette's B.
RATIO is of A; the result is hex.
The hex is read here: `color-name-to-rgb' needs a display."
  (let ((ha (if (stringp a) a (neomoon-theme-color a))) (hb (neomoon-theme-color b)))
    (apply #'format "#%02x%02x%02x"
           (mapcar (lambda (i) (round (+ (* ratio (string-to-number (substring ha i (+ i 2)) 16))
                                         (* (- 1 ratio) (string-to-number (substring hb i (+ i 2)) 16)))))
                   '(1 3 5)))))

(defun neomoon-transcript-cap-face (&optional tint)
  "The face of a row as low as its images, in the colour of the face TINT."
  (append (and tint `(:background ,(plist-get tint :background))) '(:height 8)))   ; of 1 Neomacs makes a whole row

(defun neomoon-transcript-ground (tint)
  "The face TINT under text alone, not on to the window's edge."
  (list :background (plist-get tint :background)))

(defconst neomoon-transcript-flat '(:box nil)
  "What is over a button on a plate, which sets it apart without an outline.")

(defun neomoon-transcript-tint-of (key)
  "The face that tints KEY to the edge, or nil for no tint.
KEY is `live', `live-alt' (every other task there), `card' or
`compose'."
  (pcase-let ((`(,a ,b ,ratio) (neomoon-transcript-token :tint (intern (format ":%s" key)))))
    (and a `(:extend t :background ,(neomoon-transcript-mix a b ratio)))))

(defun neomoon-transcript-tint-in (colour)
  "The face of the card where you write to who has COLOUR, a hex."
  `(:extend t :background ,(neomoon-transcript-mix colour 'bg (neomoon-transcript-token :tint :receiver))))

(defvar neomoon-transcript-tint nil
  "The tint face of the section being drawn, or nil: it goes under every piece.")

(defun neomoon-transcript-face (kind &optional colour margin)
  "The face of the piece KIND; a MARGIN piece has the section's tint under it.
KIND is `time', `dot' (in COLOUR), `gutter', `speaker' (in COLOUR), `rule',
`note', `pending' (an op not yet accepted), `code', `ask' or `heading' (a Live
entry's title).
The text gets its tint from its node."
  (append (pcase kind
            ((or 'time 'note) '(neomoon-time))
            ('dot `((:foreground ,colour)))
            ('gutter `((:foreground ,(neomoon-transcript-colour :gutter))))
            ('speaker `((:inherit neomoon-name :foreground ,colour)))
            ('pending '(neomoon-time (:slant italic)))
            ('rule '((:inherit neomoon-time :strike-through t)))
            ('code '(neomoon-code (:extend t)))
            ('ask '(bold neomoon-error))
            ('heading '(bold)))
          (and margin neomoon-transcript-tint (list neomoon-transcript-tint))))

(defconst neomoon-transcript-icons
  '((sh . "\ue760") (python . "\ue73c") (git . "\ue702") (search . "\uf002") (read . "\uf06e") (edit . "\uf040") (files . "\uf07b")
    (delete . "\uf1f8") (test . "\uf0c3") (nix . "\uf313") (rust . "\ue7a8") (web . "\uf0ac") (wait . "\uf017") (container . "\uf308")
    (build . "\uf0ad"))
  "The icon of each `neomoon-command-kind', by code point.
A typed one is easily lost.")
(defconst neomoon-transcript-icon-family "Symbols Nerd Font Mono" "The font with the logos.")

(defvar neomoon-transcript--icons-p nil "Non-nil once a screen was seen to have the logos.")

(defun neomoon-transcript-icons-p ()
  "Whether a screen of this Emacs can draw the logos."
  (or neomoon-transcript--icons-p
      (when-let* ((frame (seq-find #'display-graphic-p (frame-list))))
        (setq neomoon-transcript--icons-p (and (member neomoon-transcript-icon-family (font-family-list frame)) t)))))

(defvar neomoon-transcript--icons-missed nil
  "Non-nil when a sign was drawn without its logo.")

(defun neomoon-transcript-icons-look (&rest _)
  "Draw the signs again that had no logo, once a screen can draw it.
What is drawn before the first window connects knows no font.  A screen
without it is a fault to repair, so it is reported; a phone never has it."
  (when neomoon-transcript--icons-missed
    (neomoon-defer (lambda ()
                     (cond ((neomoon-transcript-icons-p)
                            (setq neomoon-transcript--icons-missed nil)
                            (neomoon-view-redraw-all))
                           ((and (not (eq system-type 'android)) (seq-some #'display-graphic-p (frame-list)))
                            (let ((neomoon-report-where #'neomoon-transcript-command-place))
                              (neomoon-report 'fallback 'neomoon-transcript
                                              (format "no font %s: commands have no logos" neomoon-transcript-icon-family))))))
                   0 'neomoon-transcript-icons)))

(defun neomoon-transcript-command-place ()
  "The newest command of a transcript on screen, as (BUFFER NODE-KEY), or nil."
  (seq-some (lambda (buf)
              (and (get-buffer-window buf t)
                   (when-let* ((cell (seq-find (lambda (c) (eq (car-safe (nth 1 c)) 'tool)) (buffer-local-value 'neomoon-view--cells buf))))
                     (list buf (car cell)))))
            (neomoon-view-buffers)))

(defvar neomoon-transcript-owner nil
  "The name of whose work is being drawn, in its colour, or nil.
Bound where several agents are read together: below the messages no margin
names them.")

(defun neomoon-transcript-sign-gap (at &optional face)
  "What follows a sign that starts at column AT, up to its text, in FACE.
A sign has :sign columns however wide its glyph is, so the texts of all rows
start at one, that of the messages where `neomoon-transcript-owner' comes
between; without AT it is a plain space."
  (if (not at) " "
    (let ((col (+ at (neomoon-transcript-token :cols :sign))))
      (propertize " " 'face face 'display `(space :align-to (,(if neomoon-transcript-owner (max col (neomoon-transcript-token :cols :speaker)) col) . width))))))

(defun neomoon-transcript-sign (sign at)
  "SIGN in the middle of its column, which starts at AT, and the gap to the text.
An icon is one em wide, five thirds of a column.
Without AT a plain space follows it."
  (if (not at) (concat sign " ")
    (let* ((cols (neomoon-transcript-token :cols :sign)) (room (- (neomoon-transcript-token :cols :speaker) at cols 1))   ; none on a phone: as long as it is
           (width (if (<= #xe000 (aref sign 0) #xf8ff) (/ 5 3.0) (string-width sign))))
      (concat (propertize " " 'display `(space :align-to (,(+ at (/ (- cols width) 2.0)) . width)))
              sign
              (and neomoon-transcript-owner
                   (concat (let ((neomoon-transcript-owner nil)) (neomoon-transcript-sign-gap at))
                           (if (> room 0) (truncate-string-to-width neomoon-transcript-owner room nil nil "…") neomoon-transcript-owner) " "))
              (neomoon-transcript-sign-gap at)))))

(defun neomoon-transcript-command-sign (language)
  "The sign of a command of LANGUAGE, a `neomoon-command-kind': its icon.
Nushell, which has none, has `>'.
Where the logos cannot be drawn a dollar, and `py' for Python: its code is
shown without the program."
  (let ((icon (and (neomoon-transcript-icons-p) (alist-get language neomoon-transcript-icons)))
        (face (neomoon-transcript-face 'dot (neomoon-transcript-colour :command))))
    (unless (or icon (eq language 'nu)) (setq neomoon-transcript--icons-missed t))
    (cond ((eq language 'nu) (propertize ">" 'face face))
          ((and (not icon) (eq language 'python)) (propertize "py" 'face face))
          (icon (propertize icon 'face (cons `(:family ,neomoon-transcript-icon-family) face)))
          (t (propertize (neomoon-transcript-glyph :command) 'face face)))))

(defun neomoon-transcript-busy-mark ()
  "The activity mark in its colour: the role is busy (turn, compaction).
It marks its tab and what waits for it; `neomoon-busy' finds it again."
  (propertize (neomoon-transcript-glyph :busy) 'neomoon-busy t
              'face (neomoon-transcript-face 'dot (neomoon-transcript-colour :busy) t)))

(defun neomoon-transcript-bar (done total)
  "A bar of ten, DONE of TOTAL filled, as text."
  (let ((n (round (* 10.0 (min total done)) total)))
    (concat (propertize (make-string n (string-to-char (neomoon-transcript-glyph :bar))) 'face 'neomoon-status-run)
            (propertize (make-string (- 10 n) (string-to-char (neomoon-transcript-glyph :bar-off))) 'face 'neomoon-time))))

(provide 'neomoon-transcript-tokens)
;;; neomoon-transcript-tokens.el ends here
