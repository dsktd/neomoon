;;; neomoon-frame.el --- The room, regions and shapes, the strip, GPU effects and confirm gestures -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; What needs a window, a frame or the GPU, and so what plain GNU Emacs and
;; the phone leave out or do alone (the buffer's content is `neomoon-view'):
;; the room around text (line spacing, margins, fringes, the frame's border and
;; dividers) and the base faces of the theme `neomoon-desk'; regions and shapes
;; as data, with one function for every window change (P1, P11); the strip,
;; the one line of what needs attention; the effects, shader layers and marks
;; on the GPU clock, never Lisp timers (P8, P9); and the hold and drag
;; gestures that confirm a widget.  This file and nothing else calls window
;; functions.  Terms: see neomoon.el.


;;;; Structure:

;; Customization, Room (the border, the dividers, the theme), Regions and
;; shapes (including the strip and the picker), Effects, Pointer, Confirm.  A shape is
;; a tree of splits whose leaves are region names; `neomoon-region-shape-for'
;; picks one from the frame's size and ui/shape names it.  A region shows the
;; view pinned to it (the document ui/regions) or else its default
;; (`neomoon-region-default').  Every change to the windows (a shape, a pin, a
;; start) ends in `neomoon-region-update', so there is one place that decides
;; what each window shows.  An effect is one layer of Neomacs' single
;; full-frame shader (`neomoon-deffx'); the shader is installed while an effect
;; is on and removed after the last, and without a GPU or with a refused
;; shader nothing is drawn and the text stands alone.


;;;; Configuration:

;; `neomoon-frame-room' and `neomoon-frame-room-desk': the room around text, a
;; narrow frame's and the desktop's.  `neomoon-region-narrow-cols' (70) and
;; `neomoon-region-wide-cols' (110): the widths that choose the narrow and the
;; wide shape.  `neomoon-confirm-hold-time' (1.2) and
;; `neomoon-confirm-drag-distance': the gestures.  The points
;; `neomoon-region-strip-functions' and `neomoon-region-buffer-functions' are
;; where an app puts a piece of the strip and a buffer into a region.


;;;; Usage:

;; `neomoon-region-show' puts a view in a region, `neomoon-region-pin' pins it,
;; `neomoon-region-next' steps the tabs, `neomoon-region-pick' is the picker a
;; pointer reaches.  `neomoon-fx-mark' lights a mark on a node of a view.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'neomoon-core)
(require 'neomoon-view)


;;;; Customization

;;; Room: line spacing, margins, fringes, the frame's border, the header line

(defconst neomoon-frame-room '((spacing . 0) (margin . 0) (fringe . 0) (border . 0) (divider . 2))
  "The room around text on a phone or a narrow frame, none, so text reaches the
edges (12-13): line spacing (a fraction of a line), window margins (columns),
fringes, the frame's internal border and the window dividers (pixels).")

(defconst neomoon-frame-room-desk '((spacing . 0) (margin . 0) (fringe) (border . 0) (divider . 8))
  "The room on a wide graphic frame: the desktop's, none but the dividers.")

(defvar neomoon-region-narrow-cols 70 "Frames narrower than this many columns are narrow.")

(defvar neomoon-region-wide-cols 110 "Frames at least this wide, and not taller than square, are wide.")

(defconst neomoon-region-tabs-bottom '(narrow) "Shapes whose tabs are at the frame's bottom, under the foot.")

(defconst neomoon-confirm-hold-time 1.2 "Seconds to hold a `hold' button.")

(defconst neomoon-confirm-drag-distance nil
  "Pixels to drag a `drag' button left; nil for its own width.")


;;;; Room

;; The room around text, the frame's border and dividers, and the base faces of the theme
;; `neomoon-desk' (a client looks like the desktop before the document "look" arrives).

(defun neomoon-frame--room (&optional frame)
  "The room of FRAME (default: selected): the desktop's on a wide graphic one,
`neomoon-frame-room' on a phone or a narrow frame."
  (let ((frame (or frame (selected-frame))))
    (if (and (display-graphic-p frame)
             (>= (frame-width frame) (if (boundp 'neomoon-region-wide-cols) neomoon-region-wide-cols 110)))
        neomoon-frame-room-desk
      neomoon-frame-room)))

(defun neomoon-frame-roomy ()
  "Give the current buffer the room of its frame (`neomoon-frame--room')."
  (let-alist (neomoon-frame--room)
    (setq-local line-spacing .spacing left-margin-width .margin right-margin-width .margin
                left-fringe-width .fringe right-fringe-width .fringe)))

(add-hook 'neomoon-view-mode-hook #'neomoon-frame-roomy)

(defun neomoon-frame-border (&optional frame)
  "Give FRAME (default: selected) the border and dividers of its room."
  (let-alist (neomoon-frame--room frame)
    (modify-frame-parameters frame `((internal-border-width . ,.border)
                                     (right-divider-width . ,.divider)
                                     (bottom-divider-width . ,.divider)))))

;; Code, tables and tool rows take the default's font, which is monospace: "Monospace" may resolve
;; to a proportional font, and a family copied before the first frame is a placeholder (12-12).
(face-spec-set 'fixed-pitch '((t :inherit default)) 'face-defface-spec)

(defconst neomoon-frame-font-family "JetBrains Mono"
  "The default face's family, by name: without one the first window takes the
font that the desktop's settings name, or what is nearest to it here.")

(deftheme neomoon-desk "The desktop's base faces: the facelift's calm grey.")

(defun neomoon-frame-desk-specs ()
  "The base face specs of `neomoon-desk', as `custom-theme-set-faces' takes them."
  (let-alist neomoon-theme-palette
    (let ((bar `(:line-width (1 . 3) :color ,.surf)))
      `((default ((t :family ,neomoon-frame-font-family :background ,.bg :foreground ,.text)))
        (fringe ((t :background ,.bg)))
        (shadow ((t :foreground ,.dim)))
        (success ((t :foreground ,.done)))
        (warning ((t :foreground ,.wait)))
        (error ((t :foreground ,.err)))
        (header-line ((t :background ,.surf :foreground ,.text :box ,bar :underline nil)))
        (header-line-active ((t :inherit header-line :height 1.0 :background ,.surf :foreground ,.text :box ,bar)))
        (header-line-inactive ((t :inherit header-line :height 1.0 :background ,.surf :foreground ,.dim :box ,bar)))
        (tab-line ((t :inherit default :height 1.0 :background ,.bg :foreground ,.dim :box nil)))
        (tab-bar ((t :inherit default :height 1.0 :background ,.bg :foreground ,.dim :box nil)))
        (tab-bar-tab ((t :inherit default :background ,.bg :foreground ,.text :box nil)))
        (tab-bar-tab-inactive ((t :inherit default :background ,.bg :foreground ,.dim :box nil)))
        (mode-line ((t :inherit default :height 1.0 :foreground ,.dim :overline nil :box nil)))
        (mode-line-inactive ((t :inherit default :height 1.0 :foreground ,.dim :overline nil :box nil)))
        ;; code (12-26): what runs is blue, words of the language violet, text green, values yellow
        ,@(cl-loop for (colour . names) in `((,.run keyword preprocessor operator) (,.link function-name function-call builtin property-name)
                                             (,.done string doc regexp) (,.wait constant number type escape) (,.you variable-name variable-use)
                                             (,.code property-use) (,.dim bracket delimiter punctuation misc-punctuation)
                                             (,.dim comment comment-delimiter))
                   append (mapcar (lambda (n) `(,(intern (format "font-lock-%s-face" n)) ((t :foreground ,colour)))) names))
        (sh-heredoc ((t :foreground ,.done)))
        (sh-quoted-exec ((t :foreground ,.link)))
        (window-divider ((t :foreground ,.line)))
        (window-divider-first-pixel ((t :foreground ,.line)))
        (window-divider-last-pixel ((t :foreground ,.line)))))))

(apply #'custom-theme-set-faces 'neomoon-desk (neomoon-frame-desk-specs))
(provide-theme 'neomoon-desk)

(deftheme neomoon-device "The device's ground: the desk's faces on black when OLED.")

(defun neomoon-theme-ground (&optional theme)
  "Enable `neomoon-device', the desk's ground faces black, when
`neomoon-theme-oled' is on, over any THEME just enabled (its hook)."
  (when (and neomoon-theme-oled (not (memq theme '(neomoon-device user))))
    (apply #'custom-theme-set-faces 'neomoon-device
           (cl-loop for (face spec) in (neomoon-frame-desk-specs)
                    when (memq face '(default fringe tab-line tab-bar tab-bar-tab-inactive))
                    collect `(,face ((t ,(plist-put (copy-sequence (cdar spec)) :background "#000000"))))))
    (enable-theme 'neomoon-device)))
(neomoon-theme-ground)                  ; a reload (the phone's Update) clears the theme's specs
(add-hook 'enable-theme-functions #'neomoon-theme-ground)

(defun neomoon-theme-background-mode (&rest _)
  "Tell Emacs whether the ground is dark, for the faces no theme of ours sets.
It took a daemon's frames for light: code was dark blue on near black."
  (when-let* ((rgb (color-name-to-rgb (or (face-background 'default nil t) "")))
              (mode (if (color-dark-p rgb) 'dark 'light))
              ((not (eq mode frame-background-mode))))
    (setq frame-background-mode mode)
    (mapc #'frame-set-background-mode (frame-list))))
(neomoon-theme-background-mode)
(add-hook 'enable-theme-functions #'neomoon-theme-background-mode)


;;;; Regions and shapes

;; A shape is data: the side windows (REGION SIDE SIZE) around the main window, and the regions the
;; main window shows as tabs when the frame is too small for sides (P1).  The windows are Emacs's
;; own: a region is a side window, Talk is the main window, and one `display-buffer-alist' rule
;; sends each view to its region, so a view opens through `display-buffer' like any buffer.

(defvar neomoon-region--shapes nil "The defined shapes, an alist of name and (SIDES TABS).")

(defvar neomoon-region--defaults nil "What each region shows unless pinned: (REGION . FUNCTION).")

(defvar neomoon-region--homes nil "The region each view was last shown in: (VIEW . REGION).")

(defconst neomoon-region-start-hidden '(work stage) "The regions hidden at start and in a new shape (12-13).")
(defvar neomoon-region--hidden (copy-sequence neomoon-region-start-hidden) "The regions hidden until summoned.")

(defvar neomoon-region--target nil "The region `neomoon-region-update' is placing a buffer in.")

(defvar neomoon-region-away nil
  "The regions an app leaves out of every shape.
One is there all the same while a function of `neomoon-region-buffer-functions'
has a buffer for it.")

(defvar-local neomoon-region-size nil "The size this buffer wants of its region, nil for its shape's.")

(defvar neomoon-region-shape 'wide "The shape the frame follows.")

(defmacro neomoon-defshape (name sides &optional tabs)
  "Define the shape NAME: SIDES, a list of (REGION SIDE SIZE), and TABS, the
regions of the main window.  Neither is evaluated."
  `(setf (alist-get ',name neomoon-region--shapes) '(,sides ,tabs)))

;; Every shape ends in the foot region, the compose box: under the main window, sized to its rows.
(neomoon-defshape wide ((work left 0.19) (stage right 0.32) (foot bottom 8)))

(neomoon-defshape tall ((work top 0.25) (stage top 0.25) (foot bottom 5)))

(neomoon-defshape narrow ((foot bottom 5)) (main settings))

;; a laptop's slim landscape frame: the transcript first, the rest as tabs
(neomoon-defshape slim ((foot bottom 5)) (main work stage inbox))

(neomoon-defshape focus ((foot bottom 5)))

(defconst neomoon-region-labels '((main . "Talk")) "The tab of a region not named by its own name.")

(defvar neomoon-region-strip-functions nil
  "Functions that each return a piece of the status strip, or nil.")

(defun neomoon-region-shape-for (cols lines)
  "The shape for a frame of COLS columns and LINES lines.
A line is about twice a column, so more than COLS/2 lines is taller than square."
  (cond ((< cols neomoon-region-narrow-cols) 'narrow)
        ((> (* 2 lines) cols) 'tall)
        ((< cols neomoon-region-wide-cols) 'slim) (t 'wide)))

(defun neomoon-region-default (region fn)
  "Make FN, which returns a buffer, what REGION shows unless pinned."
  (setf (alist-get region neomoon-region--defaults) fn))

(defun neomoon-region--layout () "The sides and tabs of the shape the frame follows."
       (alist-get neomoon-region-shape neomoon-region--shapes))

(defun neomoon-region-leaves (&optional layout)
  "The regions of LAYOUT (default: the shape's): its sides, then main, or
(one REGION...) where the main window has tabs."
  (pcase-let ((`(,sides ,tabs) (or layout (neomoon-region--layout))))
    (append (mapcar #'car sides) (list (if tabs (cons 'one tabs) 'main)))))

(defun neomoon-region--tab ()
  "The region the main window shows: the ui/tab one, else the first tab, else main."
  (let ((tabs (cadr (neomoon-region--layout))))
    (cond ((null tabs) 'main) ((car (memq (neomoon-get "ui/tab" 'region) tabs))) (t (car tabs)))))

(defun neomoon-region-tap (label action &optional face)
  "LABEL as a target on a mode, header or tab line that calls ACTION."
  (let ((map (make-sparse-keymap)) (cmd (lambda () (interactive) (funcall action))))
    (dolist (line '(mode-line header-line tab-line)) (define-key map (vector line 'mouse-1) cmd))
    (propertize label 'face face 'keymap map 'mouse-face 'neomoon-hover)))

(defun neomoon-region-strip (&optional tabs)
  "The status strip: what each of `neomoon-region-strip-functions' says.
It is drawn once: beside the tabs (TABS) in a shape that has them, else in
the mode line."
  (if (eq (not tabs) (and (cadr (neomoon-region--layout)) t)) ""
    (mapconcat (lambda (f) (or (funcall f) "")) neomoon-region-strip-functions "")))

(defun neomoon-region-strip-add (fn &optional depth)
  "Make FN, which returns a string or nil, a piece of the strip, DEPTH as in
`add-hook' (100 last); a repeat, as at a reload, moves it there.  The strip is
read again at every flush of the replica."
  (remove-hook 'neomoon-region-strip-functions fn)
  (add-hook 'neomoon-region-strip-functions fn (or depth t))
  (add-hook 'neomoon-state-flush-hook #'neomoon-region--strip-changed)
  (unless (member '(:eval (neomoon-region-strip)) global-mode-string)
    (setq global-mode-string (append (ensure-list global-mode-string) '((:eval (neomoon-region-strip)))))))

(defun neomoon-region--strip-changed () "Draw the strip again." (force-mode-line-update t))

(defvar neomoon-region-tab-height 1.0 "How much larger than a button a tab is; a phone sets it.")

(defun neomoon-region--tabs (regions)
  "The tab line of the window that shows one of REGIONS: the tabs, the strip."
  (let ((on (neomoon-region--tab)))
    (concat (mapconcat (lambda (r)
                         (neomoon-region-tap (format " %s " (or (alist-get r neomoon-region-labels) (capitalize (symbol-name r))))
                                        (lambda () (neomoon-region-show r)) `(,(if (eq r on) 'neomoon-button-on 'neomoon-button) (:height ,neomoon-region-tab-height))))
                       regions " ")
            " " (neomoon-region-strip t))))

(defun neomoon-region--main-window ()
  "The main window: the one showing a region, else the first non-side one."
  (let ((windows (cl-remove-if (lambda (w) (window-parameter w 'window-side))
                               (window-list nil 'no-minibuf (frame-first-window)))))
    (or (cl-find-if (lambda (w) (window-parameter w 'neomoon-region)) windows) (car windows))))

(defun neomoon-region-window (region)
  "The window showing REGION, or nil.  The main window shows the tab last chosen."
  (or (cl-find region (window-list nil 'no-minibuf) :key (lambda (w) (window-parameter w 'neomoon-region)))
      (and (eq region 'main) (neomoon-region--main-window))))

(defun neomoon-region-foot ()
  "The window of the foot when it is a box, as high as its shape says, not a line."
  (and-let* ((w (neomoon-region-window 'foot)) ((not (buffer-local-value 'neomoon-region-size (window-buffer w))))) w))

(defun neomoon-region--parse (spec)
  "SPEC, \"NAME\" or \"NAME ARG\", as (NAME . ARG)."
  (let ((i (string-search " " spec)))
    (cons (intern (substring spec 0 i)) (and i (substring spec (1+ i))))))

(defvar neomoon-region-buffer-functions nil
  "Functions called with a region until one returns the buffer it shows.
They come before a pin or a default: a temporary view (a plan) uses them.")

(defun neomoon-region-buffer (region)
  "The buffer REGION shows: a function's, its pinned view, its default, else empty."
  (let* ((pin (neomoon-get "ui/regions" region)) (spec (and pin (neomoon-region--parse pin)))
         (default (alist-get region neomoon-region--defaults)))
    (cond ((run-hook-with-args-until-success 'neomoon-region-buffer-functions region))
          ((and spec (neomoon-view-defined-p (car spec))) (neomoon-view-open (car spec) (cdr spec)))
          (default (funcall default))
          (t (get-buffer-create (format "*nm:%s*" region))))))

(defun neomoon-region--key (name)
  "The view a buffer called NAME shows, from `*nm:VIEW ARG*', else NAME."
  (if (string-match "\\`\\*nm:\\([^ *]+\\)" name) (match-string 1 name) name))

(defun neomoon-region--match (buffer-or-name &optional _action)
  "The region BUFFER-OR-NAME goes to: the one being placed, else its view's home."
  (or neomoon-region--target
      (cdr (assoc (neomoon-region--key (if (bufferp buffer-or-name) (buffer-name buffer-or-name) buffer-or-name))
                  neomoon-region--homes))))

(defun neomoon-region--display (buffer alist)
  "Show BUFFER in its region: a side window, else the main window."
  (let* ((region (neomoon-region--match buffer))
         (side (assq region (car (neomoon-region--layout)))) (window-sides-vertical t)
         (own (buffer-local-value 'neomoon-region-size (get-buffer buffer))))
    (if side
        (display-buffer-in-side-window
         buffer `((side . ,(nth 1 side)) (slot . ,(cl-position side (car (neomoon-region--layout))))
                  (,(if (memq (nth 1 side) '(left right)) 'window-width 'window-height) . ,(or own (nth 2 side)))
                  ,@(and own (list (cons 'preserve-size (if (memq (nth 1 side) '(left right)) '(t) '(nil . t)))))
                  (dedicated . side) (window-parameters (neomoon-region . ,region) (no-delete-other-windows . t)
                                     (delete-window . neomoon-region-hide))
                  ,@alist))
      (when-let* ((window (neomoon-region--main-window)))
        (set-window-parameter window 'neomoon-region (if (memq region (cadr (neomoon-region--layout))) region 'main))
        (set-window-buffer window buffer)
        window))))

;; the side windows come back from `window-toggle-side-windows' with their region, and closing one hides it
(dolist (p '(neomoon-region delete-window)) (add-to-list 'window-persistent-parameters (cons p 'writable)))

(add-to-list 'display-buffer-alist '(neomoon-region--match (neomoon-region--display)) t)

;; a menu (transient, SPC) gets its own rows below the main window: its bottom side window is the foot's
(defun neomoon-region--menu (buffer alist)
  "Show the menu BUFFER in rows of its own, split off below the main window."
  (when-let* ((main (neomoon-region--main-window)) (window-combination-limit t)
              (window (ignore-errors (split-window main nil 'below))))
    (window--display-buffer buffer window 'window alist)))
(add-to-list 'display-buffer-alist '("\\` \\*transient\\*\\'" (neomoon-region--menu)))

;; a file opened from a side region goes to the main window: the region is dedicated, and Emacs would split main for it
(defun neomoon-region--from-side-p (_buffer action)
  "Whether ACTION asks for the selected window, and that is a side region."
  (and (eq (car-safe action) 'display-buffer-same-window) (window-parameter nil 'window-side)))
(defun neomoon-region--in-main (buffer alist)
  "Show BUFFER in the main window."
  (when-let* ((main (neomoon-region--main-window))) (window--display-buffer buffer main 'reuse alist)))
(add-to-list 'display-buffer-alist '(neomoon-region--from-side-p (neomoon-region--in-main)) t)

;; narrow: every other buffer that pops (messages, warnings, help) takes the main window, a phone has one (12-13)
(add-to-list 'display-buffer-alist '((lambda (&rest _) (eq neomoon-region-shape 'narrow))
                                     ((lambda (b _) (when-let* ((w (neomoon-region--main-window))) (set-window-buffer w b) w)))) t)

(defun neomoon-region-place (region)
  "Show in REGION, and there alone, what the rules put in it.
Close it when it is left out."
  (let ((window (neomoon-region-window region)))
    (cond ((and (memq region neomoon-region-away) (not (run-hook-with-args-until-success 'neomoon-region-buffer-functions region)))
           (when (and window (window-parameter window 'window-side)) (let ((ignore-window-parameters t)) (delete-window window))))
          ((not (memq region neomoon-region--hidden))
           (let ((buf (neomoon-region-buffer region)) (neomoon-region--target region))
             (setf (alist-get (neomoon-region--key (buffer-name buf)) neomoon-region--homes nil nil #'equal) region)
             (unless (eq buf (and window (window-buffer window))) (display-buffer buf)))))))

(defun neomoon-region-update ()
  "The one function for every placement the shape decides.
Show each region's buffer where the rules put it, give the main window
its tabs, and draw what the change made visible."
  (let ((main (neomoon-region--tab)))
    (mapc #'neomoon-region-place (cons main (mapcar #'car (car (neomoon-region--layout)))))
    ;; the tabs: atop the main window, or the foot's mode line, the frame's bottom, within thumb reach
    (let* ((tabs (cadr (neomoon-region--layout))) (line (and tabs `(:eval (neomoon-region--tabs ',tabs))))
           (foot (and (memq neomoon-region-shape neomoon-region-tabs-bottom) (neomoon-region-foot))))
      (when-let* ((window (neomoon-region--main-window))) (set-window-parameter window 'tab-line-format (and (not foot) line)))
      (dolist (w (window-list nil 'no-minibuf)) (set-window-parameter w 'mode-line-format (and (eq w foot) line))))
    (neomoon-view-flush)))

(defun neomoon-region-show (region)
  "Bring REGION forward: its tab, or its side window shown again.
Nil when the shape has no such region."
  (when (memq region (flatten-tree (neomoon-region-leaves)))
    (setq neomoon-region--hidden (delq region neomoon-region--hidden))
    (neomoon-ui-set "tab" `((region . ,region)))
    (neomoon-region-update)
    t))

(defun neomoon-region-next ()
  "Show the next tab of a shape that has tabs."
  (interactive)
  (when-let* ((tabs (cadr (neomoon-region--layout))))
    (neomoon-region-show (or (cadr (memq (neomoon-region--tab) tabs)) (car tabs)))))

(defun neomoon-region--shape (shape)
  "Make SHAPE the shape, in the document ui/shape too: a view may draw by it."
  (setq neomoon-region-shape shape)
  (neomoon-ui-set "shape" `((name . ,shape))))

(defun neomoon-region-apply (&optional shape)
  "Lay the frame out as SHAPE (default: the current one): the side windows afresh."
  (interactive)
  (when shape (unless (eq shape neomoon-region-shape) (setq neomoon-region--hidden (copy-sequence neomoon-region-start-hidden)))
              (neomoon-region--shape shape))
  (dolist (w (window-list nil 'no-minibuf))
    (when (window-parameter w 'window-side) (let ((ignore-window-parameters t)) (delete-window w))))
  (neomoon-region-update)
  (set-frame-parameter nil 'neomoon-region-laid-out t))

(defun neomoon-region-reset ()
  "Forget every pin and lay the frame out from the frame's size."
  (interactive)
  (neomoon-ui-set "regions" nil)
  (neomoon-region-apply (neomoon-region-shape-for (frame-width) (frame-height))))

(defun neomoon-region-focused-p () "Non-nil while the focus shape is on." (eq neomoon-region-shape 'focus))

(defun neomoon-region-focus-toggle ()
  "Hide the side regions and keep the transcript; again, restore.
Leaving focus picks the shape from the frame's size now, so a resize while
focused is not lost."
  (interactive)
  (neomoon-region-apply (if (neomoon-region-focused-p)
                            (neomoon-region-shape-for (frame-width) (frame-height))
                          'focus))
  (message "Focus %s" (if (neomoon-region-focused-p) "on" "off")))

(defun neomoon-region--focus-strip () "The strip piece while focused." (and (neomoon-region-focused-p) " [focus]"))

(neomoon-region-strip-add #'neomoon-region--focus-strip)

(defun neomoon-region-resized (frame)
  "Lay FRAME out again when its size calls for another shape.
Focus keeps its shape through resizes, and a popup (a child frame) has none."
  (when (and (eq frame (selected-frame)) (not (frame-parent frame)) (not noninteractive) (not (neomoon-region-focused-p)))
    (let ((shape (neomoon-region-shape-for (frame-width frame) (frame-height frame))))
      (unless (eq shape neomoon-region-shape) (neomoon-region-apply shape)))))

(defun neomoon-region-new-frame ()
  "Lay a client's new graphic frame out from its size, keeping the pins.
Run for each file a client opens too: a known frame keeps its windows."
  (cond ((not (display-graphic-p)))
        ((frame-parameter nil 'neomoon-region-laid-out) (neomoon-region-resized (selected-frame)))
        (t (neomoon-region-apply (neomoon-region-shape-for (frame-width) (frame-height))))))

(defun neomoon-region-follow-size ()
  "Choose the shape from the frame's size now, at every resize and for
every new client frame."
  (add-hook 'window-size-change-functions #'neomoon-region-resized)
  (add-hook 'server-after-make-frame-hook #'neomoon-region-new-frame)
  (neomoon-region--shape (neomoon-region-shape-for (frame-width) (frame-height))))

(defun neomoon-region-pin (region view &optional arg)
  "Pin VIEW, with ARG when it has one, to REGION; nil VIEW unpins."
  (neomoon-ui-set "regions" (append (and view `((,region . ,(concat (symbol-name view)
                                                               (and arg (concat " " arg))))))
                               (cl-remove region (neomoon-get "ui/regions") :key #'car)))
  (neomoon-region-update))

;; The vim window grammar, over the side windows.

(defun neomoon-region-hide (&optional window)
  "Hide the region WINDOW (default: selected) shows until it is summoned again.
Every close of a side window (C-x 0, C-w c, q, `quit-window') comes here, as
its `delete-window' parameter.  Talk, the main window, stays."
  (interactive)
  (let* ((w (or window (selected-window))) (region (window-parameter w 'neomoon-region)))
    (unless (and region (window-parameter w 'window-side)) (user-error "Only a side region hides"))
    (cl-pushnew region neomoon-region--hidden)
    (let ((ignore-window-parameters t)) (delete-window w))))

(defun neomoon-region-only ()
  "Make the main area one window; again, hide the side windows; again, show them."
  (interactive)
  (let ((main (neomoon-region--main-window)))
    (if (cl-some (lambda (w) (not (or (eq w main) (window-parameter w 'window-side))))
                 (window-list nil 'no-minibuf))
        (progn (select-window main) (delete-other-windows main))
      (window-toggle-side-windows))))

(defun neomoon-region-balance ()
  "Balance the main area and give each side window the size its shape says."
  (interactive)
  (balance-windows)
  (dolist (side (car (neomoon-region--layout)))
    (when-let* ((w (neomoon-region-window (car side))) ((window-parameter w 'window-side))
                ((not (buffer-local-value 'neomoon-region-size (window-buffer w))))
                (vertical (memq (nth 1 side) '(top bottom)))
                (total (if vertical (frame-height) (frame-width)))
                (want (if (floatp (nth 2 side)) (round (* (nth 2 side) total)) (nth 2 side))))
      (window-resize w (- want (if vertical (window-total-height w) (window-total-width w))) (not vertical)))))

(defun neomoon-region-work ()
  "Go to the work region: select its window, or bring it forward."
  (interactive)
  (if-let* ((w (neomoon-region-window 'work))) (select-window w)
    (or (neomoon-region-show 'work) (user-error "This shape has no work region"))))

(defun neomoon-region-pick ()
  "Choose the view the selected window shows.
A region window pins it to its region; any other window shows it alone."
  (interactive)
  (let* ((region (window-parameter nil 'neomoon-region))
         (choices (mapcan (lambda (v) (or (mapcar (lambda (a) (format "%s %s" v a)) (neomoon-view-args v))
                                          (list (symbol-name v))))
                          (neomoon-view-names)))
         (pick (neomoon-region--parse (completing-read (format "View for %s: " (or region "this window")) choices nil t))))
    (if region (neomoon-region-pin region (car pick) (cdr pick))
      (set-window-buffer nil (neomoon-view-open (car pick) (cdr pick))))))


;;;; Effects

;; The one owner of GPU drawing: frame-shader layers and marks.

(declare-function neomacs-frame-shader "neomacs-surface")

(declare-function neomacs-frame-shader-set-uniform "neomacs-surface")

(declare-function neomacs-frame-shader-set-uniforms "neomacs-surface")

(defvar neomoon-fx--defs nil "The effects, bottom layer first: (NAME . plist of :layer :uniforms :reads).")

(defvar neomoon-fx--on nil "The names of the effects that are on.")

(defvar neomoon-fx--subs nil "The subscriptions of the effects that are on: (NAME . SUBS).")

(defvar neomoon-fx--origin nil "`float-time' of the shader's install, or nil without a shader.")

(defvar neomoon-fx--sent (make-hash-table :test #'eq) "The last value written to each uniform.")

(defvar neomoon-fx--marks nil "The marks, each (KEY . plist of :kind :spot :rgb :strength :start :end :rect).")
(defvar neomoon-fx--refused nil "Effects the renderer refused; they stay off until `neomoon-fx-retry'.")


(defconst neomoon-fx-fps 30
  "How often a second the wisps and marks move; nil: at the display's rate.
Each time the whole frame is drawn again, so this is what they cost the GPU.")

(defconst neomoon-fx-compile 3
  "Seconds a shader the renderer has not seen is given to compile.
It takes 1 to 2 s and reads no command meanwhile; its queue holds 64, and
the editor waits at a full one.")
(defvar neomoon-fx--seen nil "The shader sources that were installed: they compile at once.")
(defvar neomoon-fx--held 0 "`float-time' until which no uniform is written.")

(defun neomoon-fx--cap ()
  "Hold the shader to `neomoon-fx-fps'.  A Neomacs from before 12-24 cannot."
  (ignore-errors (neomacs-frame-shader-set-uniform :fps neomoon-fx-fps)))

(defun neomoon-fx-available-p ()
  "Non-nil where a frame shader can be drawn, and none was refused."
  (and (null neomoon-fx--refused) (fboundp 'neomacs-frame-shader) (seq-some #'display-graphic-p (frame-list)) t))

(defun neomoon-fx-time (wall)
  "The shader's clock at WALL, a `float-time'; 0 without a shader."
  (if neomoon-fx--origin (- wall neomoon-fx--origin) 0.0))

(defmacro neomoon-deffx (name &rest props)
  "Define the effect NAME; PROPS are :layer, :uniforms and :reads.
The layer is its WGSL, or a function that returns it."
  (declare (indent 1))
  `(setf (alist-get ',name neomoon-fx--defs) (list ,@props)))

(defun neomoon-fx--prop (name prop) (plist-get (alist-get name neomoon-fx--defs) prop))

(defun neomoon-fx--reset ()
  "Forget the shader after it went away."
  (setq neomoon-fx--origin nil)
  (clrhash neomoon-fx--sent))

(defun neomoon-fx--write (alist)
  "Write the uniforms of ALIST that differ from what the shader has."
  (let ((changed (seq-remove (lambda (u) (equal (cdr u) (gethash (car u) neomoon-fx--sent)))
                             alist))
        (start (float-time)))
    (when changed
      (if (fboundp 'neomacs-frame-shader-set-uniforms)
          (neomacs-frame-shader-set-uniforms changed)
        (pcase-dolist (`(,name . ,value) changed)
          (neomacs-frame-shader-set-uniform name value)))
      (pcase-dolist (`(,name . ,value) changed)
        (puthash name value neomoon-fx--sent))
      (neomoon-sched-note "neomoon-fx--write (the renderer's queue)" start)))) ; its queue is bounded: a full one waits

(defun neomoon-fx--compose ()
  "The shader source and uniform inits of the effects that are on."
  (let ((names (seq-filter (lambda (n) (memq n neomoon-fx--on)) (mapcar #'car neomoon-fx--defs))))
    (cons (concat (mapconcat (lambda (n) (let ((l (neomoon-fx--prop n :layer))) (if (functionp l) (funcall l) l))) names "\n")
                  "\nfn mainImage(fragCoord: vec2<f32>) -> vec4<f32> {
  let res = u.iResolution.xy;
  let p = vec2<f32>(fragCoord.x, res.y - fragCoord.y);
  var c = textureSample(iChannel0, iChannel0Sampler, p / res);\n"
                  (mapconcat (lambda (n) (format "  c = layer_%s(p, c);\n" n)) names "")
                  "  return c;\n}\n")
          (mapcan (lambda (n) (let ((u (funcall (neomoon-fx--prop n :uniforms))))
                                (and (consp u) (copy-sequence u))))
                  names))))

(defun neomoon-fx--refit ()
  "Install the shader of the effects that are on, or remove it when none is."
  (condition-case err
      (if (null neomoon-fx--on)
          (when neomoon-fx--origin (neomacs-frame-shader nil) (neomoon-fx--reset))
        (let* ((src (progn (setq neomoon-fx--origin (float-time)) ; what it comes with is on its own clock
                           (neomoon-fx--compose)))
               (epoch (neomacs-frame-shader (car src) nil (cdr src))))
          (neomoon-fx--reset)
          (unless (member (car src) neomoon-fx--seen)
            (push (car src) neomoon-fx--seen)
            (setq neomoon-fx--held (+ (float-time) neomoon-fx-compile)))
          (pcase-dolist (`(,name . ,value) (cdr src)) (puthash name value neomoon-fx--sent))
          (setq neomoon-fx--origin (if (floatp epoch) epoch (float-time)))
          (neomoon-fx--cap)   ; a new shader has none
          (mapc #'neomoon-fx-update neomoon-fx--on)))
    (error (neomoon-fx--refuse (format "the shader was refused, effects are off: %s"
                                  (error-message-string err))))))

(defun neomoon-fx--refuse (text)
  "Turn every effect off for the session and log TEXT once, without a window."
  (let ((first (null neomoon-fx--refused)))
    (setq neomoon-fx--refused (cl-union (mapcar #'car neomoon-fx--defs) neomoon-fx--refused))
    (mapc #'neomoon-fx-off (copy-sequence neomoon-fx--on))
    (setq neomoon-fx--marks nil)   ; else each draw and scroll measures them for nothing
    (neomoon-fx--reset)
    (when first
      (message "neomoon-fx: %s" text)
      (neomoon-report 'warning 'neomoon-fx text))))

(defun neomoon-fx-on (name)
  "Switch the effect NAME on (installing the shader); non-nil when drawn."
  (cond ((memq name neomoon-fx--on) t)
        ((not (neomoon-fx-available-p)) nil)
        (t (push name neomoon-fx--on)
           (push (cons name (mapcar (lambda (p) (neomoon-subscribe p (lambda (_) (neomoon-fx-update name))))
                                    (neomoon-fx--prop name :reads)))
                 neomoon-fx--subs)
           (neomoon-fx--refit)
           (and (memq name neomoon-fx--on) t))))

(defun neomoon-fx-off (name)
  "Switch the effect NAME off; the shader goes with the last."
  (when (memq name neomoon-fx--on)
    (setq neomoon-fx--on (delq name neomoon-fx--on))
    (mapc #'neomoon-unsubscribe (cdr (assq name neomoon-fx--subs)))
    (setq neomoon-fx--subs (assq-delete-all name neomoon-fx--subs))
    (unless (memq name neomoon-fx--refused) (neomoon-fx--refit))))

(defun neomoon-fx-retry ()
  "Allow the refused effects again."
  (setq neomoon-fx--refused nil))

(defun neomoon-fx-update (name)
  "Write the uniforms of the effect NAME that changed; off when it is `:idle'.
While a new shader compiles, all that changes is written once at the end."
  (when (memq name neomoon-fx--on)
    (let ((u (funcall (neomoon-fx--prop name :uniforms))) (wait (- neomoon-fx--held (float-time))))
      (cond ((eq u :idle) (neomoon-fx-off name))
            ((> wait 0) (neomoon-defer (lambda () (mapc #'neomoon-fx-update neomoon-fx--on)) wait 'neomoon-fx-held))
            (t (condition-case err (neomoon-fx--write u)
                 (error (neomoon-fx--refuse (format "%s lost the shader: %s" name (error-message-string err))))))))))

;;; Marks

(defconst neomoon-fx-slots 6 "Marks at a time.")

(defconst neomoon-fx--kinds '(glow pulse caret led spin) "Mark kinds; the shader's kind is the position plus one.")

(defvar neomoon-fx--kinds-more nil "The one-shot kinds apps added, after those: (KIND . WGSL).")

(defconst neomoon-fx--rest 0.6 "Seconds after its end that a one-shot mark stays in its slot.")

(defvar neomoon-fx--binds nil "The bindings: (VIEW . FUNCTION).")

(defconst neomoon-fx--marks-wgsl "
fn shot(p: vec2<f32>) -> vec3<f32> { return textureSampleLevel(iChannel0, iChannel0Sampler, p / u.iResolution.xy, 0.0).rgb; }
fn grey(c: vec3<f32>) -> vec3<f32> { return vec3<f32>(dot(c, vec3<f32>(0.299, 0.587, 0.114))); }
fn mark(p: vec2<f32>, s: f32, a: vec4<f32>, b: vec4<f32>, base: vec4<f32>) -> vec4<f32> {
  let kind = floor(b.z / 262144.0);
  let code = b.z - kind * 262144.0;
  let rgb = vec3<f32>(code % 64.0, floor(code / 64.0) % 64.0, floor(code / 4096.0)) / 63.0;
  let q = p - a.xy * s;
  let size = a.zw * s;
  if (kind < 0.5 || min(size.x, size.y) <= 0.0 || q.x < 0.0 || q.y < 0.0 || q.x > size.x || q.y > size.y) { return base; }
  let t = u.iTime - b.x;
  let x = t / max(b.y - b.x, 0.001);
  let r = min(size.x, size.y) * 0.5;
  let c = q - size * 0.5;
  var k = 0.0;
  var w = b.w;
  var px = base.rgb;
  if (kind < 1.5) { k = select(0.0, (1.0 - x) * (1.0 - x), x >= 0.0 && x < 1.0); }
  else if (kind < 2.5) { k = select(0.0, (1.0 - x) * min(1.0, x / 0.12), x >= 0.0 && x < 1.0); }
  else if (kind < 3.5) { k = select(0.0, 0.6 + 0.4 * sin(t * 5.0), q.x < 3.0 * s); }
  else if (kind < 4.5) { k = (1.0 - smoothstep(0.55, 0.8, length(c) / r)) * (0.7 + 0.3 * sin(t * 3.0)); }
  else if (kind < 5.5) {
    let d = length(c) / r;
    let tail = 1.0 - fract(atan2(c.y, c.x) / 6.28318 - t * 0.9);
    k = smoothstep(0.5, 0.6, d) * (1.0 - smoothstep(0.8, 0.9, d)) * tail * tail;
  }\n")

(defun neomoon-fx--pack (kind rgb)
  "KIND (a symbol) and RGB (three floats) as one integer float.
Three 6-bit channels, then the kind."
  (float (+ (cl-loop for ch below 3 for scale = 1 then (* scale 64)
                     sum (* scale (round (* 63 (max 0.0 (min 1.0 (aref rgb ch)))))))
            (* 262144 (1+ (cl-position kind (append neomoon-fx--kinds (mapcar #'car neomoon-fx--kinds-more))))))))

(defun neomoon-fx-defkind (kind wgsl)
  "Add the one-shot mark KIND, drawn by the statements WGSL, or replace it.
WGSL sets k, the light at the pixel q of the rect of size, from x (the
mark's progress, 0 to 1), t, s, a and b; it may set w, the strength, which
starts as b.w: the mark's :value, else its :strength.  It may also set px,
the pixel under the light: `shot' reads another one of the frame at a p,
`grey' takes the colour out."
  (unless (equal wgsl (alist-get kind neomoon-fx--kinds-more))
    (if-let* ((c (assq kind neomoon-fx--kinds-more))) (setcdr c wgsl)
      (setq neomoon-fx--kinds-more (append neomoon-fx--kinds-more (list (cons kind wgsl)))))
    (when (memq 'marks neomoon-fx--on) (neomoon-fx--refit))))

(defun neomoon-fx-rgb (color)
  "COLOR, a name or a palette role, as a vector of three floats.
What is neither a role nor a colour is dim: this runs in process filters."
  (let ((name (or (neomoon-theme-color color) (and (stringp color) color))))   ; nil is an error on a graphical GNU Emacs
    (apply #'vector (or (and name (color-name-to-rgb name)) (color-name-to-rgb (neomoon-theme-color 'dim))))))

(defun neomoon-fx--marks-uniforms ()
  "The uniforms of the marks effect, or `:idle'."
  (if (null neomoon-fx--marks) :idle
    (cl-loop for i below neomoon-fx-slots
             for m = (cdr (nth i neomoon-fx--marks))
             append (list (cons (intern (format "ma%d" i)) (if m (apply #'vector (or (plist-get m :rect) '(0 0 0 0))) [0 0 0 0]))
                          (cons (intern (format "mb%d" i))
                                (if m (vector (neomoon-fx-time (plist-get m :start)) (neomoon-fx-time (plist-get m :end))
                                              (neomoon-fx--pack (plist-get m :kind) (plist-get m :rgb))
                                              (plist-get m :strength))
                                  [0 0 0 0]))))))

(neomoon-deffx marks
  :layer (lambda ()
           (concat neomoon-fx--marks-wgsl
                   (cl-loop for (_ . wgsl) in neomoon-fx--kinds-more for n from 6
                            concat (format "  else if (kind < %d.5) {\n%s  }\n" n wgsl))
                   "  return vec4<f32>(mix(px, rgb, clamp(k * w, 0.0, 1.0)), base.a);\n}\n
fn layer_marks(p: vec2<f32>, base: vec4<f32>) -> vec4<f32> {
  let s = max(u.iResolution.z, 1.0);
  var c = base;\n"
                   (mapconcat (lambda (i) (format "  c = mark(p, s, u_ma%d(), u_mb%d(), c);\n" i i))
                              (number-sequence 0 (1- neomoon-fx-slots)) "")
                   "  return c;\n}\n"))
  :uniforms #'neomoon-fx--marks-uniforms)

(defun neomoon-fx-top (win)
  "The frame's pixel row that `pos-visible-in-window-p' counts from in WIN.
That is above a header line; `window-inside-pixel-edges' starts below it."
  (nth 1 (window-pixel-edges win)))

(defun neomoon-fx--box (win beg end where)
  "The frame rect of the text BEG to END in WIN, as WHERE says.
`node' is all its lines; `line' or `end' a square after its first or last."
  (let* ((start (float-time)) (e (window-inside-pixel-edges win)) (h (frame-char-height (window-frame win)))
         (stop (save-excursion (goto-char (if (eq where 'line) beg end))
                               (if (eq where 'line) (line-end-position) (progn (skip-chars-backward " \t\n" beg) (point)))))
         (top (pos-visible-in-window-p (if (eq where 'node) beg stop) win t))
         (bot (and top (pos-visible-in-window-p (max beg (1- end)) win t))))
    (neomoon-sched-note "neomoon-fx--box (measuring a row)" start)
    (when (and top bot)
      (if (eq where 'node)
          (list (nth 0 e) (+ (neomoon-fx-top win) (nth 1 top)) (- (nth 2 e) (nth 0 e)) (+ h (- (nth 1 bot) (nth 1 top))))
        (list (+ (nth 0 e) (nth 0 top) 2) (+ (neomoon-fx-top win) (nth 1 top)) h h)))))

(defun neomoon-fx-node-rect (buf key where)
  "The frame rect of node KEY of the view BUF as WHERE says.
See `neomoon-fx--box'; nil when the node is off screen."
  (with-current-buffer buf
    (when-let* ((beg (neomoon-view-pos key))
                (win (get-buffer-window buf t)))
      (neomoon-fx--box win beg (or (next-single-property-change beg 'neomoon-node) (point-max)) where))))

(defun neomoon-fx--rect (spot)
  "SPOT as a frame rect.
SPOT is a rect, a function returning one, or (BUFFER NODE-KEY WHERE)."
  (cond ((functionp spot) (funcall spot))
        ((numberp (car spot)) spot)
        (t (apply #'neomoon-fx-node-rect spot))))

;; Each shader frame draws the whole frame again, also with every mark scrolled off screen (12-25).
(defun neomoon-fx--marks-show ()
  "Have the shader draw the marks; nil when it cannot.
Its layer goes 5 s after the last left the screen: coming back builds it again."
  (let ((lit (lambda () (seq-some (lambda (m) (plist-get (cdr m) :rect)) neomoon-fx--marks))))
    (unless (memq 'marks neomoon-fx--refused)
      (when (funcall lit) (neomoon-sched-cancel 'neomoon-fx-rest) (neomoon-fx-on 'marks))
      (neomoon-fx-update 'marks)
      (when (and (memq 'marks neomoon-fx--on) (not (funcall lit)))
        (neomoon-defer (lambda () (unless (funcall lit) (neomoon-fx-off 'marks))) 5 'neomoon-fx-rest))
      (not (memq 'marks neomoon-fx--refused)))))

(defun neomoon-fx-mark (key kind spot rgb &rest props)
  "Start or update the mark KEY of KIND over SPOT in RGB; KEY, or nil.
Nil means nothing is drawn and the text stands alone.
KIND is `glow' or `pulse' (one-shot: :duration seconds, :strength), a kind
of `neomoon-fx-defkind' (one-shot; :value is what its shader reads), or the
persistent `caret', `led' or `spin'; no one-shot with
`neomoon-reduced-motion'.  Marking an existing KEY keeps its start
unless :restart is non-nil."
  (let* ((old (alist-get key neomoon-fx--marks nil nil #'equal))
         (once (not (memq kind '(caret led spin)))) (now (float-time))
         (m (list :kind kind :spot spot :rgb rgb :strength (float (or (plist-get props :value) (plist-get props :strength) 0.3))
                  :start (if (and old (not (plist-get props :restart)) (eq kind (plist-get old :kind))) (plist-get old :start) now)
                  :end 0.0)))
    (when (and (or old (< (length neomoon-fx--marks) neomoon-fx-slots)) (neomoon-fx-available-p)
               (not (and once neomoon-reduced-motion)))
      (plist-put m :end (+ (plist-get m :start) (if once (or (plist-get props :duration) 1.0) 1e6)))
      ;; text just changed: its old rect, or none, until the display caught up, measuring now lays out the window
      (plist-put m :rect (if (numberp (car-safe spot)) spot
                           (neomoon-defer #'neomoon-fx--place-now 0.03 'neomoon-fx-place) (plist-get old :rect)))
      (setf (alist-get key neomoon-fx--marks nil nil #'equal) m)
      (if (not (neomoon-fx--marks-show))
          (setq neomoon-fx--marks (cl-remove key neomoon-fx--marks :key #'car :test #'equal))
        (when once (neomoon-defer #'neomoon-fx--sweep (+ (- (plist-get m :end) now) neomoon-fx--rest) 'neomoon-fx-sweep))
        key))))

(defun neomoon-fx-unmark (key)
  "End the mark KEY; the shader goes with the last effect."
  (when (assoc key neomoon-fx--marks)
    (setq neomoon-fx--marks (cl-remove key neomoon-fx--marks :key #'car :test #'equal))
    (neomoon-fx--marks-show)))

(defun neomoon-fx--sweep ()
  "Free the one-shot marks that ended; re-arm for the next to end."
  (let ((now (float-time)) next)
    (dolist (m (copy-sequence neomoon-fx--marks))
      (let ((end (plist-get (cdr m) :end)))
        (cond ((> (- end (plist-get (cdr m) :start)) 1e5))
              ((> now (+ end neomoon-fx--rest)) (neomoon-fx-unmark (car m)))
              (t (setq next (min (or next 1e9) (+ end neomoon-fx--rest)))))))
    (when next (neomoon-defer #'neomoon-fx--sweep (- next now) 'neomoon-fx-sweep))))

(defun neomoon-fx--place-now ()
  "Measure the marks again; the mark of a killed buffer ends."
  (setq neomoon-fx--marks (cl-remove-if (lambda (m) (let ((b (car-safe (plist-get (cdr m) :spot)))) (and (bufferp b) (not (buffer-live-p b)))))
                                        neomoon-fx--marks))
  (dolist (m neomoon-fx--marks) (plist-put (cdr m) :rect (neomoon-fx--rect (plist-get (cdr m) :spot))))
  (neomoon-fx--marks-show))

(defun neomoon-fx--place (&rest _)
  "Place the marks again after a draw, scroll or resize (one 0.1 s job)."
  (when neomoon-fx--marks (neomoon-defer #'neomoon-fx--place-now 0.1 'neomoon-fx-place)))

;;; Bindings

(defun neomoon-fx-bind (view fn)
  "Have FN, called in each visible buffer of VIEW, return the marks it wants.
Each is (KEY KIND NODE-KEY WHERE RGB . PROPS), the persistent kinds; FN may
also fire one-shots itself.  A mark of an earlier call not returned ends."
  (setf (alist-get view neomoon-fx--binds) fn))

(defvar-local neomoon-fx--owned nil "The keys of the marks this view buffer's binding holds.")

(defvar-local neomoon-fx--bound-at nil "The `neomoon-view-drawn-at' the bindings last ran at.")
(defun neomoon-fx--bound (buf fn)
  "Run the binding FN for the view buffer BUF and reconcile its marks."
  (with-current-buffer buf
    (let ((want (funcall fn buf)))
      (dolist (k (cl-set-difference neomoon-fx--owned (mapcar #'car want) :test #'equal)) (neomoon-fx-unmark k))
      (setq neomoon-fx--owned
            (cl-loop for (key kind node where rgb . props) in want
                     when (apply #'neomoon-fx-mark key kind (list buf node where) rgb props) collect key)))))

(defun neomoon-fx--flush ()
  "After the views drew: run the bindings of those on screen, then place marks."
  (when (neomoon-fx-available-p)
    (dolist (buf (neomoon-view-buffers))
      (when-let* (((get-buffer-window buf t))
                  ((not (equal (neomoon-view-drawn-at buf) (buffer-local-value 'neomoon-fx--bound-at buf)))) ; rendered since
                  (fn (alist-get (neomoon-view-name buf) neomoon-fx--binds)))
        (with-current-buffer buf (setq neomoon-fx--bound-at (neomoon-view-drawn-at buf)))
        (neomoon-fx--bound buf fn))))
  (neomoon-fx--place))

(add-hook 'neomoon-state-flush-hook #'neomoon-fx--flush 90)

;; Neomacs scrolls natively only with window-scroll-functions and pre-command-hook empty (12-17):
;; scrolls are noticed before redisplay instead.
(defvar neomoon-scroll-functions nil "Called with (WINDOW START) when a window's start moved.")

(defvar-local neomoon-scroll--late nil "The functions `neomoon-scroll--quiet' took out of `pre-command-hook'.")

(defun neomoon-scroll--quiet ()
  "Keep an emptied `pre-command-hook' of the current buffer empty.
`add-hook' without LOCAL fills a local value that has no t (each cursor blink
did), and native scrolling goes off.  What is found runs once, after the next
command; an open menu or a mouse drag keeps its function, which ends it."
  (when (and (local-variable-p 'pre-command-hook) (consp pre-command-hook) (not (or (memq t pre-command-hook) (bound-and-true-p transient--prefix) overriding-terminal-local-map)))
    (setq neomoon-scroll--late (seq-union (remq 'transient--pre-command pre-command-hook) neomoon-scroll--late))
    (setq-local pre-command-hook nil)))

(defun neomoon-scroll--notice (win)
  "Run `neomoon-scroll-functions' in WIN's buffer when its start moved."
  (when (window-live-p win)
    (when (neomoon-view-name (window-buffer win))
      (with-current-buffer (window-buffer win) (neomoon-scroll--quiet)))
    (let ((start (window-start win)))
      (unless (eql start (window-parameter win 'neomoon-scroll-start))
        (set-window-parameter win 'neomoon-scroll-start start)
        (with-current-buffer (window-buffer win) (run-hook-with-args 'neomoon-scroll-functions win start))))))

(add-hook 'pre-redisplay-functions #'neomoon-scroll--notice)
(add-hook 'neomoon-scroll-functions #'neomoon-fx--place)

;; A touchpad sends more steps a second than are drawn, and each was a command and a redisplay of
;; its own: the queue grew and the text ran on behind the fingers (12-22).  After a step the frame
;; is drawn, then all that came in the meantime is one step.  It happens after a command: a hook
;; before it, a remap or an advice of `pixel-scroll-precision' would each end native scrolling.

(defun neomoon-scroll--pixels (event)
  "The pixels EVENT scrolls up (below 0: down) when it is a precise wheel event."
  (and (consp event) (progn (ignore (event-modifiers event)) t)   ; first: it parses the symbol, which `event-basic-type' only reads
       (memq (event-basic-type event) '(wheel-up wheel-down))
       (let ((y (cdr-safe (nth 4 event)))) (and (numberp y) y))))

(defun neomoon-scroll--join (a b)
  "The wheel events A and B as one step, or nil when they are two.
They are one in the same window with the same modifiers and direction, and
shorter together than the window: a longer step scrolls by lines."
  (let ((ya (neomoon-scroll--pixels a)) (yb (neomoon-scroll--pixels b)) (win (posn-window (event-start a)))
        (mods (lambda (e) (seq-difference (event-modifiers e) '(click double triple)))))
    (and ya yb (eq (event-basic-type a) (event-basic-type b))
         (eq win (posn-window (event-start b))) (eq (posn-area (event-start a)) (posn-area (event-start b)))
         (equal (funcall mods a) (funcall mods b))
         (< (abs (+ ya yb)) (window-text-height (if (windowp win) win (frame-selected-window win)) t))
         (let ((sum (copy-sequence b)))
           (setf (nth 4 sum) (cons (+ (or (car (nth 4 a)) 0) (or (car (nth 4 b)) 0)) (+ ya yb)))
           sum))))

(defun neomoon-scroll--merge ()
  "After a scroll step: draw it, then make the steps that wait one.
Other input keeps its place: the first event that is no part of the step
ends it and is read after it."
  (when neomoon-scroll--late
    (with-demoted-errors "neomoon-scroll: %S" (mapc #'funcall (prog1 neomoon-scroll--late (setq neomoon-scroll--late nil)))))
  (when (and (eq this-command 'pixel-scroll-precision) (not executing-kbd-macro) (input-pending-p))
    (redisplay)
    (let (step other next)
      (while (and (not other) (input-pending-p) (setq next (read-event nil nil 0)))
        (cond ((and (not step) (neomoon-scroll--pixels next)) (setq step next))
              ((and step (neomoon-scroll--join step next)) (setq step (neomoon-scroll--join step next)))
              (t (setq other next))))
      (setq unread-command-events (append (and step (list step)) (and other (list other)) unread-command-events)))))

(add-hook 'post-command-hook #'neomoon-scroll--merge 90)

(declare-function pixel-scroll-precision "pixel-scroll" (event))

(defun neomoon-scroll--mend (data _context)
  "Take the step again that failed with DATA for want of a redisplay.
With a header line Neomacs finds no text under the top of a window whose
last step is not drawn yet, and the step down fails."
  (when (and (eq this-command 'pixel-scroll-precision) (equal data '(wrong-type-argument integer-or-marker-p nil))
             (neomoon-scroll--pixels last-command-event))
    (redisplay)
    (ignore-errors (pixel-scroll-precision last-command-event) t)))

(add-hook 'neomoon-heal-mend-functions #'neomoon-scroll--mend)

(defun neomoon-frame--drag-mend (data _context)
  "End the drag of a divider whose window is gone, which failed with DATA.
`mouse-drag-line' holds the window; laid out afresh under the drag, every
movement failed until the button came up (12-24, a thousand times).  Without
its map the next command ends the drag, as `set-transient-map' does."
  (when (and (eq track-mouse 'dragging) (string-suffix-p "is not a valid window" (error-message-string data)))
    (setq overriding-terminal-local-map nil)
    t))

(add-hook 'neomoon-heal-mend-functions #'neomoon-frame--drag-mend)

(add-hook 'window-size-change-functions #'neomoon-fx--place)

;;;; Scroll margin

;; Not `scroll-margin': redisplay would enforce it after a wheel event too, and pull the window back
;; to point, so that no pixel scroll got past it in either direction (12-13).  It stays 0: a key that
;; moved point moves the window, once, after the command.  Text drawn since pushes point to the edge
;; again; for that one redisplay `scroll-margin' is on, which costs no measuring (the user, 12-27).

(defconst neomoon-scroll-margin 15
  "Lines kept between point and the window's top or bottom when a key moves point.
Fewer in a small window (`maximum-scroll-margin').  The wheel, touch and the
scroll commands move the window as far as they like; `scroll-margin' stays 0.")

(defvar neomoon-scroll--last nil "(WINDOW . MARKER): the selected window and point after the last command.")

(defvar neomoon-scroll--held nil "The window where a key placed point last, nil since it was scrolled by hand.")
(defvar-local neomoon-scroll--drawn nil "The `neomoon-view-drawn-at' the margin was last kept at.")

(defun neomoon-scroll--follow ()
  "After the views drew: the next redisplay keeps the margin round a placed point."
  (when-let* ((win neomoon-scroll--held) ((eq win (selected-window))) (buf (window-buffer win)) (at (neomoon-view-drawn-at buf)))
    (with-current-buffer buf
      (unless (equal at neomoon-scroll--drawn)
        (setq neomoon-scroll--drawn at)
        (setq-local scroll-margin neomoon-scroll-margin)
        (neomoon-defer (lambda () (neomoon-scroll--let-go buf)) 0.05 (list 'neomoon-scroll-follow buf))))))

(defun neomoon-scroll--let-go (buf)
  "Let the windows of BUF scroll past point again."
  (when (and (buffer-live-p buf) (buffer-local-value 'neomoon-scroll--drawn buf))   ; not one the user set in a file
    (with-current-buffer buf (kill-local-variable 'scroll-margin))))

(add-hook 'neomoon-state-flush-hook #'neomoon-scroll--follow 80)

(defun neomoon-scroll--command-p (command)
  "Whether COMMAND scrolls or places the window itself."
  (and (symbolp command)
       (or (get command 'scroll-command) (string-match-p "scroll\\|recenter" (symbol-name command)))))

(defun neomoon-scroll-margin-keep ()
  "After a command: a key that moved point keeps `neomoon-scroll-margin' around it."
  (let* ((win (selected-window)) (marker (cdr neomoon-scroll--last))
         (moved (not (and (eq (car neomoon-scroll--last) win) (eq (marker-buffer marker) (current-buffer))
                          (= marker (point)))))
         ;; a mouse, wheel or touch event is a list
         (by-hand (or (consp last-command-event) (neomoon-scroll--command-p this-command))))
    (when (eq (window-buffer win) (current-buffer))
      (setq neomoon-scroll--last (cons win (set-marker (or marker (make-marker)) (point))))
      (cond (by-hand (setq neomoon-scroll--held nil) (neomoon-scroll--let-go (current-buffer)))
            (moved (setq neomoon-scroll--held win)))
      (when (and moved (not by-hand) (not (eq this-command 'self-insert-command)))   ; a typed letter stays on its line
        (let* ((height (floor (window-screen-lines)))
               (margin (min neomoon-scroll-margin (floor (* height maximum-scroll-margin))))
               (top (save-excursion (vertical-motion (- margin) win) (point)))
               (under (save-excursion (cons (vertical-motion margin win) (point))))
               ;; no empty space past the end; a window's height of rows is counted only when they do not all show
               (low (if (or (< (cdr under) (window-end win)) (= (cdr under) (window-end win) (point-max))) (point-min) (save-excursion (vertical-motion (- (- height 1 (car under))) win) (point))))
               (to (max low (min (window-start win) top))))
          (unless (or (<= margin 0) (= to (window-start win)))
            (set-window-start win to t)   ; t: redisplay never moves point for it
            (set-window-vscroll win 0 t)))))))

;;;; Pointer

;; A window command's event whose position names the frame (a press outside every window, the tab bar,
;; a Neomacs position), none in the buffer (12-13) or one past a text that shrank since (12-23): fixed once, here.

(defun neomoon-pointer--window-posn (posn)
  "The position in the window under POSN's pixel, or nil."
  (when-let* (((null (posn-area posn))) (xy (posn-x-y posn))
              (at (posn-at-x-y (car xy) (cdr xy) (posn-window posn))) ((windowp (posn-window at))) ((integerp (posn-point at))))
    at))

(defun neomoon-pointer-fix ()
  "Point a window command's frame or pointless positions at text, or drop it."
  (let ((keys (append (this-command-keys-vector) nil)))
    (dolist (p (cdr-safe last-command-event))
      (when (and (consp p) (or (framep (car p)) (and (windowp (car p)) (null (posn-area p)) (not (<= 1 (or (posn-point p) 0) (1+ (buffer-size (window-buffer (car p))))))))
                 (not (memq (posn-area p) keys)))   ; last: it fails on a touchpad step's pixels, (0 . 113.0) (12-24)
        (if-let* ((at (neomoon-pointer--window-posn p)))
            (progn (setcar p (car at)) (setcdr p (cdr at)))
          (setq this-command #'ignore))))))

(add-hook 'pre-command-hook #'neomoon-pointer-fix)


;;;; Confirm

;; The mouse gestures of a `neomoon-widget-button' with `:confirm' `hold' or `drag'.  A hold acts as
;; soon as it is full (the user, 12-24), a drag on its release.

;; hold: the button fills from the left while it is held
(neomoon-fx-defkind 'hold "    k = select(0.0, select(0.15, 1.0, q.x < x * size.x), x >= 0.0 && x < 1.0);\n")

(defvar neomoon-confirm--down nil
  "(KIND TIME X WINDOW POS TEXT FINGER) of the press being held or dragged, or nil.
FINGER is where in the frame a finger went down, nil for the mouse.")

(defvar neomoon-confirm-map
  (define-keymap "<down-mouse-1>" #'neomoon-confirm-down "<mouse-1>" #'neomoon-confirm-up
    "<drag-mouse-1>" #'neomoon-confirm-up "<double-down-mouse-1>" #'neomoon-confirm-down
    "<double-mouse-1>" #'neomoon-confirm-up "RET" #'neomoon-widget-press)
  "The keymap of a hold or drag button.")

(setf (alist-get 'hold neomoon-widget-confirm-maps) neomoon-confirm-map
      (alist-get 'drag neomoon-widget-confirm-maps) neomoon-confirm-map)

(defun neomoon-confirm--span (win pos)
  "The start and end of the widget at POS in WIN's buffer."
  (with-current-buffer (window-buffer win)
    (let ((act (get-text-property pos 'neomoon-widget-act)))
      (cons (if (and (> pos (point-min)) (eq act (get-text-property (1- pos) 'neomoon-widget-act)))
                (previous-single-property-change pos 'neomoon-widget-act nil (point-min))
              pos)
            (next-single-property-change pos 'neomoon-widget-act nil (point-max))))))

(defun neomoon-confirm--width (win pos)
  "The pixels a drag of the widget at POS in WIN must go."
  (or neomoon-confirm-drag-distance
      (let ((s (neomoon-confirm--span win pos)))
        (* (- (cdr s) (car s)) (frame-char-width (window-frame win))))))

(defun neomoon-confirm--rect (win pos)
  "The frame rect of the widget at POS in WIN, or nil when off screen."
  (let ((s (neomoon-confirm--span win pos)) (e (window-inside-pixel-edges win)))
    (when-let* ((xy (pos-visible-in-window-p (car s) win t)))
      (list (+ (nth 0 e) (nth 0 xy)) (+ (neomoon-fx-top win) (nth 1 xy))
            (neomoon-confirm--width win pos) (frame-char-height (window-frame win))))))

(defun neomoon-confirm--hint (kind)
  "What to do with a button of KIND."
  (if (eq kind 'hold) (format "◉ Hold %gs to confirm" neomoon-confirm-hold-time)
    "◂ Drag left to confirm"))

(defun neomoon-confirm--show (kind win pos)
  "Light the button of KIND at POS in WIN: a GPU mark, else the hint."
  (unless (and (fboundp 'neomoon-fx-mark) (display-graphic-p)
               (let ((rect (neomoon-confirm--rect win pos)))
                 (and rect (if (eq kind 'hold)
                               (neomoon-fx-mark 'neomoon-confirm 'hold rect (neomoon-fx-rgb 'warn) :strength 0.6
                                           :duration neomoon-confirm-hold-time :restart t)
                             (neomoon-fx-mark 'neomoon-confirm 'led rect (neomoon-fx-rgb 'warn))))))
    (message "%s" (neomoon-confirm--hint kind))))

(defun neomoon-confirm--bar (share)
  "SHARE, 0 to 1, as a ten-step text bar."
  (let ((n (max 0 (min 10 (floor (* 10 share))))))
    (concat (make-string n ?▰) (make-string (- 10 n) ?▱))))

(defun neomoon-confirm--text (win pos)
  "The text of the widget at POS in WIN."
  (let ((s (neomoon-confirm--span win pos)))
    (with-current-buffer (window-buffer win) (buffer-substring-no-properties (car s) (cdr s)))))

(defun neomoon-confirm--act ()
  "Do what the pressed button says, with a pulse where it was."
  (pcase-let* ((`(,_ ,_ ,_ ,win ,pos . ,_) neomoon-confirm--down) (rect (neomoon-confirm--rect win pos)))
    (setq neomoon-confirm--down nil)
    (neomoon-fx-unmark 'neomoon-confirm)
    (unless (and rect (display-graphic-p) (neomoon-fx-mark 'neomoon-confirm-done 'pulse rect (neomoon-fx-rgb 'done) :strength 0.8 :duration 0.5 :restart t))
      (message "%s" (neomoon-confirm--bar 1)))
    (with-current-buffer (window-buffer win)
      (neomoon-widget-run (get-text-property pos 'neomoon-widget-act)))))

(defun neomoon-confirm--full ()
  "The hold is full: act, if the pointer is still on the same button.
Input that waits goes first: after a stall it may be a short press's release."
  (pcase neomoon-confirm--down
    ((guard (input-pending-p)) (neomoon-defer #'neomoon-confirm--full 0.03 'neomoon-confirm))
    (`(hold ,_ ,_ ,win ,pos ,text ,finger)
     (when (and (window-live-p win) (get-text-property pos 'neomoon-widget-act (window-buffer win))
                (equal text (neomoon-confirm--text win pos))
                (if finger (neomoon-confirm--finger-on-p win pos finger) (neomoon-confirm--mouse-on-p win pos)))
       ;; the release still comes: it must not click what is drawn there by then
       (set-transient-map (define-keymap "<mouse-1>" #'ignore "<drag-mouse-1>" #'ignore "<double-mouse-1>" #'ignore))
       (neomoon-confirm--act)))))

(defun neomoon-confirm--finger-on-p (win pos from)
  "Non-nil when the finger that went down at FROM is still on the button.
Asked of the finger alone, not of what is drawn under it: on the phone the
hint opens the echo area's row, which moves the text (12-26)."
  (when-let* ((now (touch-screen-last-drag-position)))
    (and (< (abs (- (car now) (car from))) (neomoon-confirm--width win pos))
         (< (abs (- (cdr now) (cdr from))) (* 2 (frame-char-height (window-frame win)))))))

(defun neomoon-confirm--mouse-on-p (win pos)
  "Non-nil when the mouse pointer is on the widget at POS in WIN."
  (pcase-let ((`(,frame ,x . ,y) (mouse-pixel-position)) (e (window-inside-pixel-edges win)))
    (when-let* (((eq frame (window-frame win))) (x) (y)
                (at (posn-at-x-y (- x (nth 0 e)) (- y (nth 1 e)) win))
                (p (posn-point at)))
      (and (eq (posn-window at) win) (integerp p)
           (eq (get-text-property p 'neomoon-widget-act (window-buffer win))
               (get-text-property pos 'neomoon-widget-act (window-buffer win)))))))

(defun neomoon-confirm-down (event)
  "Remember the press EVENT on a hold or drag button and light it."
  (interactive "e")
  (let* ((posn (event-start event)) (win (posn-window posn)) (pos (posn-point posn))
         (kind (and (window-live-p win) (integerp pos)
                    (get-text-property pos 'neomoon-widget-confirm (window-buffer win)))))
    (setq neomoon-confirm--down (and kind (list kind (posn-timestamp posn) (car (posn-x-y posn)) win pos (neomoon-confirm--text win pos)
                                                (touch-screen-last-drag-position))))
    (neomoon-sched-cancel 'neomoon-confirm)
    (when kind (neomoon-confirm--show kind win pos))
    (when (eq kind 'hold) (neomoon-defer #'neomoon-confirm--full neomoon-confirm-hold-time 'neomoon-confirm))))

(defun neomoon-confirm--share (end)
  "How far the press ending at the posn END got, 1 or more to confirm."
  (pcase-let ((`(,kind ,t0 ,x0 ,win ,pos ,text . ,_) neomoon-confirm--down))
    (cond ((not (and (eq (posn-window end) win) (equal text (neomoon-confirm--text win pos)))) 0)   ; a draw can put another there
          ((eq kind 'hold)
           (if (eq (get-text-property (or (posn-point end) 0) 'neomoon-widget-act (window-buffer win))
                   (get-text-property pos 'neomoon-widget-act (window-buffer win)))
               (if (and t0 (posn-timestamp end))
                   (/ (- (posn-timestamp end) t0) 1000.0 neomoon-confirm-hold-time)
                 0)
             0))
          ;; at the window's left edge there is less room than the button is wide
          (t (let ((width (neomoon-confirm--width win pos)))
               (/ (float (- x0 (car (posn-x-y end)))) (max 1 (/ width 2.0) (min width (* 0.8 x0)))))))))

(defun neomoon-confirm-up (event)
  "End the press of a hold or drag button with EVENT: act, or say how far."
  (interactive "e")
  (neomoon-sched-cancel 'neomoon-confirm)
  (when neomoon-confirm--down
    (let ((kind (car neomoon-confirm--down)) (share (neomoon-confirm--share (event-end event))))
      (if (>= share 1) (neomoon-confirm--act)
        (setq neomoon-confirm--down nil)
        (neomoon-fx-unmark 'neomoon-confirm)
        (message "%s %s" (neomoon-confirm--bar share) (neomoon-confirm--hint kind))))))

(provide 'neomoon-frame)
;;; neomoon-frame.el ends here
