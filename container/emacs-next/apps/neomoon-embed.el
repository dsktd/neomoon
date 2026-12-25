;;; neomoon-embed.el --- The compose box as part of the transcript -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; Prototypes, tried live: where you write to a session.  `neomoon-embed-layout'
;; is nil (the box in the foot), or one of
;;   node    the last entry of the chat, scrolling with it
;;   pinned  the foot's box, drawn as an entry of the transcript
;;   row     one line below the commands' rule, open while you write in it
;; `neomoon-embed-cycle' (C-c n c) goes through them; it keeps nothing.

;;;; Structure:

;; The compose buffer of `neomoon-talk' stays the one truth in every layout, with
;; its draft, history and ops.  A node is a second place to edit it: two nodes of
;; the transcript, `compose:head' (who it goes to) and `compose' (the text, then
;; a newline that is no part of it).  Each change goes to the other at once, and a
;; compose command runs in the compose buffer.  While point is in the text the
;; transcript buffer is writable and has the compose keys; the head and the last
;; newline are read-only text, so an edit cannot leave it.  A draw of the
;; transcript goes through `neomoon-view-draw-function', which keeps the undo.
;; To drop the prototypes, delete this file and its places in
;; `neomoon-apps-index' and remote/bundle.order.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'neomoon)
(require 'neomoon-core)
(require 'neomoon-frame)
(require 'neomoon-view)
(require 'neomoon-transcript-tokens)
(require 'neomoon-transcript)
(require 'neomoon-talk)

(declare-function evil-normal-state "evil-states")
(declare-function evil-normalize-keymaps "evil-core")
(defvar evil-state)

(defconst neomoon-embed--layouts '(nil node pinned row) "The layouts, in the order the key goes through them.")

(defcustom neomoon-embed-layout nil
  "Where you write to a session: a prototype, or nil for the box in the foot.
`node': the last entry of the chat.  `pinned': the foot, drawn as an entry of
the transcript.  `row': a line below the commands' rule that opens."
  :type '(choice (const :tag "The foot" nil) (const node) (const pinned) (const row))
  :group 'neomoon-talk :initialize #'custom-initialize-default
  :set (lambda (s v) (if (bound-and-true-p neomoon--started) (neomoon-embed-apply v) (set-default s v))))

;;;; The two buffers

(defvar neomoon-embed--syncing nil "Non-nil while a change goes from one buffer to the other.")
(defvar-local neomoon-embed--active nil "Non-nil while point is in the text of this transcript's node.")
(defvar-local neomoon-embed--open nil "Non-nil while the row is open.")
(defvar-local neomoon-embed--before nil "The bounds of the text before the change under way.")
(defvar-local neomoon-embed--undo nil "(TEXT BEG . LIST): the undo of a text point has left.")
(defvar-local neomoon-embed--keymap nil "The transcript's own keymap while the node has its own.")

(defun neomoon-embed--in-transcript-p () "Whether the layout is one of the transcript's nodes." (memq neomoon-embed-layout '(node row)))

(defun neomoon-embed--role () "The role of this transcript." (car (split-string neomoon-view-arg)))

(defun neomoon-embed--box (role)
  "The compose buffer of ROLE, its changes followed here."
  (let ((box (neomoon-talk-compose-open role)))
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

(defun neomoon-embed--transcripts (&optional role)
  "The open transcript buffers, of ROLE when given."
  (seq-filter (lambda (b) (with-current-buffer b
                            (and (eq (neomoon-view-name) 'transcript) (or (null role) (equal role (neomoon-embed--role))))))
              (neomoon-view-buffers)))

(defun neomoon-embed--props ()
  "The text properties of the node's text."
  (let ((prefix (get-text-property 0 'line-prefix
                                   (neomoon-transcript-logged (copy-sequence "\n") (neomoon-transcript-colour :you) nil nil nil
                                                              (neomoon-transcript-token :cols :speaker)))))
    (list 'line-prefix prefix 'wrap-prefix prefix 'pointer 'text)))

(defun neomoon-embed--put-props (beg end)
  "Make BEG to END, just typed or put there, text of the node, and nothing else."
  (let ((buffer-undo-list t) (inhibit-read-only t) (inhibit-modification-hooks t))
    (set-text-properties beg end (append (list 'neomoon-node (nth 2 (neomoon-view-cell "compose"))) (neomoon-embed--props)))))

(defun neomoon-embed--change (beg end)
  "Before a change of BEG to END: remember where the text was."
  (ignore beg end)
  (setq neomoon-embed--before (neomoon-embed--bounds)))

(defun neomoon-embed--push (beg end len)
  "Give the compose buffer the change of LEN characters into BEG to END."
  (when-let* (((not neomoon-embed--syncing)) (was neomoon-embed--before) ((<= (car was) beg (cdr was))))
    (neomoon-embed--put-props beg end)
    (let ((text (buffer-substring-no-properties beg end)) (at (- beg (car was) -1)) (whole (- (cdr was) (car was))))
      (with-current-buffer (neomoon-embed--box (neomoon-embed--role))
        (let ((neomoon-embed--syncing t) (inhibit-modification-hooks nil))   ; its draft is stored by its own hook
          (when (= (buffer-size) whole)
            (goto-char at) (delete-region at (+ at len)) (insert text)))))
    (unless (equal (neomoon-embed--text) (neomoon-embed--box-text)) (neomoon-embed--push-all))))

(defun neomoon-embed--text ()
  "What the node's text says."
  (pcase (neomoon-embed--bounds) (`(,beg . ,end) (buffer-substring-no-properties beg end)) (_ "")))

(defun neomoon-embed--box-text ()
  "What the compose buffer of this transcript says."
  (with-current-buffer (neomoon-embed--box (neomoon-embed--role)) (buffer-substring-no-properties (point-min) (point-max))))

(defun neomoon-embed--push-all ()
  "Make the compose buffer say what the node says: the two were out of step."
  (let ((text (neomoon-embed--text)) (neomoon-embed--syncing t) (inhibit-modification-hooks nil))
    (with-current-buffer (neomoon-embed--box (neomoon-embed--role)) (erase-buffer) (insert text))))

(defun neomoon-embed--pull (&rest _)
  "Make the nodes of this compose buffer's role say what it says."
  (when-let* (((not neomoon-embed--syncing)) ((neomoon-embed--in-transcript-p)) (role (neomoon-talk-compose-role (current-buffer))))
    (let ((new (buffer-substring-no-properties (point-min) (point-max))))
      (dolist (buf (neomoon-embed--transcripts role))
        (with-current-buffer buf
          (when-let* ((bounds (neomoon-embed--bounds)) (old (neomoon-embed--text)) ((not (equal old new))))
            (let* ((same (or (cl-mismatch old new) 0)) (beg (+ (car bounds) same))
                   (inhibit-read-only t) (inhibit-modification-hooks t) (neomoon-embed--syncing t))
              (save-excursion
                (goto-char beg)
                (delete-region beg (cdr bounds))
                (insert (substring new same))
                (neomoon-embed--put-props beg (point))))))))))

;;;; Drawing

(defun neomoon-embed--draw-head (data role)
  "The line above the text for ROLE.
DATA is (KIND STATUS), then for a shut row t and its draft's first line."
  (pcase-let ((`(,_ ,status ,shut ,draft) data))
    (propertize
     (neomoon-transcript-logged
      (concat (if shut
                  (concat (neomoon-widget-button (format "%s Write to %s" (neomoon-transcript-glyph :fold-shut) (neomoon-role-name role)) 'primary
                                                 (lambda () (neomoon-embed--goto role)) :help "Open the message here")
                          (propertize (concat "  " (truncate-string-to-width draft 60 nil nil "…")) 'face (neomoon-transcript-face 'note)))
                (propertize (string-trim status) 'face (neomoon-transcript-face 'note)))
              "\n")
      (neomoon-transcript-colour :you) nil (neomoon-transcript-glyph :dot) "You" (neomoon-transcript-token :cols :speaker))
     'read-only "Not a part of your message" 'rear-nonsticky t)))

(defun neomoon-embed--draw-text (_data role)
  "The text of the compose box of ROLE and the newline that ends it."
  (let ((props (neomoon-embed--props)))
    (concat (apply #'propertize (with-current-buffer (neomoon-embed--box role) (buffer-substring-no-properties (point-min) (point-max))) props)
            (apply #'propertize "\n" 'neomoon-embed-end t 'read-only "The end of your message" props))))

(neomoon-transcript-register 'compose-head (lambda (_) (if (eq neomoon-embed-layout 'row) 'commands 'chat)) "prototype: compose" #'neomoon-embed--draw-head)
(neomoon-transcript-register 'compose (lambda (_) (if (eq neomoon-embed-layout 'row) 'commands 'chat)) "prototype: compose" #'neomoon-embed--draw-text)

(defun neomoon-embed-nodes (role place)
  "The nodes to write to ROLE in, when the layout has them at PLACE."
  (when (eq place (pcase neomoon-embed-layout ('node 'chat) ('row 'commands)))
    (setq-local neomoon-view-draw-function #'neomoon-embed--draw)
    (add-hook 'post-command-hook #'neomoon-embed--track nil t)
    (let ((shut (and (eq place 'commands) (not neomoon-embed--open))) (box (neomoon-embed--box role)))
      (cons (cons "compose:head"
                  (cons 'compose-head
                        (with-current-buffer box
                          (if shut (list nil t (save-excursion (goto-char (point-min)) (buffer-substring-no-properties (point) (line-end-position))))
                            (list (substring-no-properties (neomoon-talk-compose-status)))))))
            (unless shut (list (cons "compose" '(compose))))))))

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
    (with-current-buffer (neomoon-embed--box (neomoon-embed--role)) (call-interactively command))
    (neomoon-embed--restore-point)))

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

(defun neomoon-embed--save-point ()
  "Put the compose buffer's point where it is in the node."
  (when-let* ((bounds (neomoon-embed--bounds)) ((neomoon-embed--in-p bounds)) (at (- (point) (car bounds) -1)))
    (with-current-buffer (neomoon-embed--box (neomoon-embed--role)) (goto-char at))))

(defun neomoon-embed--restore-point ()
  "Go to where the compose buffer's point is in the node."
  (when-let* ((bounds (neomoon-embed--bounds)))
    (goto-char (min (cdr bounds) (+ (car bounds) -1 (with-current-buffer (neomoon-embed--box (neomoon-embed--role)) (point)))))))

(defun neomoon-embed--enter (bounds)
  "Make the text in BOUNDS a compose box: writable, with its keys and its undo."
  (setq neomoon-embed--active t neomoon-embed--keymap (current-local-map) buffer-read-only nil
        buffer-undo-list (pcase neomoon-embed--undo
                           (`(,text ,beg . ,list) (when (equal text (neomoon-embed--text)) (neomoon-embed--shift list (- (car bounds) beg)) list)))
        neomoon-embed--undo nil)
  (use-local-map neomoon-embed-map)
  (add-hook 'before-change-functions #'neomoon-embed--change nil t)
  (add-hook 'after-change-functions #'neomoon-embed--push nil t)
  (when (bound-and-true-p evil-local-mode) (evil-normalize-keymaps)))

(defun neomoon-embed--leave ()
  "Make the transcript a view again, and shut the row."
  (setq neomoon-embed--active nil buffer-read-only t
        neomoon-embed--undo (and-let* ((bounds (neomoon-embed--bounds)) ((listp buffer-undo-list)))
                              (cons (neomoon-embed--text) (cons (car bounds) buffer-undo-list)))
        buffer-undo-list t)
  (use-local-map neomoon-embed--keymap)
  (remove-hook 'before-change-functions #'neomoon-embed--change t)
  (remove-hook 'after-change-functions #'neomoon-embed--push t)
  (when (bound-and-true-p evil-local-mode)
    (unless (eq evil-state 'normal) (save-excursion (evil-normal-state)))
    (evil-normalize-keymaps))
  (when neomoon-embed--open
    (setq neomoon-embed--open nil)
    (neomoon-view-render)))

(defun neomoon-embed--track ()
  "After a command: be a compose box when point is in the text, else a view."
  (let* ((bounds (neomoon-embed--bounds)) (in (neomoon-embed--in-p bounds)))
    (cond ((and in (not neomoon-embed--active)) (neomoon-embed--enter bounds))
          ((and neomoon-embed--active (not in)) (neomoon-embed--leave)))
    (when in (neomoon-embed--save-point))))

(defun neomoon-embed--goto (role)
  "Go to where a message to ROLE is written, when that is in its transcript."
  (when (neomoon-embed--in-transcript-p)
    (let ((buf (neomoon-transcript-open role)))
      (unless (eq (window-buffer) buf)
        (unless (get-buffer-window buf) (neomoon-region-show 'main))
        (pop-to-buffer buf))
      (with-current-buffer buf
        (setq neomoon-embed--open (eq neomoon-embed-layout 'row))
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

(with-eval-after-load 'evil
  (dolist (command '(evil-delete evil-change)) (advice-add command :around #'neomoon-embed--within-range))
  (dolist (command '(evil-paste-after evil-paste-before)) (advice-add command :around #'neomoon-embed--within)))

;;;; Pinned: the foot's box in the transcript's dress

(defvar-local neomoon-embed--first nil "The overlay that names the first line, or nil.")

(defun neomoon-embed--dress-lines (&rest _)
  "Give the lines the transcript's gutter, and the first one its dot and name."
  (let* ((colour (neomoon-transcript-colour :you)) (col (neomoon-transcript-token :cols :speaker))
         (named (neomoon-transcript--prefix colour col nil (neomoon-transcript-glyph :dot) "You")) (rest (neomoon-transcript--prefix colour col))
         (end (save-excursion (goto-char (point-min)) (line-end-position))))
    (unless neomoon-embed--first (setq neomoon-embed--first (make-overlay (point-min) end)))
    (move-overlay neomoon-embed--first (point-min) (min (point-max) (1+ end)))
    (overlay-put neomoon-embed--first 'line-prefix named)
    ;; an empty line has no text for the overlay
    (setq-local line-prefix (if (= (point-min) (point-max)) named rest) wrap-prefix rest)))

(defun neomoon-embed-dress (_role)
  "Draw this compose box as the layout says; called after its own look."
  (let* ((on (eq neomoon-embed-layout 'pinned)) (margin (if (and on (not (eq neomoon-region-shape 'narrow))) (neomoon-transcript-token :space :margin) 0)))
    (if (not on)
        (progn (remove-hook 'after-change-functions #'neomoon-embed--dress-lines t)
               (when neomoon-embed--first (delete-overlay neomoon-embed--first) (setq neomoon-embed--first nil)))
      (setq header-line-format nil)
      (add-hook 'after-change-functions #'neomoon-embed--dress-lines nil t)
      (neomoon-embed--dress-lines))
    (when (or on (/= margin left-margin-width) (local-variable-p 'neomoon-embed--first))
      (setq-local left-margin-width margin right-margin-width margin)
      (dolist (w (get-buffer-window-list nil nil t)) (set-window-margins w margin margin)))))

;;;; Switching

(defun neomoon-embed--at ()
  "The role whose message the selected window is in, or nil."
  (with-current-buffer (window-buffer)
    (or (neomoon-talk-compose-role (current-buffer)) (and neomoon-embed--active (neomoon-embed--role)))))

(defun neomoon-embed-apply (layout)
  "Write in LAYOUT from now on: the message, point in it and what waits stay."
  (let ((role (neomoon-embed--at)) (insert (eq (bound-and-true-p evil-state) 'insert)))
    (dolist (w (window-list nil 'no-minibuf))   ; a window's point is not its buffer's
      (when (neomoon-talk-compose-role (window-buffer w))
        (let ((at (window-point w))) (with-current-buffer (window-buffer w) (goto-char at)))))
    (dolist (buf (neomoon-embed--transcripts))
      (with-current-buffer buf
        (when neomoon-embed--active (neomoon-embed--save-point) (neomoon-embed--leave))
        (setq neomoon-embed--open nil neomoon-embed--undo nil)))
    (set-default 'neomoon-embed-layout layout)
    (setq neomoon-region-away (if (neomoon-embed--in-transcript-p) (cl-adjoin 'foot neomoon-region-away) (remq 'foot neomoon-region-away)))
    (dolist (buf (buffer-list))
      (with-current-buffer buf (when (neomoon-talk-compose-role buf) (neomoon-talk-compose-paint))))
    (dolist (buf (neomoon-embed--transcripts)) (with-current-buffer buf (neomoon-view-render)))
    (neomoon-region-update)
    (when role
      (neomoon-talk role)
      (when (and insert (fboundp 'evil-insert-state) (bound-and-true-p evil-local-mode)) (evil-insert-state)))))

(declare-function evil-insert-state "evil-states")

(defun neomoon-embed-cycle ()
  "Try the next place to write to a session: the foot, node, pinned, row."
  (interactive)
  (neomoon-embed-apply (cadr (memq neomoon-embed-layout (append neomoon-embed--layouts (list nil)))))
  (message "Compose: %s" (pcase neomoon-embed-layout
                           ('node "node, the last entry of the chat") ('pinned "pinned, the foot drawn as the transcript")
                           ('row "row, a line below the commands' rule") (_ "the box in the foot"))))

(defun neomoon-embed--start ()
  "Begin in the layout the settings name."
  (when neomoon-embed-layout (neomoon-embed-apply neomoon-embed-layout)))

(neomoon-app neomoon-embed
  :commands ((neomoon-embed-cycle "c" "talk"))
  :points ((neomoon-start-hook . neomoon-embed--start)
           (neomoon-transcript-input-functions . neomoon-embed-nodes)
           (neomoon-talk-goto-functions . neomoon-embed--goto)
           (neomoon-talk-dress-functions . neomoon-embed-dress)))
(provide 'neomoon-embed)
;;; neomoon-embed.el ends here
