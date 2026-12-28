;;; neomoon-context.el --- How full a session's context is, and of what -*- lexical-binding: t; -*-

;;; Commentary:

;; In a transcript's header line: how much of the model's context the session uses.  A click
;; there, or `neomoon-context', opens the view `context' in the stage region: what takes the space, the
;; largest first, each a button that goes to its place.  In the transcript a line says where the session was
;; compacted (neomoon-transcript.el draws it); what is above the last one is dim, as the agent has only a
;; summary of it.
;;
;; The total is exact, from the session's document (`usage': context_tokens, context_window, compacted).
;; The parts are guessed from the length of their text: no one tells their tokens.

;;; Code:

(require 'neomoon-widget)
(require 'neomoon-board)
(require 'neomoon-transcript)

(declare-function neomoon-region-pin "neomoon-frame" (region view &optional arg))
(declare-function neomoon-region-show "neomoon-frame" (region))
(defvar neomoon-region-shape)

(defconst neomoon-context-compact '(60 . 666000)
  "(PERCENT . TOKENS): a session is compacted at PERCENT of its window.
At most TOKENS of the window count, as managed-settings.json tells Claude Code.")
(defconst neomoon-context-warn 70
  "The warning colour starts at this percentage of the way to a compaction.")
(defconst neomoon-context-soon 90 "From this percentage of that way it says so.")
(defconst neomoon-context-chars 3.5 "The characters a token is taken for.")
(defconst neomoon-context-largest 15 "How many single pieces the view lists.")


;;;; Header

(defun neomoon-context--size (tokens)
  "TOKENS as text: 950, 312k or 1.2M."
  (cond ((< tokens 1000) (format "%d" tokens))
        ((< tokens 999500) (format "%dk" (round tokens 1000)))
        (t (format "%.1fM" (/ tokens 1000000.0)))))

(defun neomoon-context-label (role &optional sign)
  "How full ROLE's context is, or nil before the session's first reply.
SIGN is the percent sign: \"%%\" for a header line, which reads one as a code."
  (let* ((sign (or sign "%")) (key (concat "session/" role)) (context (neomoon-board-context role)) (tokens (car context))
         (compacted (neomoon-get key 'usage 'compacted)) (narrow (eq neomoon-region-shape 'narrow)))
    (cond ((> (or (neomoon-get key 'session 'compacting) 0) 0) (propertize "compacting…" 'face 'neomoon-pending))
          (tokens
           (let* ((percent (/ (* 100 tokens) (cdr context)))
                  (way (/ (* 10000 tokens) (car neomoon-context-compact) (min (cdr context) (cdr neomoon-context-compact))))
                  (face (if (>= way neomoon-context-warn) 'neomoon-pending 'neomoon-time)))
             (if narrow (propertize (format "%d%s" percent sign) 'face face)
               (concat (and (>= way neomoon-context-soon) (propertize "compacts soon  " 'face face))
                       (neomoon-widget-bar tokens (cdr context))
                       (propertize (format " %d%s · %s" percent sign (neomoon-context--size tokens)) 'face face)))))
          (compacted (propertize (format-time-string (if narrow "compacted" "compacted %H:%M") compacted) 'face 'neomoon-time)))))

(defun neomoon-context-header (arg)
  "The meter, a button, in the header line of the transcript of ARG.
It is at the right end, or first where the header has no title."
  (let ((role (car (split-string arg))))
    (when-let* ((label (neomoon-context-label role "%%")))
      (concat (unless (neomoon-view-untitled-p 'transcript arg)
                (propertize " " 'display `(space :align-to (- right ,(1+ (string-width (string-replace "%%" "%" label)))))))
              (propertize label 'mouse-face 'highlight 'help-echo "What is in the context"
                          'keymap (define-keymap "<header-line> <mouse-1>" (lambda () (interactive) (neomoon-context role))))))))

(put 'transcript 'neomoon-view-note #'neomoon-context-header)


;;;; What is in it

(defun neomoon-context-parts (role)
  "The pieces of ROLE's context that the transcript holds, newest first.
Each is a plist: :who, :size in tokens, a guess, :text, its first words, and
:hit, what `neomoon-transcript-search-show' goes to.  A call and its result
are one.  It ends at the last compaction, and where the pieces are the whole
context: older ones are of a session before it."
  (let ((left (or (car (neomoon-board-context role)) 0)) (by-key (make-hash-table :test #'equal)) parts)
    (cl-loop
     for b in (nreverse (neomoon-transcript--search-blocks role))
     for strings = (plist-get b :strings)
     until (or (<= left 0) (equal (car strings) neomoon-transcript-compacted))
     do (let* ((key (plist-get b :key)) (part (gethash key by-key)) (chars (or (plist-get b :size) (apply #'+ (mapcar #'length strings))))
               (size (min left (round chars neomoon-context-chars))))
          (cl-decf left size)
          (unless part
            (push (setq part (puthash key (list :who nil :size 0 :text nil :hit b) by-key)) parts))
          ;; the call comes after its result here, and says what it was for
          (plist-put part :who (plist-get b :who))
          (plist-put part :text (seq-find (lambda (s) (not (string-blank-p s))) strings))
          (plist-put part :size (+ size (plist-get part :size)))))
    (nreverse parts)))

(defun neomoon-context--nodes (role)
  "The total, a row per kind of piece, then the largest pieces of ROLE's context."
  (pcase-let* ((`(,tokens . ,window) (neomoon-board-context role)))
    (if (not tokens) (list (cons "none" '(none)))
      (let* ((parts (neomoon-context-parts role)) kinds
             (rest (- tokens (apply #'+ (mapcar (lambda (p) (plist-get p :size)) parts))))
             (larger (lambda (a b) (> (cdr a) (cdr b)))))
        (dolist (p parts) (cl-incf (alist-get (plist-get p :who) kinds 0 nil #'equal) (plist-get p :size)))
        (append (list (cons "total" (list 'total tokens window)))
                (mapcar (lambda (k) (cons (concat "kind:" (car k)) (list 'kind (car k) (cdr k) tokens)))
                        (sort (cons (cons "Instructions, tools, summary" rest) kinds) larger))
                (list (cons "largest" '(title "Largest")))
                (mapcar (lambda (p) (cons (plist-get (plist-get p :hit) :key) (list 'part p)))
                        (seq-take (sort parts (lambda (a b) (> (plist-get a :size) (plist-get b :size)))) neomoon-context-largest)))))))

(defun neomoon-context--draw (data role)
  "The text of the node DATA of the context of ROLE."
  (pcase data
    ('(none) (propertize "Nothing yet: the size comes with the next reply.\n" 'face 'neomoon-time))
    (`(total ,tokens ,window)
     (concat (neomoon-widget-bar tokens window)
             (propertize (format "  %s of %s\n" (neomoon-context--size tokens) (neomoon-context--size window)) 'face 'neomoon-title)
             (propertize "The parts are estimates.\n\n" 'face 'neomoon-time)))
    (`(kind ,who ,size ,total)
     (concat (neomoon-widget-bar size total) (format " %6s  %s\n" (neomoon-context--size size) who)))
    (`(title ,title) (propertize (concat "\n" title "\n") 'face 'neomoon-title))
    (`(part ,p)
     (let ((hit (plist-get p :hit)))
       (concat (format "%6s  " (neomoon-context--size (plist-get p :size)))
               (neomoon-widget-button (plist-get p :who) 'secondary (lambda () (neomoon-transcript-search-show role hit ""))
                                      :help "Go to it in the transcript")
               " " (propertize (truncate-string-to-width (replace-regexp-in-string "[ \t\n]+" " " (or (plist-get p :text) "")) 60 nil nil "…")
                               'face 'neomoon-time)
               "\n")))))

(neomoon-defview context
  :reads (lambda (role) (mapcar (lambda (seg) (list (concat "session/" role) seg)) '(blocks older turns agents usage)))
  :nodes #'neomoon-context--nodes :draw #'neomoon-context--draw :every 2 :anchor "total"
  :args (lambda () neomoon-roles))

;;;###autoload
(defun neomoon-context (&optional role)
  "Show what is in the context of ROLE; again, put it away.
Without ROLE it is this transcript's, else the focused one."
  (interactive)
  (let ((role (or role (car (split-string (neomoon-transcript--search-role))))))
    (if (equal (format "%s" (neomoon-get "ui/regions" 'stage)) (concat "context " role))
        (neomoon-region-pin 'stage nil)
      (neomoon-region-pin 'stage 'context role)
      (neomoon-region-show 'stage))))


;;;; What is only a summary

(defvar-local neomoon-context--dim nil "The overlay over what the agent has only a summary of.")

(defun neomoon-context--dim-all ()
  "After a flush drew: in each transcript, dim what is above its last compaction."
  (dolist (buf (neomoon-view-buffers))
    (with-current-buffer buf
      (when (eq (neomoon-view-name) 'transcript)
        (let* ((cell (cl-find-if (lambda (c) (pcase (nth 1 c) (`(divider ,b) (equal (alist-get 'text b) neomoon-transcript-compacted)))) neomoon-view--cells :from-end t))
               (end (and cell (neomoon-view-pos (car cell)))))
          (cond ((not end) (when neomoon-context--dim (delete-overlay neomoon-context--dim)))
                (t (unless neomoon-context--dim (setq neomoon-context--dim (make-overlay (point-min) end)))
                   (overlay-put neomoon-context--dim 'face `(:foreground ,(neomoon-theme-color 'dim)))
                   (unless (eql end (overlay-end neomoon-context--dim)) (move-overlay neomoon-context--dim (point-min) end)))))))))

(defun neomoon-context--start ()
  "Dim after the views drew: a point of an app is before them on the hook."
  (remove-hook 'neomoon-state-flush-hook #'neomoon-context--dim-all)
  (add-hook 'neomoon-state-flush-hook #'neomoon-context--dim-all 60))

(neomoon-app neomoon-context
  :commands ((neomoon-context "%" "tools" stage))
  :points ((neomoon-setup-hook . neomoon-context--start)))

(provide 'neomoon-context)
;;; neomoon-context.el ends here
