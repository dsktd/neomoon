;;; neomoon-timeline.el --- The messages of all agents in one flow by time -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; What you and the agents of this host said, in one order, drawn as in a transcript
;; (`neomoon-transcript'), your own messages with whom they are for.  What one agent said to
;; another is among them, once, with both names, while either of the two is on.  You answer a
;; message on the card of `neomoon-embed', that of an agent to its sender.  Below them is one line with who is busy, then what runs, then what
;; every agent asks, the ones that are off too, oldest first (`neomoon-inbox--middle-several'),
;; and Live (`neomoon-board--middle-several'), then the commands, newest first, each with its
;; agent's name.  What you read here is read in the agent's own chat too: the mark is its session's.
;;
;; A message or a command is placed by when it started, then by its agent, then by its place in the session,
;; never by when it arrived: a restart gives the same order, and a reply that lands late goes
;; above what started after it.  Block ids repeat between sessions, so a node is ROLE/ID.
;;
;; Which agents show is the list `on' of the document ui/timeline/ID; without one all do.  The
;; view's argument is ID, "main" by default.  The line at the frame's foot has a toggle for each
;; (`neomoon-timeline-foot').

;;; Code:

(require 'neomoon-transcript)
(require 'neomoon-embed)

(defun neomoon-timeline--key (id) "The document of the timeline ID." (concat "ui/timeline/" (or id "main")))

(defun neomoon-timeline--roles ()
  "The agents of this host that have a session, sorted."
  (cl-loop for key in (neomoon-state-keys)
           for role = (and (string-prefix-p "session/" key) (substring key 8))
           when (and role (not (neomoon-role-host role))) collect role))

(defun neomoon-timeline--on (id)
  "The agents the timeline ID shows."
  (let ((on (assq 'on (neomoon-get (neomoon-timeline--key id)))) (roles (neomoon-timeline--roles)))
    (if on (seq-filter (lambda (r) (member r (cdr on))) roles) roles)))

(defun neomoon-timeline--name (role)
  "The name of ROLE in its colour."
  (propertize (neomoon-role-name role) 'face (neomoon-transcript-face 'speaker (neomoon-role-colour role))))

;;;; Nodes

(defvar neomoon-timeline--sessions nil
  "Per agent (ROLE OLDER BLOCKS TURNS AGENTS MESSAGES . COMMANDS).
It is kept while its lists are the same.  A delta builds new lists, so only the
session it is for is walked again.")

(defun neomoon-timeline--session (role)
  "What ROLE's session has, (MESSAGES . COMMANDS).
A message is (SORT ROLE KIND BLOCK AT), the oldest first; a command is (SORT
ROLE KEY . DATA), the newest first, DATA as in a transcript.
SORT is when it started, else when its turn did, else the SORT of the one
after it.  AT is that time when it is known.  A row stands where the turns
begin that are not held."
  (let* ((key (concat "session/" role)) (lists (mapcar (lambda (k) (neomoon-get key k)) '(older blocks turns agents)))
         (memo (assoc role neomoon-timeline--sessions)))
    (if (and memo (cl-every #'eq lists (cdr memo))) (nthcdr 5 memo)
      (let* ((turns (make-hash-table :test #'equal))
             (blocks (neomoon-transcript--taken (neomoon-transcript--held key)))
             (pairs (neomoon-transcript-pairs blocks (nth 3 lists))) (call (neomoon-transcript--caller blocks pairs))
             (current (length (nth 1 lists)))   ; a turn's id is another one's in an earlier epoch
             (said 1.0e+INF) (ran 1.0e+INF) messages commands)
        (dolist (turn (nth 2 lists)) (puthash (alist-get 'id turn) turn turns))
        (cl-loop for b in (reverse blocks) for n from 0
                 for kind in (nreverse (neomoon-transcript--kinds blocks (neomoon-transcript--used pairs)))
                 for turn = (and (< n current) (gethash (alist-get 'turn b) turns))
                 for at = (or (alist-get 'started b) (alist-get 'started turn))
                 do (pcase kind
                      ((or 'user 'text 'peer) (push (list (setq said (or at said)) role kind b at) messages))
                      ((or 'tool 'note)
                       (let ((id (concat role "/" (alist-get 'id b))))
                         (push `(,(setq ran (or at ran)) ,role ,id
                                 ,@(if (eq kind 'note) `(note ,b) (append (funcall call b (alist-get 'state turn)) (list id))))
                               commands)))))
        (when-let* ((turn (neomoon-shim-earlier-id key))
                    (at (alist-get 'started (gethash (alist-get 'turn (car (nth 1 lists))) turns))))
          (push (list at role 'earlier turn) messages))
        (let ((session (cons messages (nreverse commands))))
          (setf (alist-get role neomoon-timeline--sessions nil nil #'equal) (append lists session))
          session)))))

(defun neomoon-timeline--items (role)
  "The messages of ROLE, as `neomoon-timeline--session' has them."
  (car (neomoon-timeline--session role)))

(defun neomoon-timeline--shown (id)
  "The messages the timeline ID shows, the oldest first.
Those of the agents that are on, and what these said to one that is off."
  (let ((on (neomoon-timeline--on id)))
    (sort (cl-loop for role in (neomoon-timeline--roles)
                   append (cond ((member role on) (copy-sequence (neomoon-timeline--items role)))   ; the sort changes the list
                                ((neomoon-transcript--peers role)
                                 (seq-filter (pcase-lambda (`(,_ ,_ ,kind ,b . ,_)) (and (eq kind 'peer) (member (alist-get 'from b) on)))
                                             (neomoon-timeline--items role)))))
          #'car-less-than-car)))   ; stable

(defun neomoon-timeline--item-key (item)
  "The key of the node of ITEM."
  (pcase item
    (`(,_ ,role earlier . ,_) (concat role "/earlier"))
    (`(,_ ,role ,_ ,b . ,_) (concat role "/" (alist-get 'id b)))))

(defun neomoon-timeline--reader-first (keys)
  "The first of the messages KEYS drawn here, when a window reads above the end.
It is not that of an agent that just went off."
  (when (let ((end (neomoon-transcript--middle))) (seq-some (lambda (w) (< (window-point w) end)) (get-buffer-window-list nil nil t)))
    (car (seq-find (lambda (c) (member (car c) keys)) neomoon-view--cells))))

;;;; Unread
;; As in a chat (`neomoon-transcript--talks'), each agent's own.

(put 'timeline 'neomoon-transcript-talks #'neomoon-timeline--roles)

(defun neomoon-timeline--unread (id items)
  "The keys of the unread replies among ITEMS, of the agents the timeline ID shows."
  (let ((unread (make-hash-table :test #'equal)))
    (dolist (role (neomoon-timeline--on id))
      (dolist (b (cdr (neomoon-transcript--unread role))) (puthash (concat role "/" b) t unread)))
    (and (> (hash-table-count unread) 0) (seq-filter (lambda (key) (gethash key unread)) (mapcar #'neomoon-timeline--item-key items)))))

(defun neomoon-timeline--unread-more ()
  "Show the next agent that is off and has unread replies; the key of its first."
  (when-let* ((off (seq-difference (neomoon-timeline--roles) (neomoon-timeline--on neomoon-view-arg)))
              (role (seq-find #'neomoon-transcript-catchup-unread off)) (first (car (neomoon-transcript-catchup-unread role))))
    (neomoon-timeline-toggle role)
    (concat role "/" (alist-get 'id first))))

(put 'timeline 'neomoon-transcript-unread-more #'neomoon-timeline--unread-more)

;;;; The card

(defun neomoon-timeline--answered (items)
  "The key of the message the card is under, or nil.
One just sent is a message of ITEMS once its session has it."
  (when-let* ((key neomoon-embed--place))
    (pcase (and (not (seq-some (lambda (r) (equal key (concat "op:" (alist-get 'id r)))) (neomoon-op-list))) (nth 1 (neomoon-view-cell key)))
      (`(,role op ,r . ,_)
       (when-let* ((said (string-trim (alist-get 'text r "")))
                   (item (cl-find-if (pcase-lambda (`(,_ ,who ,kind ,b . ,_))
                                       (and (eq kind 'user) (equal who role) (equal said (string-trim (alist-get 'text b "")))))
                                     items :from-end t)))
         (setq neomoon-embed--place (neomoon-timeline--item-key item)))))
    neomoon-embed--place))

(defun neomoon-timeline--before (key items)
  "The key of the message of ITEMS the card is under when KEY is not there.
Its agent went off: it is the one before it, so the card stays in its place."
  (when-let* ((gone (cl-find key (mapcan (lambda (r) (copy-sequence (neomoon-timeline--items r))) (neomoon-timeline--roles))
                             :key #'neomoon-timeline--item-key :test #'equal))
              (item (or (cl-find-if (lambda (i) (<= (car i) (car gone))) items :from-end t) (car items))))
    (neomoon-timeline--item-key item)))

(defun neomoon-timeline--about (role key)
  "The line that tells ROLE that the message KEY is meant, nil for its latest."
  (let* ((own (seq-filter (lambda (i) (memq (nth 2 i) '(user text))) (neomoon-timeline--items role)))
         (latest (list (car (last own)) (car (last (seq-filter (lambda (i) (eq (nth 2 i) 'text)) own)))))
         (item (cl-find key (mapcan (lambda (r) (copy-sequence (neomoon-timeline--items r))) (neomoon-timeline--roles))
                        :key #'neomoon-timeline--item-key :test #'equal)))
    (pcase item
      ((guard (memq item latest)) nil)
      (`(,_ ,who ,kind ,b ,at)
       (neomoon-transcript-about (cond ((eq kind 'text) (neomoon-role-name who))
                                       ((eq kind 'peer)
                                        (format "%s message to %s" (if (equal role (alist-get 'from b)) "your" (concat (neomoon-role-name (alist-get 'from b)) "'s"))
                                                (neomoon-role-name who)))
                                       ((equal who role) "my message")
                                       (t (concat "my message to " (neomoon-role-name who))))
                                 at (alist-get 'text b ""))))))

(defun neomoon-timeline--unsent (id role)
  "Why a message from the timeline ID to ROLE would not go or not be seen, or nil."
  (let ((name (neomoon-role-name role)))
    (cond ((not (memq (neomoon-get (concat "ui/shim/" role) 'state) '(live syncing))) (list (format "%s is not running or not reachable" name)))
          ((not (member role (neomoon-timeline--on id))) (list (format "%s is off here" name) (concat "Show " name) #'neomoon-timeline-toggle role)))))

(put 'timeline 'neomoon-embed-card #'neomoon-timeline--about)

;;;; Who is busy

(defvar neomoon-timeline--stops (make-hash-table :test #'equal)
  "The Stop button of each agent, by its name.
The line is drawn each second: with a new button in it a second press of RET
would be a first one again.")

(defun neomoon-timeline--stop (role)
  "The button that stops the turn of ROLE, and says so."
  (let ((name (neomoon-role-name role)))
    (with-memoization (gethash (cons role name) neomoon-timeline--stops)
      (neomoon-widget-button (concat "Stop " name) 'danger (lambda () (neomoon-op-interrupt role)) :confirm 'hold))))

(defun neomoon-timeline--busy (&rest _)
  "The line of who is busy here as it is now, (NODE . COUNTS).
NODE is (nil busy ROOM (ROLE KIND SECS STOP RETRY STUCK) ...), of the agents
that show."
  (let ((agents (cl-loop for role in (neomoon-timeline--on neomoon-view-arg)
                         for info = (neomoon-transcript--blocked role)
                         when info collect (pcase-let (((map :kind :secs :retry :stuck) info))
                                             (list role kind secs (and (neomoon-talk-interruptible-p role) t) retry stuck)))))
    (cons `(nil busy ,(neomoon-widget-room) ,@agents) (seq-some #'caddr agents))))

(put 'timeline 'neomoon-transcript-blocked #'neomoon-timeline--busy)

(defun neomoon-timeline--draw-busy (data _role)
  "One line with who is busy, for how long, and a Stop for each; blank with nobody.
Where they do not fit the last ones are a number, but never the only one left
or one that waits for the user."
  (pcase-let* ((`(,_ ,room . ,agents) data) (left (- room (neomoon-transcript-token :cols :speaker) 4)) (folded 0)
               (parts (cl-loop for (role kind secs stop retry stuck) in agents collect
                               (cons kind (string-join
                                           (delq nil (list (concat (neomoon-timeline--name role) (and secs (concat " " (neomoon-transcript--span secs))))
                                                           (and (not (memq kind '(tool agent thinking busy))) (neomoon-transcript--blocked-chip kind stuck))
                                                           (and stop (neomoon-timeline--stop role))
                                                           (and retry (neomoon-widget-button (concat "Retry " (neomoon-role-name role)) 'primary
                                                                                             (lambda () (neomoon-op-say role neomoon-transcript-retry-text))))))
                                           " ")))))
    (while-let (((cdr parts)) ((> (cl-loop for (_ . text) in parts sum (+ 2 (string-width text))) left))
                (part (cl-find 'you parts :key #'car :test-not #'eq :from-end t)))
      (setq parts (remq part parts) folded (1+ folded)))
    (when (seq-some #'caddr agents) (neomoon-transcript--blocked-arm))
    (neomoon-transcript-logged
     (concat (mapconcat #'cdr parts "  ")
             (and (> folded 0) (propertize (format "  +%d" folded) 'face (neomoon-transcript-face 'note))) "\n")
     (neomoon-transcript-colour :busy) nil nil nil (neomoon-transcript-token :cols :speaker))))

(neomoon-transcript-register 'busy 'chat "who is busy, of several" #'neomoon-timeline--draw-busy)

;;;; The parts

(defun neomoon-timeline--nodes (id)
  "The nodes (KEY ROLE . DATA) of the timeline ID, DATA as in a transcript.
Its parts are in the order of a transcript's."
  (append (neomoon-timeline--chat id) (neomoon-timeline--below id)))

(defun neomoon-timeline--below (id)
  "The nodes below the messages of the timeline ID.
What runs and the space it took, Live, the rule where a window rests, then the
commands, the newest first, in all as many as in a transcript.  What runs is
not pushed out by what others ran since."
  (let* ((on (neomoon-timeline--on id)) (limit (or neomoon-transcript-limit neomoon-transcript-viewport))
         (all (mapcar (lambda (role) (cdr (neomoon-timeline--session role))) on))
         (live (neomoon-transcript--several on (neomoon-timeline--roles))) (left limit) running rows)
    (pcase-dolist (`(,_ ,role ,key . ,data) (sort (mapcan (lambda (commands) (take limit commands)) all)   ; stable
                                                  (lambda (a b) (> (car a) (car b)))))
      (if (not (neomoon-transcript--runs-p (cons key data))) (push (cl-list* key role data) rows)
        (pcase-let ((`((,_ . ,gap) (,_ . ,widget))
                     (neomoon-transcript--running-nodes (list (cons key data)) (neomoon-get (concat "session/" role) 'permissions))))
          (setq left (1- left))
          (push (cl-list* (if running (concat "rule:" key) "rule:running") nil gap) running)
          (push (cl-list* key role widget) running))))
    (let* ((rows (take left (nreverse rows)))
           (hidden (- (cl-loop for commands in all sum (length commands)) (- limit left) (length rows)))
           (running (nreverse running)) (space (neomoon-transcript--space-data running (seq-some #'neomoon-transcript--turn-p on))))
      (append running (and space `(("space" nil ,@space)))
              (and live '(("rule:chat" nil rule "chat"))) live
              (list (if live '("rule" nil rule "commands") '("rule" nil rule)))
              rows (and (> hidden 0) `(("more:commands" nil more ,hidden commands)))))))

(defun neomoon-timeline--chat (id)
  "The nodes of the messages of the timeline ID, with the card and its room.
The newest are drawn, as many as in a transcript's chat, and a row for the
rest; what arrives does not push out what a window reads, nor the first unread
reply.  What you sent and no session has yet comes last, below who is busy when
its agent is."
  (let* ((items (neomoon-timeline--shown id))
         (keys (mapcar #'neomoon-timeline--item-key items)) (unread (neomoon-timeline--unread id items))
         (place (neomoon-timeline--answered items)) (place (if (or (null place) (member place keys)) place (neomoon-timeline--before place items)))
         (hidden (max 0 (- (length items) (or neomoon-transcript-limit neomoon-transcript-viewport))))
         (keep (list (and (> hidden 0) (neomoon-timeline--reader-first keys)) place (car unread)))
         (hidden (min hidden (or (cl-position-if (lambda (key) (member key keep)) keys) hidden)))
         (bars (let ((table (make-hash-table :test #'equal))) (dolist (key unread table) (puthash key 'bar table))))
         (first t) clock said behind)   ; BEHIND: your messages that wait for a turn to end
    (dolist (item (nthcdr hidden items))
      (pcase-let* ((`(,_ ,role ,kind ,b ,at) item) (time (neomoon-transcript--clock at))
                   (at (and (not (equal time clock)) at)) (lead (if first 'name 'gap))   ; each says whose it is
                   (key (neomoon-timeline--item-key item))
                   (node (cl-list* key (if (eq kind 'peer) (alist-get 'from b) role)   ; who the card answers
                                   (pcase kind
                                     ('earlier `(earlier ,b))
                                     ('user `(user ,b ,at ,lead nil to))
                                     ('peer (neomoon-transcript--peer-data role b at lead nil role))
                                     (_ (neomoon-transcript--text-data role b at lead (gethash key bars)))))))
        (setq first nil clock (or time clock))
        ;; its key is the reply's: a window that starts on the row does not go where it goes
        (when (equal key (car unread)) (push `(,(concat "unread/" key) nil unread ,(length unread) ,unread) said))
        (if (and (eq kind 'user) (alist-get 'queued b)) (push node behind) (push node said))))
    (dolist (r (neomoon-op-list))
      (when-let* ((role (alist-get 'role r)) ((member role (neomoon-timeline--on id))) ((not (neomoon-transcript--click-p r))))
        (let* ((busy (neomoon-transcript--busy-p role))
               (node (list (concat "op:" (alist-get 'id r)) role 'op r (and busy (neomoon-transcript--op-waits-p r) t) 'to)))
          (if (and busy (not (alist-get 'taken r))) (push node behind) (push node said)))))
    (neomoon-embed-card-nodes
     (append (and (> hidden 0) `(("more" nil more ,hidden chat))) (nreverse said)
             (list (cons "blocked" (car (neomoon-timeline--busy)))) (nreverse behind))   ; always there: nothing moves as a turn starts or ends
     (lambda (role) (neomoon-timeline--unsent id role))
     place)))

(defun neomoon-timeline--earlier (role turn)
  "Ask ROLE's session for its TURN, the newest one that is not held."
  (neomoon-shim-earlier role turn
                        (lambda (held)
                          (if held (neomoon-state-flush)
                            (message "Turn %s of %s is not available" turn (neomoon-role-name role))))))

(defun neomoon-timeline--draw (node _id)
  "The text of NODE, (ROLE . DATA)."
  (pcase node
    (`(,role earlier ,turn)
     (neomoon-transcript--said
      (concat (neomoon-widget-button (concat (neomoon-transcript-glyph :more) " earlier turns") 'primary
                                     (lambda () (neomoon-timeline--earlier role turn)))
              "\n")
      (neomoon-role-colour role) nil 'gap (neomoon-role-name role)))
    (`(,role . ,data)
     (let ((neomoon-transcript-owner (and role (neomoon-timeline--name role))))
       (neomoon-transcript--draw data role)))))

;;;; View

(defun neomoon-timeline--reads (id)
  "What the timeline ID reads.
The agents it shows, who is there, what all of them ask, the task records and
what a widget shows."
  (append (list (list (neomoon-timeline--key id)))
          (mapcar #'list '("ui/folds" "ui/ops" "ui/widgets" "ui/shape" "widget-repairs" "role-colours" "tasks" "tracker"))
          (mapcan (lambda (role) (list (list (concat "ui/shim/" role)) (list (concat "session/" role) 'permissions))) (neomoon-timeline--roles))
          (mapcan (lambda (role) (mapcar (lambda (seg) (list (concat "session/" role) seg)) '(older blocks turns session agents todos))) (neomoon-timeline--on id))))

(defvar-local neomoon-timeline--followed nil
  "(ON ALL . PEERS): what this buffer is drawn again for.
PEERS is what each agent that is off got from others.")

(defun neomoon-timeline--follow ()
  "Before the views draw: read what a timeline shows since an agent came or went.
Draw it when one that is off got a message: it does not read that session."
  (dolist (buf (neomoon-view-buffers))
    (with-current-buffer buf
      (when (eq (neomoon-view-name) 'timeline)
        (let* ((on (neomoon-timeline--on neomoon-view-arg)) (all (neomoon-timeline--roles))
               (agents (cl-list* on all (mapcar #'neomoon-transcript--peers (seq-difference all on)))))
          (unless (equal agents neomoon-timeline--followed)
            (setq neomoon-timeline--followed agents)
            (neomoon-view--subscribe)
            (neomoon-view-mark-dirty)))))))

(neomoon-defview timeline
  :reads #'neomoon-timeline--reads
  :nodes #'neomoon-timeline--nodes
  :draw #'neomoon-timeline--draw
  :keys (define-keymap "TAB" #'neomoon-transcript-tab "<backtab>" #'neomoon-transcript-button-previous
          "RET" #'neomoon-transcript-modal-enter "C-<tab>" #'neomoon-transcript-fold-all "^" #'neomoon-transcript-fold-parent
          "n" #'neomoon-transcript-command-next "p" #'neomoon-transcript-command-previous
          "M-n" #'neomoon-view-node-next "M-p" #'neomoon-view-node-prev "<" #'neomoon-transcript-more
          "g u" #'neomoon-transcript-unread-next "g U" #'neomoon-transcript-unread-clear
          "g g" #'neomoon-transcript-top "G" #'neomoon-transcript-bottom "t" #'neomoon-timeline-toggle
          "z a" #'neomoon-transcript-fold "r" #'neomoon-embed-card "<neomoon-space>" #'neomoon-embed-end)
  :anchor "rule")

(declare-function evil-define-key* "evil-core")
(with-eval-after-load 'evil
  (evil-define-key* '(normal motion) (neomoon-view-keymap 'timeline)
    (kbd "TAB") #'neomoon-transcript-tab (kbd "RET") #'neomoon-transcript-modal-enter
    "gg" #'neomoon-transcript-top "G" #'neomoon-transcript-bottom "gu" #'neomoon-transcript-unread-next "gU" #'neomoon-transcript-unread-clear
    "n" #'neomoon-transcript-command-next "p" #'neomoon-transcript-command-previous "^" #'neomoon-transcript-fold-parent
    "za" #'neomoon-transcript-fold (kbd "<C-tab>") #'neomoon-transcript-fold-all "t" #'neomoon-timeline-toggle "r" #'neomoon-embed-card))

(defun neomoon-timeline-toggle (role)
  "Show the agent ROLE in the timeline, or leave it out."
  (interactive
   (let ((names (mapcar (lambda (r) (cons (neomoon-role-name r) r)) (neomoon-timeline--roles))))
     (list (cdr (assoc (completing-read "Agent on or off: " names nil t) names)))))
  (let* ((id (and (memq (neomoon-view-name) '(timeline timeline-foot)) neomoon-view-arg)) (on (neomoon-timeline--on id))
         (new (if (member role on) (remove role on) (cons role on))))
    ;; all on is no list: an agent that comes later shows too
    (neomoon-ui-set (string-remove-prefix "ui/" (neomoon-timeline--key id))
                    (and (seq-difference (neomoon-timeline--roles) new) `((on . ,new))))))

(defun neomoon-timeline ()
  "Read what all agents say in one flow, beside the chat, and answer there (r).
It opens at the first unread reply, else at the end.
One on screen stays as it is."
  (interactive)
  (add-hook 'neomoon-state-flush-hook #'neomoon-timeline--follow -50)
  (let* ((buf (neomoon-view-open 'timeline)) (window (get-buffer-window buf)))
    (select-window (or window (display-buffer buf '((display-buffer-in-direction) (direction . right) (window . main)))))
    (neomoon-timeline--look)
    (neomoon-timeline--follow)
    (neomoon-view-flush)
    (unless window (neomoon-timeline--start))))

(defun neomoon-timeline--start ()
  "Go to the row above the first unread reply, which reads none, else to the end."
  (if-let* ((first (car (neomoon-transcript--unread-keys))) (at (neomoon-view-pos (concat "unread/" first))))
      (progn (goto-char at) (set-window-start nil at t))   ; `neomoon-scroll-margin-keep' puts some lines above it
    (neomoon-transcript-middle)))

(defun neomoon-timeline--look ()
  "Make this buffer look like a transcript, its commands folded."
  (neomoon-transcript--look)
  (add-to-invisibility-spec 'neomoon-transcript-fold)
  (add-hook 'post-command-hook #'neomoon-transcript--leave nil t)
  (add-hook 'post-command-hook #'neomoon-transcript--read nil t)
  (neomoon-transcript--judge)
  (neomoon-embed--holds))

(defun neomoon-timeline--again (&rest _)
  "After a reload: give the timelines that are open what this file gives a new one."
  (dolist (b (neomoon-view-buffers))
    (when (eq (neomoon-view-name b) 'timeline)
      (with-current-buffer b (neomoon-timeline--look)))))

(add-hook 'neomoon-reload-functions #'neomoon-timeline--again)

(neomoon-app neomoon-timeline
  :commands ((neomoon-timeline "m" "view")))

(provide 'neomoon-timeline)
;;; neomoon-timeline.el ends here
