;;; neomoon-timeline-foot.el --- The line at the foot while the timeline shows -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; One line in the foot region, only while its frame shows a timeline (`neomoon-timeline'): a
;; toggle for each agent, the notices, and what is left of the plan, the last two as the tab bar
;; has them; that leaves them out while this line is there.  A toggle has the agent's colour and
;; name, its state and its unread replies; that of an agent that is off is dimmed.  Where they do
;; not fit, those that are off and have nothing to say are a number, then names are cut; never is
;; one that waits for the user a number.
;;
;; The line is a view, drawn after each flush: what it says comes from many documents, and only a
;; difference draws.  Its window comes and goes by `neomoon-region-buffer-functions'.  Where the
;; foot is the compose box (`neomoon-embed-on' nil: a phone) there is no such line.

;;; Code:

(require 'neomoon)
(require 'neomoon-frame)
(require 'neomoon-timeline)
(require 'neomoon-preset)
(require 'neomoon-edge)

;;;; The line

(defun neomoon-timeline-foot--window ()
  "The window of this frame that shows a timeline, or nil."
  (seq-find (lambda (w) (eq (neomoon-view-name (window-buffer w)) 'timeline)) (window-list nil 'no-minibuf)))

(defun neomoon-timeline-foot--nodes (id)
  "The one node of the line of the timeline ID: (ROOM AGENTS NOTICES USAGE).
An agent is (ROLE NAME COLOUR ON MARK UNREAD WAITS), in the order of the tabs."
  (let ((on (neomoon-timeline--on id)) (roles (neomoon-timeline--roles)))
    `(("foot" ,(neomoon-widget-room)
       ,(cl-loop for role in (neomoon-board-session-roles) when (member role roles)
                 collect (pcase-let ((`(,mark ,unread ,waits . ,_) (neomoon-preset--role-tabs-state role)))
                           (list role (neomoon-role-name role) (neomoon-role-colour role) (and (member role on) t) mark unread waits)))
       ,(append (neomoon-preset--machine-tab) (neomoon-edge-message-item))
       ,neomoon-preset--usage-now))))

(defun neomoon-timeline-foot--run (action)
  "Run ACTION; after a click the timeline is the selected window again."
  (let ((mouse (mouse-event-p last-command-event)))
    (funcall action)
    (when-let* ((mouse) (window (neomoon-timeline-foot--window))) (select-window window))))

(defun neomoon-timeline-foot--toggle (agent short)
  "The toggle of AGENT, its name cut when SHORT."
  (pcase-let* ((`(,role ,name ,colour ,on ,mark ,unread ,waits) agent)
               (head (concat "● " (if short (truncate-string-to-width name 2) name)))
               (text (neomoon-widget-button (concat head mark (and (> unread 0) (format " %d" unread))) (if on 'chip-on 'chip)
                                            (lambda () (neomoon-timeline-foot--run (lambda () (neomoon-timeline-toggle role))))
                                            :help (concat (if on "Leave out " "Show ") name)))
               (end (1+ (length head))))
    (add-face-text-property 0 end `(:foreground ,(if on colour (neomoon-theme-color 'dim))) nil text)
    (when (or waits (> unread 0)) (add-face-text-property end (length text) 'neomoon-preset-role-tab-attention nil text))
    (if waits text (neomoon-preset--busy-colour text))))

(defun neomoon-timeline-foot--toggles (agents room)
  "The toggles of AGENTS in ROOM columns.
What does not fit is folded in this order: who is off and has nothing to say,
the names, others that are off, others that do not wait for the user."
  (let ((folded 0) short text)
    (cl-flet ((draw () (setq text (string-join (append (mapcar (lambda (a) (neomoon-timeline-foot--toggle a short)) agents)
                                                       (and (> folded 0)
                                                            (list (neomoon-widget-button (format "+%d" folded) 'chip (lambda () (neomoon-timeline-foot--run (lambda () (call-interactively #'neomoon-timeline-toggle))))
                                                                                         :help "Show or leave out an agent"))))
                                               " "))
                (> (string-width text) room)))
      (draw)
      (dolist (step (list (pcase-lambda (`(,_ ,_ ,_ ,on ,mark ,unread ,_)) (not (or on (> unread 0) (not (equal mark "")))))
                          'short
                          (pcase-lambda (`(,_ ,_ ,_ ,on ,_ ,_ ,waits)) (not (or on waits)))
                          (lambda (agent) (not (nth 6 agent)))))
        (if (eq step 'short) (when (draw) (setq short t))
          (while-let (((draw)) (agent (cl-find-if step agents :from-end t)))
            (setq agents (remq agent agents) folded (1+ folded)))))
      (draw)
      text)))

(defun neomoon-timeline-foot--piece (item)
  "The tab bar's ITEM as text here, pressed as a button is."
  (let ((text (string-trim (neomoon-edge--piece item))) (command (nth 3 item)))
    (unless (or (string-empty-p text) (eq command 'ignore))
      (add-text-properties 0 (length text) (list 'keymap neomoon-widget-map 'mouse-face 'neomoon-hover 'pointer 'hand
                                                 'neomoon-widget (lambda () (neomoon-timeline-foot--run command)))
                           text))
    text))

(defconst neomoon-timeline-foot-notice 10
  "The columns the toggles leave to the notices: a warning's.
More is cut to what is free.")

(defun neomoon-timeline-foot--draw (data _id)
  "The line of DATA, as `neomoon-timeline-foot--nodes' has it."
  (pcase-let* ((`(,room ,agents ,notices ,_) data)
               (usage (mapconcat #'neomoon-timeline-foot--piece (neomoon-preset--usage-tab) ""))
               (notice (mapconcat #'neomoon-timeline-foot--piece notices "  "))
               (room (- room (string-width usage) 1))
               (toggles (neomoon-timeline-foot--toggles agents (if notices (- room 3 (min (string-width notice) neomoon-timeline-foot-notice)) room)))
               (left (- room (string-width toggles) 3)))
    (concat toggles
            (and notices (> left 0) (concat "  " (truncate-string-to-width notice left nil nil "…")))
            (propertize " " 'display `(space :align-to (- right ,(1+ (string-width usage)))))
            usage)))

(neomoon-defview timeline-foot
  :reads nil
  :nodes #'neomoon-timeline-foot--nodes
  :draw #'neomoon-timeline-foot--draw
  :keys (define-keymap "RET" #'neomoon-widget-press "TAB" #'neomoon-transcript-button-next "<backtab>" #'neomoon-transcript-button-previous
          "t" #'neomoon-timeline-toggle))

(put 'timeline-foot 'neomoon-preset-tells t)

(declare-function evil-define-key* "evil-core")
(with-eval-after-load 'evil
  (evil-define-key* '(normal motion) (neomoon-view-keymap 'timeline-foot)
    (kbd "RET") #'neomoon-widget-press (kbd "TAB") #'neomoon-transcript-button-next (kbd "<backtab>") #'neomoon-transcript-button-previous
    "t" #'neomoon-timeline-toggle))

(defun neomoon-timeline-foot--update (&rest _)
  "Draw the lines on screen again where they say something else now."
  (dolist (buf (neomoon-view-buffers))
    (when (and (eq (neomoon-view-name buf) 'timeline-foot) (get-buffer-window buf t))
      (with-current-buffer buf (neomoon-guard 'neomoon-view (buffer-name) #'neomoon-view-render)))))

;;;; Its window

(defun neomoon-timeline-foot--buffer (region)
  "The buffer of the line when REGION is the foot and this frame shows a timeline."
  (when-let* (((eq region 'foot)) (neomoon-embed-on) (window (neomoon-timeline-foot--window))
              (buf (neomoon-view-open 'timeline-foot (buffer-local-value 'neomoon-view-arg (window-buffer window)))))
    (with-current-buffer buf
      (setq-local neomoon-region-size 1 mode-line-format nil header-line-format nil truncate-lines t)
      (add-hook 'window-size-change-functions #'neomoon-timeline-foot--update nil t))
    buf))

(defun neomoon-timeline-foot--sync (&optional frame)
  "Open the line in FRAME (default: selected) for a timeline, else close it.
The other windows keep what they show.  One closed by hand stays so until the
timeline is opened again."
  (with-selected-frame (or frame (selected-frame))
    (when (and neomoon-embed-on (not (frame-parent)) (assq 'foot (car (neomoon-region--layout))))
      (let ((shown (neomoon-timeline-foot--window)) (window (neomoon-region-window 'foot)))
        (unless shown (setq neomoon-region--hidden (delq 'foot neomoon-region--hidden)))
        (unless (eq (and shown t) (and window t))
          (neomoon-region-place 'foot)
          (neomoon-edge--draw))))))   ; the tab bar too: it says less or more now

(defun neomoon-timeline-foot--start ()
  "Watch for a timeline, and give one that is open its line.
At the start and after a reload."
  (add-hook 'neomoon-region-buffer-functions #'neomoon-timeline-foot--buffer)
  (add-hook 'window-buffer-change-functions #'neomoon-timeline-foot--sync)
  (add-hook 'neomoon-edge-draw-hook #'neomoon-timeline-foot--update)
  (add-hook 'neomoon-state-flush-hook #'neomoon-timeline-foot--update 45)   ; the tabs have their state then
  (mapc #'neomoon-timeline-foot--sync (frame-list)))

(neomoon-app neomoon-timeline-foot
  :points ((neomoon-setup-hook . neomoon-timeline-foot--start)))

(provide 'neomoon-timeline-foot)
;;; neomoon-timeline-foot.el ends here
