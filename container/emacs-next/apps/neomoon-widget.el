;;; neomoon-widget.el --- Graphical parts of the transcript's Live rows -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; The small parts a Live row is made of (design/live-widgets/DESIGN.md, task 538): a chip, a
;; meter, a state mark and a tail.  Each has two renderers, chosen once per call: an SVG one where
;; the frame can draw it, else text properties, which work in a terminal too.  Both take the
;; same number of character cells (`string-width' of the result), so a caller lays a row out without
;; knowing which one it got: chip = label width + 2, meter = 10 (+ its d/t and estimate), state = 1.  An SVG is sized in cells and cached
;; by its data; nothing here runs a timer.  Colours are the transcript tokens' palette roles.

;;; Code:

(require 'subr-x)
(require 'xml)
(require 'neomoon-view)
(require 'neomoon-transcript-tokens)

(defcustom neomoon-widget-renderer 'auto
  "The Live widgets' renderer: `svg', `text', or `auto' (SVG where drawable)."
  :type '(choice (const auto) (const svg) (const text)) :group 'neomoon)

(defvar neomoon-widget--images (make-hash-table :test #'equal) "Images by SVG data.")

(defun neomoon-widget-svg-p ()
  "Non-nil when the widgets are drawn as SVG."
  (pcase neomoon-widget-renderer
    ('svg t) ('text nil)
    (_ (and (display-graphic-p) (image-type-available-p 'svg)))))

(defun neomoon-widget-nobodys-p (frame)
  "Whether FRAME is a daemon's own first one, nobody's screen."
  (and (daemonp) (frame-initial-p frame)))

(defun neomoon-widget-readers ()
  "The windows of this buffer on a screen of the user's.
The daemon's own frame shows it too, 80 columns wide and far back for ever:
it kept 2546 nodes (12-24) and cut Live to its width (12-25)."
  (seq-remove (lambda (w) (neomoon-widget-nobodys-p (window-frame w))) (get-buffer-window-list nil nil t)))

(defvar-local neomoon-widget--room 80 "The room this buffer had where the user last saw it.")

(defun neomoon-widget-room ()
  "Columns of the narrowest of `neomoon-widget-readers', less one.
On no screen, what it was when it last was on one."
  (when-let* ((windows (neomoon-widget-readers)))
    (setq neomoon-widget--room (1- (apply #'min (mapcar #'window-body-width windows)))))
  neomoon-widget--room)

(defun neomoon-widget--svg (cells body &optional px)
  "CELLS spaces showing one image of BODY, cached by its data.
BODY is a function of the pixel width and height that returns SVG elements.
The height is PX, or the line's."
  (let* ((w (* cells (frame-char-width))) (h (or px (frame-char-height)))
         (data (format "<svg xmlns='http://www.w3.org/2000/svg' width='%d' height='%d'>%s</svg>" w h (funcall body w h))))
    (propertize (make-string cells ?\s) 'display (or (gethash data neomoon-widget--images)
                                 (puthash data (create-image data 'svg t :ascent 'center) neomoon-widget--images)))))

(defun neomoon-widget--hex (kind) (neomoon-transcript-colour kind))

(defun neomoon-widget-chip (label kind)
  "LABEL as a pill in the colour of KIND (`:agent', `:command'), 2 cells wider."
  (let ((ink (neomoon-widget--hex kind)) (tint (neomoon-transcript-mix (neomoon-transcript-token :colour kind) 'surf 0.2)))
    (if (neomoon-widget-svg-p)
        (neomoon-widget--svg
         (+ 2 (string-width label))
         (lambda (w h)
           (format "<rect x='1' y='%f' width='%d' height='%f' rx='%f' fill='%s'/><text x='%f' y='%f' font-size='%f' font-family='monospace' text-anchor='middle' fill='%s'>%s</text>"
                   (* h 0.12) (- w 2) (* h 0.76) (* h 0.38) tint (/ w 2.0) (* h 0.68) (* h 0.6) ink (xml-escape-string label))))
      (propertize (concat " " label " ") 'face `(:foreground ,ink :background ,tint :box (:line-width -1 :color ,tint))))))

(defun neomoon-widget-bar (done total)
  "Ten cells filled DONE of TOTAL, a positive number."
  (if (neomoon-widget-svg-p)
      (neomoon-widget--svg
       10 (lambda (w h)
            (format "<rect y='%f' width='%d' height='%f' rx='%f' fill='%s'/><rect y='%f' width='%f' height='%f' rx='%f' fill='%s'/>"
                    (* h 0.4) w (* h 0.2) (* h 0.1) (neomoon-theme-color 'line)
                    (* h 0.4) (* w (/ (min done total) (float total))) (* h 0.2) (* h 0.1) (neomoon-theme-color 'run))))
    (neomoon-transcript-bar done total)))

(defun neomoon-widget-meter (done total &optional eta about)
  "A bar of DONE of TOTAL, then \"d/t\" and ETA seconds as \"~4m\".
ABOUT: the total is an estimate, \"~d/t\".  Nil without a positive TOTAL."
  (when (and (numberp done) (numberp total) (> total 0))
    (concat (neomoon-widget-bar done total)
            (propertize (format " %s%s/%s" (if about "~" "") done total) 'face 'neomoon-time)
            (and (numberp eta) (> eta 0)
                 (propertize (format " ~%d%s" (if (< eta 3600) (max 1 (round eta 60)) (round eta 3600)) (if (< eta 3600) "m" "h"))
                             'face 'neomoon-time)))))

(defun neomoon-widget-cap (side edge px fill line)
  "One cell, PX pixels high: the round corner of a plate in the colour FILL.
SIDE is `left' or `right', EDGE `top' or `bottom'; LINE is the edge's colour."
  (if (not (neomoon-widget-svg-p)) " "
    (neomoon-widget--svg
     1 (lambda (w h)
         ;; a quarter circle from the side to the edge, then the edge to the cell's end
         (let* ((left (eq side 'left)) (top (eq edge 'top)) (r (- (min w h) 0.5)) (x (if left 0.5 (- w 0.5))) (bend (if left (+ x r) (- x r)))
                (y (if top 0.5 (- h 0.5))) (foot (if top h 0)) (in (if left w 0))
                (curve (format "M%s %sL%s %sA%s %s 0 0 %d %s %sL%s %s" x foot x (if top (+ y r) (- y r)) r r (if (eq left top) 1 0) bend y in y)))
           (format "<path d='%sL%s %sZ' fill='%s'/><path d='%s' fill='none' stroke='%s'/>" curve in foot fill curve line)))
     px)))

(defun neomoon-widget-wait (what)
  "A warning-colour chip for WHAT a run waits on: build, lock, user or agent."
  (neomoon-widget-chip (if (equal what "user") "you" (format "%s" what)) :pending))

(defun neomoon-widget-state (state kind)
  "One cell: STATE (`running', `ok', `fail') in KIND's colour (ok, error: theirs)."
  (let* ((key (pcase state ('ok :ok) ('fail :error) (_ kind))) (ink (neomoon-widget--hex key)))
    (if (neomoon-widget-svg-p)
        (neomoon-widget--svg
         1 (lambda (w h)
             (let ((r (* 0.22 (min w h))) (cx (/ w 2.0)) (cy (/ h 2.0)))
               (pcase state
                 ('running (format "<circle cx='%f' cy='%f' r='%f' fill='none' stroke='%s' stroke-width='1.5'/>" cx cy r ink))
                 ('ok (format "<circle cx='%f' cy='%f' r='%f' fill='%s'/>" cx cy r ink))
                 (_ (format "<path d='M%f %fL%f %fM%f %fL%f %f' stroke='%s' stroke-width='1.5'/>"
                            (- cx r) (- cy r) (+ cx r) (+ cy r) (+ cx r) (- cy r) (- cx r) (+ cy r) ink))))))
      (propertize (neomoon-transcript-glyph (pcase state ('ok :ok) ('fail :fail) (_ :dot))) 'face `(:foreground ,ink)))))

(defun neomoon-widget-col (col)
  "A space to column COL."
  (propertize " " 'display `(space :align-to ,col)))

(defun neomoon-agent-type-name (type)
  "TYPE, an agent's type, as shown: without a plugin's prefix (\"plugin:name\").
For display only; data and matching keep TYPE.  Text with a space stays."
  (if (and type (string-match "\\`\\(?:[^: \t\n]+:\\)+\\([^: \t\n]+\\)\\'" type))
      (match-string 1 type)
    type))

(provide 'neomoon-widget)
;;; neomoon-widget.el ends here
