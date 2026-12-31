;;; neomoon-embed.el --- The compose box as part of a transcript or the timeline -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; You write to a session in the last entry of its chat, so all of a talk with an
;; agent is one buffer.  A phone writes in the foot: it sets `neomoon-embed-on' nil.
;;
;; A view of several agents has a card instead (the property `neomoon-embed-card' of its
;; name): r opens it under the message at point and closes it.  It names who gets the
;; message, is on their colour, and keeps one draft for the view.

;;;; Structure:

;; The compose buffer of `neomoon-talk' stays the one truth, with
;; its draft, history and ops.  A node is a second place to edit it: two nodes of
;; the transcript, `compose:head' (who it goes to) and `compose' (the text, then
;; a newline that is no part of it).  Each change goes to the other at once, and a
;; compose command runs in the compose buffer.  While point is in the text the
;; transcript buffer is writable and has the compose keys; the head and the last
;; newline are read-only text, so an edit cannot leave it.  A draw of the
;; transcript goes through `neomoon-view-draw-function', which keeps the undo.
;;
;; The card is the same text between `compose:head', the line from the message's dot, and
;; `compose:foot', its end with why a message would not go.  With one line of text they are
;; two rows high.  `compose:room' is free rows at the view's end, which a card there takes.
;; Its compose buffer is the view's, for one receiver at a time.  Only the lines below the
;; card may move: point in it does not ask for the scroll margin, and what is drawn above
;; it moves up (`neomoon-embed--hold').  Without a card on screen the line of point is held so.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'neomoon)
(require 'neomoon-core)
(require 'neomoon-frame)
(require 'neomoon-view)
(require 'neomoon-widget)
(require 'neomoon-transcript-tokens)
(require 'neomoon-transcript)
(require 'neomoon-talk)

(declare-function evil-normal-state "evil-states")
(declare-function evil-insert-state "evil-states")
(declare-function evil-normalize-keymaps "evil-core")
(defvar evil-state)

(defvar neomoon-embed-on t
  "Non-nil: you write in the chat, nil: in a box of its own in the foot.
Set before `neomoon-start'.")

;;;; The two buffers

(defvar neomoon-embed--syncing nil "Non-nil while a change goes from one buffer to the other.")
(defvar-local neomoon-embed--active nil "Non-nil while point is in the text of this transcript's node.")
(defvar-local neomoon-embed--before nil "The bounds of the text before the change under way.")
(defvar-local neomoon-embed--undo nil "(TEXT BEG . LIST): the undo of a text point has left.")

(defvar-local neomoon-embed--place nil "The key of the message the card is under, nil when it is closed.")
(defvar-local neomoon-embed--back nil "(KEY . OFFSET): where point was before it went to the card.")
(defvar-local neomoon-embed--rows nil "The rows the text of the card has on screen.")
(defvar-local neomoon-embed--still nil "Non-nil for the command that closed the card: it moves no line above.")

(defun neomoon-embed--card-p ()
  "Non-nil when this view has a card and no box at its end.
It is a function of the receiver and the key of the message the card is under
that gives the line saying which one that is, or nil when it need not be said."
  (get (neomoon-view-name) 'neomoon-embed-card))

(defun neomoon-embed--key ()
  "The name of the draft written in this view, or nil when none is."
  (cond ((neomoon-embed--card-p) (format "%s/%s" (neomoon-view-name) (or neomoon-view-arg "main")))
        ((eq (neomoon-view-name) 'transcript) (car (split-string neomoon-view-arg)))))

(defun neomoon-embed--role ()
  "Who gets what is written here."
  (if (neomoon-embed--card-p) (neomoon-talk-compose-role (neomoon-embed--box)) (neomoon-embed--key)))

(defun neomoon-embed--box ()
  "The compose buffer of this view, its changes followed here."
  (let ((box (if (neomoon-embed--card-p) (neomoon-talk-compose-open nil (neomoon-embed--key)) (neomoon-talk-compose-open (neomoon-embed--key)))))
    (with-current-buffer box (add-hook 'after-change-functions #'neomoon-embed--pull nil t))
    box))

(defun neomoon-embed--bounds ()
  "The text of this transcript's node, (BEG . END), or nil without one."
  (save-restriction
    (widen)   ; evil's commands run narrowed to it
    (when-let* (((neomoon-view-cell "compose")) (head (neomoon-view-pos "compose:head"))
                (beg (next-single-property-change head 'neomoon-node))
                (end (text-property-any beg (point-max) 'neomoon-embed-end t)))
      (cons beg end))))

(defun neomoon-embed--in-p (bounds &optional pos)
  "Whether POS (default point) is in BOUNDS, its end too."
  (and bounds (<= (car bounds) (or pos (point)) (cdr bounds))))

(defun neomoon-embed--margin (role tint &optional first)
  "The margin of a row of the card to ROLE, on TINT; the FIRST names them."
  (let* ((at (neomoon-transcript-token :cols :text)) (name (neomoon-transcript--from-to 'you role t))
         (scale (if (display-graphic-p) (face-attribute 'neomoon-name :height) 1))
         (col (max (neomoon-transcript-token :cols :speaker) (+ at 1 (ceiling (* (if (floatp scale) scale 1) (string-width name))))))
         (gap (lambda (col &optional face) (propertize " " 'display `(space :align-to ,col) 'face face))))
    (add-face-text-property 0 (length name) tint t name)
    (concat (funcall gap (neomoon-transcript-token :cols :time))
            (if first (propertize (neomoon-transcript-glyph :dot) 'face (neomoon-transcript-face 'dot (neomoon-transcript-colour :you)))
              (propertize (neomoon-transcript-glyph :gutter) 'face (neomoon-transcript-face 'gutter)))
            (funcall gap (1- at)) (funcall gap at tint) (and first name) (funcall gap col tint))))

(defun neomoon-embed--look ()
  "The look of the text: (FACE FIRST REST).
FIRST is the margin of its first row, REST that of the others."
  (if (neomoon-embed--card-p)
      (let* ((role (neomoon-embed--role)) (tint (neomoon-transcript-tint-in (neomoon-role-colour role))))
        (list tint (neomoon-embed--margin role tint t) (neomoon-embed--margin role tint)))
    (let* ((neomoon-transcript-tint (neomoon-transcript-tint-of 'compose))
           (prefix (get-text-property 0 'line-prefix
                                      (neomoon-transcript-logged (copy-sequence "\n") (neomoon-transcript-colour :you) nil nil nil
                                                                 (neomoon-transcript-token :cols :speaker)))))
      (list neomoon-transcript-tint prefix prefix))))

(defun neomoon-embed--dress (text)
  "Give TEXT, the node's with its last newline, its look.
TEXT is a string, or nil for the one in this buffer: typed text has no draw."
  (pcase-let* ((`(,face ,first ,rest) (neomoon-embed--look))
               (`(,beg . ,end) (if text (cons 0 (1- (length text))) (neomoon-embed--bounds)))
               (line (if text (string-search "\n" text) (save-excursion (goto-char beg) (min end (pos-eol))))))
    (add-text-properties beg (1+ end) (list 'face face 'line-prefix rest 'wrap-prefix rest 'pointer 'text) text)
    (put-text-property beg (1+ line) 'line-prefix first text)
    text))

(defun neomoon-embed--put-props (beg end)
  "Make BEG to END, just typed or put there, text of the node, and nothing else."
  (let ((buffer-undo-list t) (inhibit-read-only t) (inhibit-modification-hooks t))
    (set-text-properties beg end (list 'neomoon-node (nth 2 (neomoon-view-cell "compose"))))
    (save-restriction (widen) (neomoon-embed--dress nil))))   ; evil's commands run narrowed to it

(defun neomoon-embed--change (beg end)
  "Before a change of BEG to END: remember where the text was."
  (ignore beg end)
  (setq neomoon-embed--before (neomoon-embed--bounds)))

(defun neomoon-embed--push (beg end len)
  "Give the compose buffer the change of LEN characters into BEG to END."
  (when-let* (((not neomoon-embed--syncing)) (was neomoon-embed--before) ((<= (car was) beg (cdr was))))
    (neomoon-embed--put-props beg end)
    (let ((text (buffer-substring-no-properties beg end)) (at (- beg (car was) -1)) (whole (- (cdr was) (car was))))
      (with-current-buffer (neomoon-embed--box)
        (let ((neomoon-embed--syncing t) (inhibit-modification-hooks nil))   ; its draft is stored by its own hook
          (when (= (buffer-size) whole)
            (goto-char at) (delete-region at (+ at len)) (insert text)))))
    (unless (equal (neomoon-embed--text) (neomoon-embed--box-text)) (neomoon-embed--push-all))))

(defun neomoon-embed--text ()
  "What the node's text says."
  (pcase (neomoon-embed--bounds) (`(,beg . ,end) (buffer-substring-no-properties beg end)) (_ "")))

(defun neomoon-embed--box-text ()
  "What the compose buffer of this view says."
  (with-current-buffer (neomoon-embed--box) (buffer-substring-no-properties (point-min) (point-max))))

(defun neomoon-embed--push-all ()
  "Make the compose buffer say what the node says: the two were out of step."
  (let ((text (neomoon-embed--text)) (neomoon-embed--syncing t) (inhibit-modification-hooks nil))
    (with-current-buffer (neomoon-embed--box) (erase-buffer) (insert text))))

(defun neomoon-embed--pull (&rest _)
  "Make the nodes of this compose buffer's draft say what it says."
  (when-let* (((not neomoon-embed--syncing)) (neomoon-embed-on) (key (neomoon-talk-compose-key (current-buffer))))
    (let ((new (buffer-substring-no-properties (point-min) (point-max))))
      (dolist (buf (neomoon-view-buffers))
        (with-current-buffer buf
          (when-let* (((equal key (neomoon-embed--key))) (bounds (neomoon-embed--bounds)) (old (neomoon-embed--text)) ((not (equal old new))))
            (let* ((same (or (cl-mismatch old new) 0)) (beg (+ (car bounds) same))
                   (inhibit-read-only t) (inhibit-modification-hooks t) (neomoon-embed--syncing t))
              (save-excursion
                (goto-char beg)
                (delete-region beg (cdr bounds))
                (insert (substring new same))
                (neomoon-embed--put-props beg (point))))))))))

;;;; Drawing

(defun neomoon-embed-interrupt () "Interrupt the turn of this transcript's role." (neomoon-op-interrupt (neomoon-embed--role)))

(defun neomoon-embed--draw-head (data _role)
  "The line above the text; DATA is (KIND STATUS INTERRUPTIBLE).
The way to interrupt is there for as long as that can be done, held so that no
stray click does it (the user, 12-26)."
  (propertize
   (neomoon-transcript-logged
    (concat (propertize (string-trim (nth 1 data)) 'face (neomoon-transcript-face 'note))
            ;; a named action: a hold asks whether the button is still the same one
            (and (nth 2 data) (concat "  " (neomoon-widget-button "Hold to interrupt" 'danger #'neomoon-embed-interrupt :confirm 'hold)))
            "\n")
    (neomoon-transcript-colour :you) nil (neomoon-transcript-glyph :dot) "You" (neomoon-transcript-token :cols :speaker))
   'read-only "Not a part of your message" 'rear-nonsticky t))

(defun neomoon-embed--draw-text (_data _role)
  "The text of this view's compose buffer and the newline that ends it."
  (neomoon-embed--dress (concat (neomoon-embed--box-text) (propertize "\n" 'neomoon-embed-end t 'read-only "The end of your message"))))

(neomoon-transcript-register 'compose-head 'compose "who a message goes to" #'neomoon-embed--draw-head)
(neomoon-transcript-register 'compose (lambda (data) (if (cdr data) 'chat 'compose)) "the message you write" #'neomoon-embed--draw-text)

(defun neomoon-embed-nodes (role)
  "The nodes to write to ROLE in, unless that is in the foot."
  (when neomoon-embed-on
    (setq-local neomoon-view-draw-function #'neomoon-embed--draw)
    (add-hook 'post-command-hook #'neomoon-embed--track nil t)
    (list (list "compose:head" 'compose-head
                (with-current-buffer (neomoon-embed--box) (substring-no-properties (neomoon-talk-compose-target)))
                (and (neomoon-talk-interruptible-p role) t))
          (list "compose" 'compose))))

;;;; The card
;; The nodes of a view that has one are (KEY ROLE . DATA), DATA as in a transcript.

(defconst neomoon-embed-free 3 "The rows kept free at the view's end: the card of one line, and one more.")

(defun neomoon-embed--draw-edge (data role)
  "The rows above the card's text, or below it.
DATA is (KIND top) or (KIND bottom NOTE).
Without a note they are as high as one line together, so that a card moves what
is below it by whole rows.  Without images the one above is a plain row.
NOTE, (TEXT [LABEL COMMAND ARG]), is why a message would not go, and the button
that mends it."
  (pcase-let* ((`(,_ ,edge ,note) data) (top (eq edge 'top)) (cap neomoon-transcript--cap) (bare (neomoon-transcript-cap-face))
               (tint (neomoon-transcript-tint-in (neomoon-role-colour role))) (margin (neomoon-embed--margin role tint))
               (neomoon-transcript--joined (and top (neomoon-role-colour role)))
               (low (lambda (px) (neomoon-transcript--low-margin (1- (neomoon-transcript-token :cols :text)) px))))
    (propertize
     (concat
      (pcase note
        (`(,text . ,mend)
         (propertize (concat (propertize text 'face (list 'neomoon-error tint))
                             (pcase mend (`(,label ,command ,arg) (concat " " (neomoon-widget-button label 'primary (lambda () (funcall command arg))))))
                             (propertize "\n" 'face tint))
                     'line-prefix margin 'wrap-prefix margin)))
      (cond ((neomoon-widget-svg-p)
             (concat (and top (concat (funcall low (max 2 (- (frame-char-height) (* 2 cap)))) (propertize "\n" 'face bare)))
                     (funcall low cap) (neomoon-widget-cap edge cap tint) (propertize "\n" 'face bare)))
            (top (propertize "\n" 'line-prefix (neomoon-transcript--prefix nil (neomoon-transcript-token :cols :text))))))
     'read-only "Not a part of your message" 'rear-nonsticky t)))

(defun neomoon-embed--draw-room (data _role)
  "The free rows at the view's end; DATA is (KIND ROWS)."
  (neomoon-transcript-logged (make-string (nth 1 data) ?\n) (neomoon-transcript-colour :muted)))

(neomoon-transcript-register 'compose-edge 'chat "the ends of the card" #'neomoon-embed--draw-edge)
(neomoon-transcript-register 'compose-room 'chat "the free rows at the end" #'neomoon-embed--draw-room)

(defun neomoon-embed--free (taken)
  "The free rows left at the view's end, where the card has TAKEN its own or not."
  (if taken (max 1 (- neomoon-embed-free 1 (or neomoon-embed--rows 1))) neomoon-embed-free))

(defun neomoon-embed--said-p (node) "Whether NODE, (KEY ROLE KIND ...), is a message." (or (eq (nth 2 node) 'op) (memq (nth 2 node) neomoon-transcript-said)))

(defun neomoon-embed-card-nodes (nodes note &optional place)
  "NODES with the card in them where it is open, and the free rows.
It is under PLACE where the message it was opened on is not among them.
NOTE gives for the receiver why a message would not go, as
`neomoon-embed--draw-edge' has it, or nil.  A phone has no card."
  (if (not neomoon-embed-on) nodes
    (setq-local neomoon-view-draw-function #'neomoon-embed--draw)
    (add-hook 'post-command-hook #'neomoon-embed--track nil t)
    (let* ((last (or (cl-find-if #'neomoon-embed--said-p nodes :from-end t) (car (last nodes)))) (role (and neomoon-embed--place (neomoon-embed--role)))
           ;; the message can be gone, with its agent or its session: the draft is then written at the end
           (under (and role (or (assoc neomoon-embed--place nodes) (assoc place nodes) last)))
           (card (and role `(("compose:head" ,role compose-edge top) ("compose" ,role compose card)
                             ("compose:foot" ,role compose-edge bottom ,(funcall note role))))))
      (append (cl-loop for n in nodes
                       collect (if (and (eq n under) (neomoon-embed--said-p n)) (append n `((joined . ,role))) n)
                       when (eq n under) append card)
              (and (not under) card)
              (list (list "compose:room" nil 'compose-room (neomoon-embed--free (and role (eq under last)))))))))

(defun neomoon-embed--fit ()
  "Give the free rows what the text of the card left of them."
  (when-let* ((bounds (neomoon-embed--bounds)) (window (get-buffer-window nil t)) ((neomoon-view-cell "compose:room")))
    (setq neomoon-embed--rows (max 1 (count-screen-lines (car bounds) (1+ (cdr bounds)) nil window)))
    (neomoon-view-node-update
     "compose:room" (list nil 'compose-room
                          (neomoon-embed--free (cl-loop for (key data) in (cdr (member (neomoon-view-cell "compose:foot") neomoon-view--cells))
                                                        never (neomoon-embed--said-p (cons key data)) until (equal key "compose:room")))))))

(defun neomoon-embed--message ()
  "The cell of the message at point.
Between two it is the one above, before all of them the first, after them
the last."
  (let ((here (neomoon-transcript--row)) at)
    (cl-loop for (key data) in neomoon-view--cells
             when (neomoon-embed--said-p (cons key data)) do (setq at (list key data))
             until (and here (equal key here)))
    (or at (seq-find (lambda (c) (neomoon-embed--said-p (cons (car c) (nth 1 c)))) neomoon-view--cells))))

(defun neomoon-embed--open (place role)
  "Open the card under the message PLACE and go to its text.
It is for ROLE, unless there is text for another."
  (setq neomoon-embed--back (and-let* ((key (neomoon-view-key-at))) (cons key (- (point) (neomoon-view-pos key)))))
  (neomoon-talk-compose-address role (neomoon-embed--key))
  (setq neomoon-embed--place place)
  (neomoon-view-render)
  (goto-char (cdr (neomoon-embed--bounds)))   ; to go on with the draft: ESC had stepped back into it
  (neomoon-embed--track)
  ;; the whole card in sight: the text moves up by what is missing, once
  (when-let* (((eq (window-buffer) (current-buffer))) (end (or (neomoon-view-pos "compose:foot") (point))) ((not (pos-visible-in-window-p end))))
    (save-excursion (goto-char end) (ignore-errors (recenter -1)))))

(defun neomoon-embed--close ()
  "Take the card out of the view and go back to where point was.
The draft stays in the compose buffer."
  (let ((place neomoon-embed--place))
    (setq neomoon-embed--place nil neomoon-embed--still t)
    (when neomoon-embed--active (neomoon-embed--leave))
    (neomoon-view-render)
    (setq neomoon-embed--rows nil)
    (if-let* ((back neomoon-embed--back) (pos (or (neomoon-view-pos (car back)) (neomoon-view-pos place))))
        (goto-char (min (+ pos (cdr back)) (1- (next-single-property-change pos 'neomoon-node nil (point-max)))))
      (neomoon-transcript-middle))))

(defun neomoon-embed-card ()
  "Open the card to write on under the message at point; in it, close it (r).
No line above it moves.  The draft is kept, and stays for who it was begun for."
  (interactive)
  (cond ((not neomoon-embed-on) (user-error "Write in the agent's chat"))
        ((neomoon-embed--in-p (neomoon-embed--bounds)) (neomoon-embed--close))
        (t (pcase (or (neomoon-embed--message) (user-error "No message to answer"))
             (`(,key (,role . ,_)) (neomoon-embed--open key role)))
           (when (bound-and-true-p evil-local-mode) (evil-insert-state)))))

(defun neomoon-embed--send ()
  "Send the draft to who the card names, and close it.
Where the message would not go the card says why, and keeps it."
  (neomoon-view-render)
  (when-let* ((note (nth 3 (nth 1 (neomoon-view-cell "compose:foot"))))) (user-error "Not sent: %s" (car note)))
  (let ((neomoon-talk-compose-about (funcall (neomoon-embed--card-p) (car (nth 1 (neomoon-view-cell "compose"))) neomoon-embed--place)))
    (with-current-buffer (neomoon-embed--box) (neomoon-talk-compose-send)))
  (neomoon-embed--close))   ; it is a message of the view now

(defun neomoon-embed-end ()
  "Go to the view's end, its last message in sight (SPC SPC).
An open card stays where it is; r then answers the last message."
  (interactive)
  (redisplay)   ; the menu of SPC just gave its rows back: until drawn, the window counts its bottom line as text (12-27)
  (neomoon-transcript-middle)
  (recenter -1))

(defvar neomoon-embed--stood nil
  "((WINDOW CARD . ROWS) ...): where the card on screen, else point's line, is
while the views are drawn.")

(defun neomoon-embed--row (window pos)
  "The rows above the line of POS in WINDOW, nil when it is not on screen."
  (when (and pos (>= pos (window-start window)) (pos-visible-in-window-p pos window))
    (count-screen-lines (window-start window) (neomoon-embed--line window pos) nil window)))

(defun neomoon-embed--line (window pos)
  "Where the screen line of POS in WINDOW starts."
  (save-excursion (goto-char pos) (vertical-motion 0 window) (point)))

(defun neomoon-embed--holds ()
  "Keep what the reader of a view with a card looks at in its place.
It is so while the views are drawn."
  (dolist (f '(neomoon-embed--stand neomoon-embed--hold)) (remove-hook 'neomoon-state-flush-hook f))   ; a reload changes their places
  (add-hook 'neomoon-state-flush-hook #'neomoon-embed--stand -60)   ; round the draw of the views
  (add-hook 'neomoon-state-flush-hook #'neomoon-embed--hold 40))    ; what arrived is judged after, which flushes again

(defun neomoon-embed--stand ()
  "Before the views draw: note where the cards, or the readers' lines, are.
Not in a window that rests at the end: it follows what comes."
  (setq neomoon-embed--stood nil)
  (dolist (buf (neomoon-view-buffers))
    (with-current-buffer buf
      (when (neomoon-embed--card-p)
        (dolist (w (get-buffer-window-list nil nil t))
          (if-let* ((rows (neomoon-embed--row w (neomoon-view-pos "compose")))) (push (cl-list* w t rows) neomoon-embed--stood)
            (when-let* (((< (window-point w) (neomoon-transcript--middle))) (rows (neomoon-embed--row w (window-point w))))
              (push (cl-list* w nil rows) neomoon-embed--stood))))))))

(defun neomoon-embed--hold ()
  "After the views drew: put what was noted where it was.
What came above it moves up."
  (pcase-dolist (`(,w ,card . ,rows) neomoon-embed--stood)
    (when (window-live-p w)
      (with-current-buffer (window-buffer w)
        (when-let* ((pos (if card (neomoon-view-pos "compose") (window-point w))) (line (neomoon-embed--line w pos))
                    ((or (< line (window-start w)) (/= rows (count-screen-lines (window-start w) line nil w)))))
          (save-excursion (goto-char line) (vertical-motion (- rows) w) (set-window-start w (point) t)))))))

(defun neomoon-embed--shift (list delta)
  "Move every position of the undo LIST by DELTA, in place.
In place: an undo under way holds the same conses."
  (while (consp list)
    (pcase (car list)
      ((and (pred integerp) pos) (setcar list (+ pos delta)))
      ((and entry `(,(pred integerp) . ,(pred integerp))) (cl-incf (car entry) delta) (cl-incf (cdr entry) delta))
      ((and entry `(,(pred stringp) . ,(and (pred integerp) pos))) (setcdr entry (if (< pos 0) (- pos delta) (+ pos delta)))))
    (setq list (cdr list))))

(defun neomoon-embed--draw (draw)
  "Call DRAW, which changes the text round the node, and keep the undo right."
  (if (or (not neomoon-embed--active) (eq buffer-undo-list t)) (funcall draw)
    (let* ((serial (nth 2 (neomoon-view-cell "compose"))) (beg (car (neomoon-embed--bounds))))
      (prog1 (let ((buffer-undo-list t)) (funcall draw))
        (let ((now (car (neomoon-embed--bounds))))
          (if (and beg now (eq serial (nth 2 (neomoon-view-cell "compose"))))
              (unless (= beg now) (neomoon-embed--shift buffer-undo-list (- now beg)))
            (setq buffer-undo-list nil)))))))

;;;; Point in the text

(defun neomoon-embed-run ()
  "Run the compose command this key stands for in the compose buffer."
  (interactive)
  (let ((command this-original-command))
    (neomoon-embed--save-point)
    (if (and (neomoon-embed--card-p) (eq command 'neomoon-talk-compose-send)) (neomoon-embed--send)
      (with-current-buffer (neomoon-embed--box) (call-interactively command))
      (neomoon-embed--restore-point))))

;; G and gg leave the text as anywhere in the transcript, but not while they say what to edit or select
(defun neomoon-embed-bottom ()
  "G: the chat's end; for an operator or a selection the end of the text."
  (interactive)
  (if (eq (bound-and-true-p evil-state) 'normal) (neomoon-transcript-bottom) (goto-char (cdr (neomoon-embed--bounds)))))

(defun neomoon-embed-top ()
  "gg: the chat's start; for an operator or a selection the start of the text."
  (interactive)
  (if (eq (bound-and-true-p evil-state) 'normal) (neomoon-transcript-top) (goto-char (car (neomoon-embed--bounds)))))

(defvar neomoon-embed-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map neomoon-talk-compose-mode-map)
    (dolist (command '(neomoon-talk-compose-send neomoon-talk-compose-previous neomoon-talk-compose-next neomoon-talk-compose-clear
                       neomoon-talk-compose-drop neomoon-talk-compose-interrupt neomoon-talk-compose-background))
      (define-key map (vector 'remap command) #'neomoon-embed-run))
    (define-key map [remap evil-goto-line] #'neomoon-embed-bottom)
    (define-key map [remap evil-goto-first-line] #'neomoon-embed-top)
    map)
  "The keys while point is in the node: the compose box's.")

(defvar neomoon-embed-card-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map neomoon-embed-map)
    (keymap-set map "<neomoon-space>" #'neomoon-embed-end)
    map)
  "The keys while point is in the card.")

(defun neomoon-embed--save-point ()
  "Put the compose buffer's point where it is in the node."
  (when-let* ((bounds (neomoon-embed--bounds)) ((neomoon-embed--in-p bounds)) (at (- (point) (car bounds) -1)))
    (with-current-buffer (neomoon-embed--box) (goto-char at))))

(defun neomoon-embed--restore-point ()
  "Go to where the compose buffer's point is in the node."
  (when-let* ((bounds (neomoon-embed--bounds)))
    (goto-char (min (cdr bounds) (+ (car bounds) -1 (with-current-buffer (neomoon-embed--box) (point)))))))

(defun neomoon-embed--enter (bounds)
  "Make the text in BOUNDS a compose box: writable, with its keys and its undo."
  (setq neomoon-embed--active t buffer-read-only nil
        buffer-undo-list (pcase neomoon-embed--undo
                           (`(,text ,beg . ,list) (when (equal text (neomoon-embed--text)) (neomoon-embed--shift list (- (car bounds) beg)) list)))
        neomoon-embed--undo nil)
  (use-local-map (if (neomoon-embed--card-p) neomoon-embed-card-map neomoon-embed-map))
  (add-hook 'before-change-functions #'neomoon-embed--change nil t)
  (add-hook 'after-change-functions #'neomoon-embed--push nil t)
  (when (bound-and-true-p evil-local-mode) (evil-normalize-keymaps)))

(defun neomoon-embed--leave ()
  "Make the transcript a view again."
  (setq neomoon-embed--active nil buffer-read-only t
        neomoon-embed--undo (and-let* ((bounds (neomoon-embed--bounds)) ((listp buffer-undo-list)))
                              (cons (neomoon-embed--text) (cons (car bounds) buffer-undo-list)))
        buffer-undo-list t)
  (neomoon-view-use-keys)   ; as they are now: a reload may have changed them
  (remove-hook 'before-change-functions #'neomoon-embed--change t)
  (remove-hook 'after-change-functions #'neomoon-embed--push t)
  (when (bound-and-true-p evil-local-mode)
    (unless (eq evil-state 'normal) (save-excursion (evil-normal-state)))
    (evil-normalize-keymaps)))

(defun neomoon-embed--track ()
  "After a command: be a compose box when point is in the text, else a view."
  (let* ((bounds (neomoon-embed--bounds)) (in (neomoon-embed--in-p bounds)))
    (cond ((and in (not neomoon-embed--active)) (neomoon-embed--enter bounds))
          ((and neomoon-embed--active (not in)) (neomoon-embed--leave)))
    (when in (neomoon-embed--save-point))
    (when (neomoon-embed--card-p)
      (when in (neomoon-embed--fit))
      ;; no margin round point in the card: `neomoon-scroll-margin-keep' runs next, and redisplay after a flush reads a float alone
      (if (or in neomoon-embed--still) (setq-local maximum-scroll-margin 0.0) (kill-local-variable 'maximum-scroll-margin))
      (setq neomoon-embed--still nil))))

(defun neomoon-embed--goto (role)
  "Go to where a message to ROLE is written, when that is in its transcript."
  (when neomoon-embed-on
    (let ((buf (neomoon-transcript-open role)))
      (unless (eq (window-buffer) buf)
        (unless (get-buffer-window buf) (neomoon-region-show 'main))
        (pop-to-buffer buf))
      (with-current-buffer buf
        (neomoon-view-render)
        (neomoon-embed--restore-point)
        (neomoon-embed--track)
        ;; all of the message in sight, not its first line alone
        (when-let* (((eq (window-buffer) buf)) (end (cdr (neomoon-embed--bounds))) ((not (pos-visible-in-window-p end))))
          (save-excursion (goto-char end) (ignore-errors (recenter -1))))
        t))))

;; evil's linewise commands look at the lines round the text, and would take its last newline
(defun neomoon-embed--within (command &rest args)
  "Call COMMAND with ARGS as if the node's text were the whole buffer."
  (pcase (and neomoon-embed--active (neomoon-embed--bounds))
    ((and bounds `(,beg . ,end) (guard (neomoon-embed--in-p bounds)))
     (save-restriction (narrow-to-region beg end) (apply command args)))
    (_ (apply command args))))

(defun neomoon-embed--within-range (command beg end &rest args)
  "Call COMMAND on BEG to END with ARGS.
A range that starts in the text ends in it."
  (let ((bounds (and neomoon-embed--active (neomoon-embed--bounds))))
    (if (neomoon-embed--in-p bounds beg) (apply #'neomoon-embed--within command beg (min end (cdr bounds)) args)
      (apply command beg end args))))

(declare-function evil-define-key* "evil-core")
(declare-function evil-upcase "evil-commands")
(declare-function evil-downcase "evil-commands")
(declare-function evil-replace "evil-commands")
(with-eval-after-load 'evil
  ;; the unread replies are reached from here too (the user, 12-27); a selection keeps evil's change of case
  (evil-define-key* 'normal neomoon-embed-map "gu" #'neomoon-transcript-unread-next "gU" #'neomoon-transcript-unread-clear)
  (evil-define-key* 'visual neomoon-embed-map "gu" #'evil-downcase "gU" #'evil-upcase)   ; visual has normal's keys too
  (evil-define-key* 'normal neomoon-embed-card-map "r" #'neomoon-embed-card "gu" #'neomoon-transcript-unread-next "gU" #'neomoon-transcript-unread-clear)
  (evil-define-key* 'visual neomoon-embed-card-map "r" #'evil-replace "gu" #'evil-downcase "gU" #'evil-upcase)
  (dolist (command '(evil-delete evil-change evil-upcase evil-downcase)) (advice-add command :around #'neomoon-embed--within-range))
  (dolist (command '(evil-paste-after evil-paste-before)) (advice-add command :around #'neomoon-embed--within)))

;;;; Start

(defun neomoon-embed--start ()
  "Leave the foot out of every shape: the chat has the box."
  (when neomoon-embed-on
    (cl-pushnew 'foot neomoon-region-away)
    (neomoon-region-update)))

(neomoon-app neomoon-embed
  :points ((neomoon-start-hook . neomoon-embed--start)
           (neomoon-transcript-input-functions . neomoon-embed-nodes)
           (neomoon-talk-goto-functions . neomoon-embed--goto)))
(provide 'neomoon-embed)
;;; neomoon-embed.el ends here
