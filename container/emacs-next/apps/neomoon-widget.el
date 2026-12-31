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
(require 'neomoon-view)
(require 'neomoon-transcript-tokens)

(defconst neomoon-widget-renderer 'auto
  "The Live widgets' renderer: `svg', `text', or `auto' (SVG where drawable).")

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

(defun neomoon-widget--ascent ()
  "The percent of a line above its baseline, for an image as high as the line.
Neomacs sizes a centred one that starts a row by the row above it."
  (if-let* ((info (ignore-errors (font-info (face-font 'default)))) (up (aref info 8)) ((> up 0)))
      (min 100 (round (* 100.0 up) (frame-char-height)))
    'center))

(defun neomoon-widget--low-ascent (px)
  "The ascent of an image PX pixels high in a row as low as it.
All but one pixel, the descent of the smallest font.  A centred one gets a
higher row in Neomacs, and the ground showed between a plate and its ends."
  (- 100 (/ 100 px)))

(defun neomoon-widget--svg (cells body &optional px ascent)
  "CELLS spaces showing one image of BODY, cached by its data.
BODY is a function of the pixel width and height that returns SVG elements.
The height is PX, or the line's; ASCENT is the image's, `center' by default.
Its scale is 1: Emacs enlarges images by itself where a character is wider than
10 pixels, and these are measured in characters."
  (let* ((w (* cells (frame-char-width))) (h (or px (frame-char-height)))
         (data (format "<svg xmlns='http://www.w3.org/2000/svg' width='%d' height='%d'>%s</svg>" w h (funcall body w h))))
    (propertize (make-string cells ?\s) 'display (or (gethash data neomoon-widget--images)
                                 (puthash data (create-image data 'svg t :scale 1 :ascent (or ascent 'center)) neomoon-widget--images)))))

(defun neomoon-widget--hex (kind) (neomoon-transcript-colour kind))

(defun neomoon-widget-chip (label kind &optional ratio)
  "LABEL as a pill in the colour of KIND (`:agent', `:command'), 2 cells wider.
RATIO is how much of that colour its ground has, 0.2 by default."
  (let ((ink (neomoon-widget--hex kind)) (tint (neomoon-transcript-mix (neomoon-transcript-token :colour kind) 'surf (or ratio 0.2))))
    (if (neomoon-widget-svg-p)
        (neomoon-widget--svg
         (+ 2 (string-width label))
         (lambda (w h)
           (format "<rect x='1' y='%f' width='%d' height='%f' rx='%f' fill='%s'/><text x='%f' y='%f' font-size='%f' font-family='monospace' text-anchor='middle' fill='%s'>%s</text>"
                   (* h 0.12) (- w 2) (* h 0.76) (* h 0.38) tint (/ w 2.0) (* h 0.68) (* h 0.6) ink
                   ;; not `xml-escape-string': slow, and this runs at each draw (12-28)
                   (string-replace "<" "&lt;" (string-replace "&" "&amp;" label)))))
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

(defun neomoon-widget-corner (side edge px tint)
  "One cell, PX pixels high: a round corner in the colour of the face TINT.
SIDE is `left' or `right', EDGE `top' or `bottom'."
  (neomoon-widget--svg
   1 (lambda (w h)   ; a rectangle that goes on past the cell on the sides that are not round
       (format "<rect x='%d' y='%d' width='%d' height='%d' rx='%d' fill='%s'/>"
               (if (eq side 'left) 0 (- w)) (if (eq edge 'top) 0 (- h)) (* 2 w) (* 2 h) h (plist-get tint :background)))
   px (neomoon-widget--low-ascent px)))

(defun neomoon-widget-cap (edge px tint &optional inset)
  "The EDGE (`top' or `bottom') of a plate in the face TINT.
It goes to the window's edge, or INSET columns before it.  It is PX pixels
high, with round corners, and has no newline.  Its characters are no plain
spaces: a message's blank ends are cut."
  (cl-flet ((piece (display &optional tint) (propertize "\u00a0" 'display display 'face (neomoon-transcript-cap-face tint)))
            (corner (side) (get-text-property 0 'display (neomoon-widget-corner side edge px tint))))
    (concat (piece (corner 'left)) (piece `(space :align-to (- right ,(1+ (or inset 0)))) tint) (piece (corner 'right)))))

(defun neomoon-widget-wait (what)
  "A warning-colour chip for WHAT a run waits on: build, lock, user or agent."
  (neomoon-widget-chip (if (equal what "user") "you" (format "%s" what)) :pending))

(defun neomoon-widget-gutter (&optional colour full px join)
  "One cell of the timeline, unbroken, PX pixels or a line high.
With COLOUR (`:agent', ...) it has the mark of running work: a ring, FULL a dot.
JOIN, a hex colour, is that of a line that joins two entries."
  (if (neomoon-widget-svg-p)
      (neomoon-widget--svg
       1 (lambda (w h)
           (let ((x (/ w 2.0)) (y (/ h 2.0)) (r (if colour (* 0.32 (min w h)) 0)) (ink (neomoon-widget--hex (or colour :gutter))))
             (concat (format "<path d='M%f 0V%fM%f %fV%d' stroke='%s'%s/>" x (- y r) x (+ y r) h (or join (neomoon-widget--hex :gutter)) (if join " stroke-width='2'" ""))
                     (and colour (format "<circle cx='%f' cy='%f' r='%f' fill='%s' stroke='%s' stroke-width='1.5'/>" x y r (if full ink "none") ink)))))
       px (if px (neomoon-widget--low-ascent px) (neomoon-widget--ascent)))
    (propertize (neomoon-transcript-glyph (if colour (if full :dot :read) :gutter)) 'face `(:foreground ,(neomoon-widget--hex (or colour :gutter))))))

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
