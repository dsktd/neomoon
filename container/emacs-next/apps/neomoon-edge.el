;;; neomoon-edge.el --- Tabs, messages, the context meter and prompts on one edge -*- lexical-binding: t; -*-

;;; Commentary:

;; What a frame says about itself is on one edge: the top, or by `neomoon-edge' the bottom, or where Emacs
;; has it (off).  The choice is kept in the document ui/edge.
;;
;; top: the tab bar has the messages after the role tabs, and the context meter of the role in focus before the
;; slot's name.  A prompt opens below it, over the whole width, and goes when it is answered.  The minibuffer's own
;; row, which Emacs has at the bottom, stays and is empty: no setting moves it.
;;
;; bottom: there is no tab bar.  The minibuffer's row shows the same bar while nothing is asked, and a prompt
;; takes its place, growing upwards as in any Emacs.
;;
;; A message of several lines, one too wide for the bar, and one while a prompt is open stay in the echo area.

;;; Code:

(require 'neomoon)
(require 'neomoon-preset)
(require 'neomoon-context)

(defvar tab-bar-mode)
(defvar vertico-buffer-display-action)
(defvar vertico-count)
(declare-function tab-bar-mode "tab-bar")
(declare-function vertico-buffer-mode "ext:vertico-buffer")

(defconst neomoon-edge-message-secs 6 "Seconds a message stays in the bar.")
(defconst neomoon-edge-message-width 90 "The widest message the bar takes, in columns.")

(defun neomoon-edge-side ()
  "The edge in use, `top' or `bottom', or nil: off, or a phone."
  (and neomoon-preset-tab-bar (not (eq neomoon-region-shape 'narrow)) (neomoon-edge--choice)))

(defun neomoon-edge--choice ()
  "The user's choice, `top' until they make one (the user, 12-27)."
  (alist-get 'side (neomoon-get "ui/edge") 'top))


;;;; Pieces

(defvar neomoon-edge--message nil "The message the bar shows, or nil.")

(defun neomoon-edge--message-end ()
  "Take the message out of the bar; a running search's is its prompt and stays."
  (if (bound-and-true-p isearch-mode)
      (neomoon-defer #'neomoon-edge--message-end neomoon-edge-message-secs 'neomoon-edge-message)
    (setq neomoon-edge--message nil)
    (neomoon-edge--draw)))

(defun neomoon-edge--message-set (text)
  "Show the message TEXT in the bar: t, or nil to leave it to the echo area."
  (when (and (neomoon-edge-side) (stringp text) (not (active-minibuffer-window)) (not (string-search "\n" text))
             (<= (string-width text) neomoon-edge-message-width))
    (setq neomoon-edge--message (if (string-blank-p text) nil text))
    (neomoon-edge--draw)
    (neomoon-defer #'neomoon-edge--message-end neomoon-edge-message-secs 'neomoon-edge-message)
    t))

(defun neomoon-edge-message-tab ()
  "The tab bar's message."
  (and neomoon-edge--message
       `((neomoon-edge-message menu-item ,(concat "   " (propertize neomoon-edge--message 'face 'neomoon-time)) ignore))))

(defun neomoon-edge-meter-tab ()
  "The tab bar's context meter, of the role in focus."
  (when-let* ((role (neomoon-focus-role)) (label (neomoon-context-label role)))
    `((neomoon-edge-meter menu-item ,(concat label " ") ,(lambda () (interactive) (neomoon-context role)) :help "What is in the context"))))


;;;; Bottom

(defun neomoon-edge--piece (item)
  "The tab bar's ITEM, (KEY menu-item TEXT COMMAND . PROPS), as text to click."
  (pcase-let ((`(,_ ,_ ,text ,command . ,props) item))
    (setq text (copy-sequence text))
    (add-face-text-property 0 (length text) '(:box nil) nil text)   ; its padding is higher than the row
    (if (eq command 'ignore) text
      (propertize text 'keymap (define-keymap "<mouse-1>" command) 'mouse-face 'highlight 'help-echo (plist-get props :help)))))

(defun neomoon-edge-line ()
  "The bar as one line of text."
  (let ((left (mapconcat #'neomoon-edge--piece (append (neomoon-preset-role-tabs-format) (neomoon-edge-message-tab)) ""))
        (right (mapconcat #'neomoon-edge--piece (append (neomoon-edge-meter-tab) (neomoon-preset-slot-tab)) "")))
    (concat left (propertize " " 'display `(space :align-to (- right ,(1+ (string-width right))))) right)))

(defun neomoon-edge--row (text)
  "Make TEXT what the minibuffer's row shows while nothing is asked."
  (with-current-buffer (get-buffer-create " *Minibuf-0*")
    (unless (equal-including-properties (buffer-string) text)
      (let ((inhibit-read-only t) (inhibit-modification-hooks t))
        (erase-buffer)
        (insert text)
        (goto-char (point-min))))))

(defun neomoon-edge--draw ()
  "Draw the bar again where it is."
  (pcase (neomoon-edge-side)
    ('top (force-mode-line-update t))
    ('bottom (neomoon-edge--row (neomoon-edge-line)))))


;;;; Prompts at the top

(defvar-local neomoon-edge--window nil "The window at the top that shows this prompt.")

(defun neomoon-edge--open (buffer _alist)
  "Show BUFFER in a new window over the whole width, at the top of the frame.
One line for a prompt; vertico's, whose buffer is none, has its candidates too."
  (let* ((lines (if (minibufferp buffer) 1 (1+ vertico-count)))
         (window-combination-limit t) (window-min-height 1) (window-safe-min-height 1)
         (pixels (* lines (frame-char-height)))
         (window (split-window (frame-root-window) (- pixels) 'above t)))
    (dolist (p '((mode-line-format . none) (header-line-format . none) (tab-line-format . none) (no-other-window . t) (no-delete-other-windows . t)))
      (set-window-parameter window (car p) (cdr p)))
    (set-window-buffer window buffer)   ; not dedicated: vertico puts the prompt in place of a buffer of its own
    window))

(defun neomoon-edge--follow (_window)
  "Keep the top window at the prompt's point, and the minibuffer's own row blank."
  (when-let* ((window neomoon-edge--window) ((window-live-p window)) (mini (active-minibuffer-window))
              ((eq (window-buffer mini) (current-buffer))))
    (set-window-point window (window-point mini))
    (set-window-vscroll mini 100)))

(defun neomoon-edge--prompt ()
  "Show this prompt at the top; vertico places those it completes itself."
  (when (and (eq (neomoon-edge-side) 'top) (display-graphic-p)
             (not (and (bound-and-true-p vertico-mode) minibuffer-completion-table)))
    (setq neomoon-edge--window (neomoon-edge--open (current-buffer) nil))
    (setq-local cursor-in-non-selected-windows 'box resize-mini-windows nil)
    (add-hook 'pre-redisplay-functions #'neomoon-edge--follow nil t)
    (add-hook 'minibuffer-exit-hook #'neomoon-edge--close nil t)))

(defun neomoon-edge--close ()
  "Take the window of this prompt away."
  (when (window-live-p neomoon-edge--window)
    (let ((ignore-window-parameters t)) (delete-window neomoon-edge--window)))
  (setq neomoon-edge--window nil))


;;;; Switch

(defun neomoon-edge--apply ()
  "Put everything where the choice says; safe to repeat."
  (let ((side (neomoon-edge-side)))
    (setq neomoon-preset-tab-bar-format
          (if (eq side 'top) '(neomoon-preset-role-tabs-format neomoon-edge-message-tab tab-bar-format-align-right neomoon-edge-meter-tab neomoon-preset-slot-tab)
            '(neomoon-preset-role-tabs-format tab-bar-format-align-right neomoon-preset-slot-tab)))
    (setq neomoon-context-elsewhere (and side (lambda (role) (equal role (neomoon-focus-role)))))
    (when neomoon-preset-tab-bar
      (tab-bar-mode (if (eq side 'bottom) -1 1))
      (neomoon-preset-tab-bar-install))
    (if side (add-hook 'set-message-functions #'neomoon-edge--message-set)
      (remove-hook 'set-message-functions #'neomoon-edge--message-set))
    (if (eq side 'top) (add-hook 'minibuffer-setup-hook #'neomoon-edge--prompt)
      (remove-hook 'minibuffer-setup-hook #'neomoon-edge--prompt))
    (when (and (bound-and-true-p vertico-mode) (require 'vertico-buffer nil t))
      (setq vertico-buffer-display-action '(neomoon-edge--open))
      (vertico-buffer-mode (if (eq side 'top) 1 -1)))
    (if (eq side 'bottom) (add-hook 'neomoon-state-flush-hook #'neomoon-edge--draw 90)
      (remove-hook 'neomoon-state-flush-hook #'neomoon-edge--draw)
      (neomoon-edge--row ""))
    (neomoon-edge--draw)))

(defun neomoon-edge--start ()
  "Put the bar where it was before the restart or reload.
A moment later: at a start the tab bar and vertico come after this."
  (unless (neomoon-get "ui/edge") (neomoon-state-persist "ui/edge" (neomoon-ui-file "edge")))
  (when (neomoon-edge--choice) (neomoon-defer #'neomoon-edge--apply 0.5 'neomoon-edge)))

;;;###autoload
(defun neomoon-edge ()
  "Move the tabs, messages, meter and prompts: to the top, the bottom, then off."
  (interactive)
  (let ((side (cadr (memq (neomoon-edge--choice) '(nil top bottom)))))
    (neomoon-ui-set "edge" `((side . ,side)))
    (neomoon-edge--apply)
    (message "Edge bar: %s" (or side "off"))))

(neomoon-app neomoon-edge
  :commands ((neomoon-edge "_" "view"))
  :points ((neomoon-setup-hook . neomoon-edge--start)))

(provide 'neomoon-edge)
;;; neomoon-edge.el ends here
