;;; neomoon-presence.el --- Agents as wisps: bodies, moods, moments and motion -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; Every followed session and every running subagent is a wisp (MISSION 7): a
;; small light the frame shader moves.  It roams from the middle of the frame and
;; zaps the row its agent turns to (the tool it runs or asks for, the reply
;; it writes), where that is on screen; it flickers with the tokens it writes.
;; It comes to the user and breathes when it asks, circles while it works, rings once when a
;; turn ends well and goes dim red when one failed.  When one agent sends another
;; a message, dots run along a thread from the sender to the receiver, which
;; flickers as they arrive (P7, P12).  Right-click a wisp to talk
;; to it, hold it to drag and fling it (P7, P12: calm).  The hop, the wander,
;; the breath and the fade run in WGSL from a start time, so a wisp costs no
;; Lisp wakeup while it moves (P8, P9).  A session's wisp has its role's colour and
;; a wide soft halo; a subagent's is a small bright point, lighter, with hardly any,
;; tied to its parent by a faint thread.  Its light reaches further out in as many
;; ways as its model says (Haiku 2, Sonnet 4, Opus 6, Fable 8, unknown none), as far
;; as its effort says (unknown: medium).  The dots mean a message, never work.
;; Terms: see neomoon.el.


;;;; Structure:

;; Five apps, one `neomoon-app' form each, so each switches off alone; :was names
;; the id it had (`nm-wisp', `nm-wisp-persona', `nm-moments', `nm-behavior'),
;; which `neomoon-apps-disabled' still takes: wisp (six slots, one layer, and the
;; family threads), persona (recipes, and Haiku picking one), moments (one-shot
;; flourishes), edit (a wisp flies to the edit of a file shown, and leaves a mark)
;; and behavior (SPC t v, and Vibe's dimming layer).


;;;; Configuration:

;; `neomoon-presence-persona-enabled' and `-persona-per-hour': whether Haiku may
;; pick a recipe for a resting wisp, how many an hour; `-whimsy'; `-vibe' and
;; `-vibe-dim' dim every region but main and foot.  `neomoon-presence-recipes':
;; a host's own, data never code, (:name N :doc D :mood M :spot S).
;; `neomoon-presence-wisp-family' (`tether': the thread to a parent).  The points
;; `-wisp-shape-functions' (ID MOOD SPOT: return (MOOD . SPOT)) and
;; `-wisp-talk-functions' (ROLE) take the first non-nil answer.


;;;; Usage:

;; `neomoon-presence-wisp-mode' wisps on or off, `neomoon-presence-wisp-talk'
;; talks to the one under the pointer, `neomoon-presence-behave' gives a wisp a
;; recipe.  The persona asks the wisp-chat service (the subscription, never the
;; paid API) at most per hour and only when a session changes (no timer, P9);
;; its reply is checked, never evaluated.  `neomoon-presence-behavior' is the
;; menu, `neomoon-presence-wisps' (C-c n W) the panel of every switch of the
;; wisps, `neomoon-presence-moments-fire' draws a moment.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'transient)
(require 'neomoon-core)
(require 'neomoon-frame)
(require 'neomoon)
(require 'neomoon-transcript)
(require 'neomoon-board)
(require 'neomoon-preset)


;;;; Customization

;; The group is under `nm' until neomoon.el brings the `neomoon' group (step 20).
(defgroup neomoon-presence nil
  "Agents as wisps, their moods and motion."
  :group 'neomoon
  :prefix "neomoon-presence-")

(defcustom neomoon-presence-persona-enabled t
  "Whether Haiku may pick a behaviour for a resting wisp now and then."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-persona-per-hour 6 "Most picks asked for in an hour."
  :type 'integer :group 'neomoon-presence)
(defcustom neomoon-presence-whimsy t
  "Whether a resting wisp plays out its recipe.  Nil keeps its usual ways."
  :type 'boolean :group 'neomoon-presence)
(defconst neomoon-presence-wisp-family '(tether)
  "How a subagent's wisp is tied to its parent's.
`tether': a faint thread.  A message runs along it as dots.")
(defcustom neomoon-presence-vibe nil
  "Non-nil: Vibe, every region but main and foot dimmed."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-roam t
  "Non-nil: a wisp at home roams the frame from there."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-edge-excursion t
  "Non-nil: a roaming wisp strays past an edge of the frame now and then."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-flight-speed 1.0
  "How fast a wisp flies to a new place: 1 is about 3 s, 2 twice as fast."
  :type 'number :group 'neomoon-presence)
(defcustom neomoon-presence-lantern t
  "Non-nil: a wisp lights the text near it."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-lantern-strength 0.55
  "How much a wisp's lantern lights the text under it, 0 to 1.5."
  :type 'number :group 'neomoon-presence)
(defcustom neomoon-presence-lens t
  "Non-nil: the text under a wisp bulges and ripples as under water."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-ink t
  "Non-nil: the newest words of a reply fade in out of its wisp's light."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-zap nil
  "Non-nil: a wisp zaps the row its agent turns to, where that is shown."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-tokens t
  "Non-nil: a wisp flickers with the tokens its agent writes."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-embers t
  "Non-nil: each token an agent writes leaves its wisp as an ember.
Only where the renderer has room for them, `neomoon-presence--ember-room-p'."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-nibble-spill t
  "Non-nil: an edit's deleted text streams into its wisp, the new out of it."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-fishing-line t
  "Non-nil: a fine thread from a wisp held at an edit to the line it changed."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-make-way t
  "Non-nil: a wisp near point backs off while the user types."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-mail t
  "Non-nil: a message between two agents runs as dots from wisp to wisp.
A brief to a subagent, a SendMessage, a subagent's report and a line one
role writes to another on the bus; never the text of one."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-swarm t
  "Non-nil: a subagent's wisp gathers out of the tokens of its brief.
At its end it disperses into those it used, a mote for each thousand."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-mail-dot-size 0.75
  "How big a dot of a message is, 0.1 to 10."
  :type 'number :group 'neomoon-presence)
(defcustom neomoon-presence-mail-clump 0.6
  "How much the dots of a message bunch up, 0 (evenly spaced) to 3.
From 1 on they overtake each other."
  :type 'number :group 'neomoon-presence)
(defcustom neomoon-presence-mail-clump-tokens 9
  "About how many dots of a message make one clump, 2 to 64."
  :type 'number :group 'neomoon-presence)
(defcustom neomoon-presence-mail-spread 0
  "How many pixels the dots of a message stray off its thread, 0 to 200."
  :type 'number :group 'neomoon-presence)
(defcustom neomoon-presence-vibe-dim 0.45
  "How bright a dimmed region stays under Vibe, 0 to 1."
  :type 'number :group 'neomoon-presence)

;; Hooks and a host's own data, not settings.
(defvar neomoon-presence-wisp-shape-functions nil
  "Functions called with a wisp's id, mood and spot to reshape them.
One returns (MOOD . SPOT) to replace both, nil to leave them; the first
answer wins.  A function that changes its mind calls
`neomoon-presence-wisp-refresh'.")

(defvar neomoon-presence--edit-held nil
  "Wisps held at an edit: a list of (ID BUFFER MARKER TIME SPOT LINE).
LINE is the frame point of the edit the wisp's fishing line ends at, or nil.")

(defvar neomoon-presence-wisp-talk-functions nil
  "Functions called with a role when its wisp is right-clicked.
They run until one returns non-nil.")
(defvar neomoon-presence-trip-functions nil
  "Functions called with a wisp that has rested long and may leave its place.
The first to return non-nil has it; else it looks about or visits.")
(defvar neomoon-presence-game nil
  "How a wisp with a :play is moved, a plist, or nil without the app neomoon-play.
:wgsl defines `wplay', its place at a time, and :uniforms returns what that
reads; :place says where the wisp W is drawn now, :drop forgets the game.")
(defvar neomoon-presence-recipes nil
  "A host's own recipes, in the form of `neomoon-presence-recipe-presets'.")


;;;; The wisps
;; What is out, where each goes and what it feels, and the sync that makes the
;; wisps out the ones wanted.

(defconst neomoon-presence-wisp-slots 6
  "Wisps at a time, of every session and subagent together.
Each takes three of the renderer's 40 vec4 uniforms.  The layer has two
more, `wk' for its switches and `wd' for the dots of a message, and a
game's own.")
(defconst neomoon-presence--wisp-fade 1.3 "Seconds a wisp takes to fade out, as the shader has it.")
(defconst neomoon-presence--wisp-reach 56.0 "Pixels from a wisp's place within which a right-click is its.")
(defconst neomoon-presence--wisp-moods '(calm accent warn done bad)
  "The colour of each mood: 0 rest, 1 work, 2 ask, 3 done, 4 failed.
A paused agent (waiting on its own background work) is mood 5, in its role's
colour: still and breathing.")

(defvar neomoon-presence--wisps nil
  "The wisps on screen, each a plist:
:id :role :parent :slot :from :to :hop :born :fade :mood :rest :react
:react-at, and
:zap ((BLOCK . WHERE) X . Y) with its :zap-at, :written (TIME BLOCK SIZE),
what its agent had written when its embers were last lit, and :token-at,
when it last flickered at what its agent writes, and :spent, the motes a
fading one disperses into.  Places are frame pixels
(X . Y); times are `float-time'.")

(defvar neomoon-presence--wisp-sub nil "The subscription of the app.")
(defcustom neomoon-presence-wisp-doze 60
  "Seconds wisps that all rest stay drawn after the last change; nil: always.
Then their layer leaves the frame shader, which stops the frame from being
redrawn at full rate, and the next change fades them back in."
  :type '(choice (const :tag "Always drawn" nil) number) :group 'neomoon-presence)
(defvar neomoon-presence--wisp-dozed nil "Non-nil while the wisps doze, their layer off.")
(defvar neomoon-presence--wisp-put nil
  "Where the user put wisps: an alist of id to (X . Y), until the wisp goes.")
(defcustom neomoon-presence-wisp-trail 72
  "Pixels an asking wisp keeps from the cursor at most, and trails it at.
It stays where it is while the cursor is nearer, else it follows at this
distance.  More than `neomoon-presence--wisp-reach', so it never covers the
cursor and a click still finds it."
  :type 'natnum :group 'neomoon-presence)
(defconst neomoon-presence--wisp-slop 4 "Pixels the pointer may move and a press stay a click.")
(defconst neomoon-presence--wisp-throw 0.25 "Seconds of the release speed a fling travels.")

(defun neomoon-presence--wisp-corner ()
  "The place a wisp is at home: the middle of the frame.
A wisp at home roams the screen from there (the user, 12-19: not the corner)."
  (let ((f (neomoon-presence--wisp-frame))) (cons (/ (frame-pixel-width f) 2) (/ (frame-pixel-height f) 2))))

(defun neomoon-presence--wisp-row (role block &optional where)
  "The place beside the row of BLOCK in ROLE's transcript, or nil off screen.
WHERE is `line' (its first line, the default) or `end' (its last)."
  (when-let* ((buf (get-buffer (format "*nm:transcript %s*" role))))
    (neomoon-presence--node-spot buf block (or where 'line))))

(defun neomoon-presence--node-spot (buf key where)
  "The place beside node KEY of the view BUF as WHERE says, or nil off screen."
  (when-let* ((r (neomoon-fx-node-rect buf key where)))
    (cons (+ (nth 0 r) (nth 2 r) 14) (+ (nth 1 r) (/ (nth 3 r) 2)))))

(defun neomoon-presence--wisp-open-tool (key)
  "The id of the last tool_use block of the document KEY with no result yet."
  (let* ((blocks (neomoon-get key 'blocks)) (pairs (neomoon-transcript-pairs blocks (neomoon-get key 'agents))))
    (cl-loop for b in (reverse blocks)
             when (and (equal (alist-get 'type b) "tool_use") (not (alist-get 'agent b))
                       (not (gethash (alist-get 'id b) pairs)))
             return (alist-get 'id b))))

(defun neomoon-presence--wisp-writing (key)
  "The id of the session's open text block in the document KEY, or nil."
  (alist-get 'id (cl-find-if (lambda (b) (and (equal (alist-get 'type b) "text") (equal (alist-get 'state b) "open")
                                              (not (alist-get 'agent b))))
                             (neomoon-get key 'blocks) :from-end t)))

(defun neomoon-presence--wisp-writing-end (role)
  "Where the reply being written in ROLE's transcript ends, or nil."
  (when-let* ((block (neomoon-presence--wisp-writing (concat "session/" role))))
    (neomoon-presence--wisp-row role block 'end)))

(defvar neomoon-presence--ink-at nil "Where each role's reply last got ink: (ROLE . SPOT).")
(defconst neomoon-presence--ink-every 0.25 "Seconds between two looks at the end of a streamed reply.")

(defun neomoon-presence--ink (role)
  "Let the newest words of the reply ROLE writes fade in out of its wisp's light.
One `ink' mark over the end of the line, drawn again where the reply has
grown to; nil when nothing is written or drawn."
  (let ((at (and neomoon-presence-ink (not neomoon-reduced-motion) (neomoon-presence--wisp-writing-end role)))
        (was (assoc role neomoon-presence--ink-at)))
    (cond ((not at) (setq neomoon-presence--ink-at (delq was neomoon-presence--ink-at)) nil)
          ((equal at (cdr was)) nil)
          (t (setf (alist-get role neomoon-presence--ink-at nil nil #'equal) at)
             (let* ((h (frame-char-height (neomoon-presence--wisp-frame))) (x (- (car at) 14)) (wide (min x (* 7 h))))
               (neomoon-fx-mark (list 'neomoon-presence-ink role) 'ink
                                (list (- x wide) (- (cdr at) (/ h 2)) wide h)
                                (neomoon-fx-rgb (neomoon-role-colour role))
                                :duration 0.9 :strength 0.4 :restart t))))))

(defun neomoon-presence--ink-soon (role)
  "Have the ink follow the reply ROLE streams: one job, four looks a second.
A change to its running session arms it, so it measures after the transcript
drew the new words, and nothing runs once the changes stop (P9)."
  (when (and neomoon-presence-ink (not neomoon-reduced-motion) (not (neomoon-role-host role))
             (equal (neomoon-get (concat "session/" role) 'session 'state) "running"))
    (neomoon-defer (lambda () (neomoon-presence--ink role)) neomoon-presence--ink-every
                   (list 'neomoon-presence-ink role))))

(defun neomoon-presence--wisp-sent (key)
  "The id of the message just sent in the document KEY, or nil.
It is the session's own last block while that is a \"user\" block: the
reply has not started."
  (when-let* ((b (cl-find-if-not (lambda (b) (alist-get 'agent b)) (neomoon-get key 'blocks) :from-end t))
              ((equal (alist-get 'type b) "user")))
    (alist-get 'id b)))

(defun neomoon-presence--wisp-look ()
  "Where the user looks: beside point in the selected window, else its middle."
  (let* ((win (selected-window)) (e (window-inside-pixel-edges win))
         (v (pos-visible-in-window-p (window-point win) win t)))
    (if (consp v) (cons (+ (nth 0 e) (car v) 14) (+ (neomoon-fx-top win) (cadr v)))
      (cons (/ (+ (nth 0 e) (nth 2 e)) 2) (/ (+ (nth 1 e) (nth 3 e)) 2)))))

(defun neomoon-presence--wisp-trail (from cursor max)
  "FROM (X . Y) pulled to within MAX pixels of CURSOR along the line to it."
  (let* ((dx (- (car from) (car cursor))) (dy (- (cdr from) (cdr cursor))) (d (sqrt (+ (* dx dx) (* dy dy)))))
    (if (<= d max) from
      (cons (round (+ (car cursor) (* dx (/ max d)))) (round (+ (cdr cursor) (* dy (/ max d))))))))

(defun neomoon-presence--wisp-spot (role mood)
  "Where the wisp of ROLE goes in MOOD: home, whatever its transcript does.
It does not fly to the row it works at, it zaps that (the user,
12-29).  One that asks goes where the user looks, so it is seen."
  (if (not (eql mood 2)) (neomoon-presence--wisp-corner)
    (let ((look (neomoon-presence--wisp-look)) (w (neomoon-presence--wisp-find role)))
      (if w (neomoon-presence--wisp-trail (plist-get w :to) look neomoon-presence-wisp-trail) look))))

;;;; Zaps
;; When its agent turns to another row, a wisp zaps that from where it is: one
;; short thread, drawn by the shader from its start time.  No steady light (the
;; user, 12-29).

(defun neomoon-presence--zap-block (w)
  "The block wisp W's agent is at, as (ID . WHERE), or nil.
Asking, the tool that asks; working, the message just sent until the reply
starts, else the running tool, else the end of the reply it writes.  A
subagent at work: the call that started it."
  (let* ((role (plist-get w :role)) (key (concat "session/" role)) (mood (plist-get w :mood)) id)
    (cond ((neomoon-presence--wisp-small-p w)
           (when (and (memql mood '(1 5))
                      (setq id (alist-get 'parent_block (cl-find (substring (plist-get w :id) (1+ (length role))) (neomoon-get key 'agents)
                                                                 :key (lambda (a) (alist-get 'id a)) :test #'equal))))
             (cons id 'line)))
          ((eql mood 2)
           (when (setq id (alist-get 'block (cl-find "asked" (neomoon-get key 'permissions)
                                                     :key (lambda (p) (alist-get 'state p)) :test #'equal)))
             (cons id 'line)))
          ((not (eql mood 1)) nil)
          ((setq id (or (neomoon-presence--wisp-sent key) (neomoon-presence--wisp-open-tool key))) (cons id 'line))
          ((setq id (neomoon-presence--wisp-writing key)) (cons id 'end)))))

(defun neomoon-presence--zap ()
  "Have each wisp zap the row its agent turned to, if it is on screen."
  (when neomoon-presence-zap
    (dolist (w neomoon-presence--wisps)
      (when-let* (((not (plist-get w :fade))) (block (neomoon-presence--zap-block w))
                  ((not (equal block (car (plist-get w :zap)))))
                  (at (neomoon-presence--wisp-row (plist-get w :role) (car block) (cdr block))))
        (plist-put w :zap (cons block (cons (- (car at) 14) (cdr at)))) ; the row's text ends 14 px before the place beside it
        (plist-put w :zap-at (float-time))))))

(defun neomoon-presence--zap-uniform (w)
  "What wisp W's uniform says of its zap, as `neomoon-presence--mail-uniform'.
CODE is 31; none from long before the shader's clock started.  One just
before, as when the message sent wakes the wisps, starts with it."
  (let* ((zap (plist-get w :zap)) (at (and zap (neomoon-fx-time (plist-get w :zap-at)))))
    (if (and at (> at -0.5)) (list 31 (max 0.0 at) (cadr zap) (cddr zap)) '(0 0 0 0))))

(defun neomoon-presence--wisp-mood (key)
  "The mood of the session document KEY, or nil when it has ended.
A session that went without a word leaves its last state: its link tells."
  (let ((state (neomoon-get key 'session 'state)))
    (cond ((or (equal state "ended") (memq (neomoon-get (concat "ui/shim/" (substring key 8)) 'state) '(down absent))) nil)
          ((or (equal state "waiting")
               (cl-find "asked" (neomoon-get key 'permissions) :key (lambda (p) (alist-get 'state p)) :test #'equal)) 2)
          ((equal state "running") 1)
          ((equal (alist-get 'state (car (last (neomoon-get key 'turns)))) "failed") 4)
          (t 0))))

(defun neomoon-presence--wisp-shape (id mood spot)
  "ID's wanted (MOOD . SPOT) after `neomoon-presence-wisp-shape-functions'."
  (let ((spot (or (cdr (assoc id neomoon-presence--wisp-put)) spot)))
    (or (run-hook-with-args-until-success 'neomoon-presence-wisp-shape-functions id mood spot)
        (cons mood spot))))

(defun neomoon-presence--wisp-parent (key agent)
  "The wisp id of the parent of AGENT in the session document KEY.
The agent whose block started it, when it has one, else the session."
  (let* ((role (substring key 8))
         (b (cl-find (alist-get 'parent_block agent) (neomoon-get key 'blocks)
                     :key (lambda (b) (alist-get 'id b)) :test #'equal))
         (up (alist-get 'agent b)))
    (if (and up (not (equal up (alist-get 'id agent)))) (concat role "/" up) role)))

(defvar neomoon-presence--hidden)
(defun neomoon-presence--wisp-undrawn-p ()
  "Non-nil while no wisp can be seen.
Reduced motion, frames too slow, no graphic frame, or a shader the
renderer refused."
  (or neomoon-reduced-motion neomoon-presence--hidden (not (neomoon-fx-available-p))))

(defun neomoon-presence--wisp-agent-mood (agent jobs)
  "The mood of AGENT, or nil when it is over.
Claude ends an agent whose turn is over while a command of its runs, and
wakes it after: JOBS (`neomoon-board--open-jobs') tell, as on the board."
  (or (cdr (assoc (alist-get 'state agent) '(("running" . 1) ("queued" . 0) ("lost" . 4))))
      (and (neomoon-board--agent-jobs agent 'id jobs) 1)
      (and (neomoon-board--agent-jobs agent 'agent jobs) 5)))

(defun neomoon-presence--wisp-wanted ()
  "Who should be out, as (ID ROLE MOOD SPOT PARENT).
Each session first, then each live subagent in the mood of its state,
with its parent's id (the agent that started it, else the session);
none while `neomoon-presence--wisp-undrawn-p'.  An agent has one body, on
its own host: a role of another host is out here only on a travel."
  (let (roles agents)
    (dolist (key (and (not (neomoon-presence--wisp-undrawn-p)) (neomoon-state-keys)))
      (when (and (string-prefix-p "session/" key) (not (neomoon-role-host (substring key 8))))
        (let* ((role (substring key 8)) (mood (neomoon-presence--wisp-mood key)) (jobs (and mood (neomoon-board--open-jobs role))))
          (when mood
            (pcase (and (not (eql mood 2)) (neomoon-presence--travel-phase role)) ; one that asks the user is here
              ('away)
              ('gate (push (list role role mood (neomoon-presence--travel-gate role) nil) roles))
              (_ (let ((s (neomoon-presence--wisp-shape role mood (neomoon-presence--wisp-spot role mood))))
                   (push (list role role (car s) (cdr s) nil) roles))))
            (dolist (a (neomoon-get key 'agents))
              (when-let* ((m (neomoon-presence--wisp-agent-mood a jobs)))
                (let* ((id (concat role "/" (alist-get 'id a)))
                       (s (neomoon-presence--wisp-shape id m (neomoon-presence--wisp-corner))))
                  (push (list id role (car s) (cdr s) (neomoon-presence--wisp-parent key a)) agents))))))))
    (append (nreverse roles) (and (not (neomoon-presence--wisp-undrawn-p)) (neomoon-presence--travel-guests)) (nreverse agents))))

(defvar neomoon-presence--overflow nil "How many wanted wisps had no free slot at the last sync.")
(defun neomoon-presence--wisp-find (id) (cl-find id neomoon-presence--wisps :key (lambda (w) (plist-get w :id)) :test #'equal))

(defun neomoon-presence--wisp-slot ()
  "A free slot, or nil."
  (cl-find-if-not (lambda (i) (cl-find i neomoon-presence--wisps :key (lambda (w) (plist-get w :slot)))) (number-sequence 0 (1- neomoon-presence-wisp-slots))))

(defun neomoon-presence--wisp-frame ()
  "The frame places are measured on: the selected one if graphic, else any."
  (if (display-graphic-p) (selected-frame) (or (seq-find #'display-graphic-p (frame-list)) (selected-frame))))

(defun neomoon-presence--wisp-roam-p (spot)
  "Non-nil when a wisp whose place is SPOT roams: at home, with the switch on."
  (and neomoon-presence-roam (equal spot (neomoon-presence--wisp-corner))))

(defvar neomoon-presence--trips)
(defun neomoon-presence--wisp-sync (&optional _frame)
  "Make the wisps out be the ones wanted.
Place, retarget and fade them, and tell the shader.  Places are measured on a
graphic frame: the daemon's text frame counts characters, not pixels.
Trips that are over are dropped first: one left would keep the wisps awake."
  (setq neomoon-presence--trips (cl-remove-if (lambda (c) (< (cddr c) (float-time))) neomoon-presence--trips))
  (let ((now (float-time))
        (wanted (with-selected-frame (neomoon-presence--wisp-frame) (neomoon-presence--wisp-wanted))))
    (pcase-dolist (`(,id ,role ,mood ,spot ,parent) wanted)
      (let ((w (neomoon-presence--wisp-find id)))
        (when w (plist-put w :parent parent))
        (when (and w (plist-get w :fade)) (plist-put w :fade nil))
        (cond ((and w (equal spot (plist-get w :to)) (eql mood (if (eql (plist-get w :mood) 3) 0 (plist-get w :mood)))
                    (eq (neomoon-presence--wisp-roam-p spot) (and (plist-get w :roam) t))))
              (w (let ((old (plist-get w :mood)) (roam (neomoon-presence--wisp-roam-p spot)))
                   (when (and (eql old 2) (> (- now (plist-get w :hop)) 300)) (neomoon-presence--temper-nudge id 'steadiness 0.01))
                   (neomoon-sched-cancel (list 'neomoon-presence-settle id))
                   (when (and (eql mood 0) (memq old '(1 2)))
                     (neomoon-defer (lambda () (neomoon-presence--react id 'settle)) 120 (list 'neomoon-presence-settle id)))
                   (setq neomoon-presence--wisps
                         (cons (list :id id :role role :parent parent :slot (plist-get w :slot) :from (neomoon-presence--wisp-hop-from w mood roam) :to spot
                                     :zap (plist-get w :zap) :zap-at (plist-get w :zap-at)
                                     :token-at (plist-get w :token-at) :written (plist-get w :written)
                                     :roam roam :hop now :born (plist-get w :born) :rest (and (eql mood 0) (or (plist-get w :rest) now))
                                     :mood (if (and (eql mood 0) (memq old '(1 2))) 3 mood))
                               (delq w neomoon-presence--wisps))))))
        (when-let* (((not (neomoon-presence--wisp-find id))) (slot (neomoon-presence--wisp-slot)))
          (push (list :id id :role role :parent parent :slot slot :from (or (neomoon-presence--travel-gate id) spot) :to spot
                      :hop now :born now :mood mood
                      :roam (neomoon-presence--wisp-roam-p spot)
                      :rest (and (eql mood 0) now))
                neomoon-presence--wisps))))
    (dolist (m neomoon-fx--marks) ; the spin of a wisp no longer wanted ends
      (when (and (eq (car-safe (car m)) 'neomoon-presence-work) (not (assoc (cadr (car m)) wanted))) (neomoon-fx-unmark (car m))))
    (setq neomoon-presence--overflow (cl-count-if-not (lambda (x) (neomoon-presence--wisp-find (car x))) wanted))
    (dolist (w neomoon-presence--wisps)
      (unless (or (plist-get w :fade) (assoc (plist-get w :id) wanted))
        (plist-put w :fade now)
        (plist-put w :spent (neomoon-presence--spent w))
        (neomoon-defer #'neomoon-presence--wisp-free (+ neomoon-presence--wisp-fade 0.2) 'neomoon-presence-wisp-free)))
    (setq neomoon-presence--wisp-put (cl-remove-if-not (lambda (p) (assoc (car p) wanted)) neomoon-presence--wisp-put))
    (neomoon-presence--zap)
    (neomoon-presence--wisp-show)))

(defun neomoon-presence-wisp-refresh ()
  "Sync the wisps now, for a shape that changed; nothing while they are off."
  (when neomoon-presence--wisp-sub (neomoon-presence--wisp-sync)))

(defun neomoon-presence--wisp-free ()
  "Free the slots of the wisps that finished fading.
Re-arm while one is still fading."
  (let ((now (float-time)))
    (setq neomoon-presence--wisps (cl-remove-if (lambda (w) (and (plist-get w :fade) (> now (+ (plist-get w :fade) (neomoon-presence--fade-secs w)))
                                                     (not (neomoon-presence--mail-tied-p (plist-get w :id)))))
                                       neomoon-presence--wisps))
    (when (cl-find-if (lambda (w) (plist-get w :fade)) neomoon-presence--wisps) (neomoon-defer #'neomoon-presence--wisp-free 0.5 'neomoon-presence-wisp-free))
    (neomoon-presence--wisp-show)))

;;;; Dispersal

(defvar neomoon-presence--mail-live)
(defconst neomoon-presence--spent-most 200 "Motes a wisp disperses into at most.")

(defun neomoon-presence--spent (w)
  "The motes wisp W disperses into, one for each 1000 tokens its agent used.
Nil for a session, an agent still at work and one whose tokens are not known."
  (when-let* (((and neomoon-presence-swarm (neomoon-presence--wisp-small-p w) (not (neomoon-presence--wisp-undrawn-p))))
              (role (plist-get w :role))
              (a (cl-find (substring (plist-get w :id) (1+ (length role))) (neomoon-get (concat "session/" role) 'agents)
                          :key (lambda (a) (alist-get 'id a)) :test #'equal))
              ((not (member (alist-get 'state a) neomoon-presence--mail-live)))
              (tokens (alist-get 'tokens a)) ((> tokens 0)))
    (max 1 (min neomoon-presence--spent-most (round tokens 1000)))))

(defun neomoon-presence--fade-secs (w)
  "Seconds the fading wisp W is drawn, as the shader has it."
  (if-let* ((n (plist-get w :spent))) (+ (min 2.4 (* 0.05 n)) 1.9) neomoon-presence--wisp-fade))

;;;; Pace
;; While the wisps are drawn the renderer owes `neomoon-fx-fps' frames a second.  Its own count of
;; frames shown (Neomacs's diagnostics server, on the loopback) says whether it keeps up.  Frames
;; that stay slow send the wisps away, which stops the drawing they ask for; after a rest they
;; come back, and one that finds it slow again rests twice as long (the user, 12-25).

(defconst neomoon-presence-pace 0.6
  "The share of `neomoon-fx-fps' below which frames are slow.
Nil: the wisps never hide.")
(defconst neomoon-presence-pace-every 5 "Seconds between two looks at the frames, while wisps are drawn.")
(defconst neomoon-presence-pace-patience 3 "Slow looks in a row before the wisps hide.")
(defconst neomoon-presence-pace-rest '(60 . 960)
  "Seconds hidden wisps rest, (FIRST . MOST).
Doubled each time they come back to slow frames.")

(defconst neomoon-presence--pace-unseen 3
  "Frames a second below which nobody sees the frame: a compositor holds back
what is on another workspace, and that is not lag.")
(defvar neomoon-presence--pace-last nil "The last count of frames, (TIME . COUNT).")
(defvar neomoon-presence--pace-slow 0 "Slow looks in a row.")
(defvar neomoon-presence--pace-well 0 "Looks that were not slow since the wisps came back.")
(defvar neomoon-presence--pace-rested nil "Seconds of the last rest, nil once the frames kept up.")
(defvar neomoon-presence--hidden nil "Non-nil while the wisps hide from slow frames.")

(defun neomoon-presence--pace-fetch (callback)
  "Call CALLBACK with the frames shown since the start, or nil, never waiting."
  (let* ((parts nil)
         (done (lambda (proc)
                 (when callback
                   (neomoon-sched-cancel 'neomoon-presence-pace-late)
                   (let ((text (apply #'concat (nreverse parts))))
                     (funcall (prog1 callback (setq callback nil))
                              (and (string-match "\"presents\":[ ]*\\([0-9]+\\)" text) (string-to-number (match-string 1 text)))))
                   (when proc (delete-process proc))))))
    (condition-case nil
        (let ((proc (make-network-process
                     :name "neomoon-pace" :host "127.0.0.1" :service (string-to-number (getenv "NEOMACS_DIAGNOSTICS_PORT"))
                     :coding 'utf-8 :noquery t :nowait t
                     :filter (lambda (_ s) (push s parts))
                     :sentinel (lambda (p _)
                                 (if (eq (process-status p) 'open)
                                     (process-send-string p "GET /metrics HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")
                                   (funcall done p))))))
          (neomoon-defer (lambda () (funcall done proc)) 3 'neomoon-presence-pace-late))
      (error (funcall done nil)))))

(defun neomoon-presence--pace-watch ()
  "Look at the frames in a while, if they can be counted."
  (when (and neomoon-presence-pace (getenv "NEOMACS_DIAGNOSTICS_PORT"))
    (neomoon-defer #'neomoon-presence--pace-look neomoon-presence-pace-every 'neomoon-presence-pace)))

(defun neomoon-presence--pace-look ()
  "Count the frames and look again later; stop while no wisp is drawn."
  (if (not (memq 'wisp neomoon-fx--on)) (setq neomoon-presence--pace-last nil neomoon-presence--pace-slow 0)
    (neomoon-presence--pace-fetch (lambda (count) (neomoon-presence--pace-take count (float-time))))
    (neomoon-presence--pace-watch)))

(defun neomoon-presence--pace-take (count now)
  "Judge the frames since the last look: COUNT of them shown by NOW."
  (let* ((last neomoon-presence--pace-last)
         (rate (and count last (> now (car last)) (/ (- count (cdr last)) (- now (car last))))))
    (setq neomoon-presence--pace-last (and count (cons now count)))
    (when (and rate neomoon-presence-pace (memq 'wisp neomoon-fx--on))
      (if (and (>= rate neomoon-presence--pace-unseen) (< rate (* neomoon-presence-pace (or neomoon-fx-fps 30))))
          (when (>= (cl-incf neomoon-presence--pace-slow) neomoon-presence-pace-patience) (neomoon-presence--pace-hide rate))
        (setq neomoon-presence--pace-slow 0)
        (when (>= (cl-incf neomoon-presence--pace-well) (* 4 neomoon-presence-pace-patience)) (setq neomoon-presence--pace-rested nil))))))

(defun neomoon-presence--pace-hide (rate)
  "Send the wisps away from frames shown at RATE a second, and set their return."
  (let ((rest (if neomoon-presence--pace-rested (min (* 2 neomoon-presence--pace-rested) (cdr neomoon-presence-pace-rest))
                (car neomoon-presence-pace-rest))))
    (setq neomoon-presence--hidden t neomoon-presence--pace-rested rest neomoon-presence--pace-slow 0 neomoon-presence--pace-last nil)
    (message "Wisps hide for %d s: %d frames a second" rest rate)
    (neomoon-defer #'neomoon-presence--pace-return rest 'neomoon-presence-pace-return)
    (neomoon-presence--wisp-sync)))

(defun neomoon-presence--pace-return ()
  "Let the hidden wisps come back."
  (neomoon-sched-cancel 'neomoon-presence-pace-return)
  (setq neomoon-presence--hidden nil neomoon-presence--pace-well 0)
  (neomoon-presence--wisp-sync))

(defvar neomoon-presence--mail-now nil
  "The messages under way: a list of plists :from :to :carrier :partner :at :done.
:carrier is the wisp whose uniform draws it, :partner the other end, :done
non-nil once the receiver flickered.")

(defun neomoon-presence--wisp-dozing-p (now)
  "Non-nil when at NOW every wisp has rested `neomoon-presence-wisp-doze' seconds.
Resting is mood 0 or done, untouched since its last hop, none fading,
ambling, on a trip or held at an edit."
  (and neomoon-presence-wisp-doze
       (not (or neomoon-presence--trips neomoon-presence--edit-held
                neomoon-presence--mail-now))
       (cl-every (lambda (w) (and (memql (plist-get w :mood) '(0 3)) (not (plist-get w :fade)) (not (plist-get w :amble))
                                  (> (- now (plist-get w :hop)) neomoon-presence-wisp-doze)))
                 neomoon-presence--wisps)))

(defun neomoon-presence--wisp-show ()
  "Draw the wisps out, or take their layer off when none is out or all doze.
A dozing wisp is pinned where it settled; waking, each fades in from there.
While drawn, look again once they could doze."
  (let ((now (float-time)))
    (cond ((null neomoon-presence--wisps) (neomoon-fx-off 'wisp))
          ((neomoon-presence--wisp-dozing-p now)
           (unless neomoon-presence--wisp-dozed
             (dolist (w neomoon-presence--wisps) (plist-put w :from (plist-get w :to)))
             (setq neomoon-presence--wisp-dozed t)
             (neomoon-fx-off 'wisp)))
          (t (when neomoon-presence--wisp-dozed
               (setq neomoon-presence--wisp-dozed nil)
               (dolist (w neomoon-presence--wisps) (plist-put w :born now)))
             (neomoon-fx-on 'wisp)
             (neomoon-fx-update 'wisp)
             (neomoon-presence--pace-watch)
             (when neomoon-presence-wisp-doze
               (neomoon-defer #'neomoon-presence--wisp-show (1+ neomoon-presence-wisp-doze) 'neomoon-presence-wisp-doze))))))

(defun neomoon-presence--stream-p (path)
  "Non-nil when PATH is a session's per-token `stream', which no wisp reads."
  (and (string-prefix-p "session/" (car path)) (eq (cadr path) 'stream)))

(defconst neomoon-presence--wisp-lag 0.05
  "Seconds from a change to its sync: the display has caught up by then.")
(defvar neomoon-presence--wisp-changed nil "The documents changed since the last sync.")

(defvar neomoon-presence--wisp-asleep nil "Non-nil once the wisps were put away because none can be seen.")

(defun neomoon-presence--wisp-learn ()
  "Learn what the sessions hold, so that only what comes later plays."
  (dolist (key (neomoon-state-keys))
    (when (string-prefix-p "session/" key)
      (neomoon-presence--react-scan key t)
      (neomoon-presence--mail-session key t)
      (neomoon-presence--visit-scan key t))
    (when (string-prefix-p "mail/" key) (neomoon-presence--mail-bus (substring key 5) t)))
  (neomoon-presence--mail-follow))

(defun neomoon-presence--wisp-event (paths)
  "Something changed in PATHS: follow it while wisps can be seen.
The first change after they cannot puts them away, the first after they can
again brings them back; between the two nothing is done."
  (cond ((not (neomoon-presence--wisp-undrawn-p))
         (when neomoon-presence--wisp-asleep
           (setq neomoon-presence--wisp-asleep nil)
           (neomoon-presence--wisp-learn)
           (neomoon-presence--wisp-sync))
         (neomoon-presence--wisp-changes paths))
        ((not neomoon-presence--wisp-asleep)
         (setq neomoon-presence--wisp-asleep t)
         (neomoon-presence--wisp-sync))))

(defun neomoon-presence--wisp-changes (paths)
  "A session document, a pin or a setting changed in PATHS: sync soon.
Every change to a session, its `stream' too, lets the ink follow its reply.
A changed inbox of the bus sends its new messages.
The sync is one deferred job for all changes until it runs: a place measured
before the changed text is displayed lays out the window anew, 5 ms a row."
  (dolist (key (delete-dups (mapcar #'car paths)))
    (when (string-prefix-p "mail/" key) (neomoon-presence--mail-bus (substring key 5))))
  (dolist (key (delete-dups (mapcar #'car paths)))
    (when (string-prefix-p "session/" key) (neomoon-presence--ink-soon (substring key 8))))
  (dolist (p paths) ; what is being written grew: a reply, a thought or a call's input
    (when (and (eq (cadr p) 'blocks) (memq (nth 3 p) '(text input)) (string-prefix-p "session/" (car p)))
      (neomoon-presence--token (substring (car p) 8) (nth 2 p))))
  (dolist (p (seq-remove #'neomoon-presence--stream-p paths))
    (when (or (string-prefix-p "session/" (car p)) (string-prefix-p "ui/shim/" (car p)) (member (car p) '("ui/regions" "ui/settings")))
      (cl-pushnew (car p) neomoon-presence--wisp-changed :test #'equal)))
  (when neomoon-presence--wisp-changed
    (neomoon-defer #'neomoon-presence--wisp-catch-up neomoon-presence--wisp-lag 'neomoon-presence-wisp-sync)))

(defun neomoon-presence--wisp-catch-up ()
  "Sync the wisps, then play what is new in the documents that changed."
  (let ((keys (nreverse (prog1 neomoon-presence--wisp-changed (setq neomoon-presence--wisp-changed nil)))))
    (neomoon-presence--wisp-sync)
    (dolist (key keys)
      (when (string-prefix-p "session/" key)
        (neomoon-presence--react-scan key)
        (neomoon-presence--mail-session key)
        (neomoon-presence--visit-scan key)))
    (neomoon-presence--mail-follow)
    (neomoon-presence--trip-maybe)))

;;;; Reactions
;; A short, small answer to an event, drawn by the shader from the wisp's hop
;; time: the wisp's :react is the kind, written where a fade time is not.

(defconst neomoon-presence--react-kinds '(flicker shiver lift settle)
  "The reactions; the shader's kind is the position plus one.")
(defvar neomoon-presence--react-seen (make-hash-table :test #'equal)
  "The newest block of each kind seen in each session document.")

(defun neomoon-presence--react (id kind &optional late)
  "Make the wisp ID react with KIND, one of `neomoon-presence--react-kinds'.
Not under reduced motion, not while it fades or ambles, and not sooner than
its energy allows; while it still travels it waits (once, unless LATE).
Return non-nil when it reacted."
  (let ((w (neomoon-presence--wisp-find id)) (now (float-time)))
    (when (and w (not neomoon-reduced-motion) (not (plist-get w :fade)) (not (plist-get w :amble)) (not (plist-get w :play))
               (or (not (eq kind 'settle)) (memq (plist-get w :mood) '(0 3)))
               (> (- now (or (plist-get w :react-at) 0)) (/ 1.5 (+ 0.5 (neomoon-presence-temper id 'energy)))))
      (if (and (< (- now (plist-get w :hop)) 1.2) (not (equal (plist-get w :from) (plist-get w :to))))
          (progn (unless late
                   (neomoon-defer (lambda () (neomoon-presence--react id kind t)) (+ 0.1 (- 1.2 (- now (plist-get w :hop))))
                                  (list 'neomoon-presence-react id kind)))
                 nil)
        (plist-put w :from (neomoon-presence--wisp-hop-from w (plist-get w :mood) 'keep))
        (plist-put w :hop now)
        (plist-put w :react-at now)
        (plist-put w :react (1+ (cl-position kind neomoon-presence--react-kinds)))
        (neomoon-presence--wisp-show)
        t))))

(defconst neomoon-presence--token-every 0.12
  "Seconds between two flickers at the tokens an agent writes.
They come faster than an eye can tell apart: one flicker stands for a few.")

(defun neomoon-presence--token (role block)
  "Tokens of ROLE arrived in its block number BLOCK.
Its wisp flickers, unless it just did, and gives off an ember for each."
  (let ((w (neomoon-presence--wisp-find role)) (now (float-time)))
    (when (and w (not (plist-get w :fade)))
      (let ((flicker (and neomoon-presence-tokens (>= (- now (or (plist-get w :token-at) 0)) neomoon-presence--token-every)))
            (embers (neomoon-presence--ember-tokens w block now)))
        (when flicker (plist-put w :token-at now))
        (when (or flicker embers) (neomoon-fx-update 'wisp))))))

;;;; Embers
;; Each token an agent writes is an ember: a mote that leaves its wisp, rises,
;; cools and goes out.  The pool is a ring of `neomoon-presence--embers': a
;; new one takes the place of the oldest, and is only its start time and a
;; code; its whole flight is the shader's, so none is ever moved or freed.

(defconst neomoon-presence--ember-uniforms 32 "The uniforms of the pool, two embers in each.")
(defconst neomoon-presence--ember-every 0.05 "Seconds between two looks at what was written.")
(defconst neomoon-presence--ember-most 12 "Embers of one look at most.")
(defvar neomoon-presence--embers (make-vector (* 2 neomoon-presence--ember-uniforms) nil)
  "The pool, a ring: each (TIME . CODE), or nil.
CODE is the wisp's slot plus 8 times a number that gives its way.")
(defvar neomoon-presence--ember-next 0 "How many embers there were: the next goes there in the ring.")

(defvar neomacs-surface-uniform-slots)
(defun neomoon-presence--ember-room-p ()
  "Non-nil when the renderer has room for the pool beside the other effects.
A Neomacs that does not tell its number has 40 uniforms, all in use."
  (and (fboundp 'neomacs-frame-shader) (require 'neomacs-surface nil t)
       (boundp 'neomacs-surface-uniform-slots)
       (>= neomacs-surface-uniform-slots (+ 40 neomoon-presence--ember-uniforms))))

(defun neomoon-presence--ember-tokens (w block now)
  "Light an ember for each token wisp W's agent wrote in BLOCK since the last look.
NOW is the time; they are spread over the time since then, as the text comes
in lumps.  A token is guessed as four characters.  Non-nil when one was lit."
  (pcase-let ((`(,at ,last ,had) (or (plist-get w :written) '(0 nil 0))))
    (when (and neomoon-presence-embers (>= (- now at) neomoon-presence--ember-every) (neomoon-presence--ember-room-p))
      (let* ((text (neomoon-get (concat "session/" (plist-get w :role)) 'blocks block 'text)) (size (if (stringp text) (length text) 0))
             (new (- size (if (eql block last) had 0)))
             (n (min neomoon-presence--ember-most (max 1 (round new 4)))) (span (min 0.2 (- now at))))
        (plist-put w :written (list now block size))
        (dotimes (i n)
          (aset neomoon-presence--embers (mod neomoon-presence--ember-next (length neomoon-presence--embers))
                (cons (+ now (/ (* i span) n)) (+ (plist-get w :slot) (* 8 (mod neomoon-presence--ember-next 1024)))))
          (cl-incf neomoon-presence--ember-next))
        t))))

(defun neomoon-presence--ember-values ()
  "The uniforms of the pool: a start and a code for each ember, -100 for none."
  (cl-loop for i below neomoon-presence--ember-uniforms
           collect (cons (intern (format "em%d" i))
                         (cl-loop with v = (make-vector 4 -100) for j below 2 for e = (aref neomoon-presence--embers (+ (* 2 i) j))
                                  when e do (aset v (* 2 j) (neomoon-fx-time (car e))) (aset v (1+ (* 2 j)) (cdr e))
                                  finally return v))))

(defconst neomoon-presence--ember-wgsl
  (concat "fn ember_at(k: i32) -> vec4<f32> {\n  switch (k) {\n"
          (mapconcat (lambda (i) (format "    case %1$d: { return u_em%1$d(); }\n" i))
                     (number-sequence 0 (1- neomoon-presence--ember-uniforms)) "")
          "    default: { return vec4<f32>(-100.0); }\n  }\n}\n"
          (format "
// the embers of the wisp in slot i: each leaves the place the wisp had at its start, on a way of its
// own, slows down, rises, and cools from near white to the wisp's colour until it is out
fn embers(p: vec2<f32>, a: vec4<f32>, b: vec4<f32>, i: f32, s: f32) -> vec3<f32> {
  let mood = wmood(b.w);
  if (mood < -0.5) { return vec3<f32>(0.0); }
  let t = u.iTime;
  let q = p / s;
  let seed = wseed(a);
  if (distance(q, at(a, b, t, seed, mood)) > 100.0) { return vec3<f32>(0.0); }
  let rgb = wcol(b);
  var sum = vec3<f32>(0.0);
  for (var k = 0; k < %d; k = k + 1) {
    let two = ember_at(k);
    for (var j = 0; j < 2; j = j + 1) {
      let e = select(two.zw, two.xy, j == 0);
      let age = (t - e.x) / 1.3;
      if (age <= 0.0 || age >= 1.0 || abs(e.y %% 8.0 - i) > 0.5) { continue; }
      let n = floor(e.y / 8.0);
      let ang = n * 2.39996;
      let r = 12.0 + 24.0 * fract(n * 0.618);
      let way = 1.0 - exp(-3.0 * age);
      let c = at(a, b, e.x, seed, mood) + vec2<f32>(cos(ang) * r + sin(age * 5.0 + ang) * 3.0, sin(ang) * r * 0.7) * way - vec2<f32>(0.0, 26.0 * age * age);
      let d = distance(q, c);
      if (d > 8.0) { continue; }
      let heat = (1.0 - age) * (1.0 - age) * smoothstep(0.0, 0.06, age);
      sum = sum + mix(rgb, vec3<f32>(1.0), 0.4 * heat) * (exp(-d * d / 1.3) * 0.75 + exp(-d * d / 9.0) * 0.14) * heat;
    }
  }
  return sum * wfade(b, t);
}\n" neomoon-presence--ember-uniforms))
  "WGSL: the embers of a wisp.")

(defun neomoon-presence--react-uniform (w)
  "Wisp W's fade time, or -1 less its reaction, or -8 less its last token's time.
The later of the reaction and the token counts."
  (let* ((token (plist-get w :token-at)) (at (and token (neomoon-fx-time token))))
    (cond ((plist-get w :fade) (neomoon-fx-time (plist-get w :fade)))
          ((and at (> at 0) (> token (or (plist-get w :react-at) 0))) (- -8 at))
          (t (- -1 (or (plist-get w :react) 0))))))

(defun neomoon-presence--react-resting (kind)
  "Make every wisp that is at rest or done react with KIND."
  (dolist (w (copy-sequence neomoon-presence--wisps))
    (when (memq (plist-get w :mood) '(0 3)) (neomoon-presence--react (plist-get w :id) kind))))

(defun neomoon-presence--react-fresh (key what b)
  "Non-nil when block B, the newest of WHAT in KEY, is new since the last look.
The first look only learns it."
  (let* ((tag (cons key what)) (id (and b (or (alist-get 'id b) (alist-get 'tool_use b))))
         (old (gethash tag neomoon-presence--react-seen 'none)))
    (puthash tag id neomoon-presence--react-seen)
    (and id (not (eq old 'none)) (not (equal id old)))))

(defun neomoon-presence--react-scan (key &optional quiet)
  "React to a new tool call or failed result in the session document KEY.
With QUIET only learn what is there."
  (let* ((recent (last (neomoon-get key 'blocks) 40)) (role (substring key 8))
         (use (cl-find "tool_use" recent :key (lambda (b) (alist-get 'type b)) :test #'equal :from-end t))
         (bad (cl-find-if (lambda (b) (and (equal (alist-get 'type b) "tool_result") (eq (alist-get 'ok b) :false)))
                          recent :from-end t)))
    (cl-flet ((owner (b) (concat role (and (alist-get 'agent b) (concat "/" (alist-get 'agent b))))))
      (when (and (neomoon-presence--react-fresh key 'use use) (not quiet)
                 (neomoon-presence--react (owner use) 'flicker))
        (neomoon-presence--temper-nudge role 'energy 0.004))
      (when (and (neomoon-presence--react-fresh key 'bad bad) (not quiet))
        (let ((id (owner bad)) (now (float-time)) (at (gethash (cons key 'bad-at) neomoon-presence--react-seen 0)))
          (neomoon-presence--temper-nudge role 'steadiness -0.01)
          (puthash (cons key 'bad-at) now neomoon-presence--react-seen)
          (when (or (< (neomoon-presence-temper role 'steadiness) 0.65) (< (- now at) 90))
            (neomoon-presence--react id 'shiver)))))))

;;;; Messages
;; One agent tells another something: dots run along the thread between their
;; wisps, from the sender's to the receiver's, in the sender's colour, and the
;; receiver flickers as they arrive.  Each dot is a token of the message, guessed
;; from its length, with a short pause after each paragraph (a sentence, when it
;; has but one).  Two wisps with no thread between them get a passing one.  Within a session they are found in its document; between
;; roles in the inboxes of the bus, followed as core's sources.  One deferred
;; job times the arrivals and the ends; the dots run on the GPU clock.

(defconst neomoon-presence--mail-travel 1.2 "Seconds a dot takes to the receiver, as the shader has it.")
(defconst neomoon-presence--mail-gap 0.03 "Seconds between two dots at most, as the shader has it.")
(defconst neomoon-presence--mail-span 2.6 "Seconds in which all dots leave, without the pauses, as the shader has it.")
(defconst neomoon-presence--mail-tokens 600 "Dots of a message at most: more are one line of light.")
(defconst neomoon-presence--mail-parts 12 "Parts of a message with a pause between them at most.")
(defconst neomoon-presence--mail-plain '(24 1) "The dots of a message whose text is not known.")
(defconst neomoon-presence--mail-most 3 "Messages drawn at a time; the rest are dropped.")
(defconst neomoon-presence--mail-burst 2.0 "Seconds within which the same two wisps show one message.")
(defconst neomoon-presence--mail-lines 60 "Newest lines of an inbox that are looked at.")
(defconst neomoon-presence--mail-nobody '("host" "editor" "update") "Senders on the bus that are no agent.")
(defconst neomoon-presence--mail-live '("running" "queued") "The states of a subagent at work.")
(defvar neomoon-presence--mail-seen (make-hash-table :test #'equal)
  "What was there at the last look, under (KIND . NAME).")
(defvar neomoon-presence--mail-last (make-hash-table :test #'equal)
  "When each pair of wisps last showed a message, under their sorted ids.")

(defun neomoon-presence--mail-tied-p (id)
  "Non-nil when a message under way starts or ends at the wisp ID."
  (cl-some (lambda (m) (or (equal id (plist-get m :from)) (equal id (plist-get m :to)))) neomoon-presence--mail-now))

(defun neomoon-presence--mail-sizes (text)
  "The dots of a message TEXT, as (TOKENS WEIGHT...).
A weight, 1 to 7, is how long a part is beside the longest.  A part is a
paragraph, or a sentence of a text with one paragraph; of a long text it is
several."
  (when (and (stringp text) (not (string-blank-p text)))
    (let* ((parts (split-string text "\n[ \t]*\n" t "[ \t\n]+"))
           (parts (if (cdr parts) parts (split-string (car parts) "[.!?:;][ \n]+\\|\n" t "[ \t\n]+")))
           (each (ceiling (length parts) neomoon-presence--mail-parts))
           (sizes (mapcar (lambda (group) (max 1 (/ (apply #'+ (mapcar #'length group)) 4))) (seq-partition parts each)))
           (most (apply #'max sizes)))
      (cons (min neomoon-presence--mail-tokens (apply #'+ sizes))
            (mapcar (lambda (n) (max 1 (round (* 7.0 n) most))) sizes)))))

(defconst neomoon-presence--swarm-travel 1.6 "Seconds a dot of a brief takes into the wisp it makes, as the shader has it.")

(defun neomoon-presence--mail-secs (m)
  "Seconds the message M is drawn: until its last dot is there and faded."
  (pcase-let* ((`(,tokens . ,weights) (plist-get m :dots))
               (gap (min neomoon-presence--mail-gap (/ neomoon-presence--mail-span tokens))))
    (if (plist-get m :birth) (+ neomoon-presence--swarm-travel 0.3 (* gap tokens))
      (+ neomoon-presence--mail-travel 0.3 (* gap (+ tokens -1 (* 3 (1- (length weights)))))))))

(defun neomoon-presence--mail-lands (m)
  "Seconds until the receiver of the message M flickers.
That is at the first dot, or at the last of those it is made of."
  (if (plist-get m :birth) (- (neomoon-presence--mail-secs m) 0.3) neomoon-presence--mail-travel))

(defun neomoon-presence--mail-carrier (from to)
  "The wisp whose uniform draws a message from FROM to TO, or nil.
A subagent's before its parent's, else the sender's, else the receiver's:
each draws one at a time."
  (cl-find-if-not (lambda (id) (cl-find id neomoon-presence--mail-now :test #'equal
                                        :key (lambda (m) (plist-get m :carrier))))
                  (if (equal (plist-get (neomoon-presence--wisp-find to) :parent) from) (list to from) (list from to))))

(defun neomoon-presence--mail (from to &optional dots birth)
  "Show a message from the wisp FROM to the wisp TO; non-nil when shown.
DOTS are its sizes (`neomoon-presence--mail-sizes'), nil when not known.
With BIRTH it is the brief TO starts with: TO gathers out of its dots.
Nothing with the switch off or under reduced motion, without both wisps,
for a receiver that fades, within a burst, or with enough under way."
  (let* ((a (neomoon-presence--wisp-find from)) (b (neomoon-presence--wisp-find to))
         (now (float-time)) (pair (sort (list from to) #'string<))
         (carrier (and a b (neomoon-presence--mail-carrier from to))))
    (when (and neomoon-presence-mail (not neomoon-reduced-motion) carrier (not (equal from to)) (not (plist-get b :fade))
               (< (length neomoon-presence--mail-now) neomoon-presence--mail-most)
               (> (- now (gethash pair neomoon-presence--mail-last 0)) neomoon-presence--mail-burst))
      (puthash pair now neomoon-presence--mail-last)
      (push (list :from from :to to :carrier carrier :partner (if (equal carrier from) to from) :at now
                  :dots (or dots neomoon-presence--mail-plain) :birth (and birth neomoon-presence-swarm (equal carrier to)))
            neomoon-presence--mail-now)
      (when (plist-get (car neomoon-presence--mail-now) :birth) (plist-put b :born (+ now neomoon-presence--swarm-travel)))
      (neomoon-presence--mail-arm)
      (neomoon-presence--wisp-show) ; dozing wisps wake: a message is a change
      t)))

(defun neomoon-presence--mail-arm ()
  "Have the one job of the messages run at the next arrival or end."
  (when neomoon-presence--mail-now
    (neomoon-defer #'neomoon-presence--mail-step
                   (max 0.01 (- (cl-loop for m in neomoon-presence--mail-now
                                         minimize (+ (plist-get m :at) (if (plist-get m :done) (neomoon-presence--mail-secs m)
                                                                         (neomoon-presence--mail-lands m))))
                                (float-time)))
                   'neomoon-presence-mail)))

(defun neomoon-presence--mail-step ()
  "Flicker the receivers the dots have reached, and drop the messages over."
  (let ((now (float-time)))
    (dolist (m neomoon-presence--mail-now)
      (when (and (not (plist-get m :done)) (>= now (+ (plist-get m :at) (neomoon-presence--mail-lands m))))
        (plist-put m :done t)
        (when neomoon-presence-mail (neomoon-presence--react (plist-get m :to) 'flicker))))
    (setq neomoon-presence--mail-now
          (cl-remove-if (lambda (m) (>= now (+ (plist-get m :at) (neomoon-presence--mail-secs m)))) neomoon-presence--mail-now))
    (neomoon-presence--mail-arm)
    (neomoon-presence--wisp-show)))

(defun neomoon-presence--mail-uniform (w)
  "What wisp W's uniform says of the message it draws, as (CODE START X Y).
X and Y hold its :dots, see `neomoon-presence--mail-pack'.
CODE is 0 with none, else 1 plus the other end's slot, 8 when the dots run
towards W, 16 when a family thread joins the two already and 2048 when W
gathers out of them."
  (let* ((id (plist-get w :id))
         (m (and neomoon-presence-mail
                 (cl-find id neomoon-presence--mail-now :key (lambda (m) (plist-get m :carrier)) :test #'equal)))
         (o (and m (neomoon-presence--wisp-find (plist-get m :partner)))))
    (if (not o) '(0 0 0 0)
      (cl-list* (+ 1 (plist-get o :slot)
                    (if (equal id (plist-get m :to)) 8 0)
                    (if (plist-get m :birth) 2048 0)
                    (if (and (memq 'tether neomoon-presence-wisp-family)
                             (not (plist-get w :fade)) (not (plist-get o :fade))
                             (or (equal (plist-get w :parent) (plist-get o :id)) (equal (plist-get o :parent) id)))
                        16 0))
                 (neomoon-fx-time (plist-get m :at))
                 (neomoon-presence--mail-pack (plist-get m :dots))))))

(defun neomoon-presence--mail-pack (dots)
  "DOTS (TOKENS WEIGHT...) as two numbers: a float of the shader holds 24 bits.
The first has the tokens in 12 bits and 4 weights, 3 bits each, the second
8 more; 0 follows the last weight."
  (let ((pack (lambda (weights) (cl-reduce (lambda (n rest) (+ n (* 8 rest))) weights :from-end t :initial-value 0))))
    (list (+ (car dots) (* 4096 (funcall pack (seq-take (cdr dots) 4))))
          (funcall pack (seq-drop (cdr dots) 4)))))

(defun neomoon-presence--mail-to (key to)
  "The wisp id the SendMessage address TO names in the session document KEY.
A subagent by its task id, its id or the name it was started with; \"main\"
and \"team-lead\" are the session.  Nil for any other."
  (let ((role (substring key 8)))
    (if (member to '("main" "team-lead")) role
      (when-let* ((a (cl-find-if
                      (lambda (a)
                        (or (equal to (alist-get 'task_id a)) (equal to (alist-get 'id a))
                            (equal to (alist-get 'name (alist-get 'input (cl-find (alist-get 'parent_block a) (neomoon-get key 'blocks)
                                                                                  :key (lambda (b) (alist-get 'id b)) :test #'equal))))))
                      (neomoon-get key 'agents) :from-end t)))
        (concat role "/" (alist-get 'id a))))))

(defun neomoon-presence--mail-session (key &optional quiet)
  "Send what is new in the session document KEY: briefs, reports, SendMessages.
A new live subagent was briefed by its parent; one that is done now reports
back to it.  With QUIET, and at the first look, only learn what is there."
  (let* ((role (substring key 8)) (agents (neomoon-get key 'agents)) (blocks (neomoon-get key 'blocks))
         (sends (cl-remove-if-not (lambda (b) (or (and (equal (alist-get 'tool b) "SendMessage")
                                                       (alist-get 'to (alist-get 'input b)))
                                                  (neomoon-presence--travel-note b)))
                                  (last blocks 40)))
         (old (gethash (cons 'session key) neomoon-presence--mail-seen)))
    (when (or blocks agents) ; a document not read yet teaches nothing
      (puthash (cons 'session key)
               (cons (mapcar (lambda (a) (cons (alist-get 'id a) (alist-get 'state a))) agents)
                     (mapcar (lambda (b) (alist-get 'id b)) sends))
               neomoon-presence--mail-seen)
      (when (and old (not quiet))
        (dolist (a agents)
          (let ((id (concat role "/" (alist-get 'id a))) (was (cdr (assoc (alist-get 'id a) (car old))))
                (state (alist-get 'state a)))
            (cond ((and (not was) (member state neomoon-presence--mail-live))
                   (neomoon-presence--mail (neomoon-presence--wisp-parent key a) id
                                           (neomoon-presence--mail-sizes
                                            (alist-get 'prompt (alist-get 'input (cl-find (alist-get 'parent_block a) blocks
                                                                                          :key (lambda (b) (alist-get 'id b)) :test #'equal))))
                                           t))
                  ((and (member was neomoon-presence--mail-live) (equal state "done"))
                   (neomoon-presence--mail id (neomoon-presence--wisp-parent key a)
                                           (neomoon-presence--mail-sizes
                                            (alist-get 'text (cl-find-if (lambda (b) (and (equal (alist-get 'type b) "text")
                                                                                          (equal (alist-get 'agent b) (alist-get 'id a))))
                                                                         blocks :from-end t))))))))
        (dolist (b sends)
          (unless (member (alist-get 'id b) (cdr old))
            (if-let* ((host (neomoon-presence--travel-note b)))
                (neomoon-presence--travel role host)
              (when-let* ((to (neomoon-presence--mail-to key (alist-get 'to (alist-get 'input b)))))
                (neomoon-presence--mail (concat role (and (alist-get 'agent b) (concat "/" (alist-get 'agent b)))) to
                                        (neomoon-presence--mail-sizes (alist-get 'message (alist-get 'input b))))))))))))

(defun neomoon-presence--mail-read (file)
  "Who wrote to another in the newest lines of the inbox FILE.
A list of (id from to dots) alists.
Of its text only the sizes of the dots are kept.  A note of another
host is from HOST:ROLE, the role its fixed beginning names."
  (let (rows)
    (dolist (line (last (split-string (neomoon-source-text file) "\n" t) neomoon-presence--mail-lines))
      (let* ((r (ignore-errors (neomoon-state-decode line)))
             (id (alist-get 'id r)) (from (alist-get 'from r)) (to (alist-get 'to r)) (msg (alist-get 'msg r)))
        (when (and (stringp from) (string-prefix-p "host:" from))
          (setq from (and (stringp msg)
                          (string-match "\\`from a role that calls itself \\([a-z0-9_-]+\\) (unproven): " msg)
                          (concat (substring from 5) ":" (match-string 1 msg)))
                msg (and from (substring msg (match-end 0)))))
        (when (and id (stringp from) (stringp to) (not (equal from to))
                   (not (member from neomoon-presence--mail-nobody)))
          (push `((id . ,id) (from . ,from) (to . ,to) (dots . ,(neomoon-presence--mail-sizes msg))) rows))))
    (nreverse rows)))

(defun neomoon-presence--mail-bus (role &optional quiet)
  "Send the new lines of ROLE's inbox.  With QUIET, or at first, only learn them."
  (let ((rows (neomoon-get (concat "mail/" role)))
        (old (gethash (cons 'bus role) neomoon-presence--mail-seen 'none)))
    (puthash (cons 'bus role) (mapcar (lambda (r) (alist-get 'id r)) rows) neomoon-presence--mail-seen)
    (unless (or quiet (eq old 'none))
      (dolist (r rows)
        (unless (member (alist-get 'id r) old)
          (let ((from (alist-get 'from r)))
            (if (neomoon-role-host from) (neomoon-presence--travel from role nil (alist-get 'dots r))
              (neomoon-presence--mail from role (alist-get 'dots r)))))))))

(defun neomoon-presence--mail-follow ()
  "Watch the inbox of every role with a wisp, once, where there are host files.
What is in it then fires nothing."
  (when (and neomoon-presence-mail (neomoon-can 'files))
    (dolist (w neomoon-presence--wisps)
      (let* ((role (plist-get w :id))
             (dir (and (equal role (plist-get w :role)) (neomoon-service-file (format "bus/%s/" role)))))
        (when (and dir (eq 'none (gethash (cons 'bus role) neomoon-presence--mail-seen 'none)) (file-directory-p dir))
          (neomoon-source-define (concat "mail/" role) (lambda () (concat dir "inbox.jsonl")) #'neomoon-presence--mail-read)
          (neomoon-source-watch (concat "mail/" role))
          (neomoon-presence--mail-bus role t))))))

(defvar neomoon-presence--travels)
(defun neomoon-presence--mail-forget ()
  "Drop the messages under way and what was learnt."
  (neomoon-sched-cancel 'neomoon-presence-mail)
  (neomoon-sched-cancel 'neomoon-presence-travel)
  (setq neomoon-presence--mail-now nil neomoon-presence--travels nil)
  (clrhash neomoon-presence--mail-seen)
  (clrhash neomoon-presence--mail-last))

;;;; Travels
;; An agent has one body, and its home is its own host.  A note to a role of
;; another host (neom-msg) takes it there: here it leaves past the edge that
;; host is at and is gone for a while; there it comes in from the edge this
;; host is at, tells its message and leaves again.  Both ends see the same note
;; and go by the same times, so nothing more passes between the hosts.
;; One that is answered while it is away comes home for the answer, so that
;; the two do not cross and leave both hosts empty.

(defconst neomoon-presence--travel-flight 3 "Seconds a flight to or from the edge takes.")
(defconst neomoon-presence--travel-stay 9 "Seconds a wisp stays with who it visits.")
(defconst neomoon-presence--travel-back 17 "Seconds from the note until a wisp is home again.")
(defvar neomoon-presence--travels nil
  "Travels under way: plists :id :host :to :at :told :dots.
:to is the role a wisp of another host visits, nil for one of ours that is
away; :host is the other host, :at when the note was seen, :dots its sizes.")

(defun neomoon-presence--travel-of (id)
  "The travel of the wisp ID, or nil."
  (cl-find id neomoon-presence--travels :key (lambda (v) (plist-get v :id)) :test #'equal))

(defun neomoon-presence--travel-note (b)
  "The host that the tool call B sends a note to, one we know; else nil."
  (let ((command (and (equal (alist-get 'tool b) "Bash") (alist-get 'command (alist-get 'input b)))))
    (when (and (stringp command) (string-match "\\`\\(?:[^ ]*/\\)?neom-msg send [a-z0-9_-]+@\\([a-z0-9-]+\\) " command))
      (let ((host (match-string 1 command)))
        (and (assq (intern host) (neomoon-get "ui/hosts" 'hosts)) host)))))

(defun neomoon-presence--travel-gate (id)
  "The place past the edge where the wisp ID on a travel comes and goes, else nil.
The hosts are in the order of their tabs, so one is left by the edge that
the other is entered from the far side of."
  (when-let* ((v (neomoon-presence--travel-of id)))
    (let ((f (neomoon-presence--wisp-frame)))
      (cons (if (string< (plist-get v :host) (or (neomoon-get "ui/hosts" 'self) "")) -60 (+ (frame-pixel-width f) 60))
            (/ (frame-pixel-height f) 2)))))

(defun neomoon-presence--travel-ends (v)
  "The times at which the travel V changes: a guest's three, our own's two."
  (let ((at (plist-get v :at)) (flight neomoon-presence--travel-flight))
    (if (plist-get v :to)
        (list (+ at flight) (+ at (* 2 flight)) (+ at flight neomoon-presence--travel-stay) (+ at (* 2 flight) neomoon-presence--travel-stay))
      (list (+ at flight) (+ at neomoon-presence--travel-back)))))

(defun neomoon-presence--travel-phase (id)
  "Where the wisp ID is on its travel: `gate', `away' or `visit'; nil at home."
  (when-let* ((v (neomoon-presence--travel-of id)))
    (let ((ends (neomoon-presence--travel-ends v)) (now (float-time)))
      (if (plist-get v :to)
          (cond ((< now (nth 0 ends)) 'away) ((< now (nth 2 ends)) 'visit) ((< now (nth 3 ends)) 'gate) (t 'away))
        (cond ((< now (nth 0 ends)) 'gate) ((< now (nth 1 ends)) 'away))))))

(defun neomoon-presence--travel-guests ()
  "The wisps of other hosts out here, as `neomoon-presence--wisp-wanted' has it."
  (cl-loop for v in neomoon-presence--travels for id = (plist-get v :id)
           for phase = (and (plist-get v :to) (neomoon-presence--travel-phase id))
           when (memq phase '(visit gate))
           collect (list id id 1 (or (and (eq phase 'visit) (neomoon-presence--travel-beside (plist-get v :to)))
                                     (neomoon-presence--travel-gate id))
                         nil)))

(defun neomoon-presence--travel-beside (role)
  "A place beside where the wisp of ROLE is or goes, or nil without one."
  (and-let* ((w (neomoon-presence--wisp-find role)) (to (plist-get w :to))) (cons (+ (car to) 55) (- (cdr to) 25))))

(defun neomoon-presence--travel (id to &optional why dots)
  "Let the wisp ID travel on account of a note, or of a visit (WHY).
TO is the role here that a wisp of another host visits, or the host that one
of ours goes to.  DOTS are the sizes of the note it tells.  Nothing with
the messages (for a visit, whimsy) off, under reduced motion, or while it
travels already."
  (when (and (if why neomoon-presence-whimsy neomoon-presence-mail) (not neomoon-reduced-motion)
             (not (neomoon-presence--travel-of id)) (or (neomoon-role-host id) (neomoon-presence--wisp-find id)))
    (let* ((host (neomoon-role-host id)) (out (and host (neomoon-presence--travel-of to))))
      (when (equal host (plist-get out :host)) ; the host it is at answers
        (plist-put out :at (- (float-time) neomoon-presence--travel-back)))
      (push (list :id id :host (or host to) :to (and host to) :at (float-time) :why why :dots dots)
            neomoon-presence--travels))
    (neomoon-presence--travel-step)))

(defconst neomoon-presence--gate-looks
  '((ripple 1.7 0.05 (290 520)) (dust 1.6 0.4 (280 360)) (trace 11.0 0 (140 360)))
  "The looks of the edge a wisp goes through: (NAME SECONDS LEAD (WIDTH HEIGHT)).
LEAD is how long before the wisp is at the edge the look starts.")

(defun neomoon-presence--gate-cross (w)
  "When and where the wisp W goes through the edge, as (SECONDS X Y OUT).
SECONDS from its hop on, X the edge, OUT non-nil when it leaves; else nil."
  (let* ((wide (frame-pixel-width (neomoon-presence--wisp-frame))) (from (plist-get w :from)) (to (plist-get w :to))
         (off (lambda (p) (not (<= 0 (car p) wide)))) (out (funcall off to)) (hop (neomoon-fx-time (plist-get w :hop))))
    (unless (eq out (funcall off from))
      (cl-loop for s from 0.0 to 5.0 by 0.05
               for p = (neomoon-presence--wisp-pos (plist-get w :id) from to (plist-get w :mood) nil hop (+ hop s))
               when (eq out (funcall off p))
               return (list s (if (< (car (if out to from)) 0) 0 wide) (round (cdr p)) out)))))

(defun neomoon-presence--gate-watch ()
  "Have the looks of the travels play where their wisps go through the edge."
  (dolist (v neomoon-presence--travels)
    (when-let* ((w (neomoon-presence--wisp-find (plist-get v :id))) ((not (plist-get w :fade)))
                (cross (with-selected-frame (neomoon-presence--wisp-frame) (neomoon-presence--gate-cross w)))
                (way (if (nth 3 cross) 'out 'in)) ((not (eq way (plist-get v :crossed)))))
      (plist-put v :crossed way)
      (pcase-dolist (`(,name ,secs ,lead (,wide ,high)) neomoon-presence--gate-looks)
        (when (pcase name
                ('ripple (eq (plist-get v :why) 'show)) ; one that shows off
                ('dust (not (eq (plist-get v :why) 'show)))
                ('trace (and (nth 3 cross) (not (plist-get v :to))))) ; one of ours that is away
          (let ((rect (list (if (= 0 (nth 1 cross)) 0 (- (nth 1 cross) wide)) (- (nth 2 cross) (/ high 2)) wide high))
                (rgb (neomoon-presence--wisp-rgb w)) (key (list 'neomoon-presence-gate (plist-get v :id) name)))
            (neomoon-defer (lambda ()
                             (neomoon-fx-mark key (intern (format "gate-%s" name)) rect rgb
                                              :duration secs :value (if (nth 3 cross) 1 2) :restart t))
                           (max 0.01 (- (+ (plist-get w :hop) (car cross)) lead (float-time))) key)))))))

(defun neomoon-presence--travel-step ()
  "Move the travelling wisps on, and have the one job run at the next change."
  (neomoon-presence-wisp-refresh)
  (neomoon-presence--gate-watch)
  (let ((now (float-time)))
    (dolist (v neomoon-presence--travels)
      (when (and (plist-get v :to) (not (plist-get v :told)) (>= now (nth 1 (neomoon-presence--travel-ends v))))
        (plist-put v :told t)
        (pcase (plist-get v :why) ; dots are a message's alone
          ('nil (neomoon-presence--mail (plist-get v :id) (plist-get v :to) (plist-get v :dots)))
          ('show (neomoon-presence--react (plist-get v :id) 'lift)))))
    ;; dropped after the sync: one that comes home starts at the edge
    (setq neomoon-presence--travels
          (cl-remove-if (lambda (v) (>= now (car (last (neomoon-presence--travel-ends v))))) neomoon-presence--travels))
    (when-let* ((next (cl-loop for v in neomoon-presence--travels
                               append (cl-remove-if (lambda (at) (<= at now)) (neomoon-presence--travel-ends v)))))
      (neomoon-defer #'neomoon-presence--travel-step (+ 0.05 (- (apply #'min next) now)) 'neomoon-presence-travel))))

;;;; Visits
;; A wisp goes to another host for more than a note: to show off when a long
;; turn of its own is done, to join a role there that changes the same file,
;; and, rested, to drop by at one that starts a turn.  The editors of both
;; hosts follow the sessions of both, so each works the same visit out by
;; itself: who and where hang on the documents alone, chance on a turn's id.

(defconst neomoon-presence--visit-long 300 "Seconds of a turn that is shown off, and of rest before a wisp drops by.")
(defconst neomoon-presence--visit-odds 5 "One turn in so many is dropped by at.")
(defconst neomoon-presence--visit-fresh 60 "Seconds after which news is old, as after a link that was lost.")

(defun neomoon-presence--visit-full (role)
  "ROLE as every host names it, HOST:ROLE; nil while this host has no name."
  (if (neomoon-role-host role) role
    (and-let* ((self (neomoon-get "ui/hosts" 'self))) (concat self ":" role))))

(defun neomoon-presence--visit-hash (id)
  "A number from ID that is the same on every host."
  (string-to-number (substring (secure-hash 'md5 id) 0 6) 16))

(defun neomoon-presence--visit-go (full host to why)
  "Have the wisp FULL (HOST:ROLE) visit the wisp TO on HOST for WHY.
Only the two hosts of the visit show it; TO nil is any wisp there."
  (let ((self (neomoon-get "ui/hosts" 'self)))
    (cond ((equal self (neomoon-role-host full))
           (when (cl-some (lambda (r) (and (equal host (neomoon-role-host r)) (eq (neomoon-get (concat "ui/shim/" r) 'state) 'live)))
                          (neomoon-role-others))
             (neomoon-presence--travel (neomoon-role-key full) host why)))
          ((equal self host)
           (when-let* ((to (or to (cl-some (lambda (w) (and (equal (plist-get w :id) (plist-get w :role)) (not (neomoon-role-host (plist-get w :id)))
                                                            (plist-get w :id)))
                                           neomoon-presence--wisps))))
             (neomoon-presence--travel full to why))))))

(defun neomoon-presence--visit-roles (host test)
  "The roles not on HOST whose session document TEST holds for, each in full."
  (sort (cl-loop for key in (neomoon-state-keys)
                 for full = (and (string-prefix-p "session/" key) (neomoon-presence--visit-full (substring key 8)))
                 when (and full (not (equal host (neomoon-role-host full))) (funcall test key)) collect full)
        #'string<))

(defun neomoon-presence--visit-edit (key)
  "The newest edit of the turn that runs in the document KEY, as (ID . FILE).
FILE is what every checkout calls it: its path below the workspace."
  (when-let* ((turn (car (last (neomoon-get key 'turns)))) ((equal (alist-get 'state turn) "running"))
              (b (cl-find-if (lambda (b) (and (equal (alist-get 'turn b) (alist-get 'id turn))
                                              (member (alist-get 'tool b) '("Edit" "Write" "MultiEdit" "NotebookEdit"))))
                             (last (neomoon-get key 'blocks) 40) :from-end t))
              (path (alist-get 'file_path (alist-get 'input b)))
              ((and (stringp path) (string-match "/claude/[^/]+/\\(.+\\)" path))))
    (cons (alist-get 'id b) (match-string 1 path))))

(defun neomoon-presence--visit-scan (key &optional quiet)
  "Start the visits that what is new in the session document KEY calls for.
With QUIET, and at the first look, only learn what is there."
  (when-let* ((full (neomoon-presence--visit-full (substring key 8))) (home (neomoon-role-host full))
              (turn (car (last (neomoon-get key 'turns)))) (id (alist-get 'id turn)))
    (let* ((state (alist-get 'state turn)) (now (float-time)) (edit (neomoon-presence--visit-edit key))
           (old (gethash (cons 'visit key) neomoon-presence--mail-seen)) (n (neomoon-presence--visit-hash id)))
      (puthash (cons 'visit key) (list id state (or (car edit) (nth 2 old))) neomoon-presence--mail-seen)
      (when (and old (not quiet))
        (cond
         ((and (equal state "done") (equal (nth 0 old) id) (equal (nth 1 old) "running") (numberp (alist-get 'ended turn))
               (< (- now (alist-get 'ended turn)) neomoon-presence--visit-fresh)
               (>= (- (alist-get 'ended turn) (alist-get 'started turn)) neomoon-presence--visit-long))
          (when-let* ((hosts (delete home (sort (cons (neomoon-get "ui/hosts" 'self) (mapcar (lambda (h) (symbol-name (car h))) (neomoon-get "ui/hosts" 'hosts)))
                                                #'string<))))
            (neomoon-presence--visit-go full (nth (% n (length hosts)) hosts) nil 'show)))
         ((and (equal state "running") (not (equal (nth 0 old) id)) (= 0 (% n neomoon-presence--visit-odds))
               (< (- now (alist-get 'started turn)) neomoon-presence--visit-fresh))
          (when-let* ((rested (neomoon-presence--visit-roles
                               home (lambda (k) (let ((last (car (last (neomoon-get k 'turns)))))
                                                  (and (eql 0 (neomoon-presence--wisp-mood k)) (numberp (alist-get 'ended last))
                                                       (> (- now (alist-get 'ended last)) neomoon-presence--visit-long)))))))
            (neomoon-presence--visit-go (nth (% (/ n neomoon-presence--visit-odds) (length rested)) rested)
                                        home (neomoon-role-key full) 'idle))))
        (when (and edit (not (equal (car edit) (nth 2 old))))
          (when-let* ((there (car (neomoon-presence--visit-roles home (lambda (k) (equal (cdr edit) (cdr (neomoon-presence--visit-edit k)))))))
                      (pair (list 'joined (sort (list full there) #'string<) (cdr edit)))
                      ((not (gethash pair neomoon-presence--mail-seen)))) ; once for the two and the file
            (puthash pair t neomoon-presence--mail-seen)
            (neomoon-presence--visit-go full (neomoon-role-host there) (neomoon-role-key there) 'join)))))))

;;;; Idle trips
;; A wisp that has rested long may stroll off for a while.  No timer decides:
;; a session event may start one, at most one in six to twelve minutes.

(defconst neomoon-presence--trip-hold 25 "Seconds a wisp stays where its trip took it.")
(defvar neomoon-presence--trips nil "Trips under way: an alist of id to (SPOT . UNTIL).")
(defvar neomoon-presence--trip-next 0 "The earliest time the next trip may start.")

(defun neomoon-presence--trip-shape (id mood _spot)
  "The place of the trip of the resting wisp ID, as (MOOD . SPOT), else nil."
  (when-let* (((eql mood 0)) (cell (cdr (assoc id neomoon-presence--trips))) ((> (cdr cell) (float-time))))
    (cons 0 (car cell))))

(defun neomoon-presence--trip-spot (w kind)
  "Where wisp W goes on a trip of KIND: `look' towards the pointer, else `visit'.
Look rests 60 % of the way from its corner to the pointer (else the
selected window's middle); visit, beside another wisp."
  (let ((home (neomoon-presence--wisp-corner)) (e (window-inside-pixel-edges)))
    (if (eq kind 'look)
        (when-let* ((p (or (neomoon-presence--persona-place 'pointer)
                           (cons (/ (+ (nth 0 e) (nth 2 e)) 2) (/ (+ (nth 1 e) (nth 3 e)) 2)))))
          (cons (round (+ (car home) (* 0.6 (- (car p) (car home))))) (round (+ (cdr home) (* 0.6 (- (cdr p) (cdr home)))))))
      (when-let* ((o (cl-find-if (lambda (o) (and (not (eq o w)) (not (plist-get o :fade)))) neomoon-presence--wisps)))
        (cons (+ (car (plist-get o :to)) 55) (- (cdr (plist-get o :to)) 25))))))

(defun neomoon-presence--trip-maybe ()
  "Maybe send a wisp that has rested five minutes on a trip: look or visit,
or what one of `neomoon-presence-trip-functions' has for it.
Curiosity and sociability weigh them; none under reduced motion,
without whimsy, for a wisp the user put or one with a recipe."
  (let ((now (float-time)))
    (when-let* (((and neomoon-presence-whimsy (not neomoon-reduced-motion) (> now neomoon-presence--trip-next)))
                (cands (cl-remove-if-not
                        (lambda (w) (let ((id (plist-get w :id)))
                                      (and (eql (plist-get w :mood) 0) (not (plist-get w :fade)) (not (plist-get w :amble))
                                           (> (- now (or (plist-get w :rest) now)) 300)
                                           (not (assoc id neomoon-presence--trips)) (not (assoc id neomoon-presence--wisp-put))
                                           (not (neomoon-presence--persona-shape id 0 nil)))))
                        neomoon-presence--wisps))
                ((< (random 100) 60))
                (w (nth (random (length cands)) cands)) (id (plist-get w :id))
                ((not (and (run-hook-with-args-until-success 'neomoon-presence-trip-functions w)
                           (setq neomoon-presence--trip-next (+ now (* 60 (+ 6 (random 7))))))))
                (c (neomoon-presence-temper id 'curiosity))
                (s (if (cdr neomoon-presence--wisps) (neomoon-presence-temper id 'sociability) 0.0))
                (kind (if (< (random 1000) (* 1000 (/ c (+ c s)))) 'look 'visit))
                (spot (with-selected-frame (neomoon-presence--wisp-frame) (neomoon-presence--trip-spot w kind))))
      (push (cons id (cons spot (+ now neomoon-presence--trip-hold))) neomoon-presence--trips)
      (setq neomoon-presence--trip-next (+ now (* 60 (+ 6 (random 7)))))
      (neomoon-presence--temper-nudge id (if (eq kind 'look) 'curiosity 'sociability) 0.01)
      (neomoon-defer #'neomoon-presence-wisp-refresh (+ neomoon-presence--trip-hold 0.2) (list 'neomoon-presence-trip id))
      (neomoon-presence-wisp-refresh))))

;;;; Temperament
;; Who a wisp is: four traits that start from its role and drift with what it
;; does.  Subagents have their role's.  Lisp reads them to choose; the shader
;; never sees one.

(defconst neomoon-presence--temper-traits '(energy curiosity sociability steadiness)
  "The traits of a wisp, each 0 to 1.")
(defconst neomoon-presence--temper-halflife (* 3 86400.0)
  "Seconds in which a trait comes half way back to its seed.")
(defvar neomoon-presence--temper nil
  "Hash of role to its traits, ((at . TIME) (TRAIT . VALUE)...); nil until read.")
(defvar neomoon-presence--temper-dirty nil "Non-nil when the traits changed since a save.")

(defun neomoon-presence--temper-file ()
  "The file the traits are kept in, in the editor slot's state directory."
  (neomoon-service-file (concat (neomoon-slot-service (neomoon-slot)) "/temperament.json")))

(defun neomoon-presence--temper-seed (role trait)
  "ROLE's starting TRAIT: 0.2 to 0.8 from a hash of both."
  (+ 0.2 (* 0.6 (/ (string-to-number (substring (secure-hash 'md5 (format "%s/%s" role trait)) 0 6) 16) 16777215.0))))

(defun neomoon-presence--temper-table ()
  "The traits of every role, read from the file the first time."
  (or neomoon-presence--temper
      (let ((table (make-hash-table :test #'equal)) (file (neomoon-presence--temper-file)))
        (when (file-readable-p file)
          (dolist (e (ignore-errors (neomoon-source-json file)))
            (puthash (symbol-name (car e)) (cdr e) table)))
        (setq neomoon-presence--temper table))))

(defun neomoon-presence-temper (id trait)
  "TRAIT of the wisp ID now, 0 to 1: its kept value pulled back towards its seed."
  (let* ((role (car (split-string id "/"))) (e (gethash role (neomoon-presence--temper-table)))
         (seed (neomoon-presence--temper-seed role trait)) (v (alist-get trait e)))
    (if (not v) seed
      (+ seed (* (- v seed) (expt 0.5 (/ (- (float-time) (alist-get 'at e)) neomoon-presence--temper-halflife)))))))

(defun neomoon-presence--temper-nudge (id trait delta)
  "Move TRAIT of the wisp ID by DELTA and keep it, saved at most every 5 minutes."
  (let ((role (car (split-string id "/"))))
    (puthash role (cons (cons 'at (float-time))
                        (mapcar (lambda (tr) (cons tr (max 0.05 (min 0.95 (+ (neomoon-presence-temper role tr) (if (eq tr trait) delta 0))))))
                                neomoon-presence--temper-traits))
             (neomoon-presence--temper-table))
    (setq neomoon-presence--temper-dirty t)
    (neomoon-defer #'neomoon-presence--temper-save 300 'neomoon-presence-temper-save)))

(defun neomoon-presence--temper-save ()
  "Write the traits whole when they changed."
  (when (and neomoon-presence--temper-dirty neomoon-presence--temper)
    (setq neomoon-presence--temper-dirty nil)
    (neomoon-file-write (neomoon-presence--temper-file)
                        (json-serialize (cl-loop for id being the hash-keys of neomoon-presence--temper using (hash-values e)
                                                 collect (cons (intern id) e)))
                        #o600)))


;;;; Shader and pointer
;; The WGSL layer of the wisps and its uniforms; reach, hold, drag and fling.

(defconst neomoon-presence--wisp-wgsl "
fn at(a: vec4<f32>, b: vec4<f32>, t: f32, seed: f32, mood: f32) -> vec2<f32> {
  // playing (6): it slides over to its path in 2.4 s, then the path alone says where it is
  if (mood > 5.5) { return mix(a.xy, wplay(t), smoothstep(0.0, 1.0, (t - b.x) / 2.4)); }
  // a flight from a.xy to a.zw, from rest at b.x: it eases in and settles in about 3 s, never overshoots
  let s = max(t - b.x, 0.0);
  let k = (1.5 + 0.15 * seed) * max(u_wk().z, 0.1);
  var y = 1.0 - (1.0 + k * s) * exp(-k * s);
  // a wisp ambling back in (b.w bit 22) eases over 2.4 s instead
  if (floor(b.w / 4194304.0) % 2.0 > 0.5) { y = smoothstep(0.0, 1.0, s / 2.4); }
  let ph = seed * 3.7;
  // the drift runs on the wall clock (wk.w), so a new shader, whose t starts at 0, does not move it
  let d = t + abs(u_wk().w) - 1.0;
  // on the way it swoops along an arc of its own and flutters, both gone once it arrives
  let dv = a.zw - a.xy;
  let arc = sin(3.14159 * y) * (0.15 * (seed - 2.0) + 0.04) + 0.16 * y * (1.0 - y) * sin(s * 7.0 + ph);
  let fly = vec2<f32>(-dv.y, dv.x) * arc;
  let still = mood > 4.5;
  // rest: Lissajous terms at irrational ratios; work: a small circle; ask: a bob
  var o = vec2<f32>(sin(d * 0.37 + ph) * 30.0 + sin(d * 0.52 + ph * 1.7) * 16.0,
                    cos(d * 0.29 + ph * 2.3) * 20.0 + sin(d * 0.47 + ph) * 10.0);
  if (mood > 0.5 && mood < 1.5) { o = vec2<f32>(cos(d * 1.6 + ph), sin(d * 1.6 + ph) * 0.7) * 20.0; }
  // asking: a bob that grows from 3 to 8 px over three minutes of waiting
  if (mood > 1.5 && mood < 2.5) { o = vec2<f32>(0.0, sin(d * 2.6 + ph) * (3.0 + 5.0 * clamp((t - b.x) / 180.0, 0.0, 1.0))); }
  // at home (b.w bit 23) it roams the screen, slowly, on a path of its own; when its waves line
  // up it strays past an edge for a while (there is no wall), and they always bring it back;
  // without the excursion (wk.w below 0) the path is a fifth smaller and stays inside
  if (floor(b.w / 8388608.0) > 0.5) {
    let fr = u.iResolution.xy / max(u.iResolution.z, 1.0) * select(0.8, 1.0, u_wk().w > 0.0);
    o = o + vec2<f32>(fr.x * (0.22 * sin(d * 0.07 + ph) + 0.12 * sin(d * 0.031 + ph * 2.1) + 0.2 * sin(d * 0.017 + ph * 3.1)),
                      fr.y * (0.2 * cos(d * 0.053 + ph * 1.3) + 0.1 * sin(d * 0.023 + ph * 0.7) + 0.22 * sin(d * 0.013 + ph * 1.9)));
  }
  return mix(a.xy, a.zw, y) + fly + select(o, vec2<f32>(0.0), still);
}

// a.x and a.z carry the wisp's phase in their fraction (0 to 0.49 px): its own seed, 0 to 4
fn wseed(a: vec4<f32>) -> f32 { return (a.x - floor(a.x)) * 8.0; }

// b.z: the fade time, or -1 minus a reaction's kind
// b.w: 5-bit r, g, b, then mood + 1 (3 bits), parent slot + 1 (3 bits), small (1 bit), amble (1 bit), roam (1 bit)
fn wmood(w: f32) -> f32 { return floor(w / 32768.0) % 8.0 - 1.0; }

// the colour of b.w, linear
fn wcol(b: vec4<f32>) -> vec3<f32> {
  let code = b.w % 32768.0;
  return pow(vec3<f32>(code % 32.0, floor(code / 32.0) % 32.0, floor(code / 1024.0)) / 31.0, vec3<f32>(2.2));
}

// in from its birth at b.y, out from its fade at b.z; one that disperses has -1e7 less its motes in b.y
fn wfade(b: vec4<f32>, t: f32) -> f32 {
  if (b.y < -9999999.5) { return 1.0 - clamp((t - b.z) / 1.2, 0.0, 1.0); }
  var fade = clamp((t - b.y) / 0.8, 0.0, 1.0);
  if (b.z >= 0.0) { fade = fade * (1.0 - clamp((t - b.z) / 1.2, 0.0, 1.0)); }
  return fade;
}

// the switches, one uniform for all wisps: wk = (lens 0 or 1, the lantern's strength or 0, the
// flight's speed, 1 + what the drift's clock is ahead of t, below 0 without the edge excursion)
// what a wisp does to the text near it: a lens (xy, the offset to sample the frame at, so the
// glyphs under it bulge and ripple as under water) and a lantern (z, how much it lights them)
fn wisp_lamp(p: vec2<f32>, a: vec4<f32>, b: vec4<f32>, s: f32) -> vec3<f32> {
  let mood = wmood(b.w);
  if (mood < -0.5) { return vec3<f32>(0.0); }
  let t = u.iTime;
  let q = p - at(a, b, t, wseed(a), mood) * s;
  let d = length(q) / s;
  let fade = wfade(b, t);
  let bub = exp(-(d / 20.0) * (d / 20.0)) * fade;
  let off = (-q * 0.22 * bub + vec2<f32>(sin(t * 1.7 + d * 0.35), cos(t * 1.3 + d * 0.3)) * 0.8 * s * bub) * u_wk().x;
  return vec3<f32>(off, u_wk().y * exp(-(d / 70.0) * (d / 70.0)) * fade);
}

// how far pl is from the thread that runs from the wisp to ab (both from the wisp), and how far along it
fn wthread(pl: vec2<f32>, ab: vec2<f32>) -> vec2<f32> {
  let len = max(length(ab), 1.0);
  let along = dot(pl, ab) / len;
  return vec2<f32>(distance(pl, ab * clamp(along / len, 0.0, 1.0)), along);
}

// a swarm: mote k is on a spiral of its own round the wisp, far from its middle
fn wrand(k: f32, salt: f32) -> f32 { return fract(sin(k * 12.9898 + salt * 78.233) * 43758.5453); }
fn wring(k: f32, turn: f32, far: f32) -> vec2<f32> {
  let a = 6.28318 * wrand(k, 1.0) + turn;
  return vec2<f32>(cos(a), sin(a) * 0.8) * far;
}
// when, 0 to 1, a mote is y of its way along the thread: smoothstep turned round
fn wwhen(y: f32) -> f32 { return 0.5 - sin(asin(1.0 - 2.0 * clamp(y, 0.0, 1.0)) / 3.0); }

// the birth of a wisp (c.z has 4096): the tokens of its brief come from its parent at ab in 0.9 s, circle it and are in
// it after 0.7 s more.  Only the motes that can be near pl now are looked at
fn wborn(pl: vec2<f32>, ab: vec2<f32>, tokens: i32, age: f32) -> f32 {
  let size = u_wd().x;
  let room = 25.0 + 4.5 * size;
  let len = max(length(ab), 1.0);
  let along = dot(pl, ab) / len;
  if (along < -room || along > len + room || abs(pl.x * ab.y - pl.y * ab.x) / len > room) { return 0.0; }
  let gap = min(0.03, 2.6 / f32(tokens));
  let from_s = 0.9 * wwhen(1.0 - (along + room) / len);
  let to_s = select(0.9 * wwhen(1.0 - (along - room) / len), 1.6, along < room);
  var sum = 0.0;
  for (var k = max(i32(ceil((age - to_s) / gap)), 0); k <= min(i32(floor((age - from_s) / gap)), tokens - 1); k = k + 1) {
    let i = f32(k);
    let s = age - i * gap;
    if (s <= 0.0 || s >= 1.6) { continue; }
    let e = smoothstep(0.0, 0.9, s);
    let turn = clamp((s - 0.9) / 0.7, 0.0, 1.0);
    let far = (10.0 + 14.0 * wrand(i, 2.0)) * (1.0 - smoothstep(0.0, 1.0, turn));
    let d = pl - ab * (1.0 - e) - wring(i, 2.5 * turn, far) * e;
    sum = sum + exp(-dot(d, d) / (4.6 * size * size)) * 0.4 * min(s / 0.1, 1.0);
  }
  return min(sum, 0.6);
}

// the end of a subagent's wisp: it unwinds into n motes, one for each 1000 tokens it used, that circle out and rise
fn wspent(pl: vec2<f32>, n: i32, age: f32) -> f32 {
  let size = u_wd().x;
  if (age < 0.0 || length(pl) > 106.0 + 4.5 * size) { return 0.0; }
  let gap = min(0.05, 2.4 / f32(n));
  var sum = 0.0;
  for (var k = max(i32(ceil((age - 1.8) / gap)), 0); k <= min(i32(floor(age / gap)), n - 1); k = k + 1) {
    let i = f32(k);
    let way = clamp((age - i * gap) / 1.8, 0.0, 1.0);
    let far = (18.0 + 60.0 * wrand(i, 2.0)) * smoothstep(0.0, 1.0, way);
    let d = pl - wring(i, -4.0 * way, far) + vec2<f32>(0.0, 26.0 * way * way);
    sum = sum + exp(-dot(d, d) / (4.6 * size * size)) * 0.8 * pow(1.0 - way, 0.8);
  }
  return min(sum, 1.1);
}

// the message slot i draws, between it and slot m % 8: c.z holds 2 (m + 1) below 64 (above are
// the looks, `wrays`), c.w its start.  m has 8 when the dots run towards this wisp, 16 when a family
// thread is there already, else a passing one is drawn.  The dots, one a token, leave the sender in
// its colour, a little bunched (wd: size, bunching, dots in a clump, pixels off the thread), all within 2.6 s and the pauses between the parts, and take 1.2 s each.  c.xy holds the
// tokens and the weights of the parts (neomoon-presence--mail-pack); a wisp held at an edit has its line
// there, so its dots are plain ones.  No dot is kept anywhere: which one is here follows from the time
fn wmail(pl: vec2<f32>, h: vec2<f32>, rgb: vec3<f32>, c: vec4<f32>, t: f32) -> vec3<f32> {
  let m = i32(floor(c.z / 2.0) % 32.0) - 1;
  let age = t - c.w;
  if (m < 0 || m > 29 || age < 0.0 || age > 6.0) { return vec3<f32>(0.0); }
  let other = wisp_pos(m % 8, t);
  let ab = other.xy - h;
  if (c.z > 4095.5) {
    return wisp_ink(m % 8) * wborn(pl, ab, select(max(i32(c.x) % 4096, 1), 24, c.z % 2.0 > 0.5), age) * other.z;
  }
  let len = max(length(ab), 1.0);
  let th0 = wthread(pl, ab);
  let look = u_wd();
  let wide = 4.5 * look.x; // the light of a dot ends here
  if (th0.x > max(24.0, wide + look.w)) { return vec3<f32>(0.0); }
  let back = (m / 8) % 2 == 1;
  let along = select(th0.y, len - th0.y, back);
  let held = c.z % 2.0 > 0.5;
  let lo = select(i32(c.x), 4120, held);
  let hi = select(i32(c.y), 0, held);
  let tokens = max(lo % 4096, 1);
  let gap = min(0.03, 2.6 / f32(tokens));
  var weights = array<i32, 12>();
  var all = 0;
  var parts = 0;
  for (var j = 0; j < 12; j = j + 1) {
    let w = select(hi >> u32(max(3 * (j - 4), 0)), lo >> u32(12 + 3 * min(j, 3)), j < 4) & 7;
    if (w == 0) { break; }
    weights[j] = w;
    all = all + w;
    parts = parts + 1;
  }
  let last = gap * f32(tokens - 1 + 3 * (parts - 1));
  // when the dot that is here now left: the eased flight, turned round
  let side = (pl.x * ab.y - pl.y * ab.x) / len;
  // a dot leaves up to `pull' places early or late, towards the middle of its clump
  let turn = 6.28318 / look.z;
  let pull = look.y / turn;
  let reach = 2 + i32(ceil(pull + min(wide * 1.2 / (gap * len), 40.0)));
  let left = age - 1.2 * (0.5 - sin(asin(1.0 - 2.0 * clamp(along / len, 0.0, 1.0)) / 3.0));
  var dots = 0.0;
  var sum = 0;
  var first = 0;
  for (var j = 0; j < parts; j = j + 1) {
    sum = sum + weights[j];
    let next = (tokens * sum) / all;
    let near = i32(round(left / gap)) - 3 * j;
    for (var k = max(near - reach, first); k <= min(near + reach, next - 1); k = k + 1) {
      // no two clumps bunch alike
      let shift = pull * (0.7 + 0.3 * sin(f32(k) * turn * 0.37)) * sin(f32(k) * turn);
      let way = (age - gap * (f32(k + 3 * j) - shift)) / 1.2;
      if (way <= 0.0 || way >= 1.0) { continue; }
      let r = fract(sin(f32(k) * 12.9898) * 43758.5453);
      let d = vec2<f32>(along - len * smoothstep(0.0, 1.0, way), side - (r - 0.5) * 2.0 * look.w * sin(3.14159 * way));
      dots = dots + exp(-dot(d, d) / ((3.2 + 3.0 * r) * look.x * look.x)) * (0.6 + 0.4 * r) * smoothstep(0.0, 0.08, way) * (1.0 - smoothstep(0.92, 1.0, way));
    }
    first = next;
  }
  // the more there are, the fainter each
  var th = min(dots * clamp(gap / 0.012, 0.6, 1.0), 1.1);
  if (m < 16) { th = th + exp(-th0.x * th0.x / 1.2) * 0.22; }
  let ink = select(rgb, wisp_ink(m % 8), back);
  return ink * th * other.z * min(1.0, age / 0.15) * (1.0 - smoothstep(last + 1.2, last + 1.5, age));
}

// the light reaching further out of a wisp, v from its middle: c.z / 64 is half the number of ways
// (the model, 0 to 4) plus 8 times the effort (0 medium, 1 low, 2 high, 3 xhigh, 4 max, a long
// drifting corona).  Each way is the glow itself, widening and fading with no end; it sways, bends
// and breathes on a slow phase of its own.  The first points up, so two never lie flat like failed
fn wrays(v: vec2<f32>, cz: f32, small: bool, t: f32, seed: f32) -> f32 {
  let looks = floor(cz / 64.0) % 64.0; // above is the birth
  let n = 2.0 * (looks % 8.0);
  if (n < 0.5) { return 0.0; }
  let e = floor(looks / 8.0);
  var len = 9.0;
  if (abs(e - 1.0) < 0.5) { len = 5.5; }
  if (abs(e - 2.0) < 0.5) { len = 12.5; }
  if (abs(e - 3.0) < 0.5) { len = 16.0; }
  if (e > 3.5) { len = 22.0; }
  if (small) { len = len * 0.65; }
  let r = length(v);
  if (r > len * 4.5) { return 0.0; }
  let drift = select(1.0, 1.5, e > 3.5);
  let step = 6.28318 / n;
  // fewer ways have more room to lean in; past half a sector a way would be cut off
  let lean = drift * min(step / 0.785, 2.0);
  let ang = atan2(v.x, -v.y);
  let near = floor(ang / step);
  var sum = 0.0;
  // the two ways on either side of the pixel
  for (var j = 0; j < 2; j = j + 1) {
    let k = near + f32(j);
    let ph = seed * 2.1 + ((k + 2.0 * n) % n) * 2.4;
    // it curls like smoke, and denser puffs drift outwards along it
    let curl = 1.7 / max(r, 12.0) * smoothstep(3.0, 14.0, r) * sin(r * 0.1 - t * 0.4 + ph);
    let puff = 0.86 + 0.14 * sin(r * 0.15 - t * 0.5 + ph * 1.9);
    let da = ang - k * step - curl - lean * (0.05 * sin(ph * 3.1) + 0.06 * sin(t * 0.23 + ph) + 0.0065 * min(r, 26.0) * sin(t * 0.17 + ph * 1.7));
    let l = len * (1.0 + 0.28 * sin(t * 0.31 + ph * 1.3));
    let w = select(2.0, 1.1, small) + select(0.19, 0.14, small) * r;
    let perp = r * sin(da) / w;
    let lit = (0.85 + 0.15 * sin(t * 0.37 + ph * 0.9)) * select(1.0, 0.8, e > 3.5);
    sum = sum + exp(-perp * perp) * exp(-r / l) * smoothstep(0.0, 0.5, cos(da)) * lit * puff;
  }
  // it dies out to nothing before the cut above: dim light still shows on a dark screen
  return sum * smoothstep(0.0, 4.0, r) * (1.0 - smoothstep(len * 1.5, len * 4.5, r));
}


// the zap to the frame point c.xy, the row the agent turned to, when c.z holds 31 where a message has
// its slot: the same faint thread that ties two wisps, there at once and gone in half a second
fn wzap(pl: vec2<f32>, h: vec2<f32>, c: vec4<f32>, t: f32) -> f32 {
  let age = t - c.w;
  if (abs(c.z % 64.0 - 62.0) > 0.5 || age < 0.0 || age > 0.5) { return 0.0; }
  let dl = wthread(pl, c.xy - h).x;
  return exp(-dl * dl / 1.2) * 0.13 * smoothstep(0.0, 0.06, age) * (1.0 - smoothstep(0.2, 0.5, age));
}

// c: the frame point a wisp held at an edit is tied to (xy), when z is odd, else the dots of its message; the message (wmail)
// or the zap (wzap); the looks (wrays)
fn wisp(p: vec2<f32>, a: vec4<f32>, b: vec4<f32>, c: vec4<f32>, s: f32) -> vec3<f32> {
  let seed = wseed(a);
  let mood = wmood(b.w);
  if (mood < -0.5) { return vec3<f32>(0.0); }
  let rgb = wcol(b);
  let pk = i32(floor(b.w / 262144.0) % 8.0) - 1;
  let small = floor(b.w / 2097152.0) % 2.0 > 0.5;
  let sz = select(1.0, 1.55, small);
  let t = u.iTime;
  let motes = i32(-10000000.0 - b.y); // above 0 while it disperses, b.z the time since
  // b.z below -1 is a reaction, -1 minus its kind (1 flicker, 2 shiver, 3 lift, 4 settle), from b.x
  // below -8 it is a token's, -8 minus the time it came
  let written = b.z < -7.5 && motes < 1;
  let rk = select(max(floor(0.5 - b.z) - 1.0, 0.0), 0.0, written || motes > 0);
  let r = max(t - b.x, 0.0);
  var h = at(a, b, t, seed, mood);
  if (abs(rk - 2.0) < 0.5) { h.x = h.x + sin(r * 70.0) * 3.0 * exp(-r * 4.5); }
  if (abs(rk - 3.0) < 0.5) { h.y = h.y - 12.0 * sin(3.14159 * clamp(r / 1.4, 0.0, 1.0)); }
  let q = (p - h * s) / s;
  // the form: a change of mood wobbles it once; failed is flat
  let k = clamp((t - b.x) / 0.6, 0.0, 1.0);
  let wob = (1.0 - k) * sin(k * 18.0) * 0.35 * step(0.5, t - b.x) * select(1.0, 0.0, rk > 0.5);
  let d0 = length(q) * sz;
  var v = vec2<f32>(q.x * (1.0 + wob), q.y * (1.0 - wob));
  let flat = abs(mood - 4.0) < 0.5;
  if (flat) { v = vec2<f32>(q.x * 0.6, q.y * 1.8); }
  let d = length(v);
  var tail = vec3<f32>(0.0);
  for (var j = 1; j <= 6; j = j + 1) {
    let g = at(a, b, t - 0.05 * f32(j), seed, mood);
    let gd = distance(p, g * s) / s;
    tail = tail + rgb * exp(-gd * gd / 8.0) * 0.22 * (1.0 - f32(j) / 7.0) * smoothstep(1.0, 6.0, distance(g, h));
  }
  var fade = wfade(b, t);
  // it grows by each token that is in it, and shrinks by each mote that left
  if (c.z > 4095.5) {
    let tokens = select(max(f32(i32(c.x) % 4096), 1.0), 24.0, c.z % 2.0 > 0.5);
    fade = clamp((t - c.w - 1.6) / min(0.03 * tokens, 2.6), 0.0, 1.0);
  }
  if (motes > 0) { fade = 1.0 - clamp((t - b.z) / min(0.05 * f32(motes), 2.4), 0.0, 1.0); }
  var core = exp(-(d / 7.5) * (d / 7.5) * 4.0);
  let ask = mood > 1.5 && mood < 2.5;
  if (ask) { core = exp(-((d - 7.0) / 3.5) * ((d - 7.0) / 3.5)); }
  // two bodies: a session has a wide soft halo, a subagent is a tight bright point with hardly any;
  // the ring of one that asks and the flat form of one that failed stay as plain as they were
  let plain = ask || flat;
  let reach = select(select(17.0, 8.0, small), 12.0, plain);
  let halo = select(select(0.34, 0.08, small), 0.3, plain) / pow(1.0 + (d / reach) * (d / reach), 1.5);
  let point = select(1.5, 2.6, small && !plain);
  var faint = select(0.62, 0.45, small);
  if (plain) { faint = faint * 0.15; }
  if (abs(mood - 5.0) < 0.5) { faint = faint * 0.4; }
  var glow = 1.0 - exp(-(core * point + halo + wrays(v, c.z, small, t, seed) * faint));
  if (ask) { glow = glow * (0.65 + 0.35 * sin(t * 2.6 + seed)); }
  // paused (5): still, and a slow breath
  if (abs(mood - 5.0) < 0.5) { glow = glow * (0.45 + 0.4 * (0.5 + 0.5 * sin(t * 1.571 + seed))); }
  var col = rgb * glow + tail;
  if (abs(mood - 3.0) < 0.5 && t - b.x >= 0.0 && t - b.x < 0.9) {
    let r = 5.0 + 45.0 * (t - b.x);
    col = col + rgb * exp(-(d0 - r) * (d0 - r) / 8.0) * (1.0 - (t - b.x) / 0.9) * 0.6;
  }
  // a faint thread to the parent
  if (pk >= 0) {
    let pp = wisp_pos(pk, t);
    let dl = wthread(p / s - h, pp.xy - h).x;
    col = col + rgb * exp(-dl * dl / 1.2) * 0.22 * pp.z;
  }
  // the fishing line: a fine thread down to the line it changes, cast as the wisp comes near
  if (c.z % 2.0 > 0.5) {
    let ab = c.xy - h;
    let dl = wthread(p / s - h, ab).x;
    col = col + rgb * exp(-dl * dl / 0.6) * 0.4 * (1.0 - smoothstep(80.0, 260.0, length(ab)));
  }
  var rg = 1.0;
  if (abs(rk - 1.0) < 0.5) { rg = 1.0 + 0.8 * exp(-r * 6.0) * (0.5 + 0.5 * sin(r * 30.0)); }
  if (abs(rk - 3.0) < 0.5) { rg = 1.0 + 0.4 * (1.0 - clamp(r / 1.4, 0.0, 1.0)); }
  if (abs(rk - 4.0) < 0.5) { rg = 1.0 - 0.3 * smoothstep(0.0, 5.0, r); }
  // a candle's flicker at each token, no two alike, and plain again a second after the last
  if (written) {
    let came = -8.0 - b.z;
    let g = max(t - came, 0.0);
    rg = 0.84 + (0.3 + 0.4 * fract(came * 7.13)) * exp(-g * 9.0) + 0.16 * smoothstep(0.3, 1.2, g);
  }
  col = col + rgb * wzap(p / s - h, h, c, t);
  // outside the fade: the report of a subagent that fades out is still seen whole
  col = col * fade * rg + wmail(p / s - h, h, rgb, c, t);
  if (motes > 0) { col = col + rgb * wspent(p / s - h, motes, t - b.z); }
  return col;
}

fn layer_wisp(p: vec2<f32>, base: vec4<f32>) -> vec4<f32> {
  let s = max(u.iResolution.z, 1.0);
  var rgb = base.rgb;
  var off = vec2<f32>(0.0);
  var lit = vec3<f32>(0.0);\n")

(defun neomoon-presence--wisp-small-p (w)
  "Non-nil when wisp W is a subagent's."
  (not (equal (plist-get w :id) (plist-get w :role))))

(defun neomoon-presence--wisp-rgb (w)
  "Wisp W's colour as three floats: its role's, a subagent's lighter.
Asking, done and failed take a third of their mood's colour."
  (let ((rgb (neomoon-fx-rgb (neomoon-role-colour (plist-get w :role)))) (mood (plist-get w :mood)))
    (cl-flet ((mix (to f) (setq rgb (cl-map 'vector (lambda (x y) (+ x (* f (- y x)))) rgb to))))
      (when (memq mood '(2 3 4)) (mix (neomoon-fx-rgb (nth mood neomoon-presence--wisp-moods)) 0.33))
      (when (neomoon-presence--wisp-small-p w) (mix [1.0 1.0 1.0] 0.35)))
    rgb))

(defconst neomoon-presence--wisp-models '("haiku" "sonnet" "opus" "fable")
  "The model families, smallest first: a wisp has twice its place in ways of light.")
(defconst neomoon-presence--wisp-efforts '("medium" "low" "high" "xhigh" "max")
  "The efforts, as the shader numbers them.  Any other is medium.")

(defun neomoon-presence--wisp-model-effort (w)
  "The model and effort of wisp W as (MODEL . EFFORT), nil where not known.
A session's are its document's.  A subagent's model is the one its replies
name; before the first, or in an older document, the one of its resume
record, else of the call that started it."
  (let* ((role (plist-get w :role)) (key (concat "session/" role)))
    (if (not (neomoon-presence--wisp-small-p w))
        (cons (neomoon-get key 'session 'model) (neomoon-get key 'session 'effort))
      (let* ((id (substring (plist-get w :id) (1+ (length role))))
             (a (cl-find id (neomoon-get key 'agents) :key (lambda (a) (alist-get 'id a)) :test #'equal)))
        (cons (or (alist-get 'model a)
                  (alist-get 'model (alist-get 'resume (neomoon-board-detail-find (downcase (concat "agent-" id))
                                                                                  (neomoon-board-detail-tasks))))
                  (alist-get 'model (alist-get 'input (cl-find (alist-get 'parent_block a) (neomoon-get key 'blocks)
                                                               :key (lambda (b) (alist-get 'id b)) :test #'equal))))
              (alist-get 'effort a))))))

(defun neomoon-presence--wisp-looks (w)
  "Wisp W's model and effort as the shader reads them.
Half the number of its rays (0 for a model not known) plus 8 times the place
of its effort in `neomoon-presence--wisp-efforts' (0, medium, when not known)."
  (pcase-let* ((`(,model . ,effort) (neomoon-presence--wisp-model-effort w))
               (family (and (stringp model)
                            (cl-position-if (lambda (f) (string-match-p f model)) neomoon-presence--wisp-models))))
    (+ (if family (1+ family) 0)
       (* 8 (or (cl-position effort neomoon-presence--wisp-efforts :test #'equal) 0)))))

(defun neomoon-presence--wisp-pack (w)
  "Wisp W's colour, mood, parent slot and size as one integer float.
Three 5-bit channels, the mood plus one (3 bits; mood 6 plays), the parent's
slot plus one or 0 (3 bits), one bit each for a subagent, an amble and a
roam: below 2^24, exact in f32."
  (let ((parent (and (memq 'tether neomoon-presence-wisp-family)
                     (plist-get (neomoon-presence--wisp-find (plist-get w :parent)) :slot)))
        (rgb (neomoon-presence--wisp-rgb w)))
    (float (+ (cl-loop for ch below 3 for scale = 1 then (* scale 32)
                       sum (* scale (round (* 31 (aref rgb ch)))))
              (* 32768 (1+ (if (plist-get w :play) 6 (plist-get w :mood))))
              (* 262144 (if parent (1+ parent) 0))
              (if (neomoon-presence--wisp-small-p w) 2097152 0)
              (if (plist-get w :amble) 4194304 0)
              (if (plist-get w :roam) 8388608 0)))))

(defun neomoon-presence--wisp-phase (id)
  "A phase of 0 to 0.49 from a hash of the wisp ID: its own seed in the shader."
  (* 0.49 (/ (string-to-number (substring (secure-hash 'md5 id) 0 6) 16) 16777215.0)))

(defun neomoon-presence--wisp-clock ()
  "Seconds the clock of the wisps' drift is ahead of the shader's.
It is the wall clock, so a new shader does not move them, within 2000 pi:
every rate of the drift is a multiple of 0.001, so there it comes round."
  (if neomoon-fx--origin (mod neomoon-fx--origin (* 2000 float-pi)) 0.0))

(defun neomoon-presence--wisp-switches ()
  "The switches of the wisp layer as its one uniform `wk'.
The lens (0 or 1), the lantern's strength (0 when off), the flight's
speed, and 1 + `neomoon-presence--wisp-clock', negative without the edge
excursion."
  (vector (if neomoon-presence-lens 1 0)
          (if neomoon-presence-lantern (float (max 0.0 (min 1.5 neomoon-presence-lantern-strength))) 0)
          (float (max 0.1 neomoon-presence-flight-speed))
          (* (if neomoon-presence-edge-excursion 1 -1) (1+ (neomoon-presence--wisp-clock)))))

(defun neomoon-presence--mail-look ()
  "How the dots of a message look, as the uniform `wd'.
Their size, how much they bunch, the dots in a clump and their spread."
  (vector (float (max 0.1 (min 10 neomoon-presence-mail-dot-size)))
          (float (max 0 (min 3 neomoon-presence-mail-clump)))
          (float (max 2 (min 64 neomoon-presence-mail-clump-tokens)))
          (float (max 0 (min 200 neomoon-presence-mail-spread)))))

(defun neomoon-presence--wisp-uniforms ()
  "The uniforms of every slot, or `:idle' with no wisp out."
  (if (null neomoon-presence--wisps) :idle
    (cl-loop for i below neomoon-presence-wisp-slots
             for w = (cl-find i neomoon-presence--wisps :key (lambda (w) (plist-get w :slot)))
             append (and (= i 0) (cl-list* (cons 'wk (neomoon-presence--wisp-switches)) (cons 'wd (neomoon-presence--mail-look))
                                         (append (and neomoon-presence-game (funcall (plist-get neomoon-presence-game :uniforms)))
                                                 (and (neomoon-presence--ember-room-p) (neomoon-presence--ember-values)))))
             append (list (cons (intern (format "wa%d" i))
                                (if w (let ((ph (neomoon-presence--wisp-phase (plist-get w :id))))
                                        (vector (+ ph (floor (car (plist-get w :from)))) (cdr (plist-get w :from))
                                                (+ ph (floor (car (plist-get w :to)))) (cdr (plist-get w :to))))
                                  [0 0 0 0]))
                          (cons (intern (format "wb%d" i))
                                (if w (vector (neomoon-fx-time (plist-get w :hop))
                                              (if (and (plist-get w :fade) (plist-get w :spent)) (- -1e7 (plist-get w :spent))
                                                (neomoon-fx-time (plist-get w :born)))
                                              (neomoon-presence--react-uniform w)
                                              (neomoon-presence--wisp-pack w))
                                  [0 0 0 0]))
                          ;; the point a wisp held at an edit is tied to, the message this slot draws, else its zap, and its looks
                          (cons (intern (format "wc%d" i))
                                (let* ((id (and w (not (plist-get w :fade)) (plist-get w :id)))
                                       (line (and id (nth 5 (assoc id neomoon-presence--edit-held))))
                                       (mail (if w (neomoon-presence--mail-uniform w) '(0 0 0 0)))
                                       (mail (if (and w (not line) (eql 0 (car mail))) (neomoon-presence--zap-uniform w) mail)))
                                  (vector (if line (car line) (nth 2 mail)) (if line (cdr line) (nth 3 mail))
                                          (+ (if line 1 0) (* 2 (car mail)) (if w (* 64 (neomoon-presence--wisp-looks w)) 0))
                                          (nth 1 mail))))))))

(defconst neomoon-presence--wisp-pos-wgsl
  (concat "fn wisp_pos(k: i32, t: f32) -> vec3<f32> {\n  var r = vec3<f32>(0.0);\n"
          (mapconcat (lambda (i)
                       (format "  if (k == %1$d) { let b = u_wb%1$d(); r = vec3<f32>(at(u_wa%1$d(), b, t, wseed(u_wa%1$d()), wmood(b.w)), step(-0.5, wmood(b.w))); }\n" i))
                     (number-sequence 0 (1- neomoon-presence-wisp-slots)) "")
          "  return r;\n}\n"
          "fn wisp_ink(k: i32) -> vec3<f32> {\n  var r = vec3<f32>(0.0);\n"
          (mapconcat (lambda (i) (format "  if (k == %1$d) { r = wcol(u_wb%1$d()); }\n" i))
                     (number-sequence 0 (1- neomoon-presence-wisp-slots)) "")
          "  return r;\n}\n")
  "WGSL: slot K's place at T and whether it is lit (z), and its colour.")

(defun neomoon-presence--wisp-layer (embers)
  "WGSL: the layer of the wisps, with EMBERS that of theirs."
  (concat neomoon-presence--wisp-pos-wgsl (if embers neomoon-presence--ember-wgsl "") neomoon-presence--wisp-wgsl
          (mapconcat (lambda (i) (format "  { let l = wisp_lamp(p, u_wa%1$d(), u_wb%1$d(), s); off = off + l.xy; lit = lit + wcol(u_wb%1$d()) * l.z; }\n" i))
                     (number-sequence 0 (1- neomoon-presence-wisp-slots)) "")
          ;; the text under the lenses, sampled again, then lit
          "  if (dot(off, off) > 0.01) { rgb = textureSampleLevel(iChannel0, iChannel0Sampler, (p + off) / u.iResolution.xy, 0.0).rgb; }\n"
          "  rgb = rgb + rgb * lit;\n"
          (mapconcat (lambda (i) (format "  rgb = rgb + wisp(p, u_wa%1$d(), u_wb%1$d(), u_wc%1$d(), s)%s;\n" i
                                         (if embers (format " + embers(p, u_wa%1$d(), u_wb%1$d(), %1$d.0, s)" i) "")))
                     (number-sequence 0 (1- neomoon-presence-wisp-slots)) "")
          "  return vec4<f32>(rgb, base.a);\n}\n"))

(neomoon-deffx wisp
  :layer (lambda ()
           (concat (or (plist-get neomoon-presence-game :wgsl) "fn wplay(t: f32) -> vec2<f32> { return vec2<f32>(0.0); }\n")
                   (neomoon-presence--wisp-layer (neomoon-presence--ember-room-p))))
  :uniforms #'neomoon-presence--wisp-uniforms)

(defun neomoon-presence--wisp-at (x y)
  "The wisp drawn within reach of the frame pixel X, Y, or nil."
  (cl-find-if (lambda (w) (and (not (plist-get w :fade)) (not neomoon-presence--wisp-dozed)
                               (let ((at (neomoon-presence--wisp-drawn-at w)))
                                 (< (neomoon-presence--wisp-dist2 x y (car at) (cdr at)) (* neomoon-presence--wisp-reach neomoon-presence--wisp-reach)))))
              neomoon-presence--wisps))

(defun neomoon-presence--wisp-dist2 (x1 y1 x2 y2) (+ (expt (- x1 x2) 2) (expt (- y1 y2) 2)))

(defun neomoon-presence--wisp-under-pointer ()
  "The wisp under the mouse pointer, or nil."
  (let ((pos (mouse-pixel-position)))
    (and (cadr pos) (neomoon-presence--wisp-at (cadr pos) (cddr pos)))))

(defun neomoon-presence--wisp-asking-under-pointer ()
  "The wisp under the mouse pointer when it is asking, else nil."
  (let ((w (neomoon-presence--wisp-under-pointer))) (and w (eql (plist-get w :mood) 2) w)))

(defun neomoon-presence--wisp-clamp (pos &optional slack)
  "POS (X . Y) held inside the selected frame, or SLACK frames beyond it."
  (let ((w (frame-pixel-width)) (h (frame-pixel-height)) (k (or slack 0)))
    (cons (round (max (- (* k w)) (min (car pos) (* (1+ k) w))))
          (round (max (- (* k h)) (min (cdr pos) (* (1+ k) h)))))))

(defun neomoon-presence--wisp-velocity (samples)
  "Pointer speed (VX . VY) from SAMPLES, newest first: (TIME X . Y).
Only the last 0.15 s count, so a pause before the release throws nothing."
  (let* ((new (car samples))
         (old (car (last (seq-take-while (lambda (s) (< (- (car new) (car s)) 0.15))
                                         samples))))
         (dt (and new old (- (car new) (car old)))))
    (if (and dt (> dt 0.0))
        (cons (/ (- (cadr new) (cadr old)) dt) (/ (- (cddr new) (cddr old)) dt))
      '(0.0 . 0.0))))

(defun neomoon-presence--wisp-rate (id)
  "How fast wisp ID nears its place, per second, as the shader has it."
  (* (+ 1.5 (* 0.15 8 (neomoon-presence--wisp-phase id))) (max 0.1 neomoon-presence-flight-speed)))

(defun neomoon-presence--wisp-flight-left (w)
  "Seconds until wisp W is within 24 pixels of its place, 0 when it is."
  (let* ((k (neomoon-presence--wisp-rate (plist-get w :id))) (gone (max 0.0 (- (float-time) (plist-get w :hop))))
         (from (plist-get w :from)) (to (plist-get w :to))
         (far (sqrt (neomoon-presence--wisp-dist2 (car from) (cdr from) (car to) (cdr to)))))
    (cl-loop for s from gone by 0.1
             when (<= (* far (+ 1.0 (* k s)) (exp (- (* k s)))) 24) return (- s gone))))

(defun neomoon-presence--wisp-pos (id from to mood amble t0 now &optional roam)
  "Where the shader draws wisp ID at shader time NOW: the Lisp twin of `at'.
It hopped at T0 from FROM to TO (X . Y) in MOOD, ambling or not, roaming
from home with ROAM."
  (let* ((seed (* 8 (neomoon-presence--wisp-phase id))) (ph (* seed 3.7))
         (s (max (- now t0) 0.0)) (k (neomoon-presence--wisp-rate id))
         (y (if amble (let ((x (min 1.0 (/ s 2.4)))) (* x x (- 3 (* 2 x))))
              (- 1.0 (* (+ 1.0 (* k s)) (exp (- (* k s)))))))
         (dx (- (car to) (car from))) (dy (- (cdr to) (cdr from)))
         (arc (+ (* (sin (* float-pi y)) (+ (* 0.15 (- seed 2.0)) 0.04))
                 (* 0.16 y (- 1.0 y) (sin (+ (* s 7.0) ph)))))
         (o (neomoon-presence--wisp-bob mood ph now t0 roam)))
    (cons (+ (car from) (* y dx) (* (- dy) arc) (car o))
          (+ (cdr from) (* y dy) (* dx arc) (cdr o)))))

(defun neomoon-presence--wisp-bob (mood ph now t0 &optional roam)
  "The offset (X . Y) the shader adds in MOOD at shader time NOW, hopped at T0.
With ROAM also the slow wander over the frame of a wisp at home."
  (let ((o (neomoon-presence--wisp-drift mood ph now t0)) (now (+ now (neomoon-presence--wisp-clock))))
    (if (or (not roam) (eql mood 5)) o
      (let* ((in (if neomoon-presence-edge-excursion 1.0 0.8)) ; without the excursion the path stays inside
             (fw (* in (frame-pixel-width (neomoon-presence--wisp-frame)))) (fh (* in (frame-pixel-height (neomoon-presence--wisp-frame)))))
        (cons (+ (car o) (* fw (+ (* 0.22 (sin (+ (* now 0.07) ph))) (* 0.12 (sin (+ (* now 0.031) (* ph 2.1))))
                                  (* 0.2 (sin (+ (* now 0.017) (* ph 3.1)))))))
              (+ (cdr o) (* fh (+ (* 0.2 (cos (+ (* now 0.053) (* ph 1.3)))) (* 0.1 (sin (+ (* now 0.023) (* ph 0.7))))
                                  (* 0.22 (sin (+ (* now 0.013) (* ph 1.9))))))))))))

(defun neomoon-presence--wisp-drift (mood ph now t0)
  "The small motion of MOOD at shader time NOW, hopped at T0: swarm, circle or bob."
  (let ((d (+ now (neomoon-presence--wisp-clock))))
    (cond ((eql mood 5) '(0.0 . 0.0))
          ((eql mood 1) (cons (* 20 (cos (+ (* d 1.6) ph))) (* 14 (sin (+ (* d 1.6) ph)))))
          ((eql mood 2) (cons 0.0 (* (sin (+ (* d 2.6) ph)) (+ 3.0 (* 5.0 (max 0.0 (min 1.0 (/ (- now t0) 180.0))))))))
          (t (cons (+ (* 30 (sin (+ (* d 0.37) ph))) (* 16 (sin (+ (* d 0.52) (* ph 1.7)))))
                   (+ (* 20 (cos (+ (* d 0.29) (* ph 2.3)))) (* 10 (sin (+ (* d 0.47) ph)))))))))

(defun neomoon-presence--wisp-drawn-at (w)
  "The place wisp W is drawn at now."
  (if (plist-get w :play) (funcall (plist-get neomoon-presence-game :place) w)
    (neomoon-presence--wisp-pos (plist-get w :id) (plist-get w :from) (plist-get w :to) (plist-get w :mood)
                                (plist-get w :amble) (neomoon-fx-time (plist-get w :hop)) (neomoon-fx-time (float-time))
                                (plist-get w :roam))))

(defun neomoon-presence--wisp-hop-from (w mood &optional roam)
  "Where wisp W should hop from so that its drawn place does not jump.
That is the place it is drawn at now, less the bob MOOD (roaming with
ROAM, else as W does) adds from now on."
  (let* ((id (plist-get w :id)) (tn (neomoon-fx-time (float-time)))
         (here (neomoon-presence--wisp-drawn-at w))
         (bob (neomoon-presence--wisp-bob mood (* 3.7 8 (neomoon-presence--wisp-phase id)) tn tn
                                          (if (eq roam 'keep) (plist-get w :roam) roam))))
    (cons (round (- (car here) (car bob))) (round (- (cdr here) (cdr bob))))))

(defun neomoon-presence--wisp-hold (w pos &optional to)
  "Put wisp W at POS at once, or send it from POS to TO on the shader's clock."
  (when (plist-get w :play) (plist-put w :play nil) (funcall (plist-get neomoon-presence-game :drop)))
  (plist-put w :from pos)
  (plist-put w :to (or to pos))
  (plist-put w :hop (float-time))
  (plist-put w :amble nil)
  (neomoon-presence--wisp-show))

(defconst neomoon-presence--wisp-inset 90 "Pixels inside an edge where a returning wisp settles.")

(defun neomoon-presence--wisp-mosey (id from n)
  "Let wisp ID, resting at FROM off screen, amble back in: N hops to go.
Each hop is a third of the way to a point inside the nearest edge, with a
sideways wander.  It stops if the wisp was moved meanwhile.  Reduced
motion brings it straight in."
  (let* ((w (neomoon-presence--wisp-find id))
         (fw (frame-pixel-width)) (fh (frame-pixel-height)) (i neomoon-presence--wisp-inset)
         (goal (cons (max i (min (car from) (- fw i))) (max i (min (cdr from) (- fh i))))))
    (when (and w (equal (plist-get w :to) from) (not (equal from goal)))
      (let* ((n (if neomoon-reduced-motion 1 n))
             (dx (/ (- (car goal) (car from)) n)) (dy (/ (- (cdr goal) (cdr from)) n))
             (wander (if (> n 1) (- (random 81) 40) 0))
             (to (if (= n 1) goal
                   (cons (+ (car from) dx (round (* wander (/ (float dy) (max 1 (abs dy))))))
                         (+ (cdr from) dy (round (* wander (/ (float dx) (max 1 (abs dx))))))))))
        (setf (alist-get id neomoon-presence--wisp-put nil nil #'equal) to)
        (neomoon-presence--wisp-hold w from to)
        (plist-put w :amble (not neomoon-reduced-motion))
        (when (> n 1)
          (neomoon-defer (lambda () (neomoon-presence--wisp-mosey id to (1- n))) 2.6
                         (list 'neomoon-presence-mosey id)))))))

(defun neomoon-presence--wisp-rest (id at)
  "Once wisp ID has come to rest at AT off the frame, send it back in."
  (let ((w (neomoon-presence--wisp-clamp at)))
    (unless (equal w at)
      (neomoon-defer (lambda () (neomoon-presence--wisp-mosey id at 3))
                     (+ 0.8 (/ (+ 1000 (random 2000)) 1000.0))
                     (list 'neomoon-presence-mosey id)))))


;;;; Recipes and the persona
;; A recipe holds a resting wisp in a mood and place for a while; a real ask or
;; failure always wins.  The persona asks the wisp-chat service for one.

(defconst neomoon-presence-recipe-presets
  '((:name "calm" :doc "Drifts as usual." :mood 0)
    (:name "busy" :doc "Circles as if at work." :mood 1)
    (:name "watchful" :doc "Waits near the compose box." :mood 2 :spot compose)
    (:name "sleepy" :doc "Rests in the bottom left corner." :mood 0 :spot bl)
    (:name "perched" :doc "Rests in the top right corner." :mood 0 :spot tr)
    (:name "lookout" :doc "Bobs in the top left corner." :mood 2 :spot tl)
    (:name "curious" :doc "Circles by the pointer." :mood 1 :spot pointer))
  "The shipped recipes.")

(defvar neomoon-presence--persona-active nil
  "Recipes in force, an alist of ID to (RECIPE . UNTIL).")
(defvar neomoon-presence--persona-calls nil "Times of recent asks, newest first.")
(defvar neomoon-presence--persona-history nil
  "Picks, newest first, as (TIME ID NAME REASON).")
(defvar neomoon-presence--persona-sub nil "The subscription of the app.")

(defun neomoon-presence-recipe-check (r)
  "R as a recipe plist when it is valid, else nil.
Unknown keys, a mood outside 0 to 2 or an unknown spot fail it."
  (and (listp r) (zerop (% (length r) 2))
       (cl-loop for (k) on r by #'cddr always (memq k '(:name :doc :mood :spot)))
       (memq (plist-get r :mood) '(0 1 2))
       (memq (plist-get r :spot) '(nil tl tr bl br pointer compose))
       (let ((n (plist-get r :name))) (and (stringp n) (<= 1 (length n) 40)))
       r))

(defun neomoon-presence-recipe-get (name)
  "The valid recipe called NAME, a host's before a shipped one, or nil."
  (cl-some (lambda (r) (and (equal (plist-get r :name) name) (neomoon-presence-recipe-check r)))
           (append neomoon-presence-recipes neomoon-presence-recipe-presets)))

(defun neomoon-presence--persona-place (spot)
  "The frame pixel (X . Y) of SPOT, or nil for none."
  (when spot
    (let* ((foot (neomoon-region-foot)) (win (or (and (eq spot 'compose) foot) (neomoon-region-window 'main)))
           (e (if win (window-inside-pixel-edges win)
                (list 0 0 (frame-pixel-width) (frame-pixel-height))))
           (pos (mouse-pixel-position)))
      (pcase spot
        ('tl (cons (+ (nth 0 e) 60) (+ (nth 1 e) 50)))
        ('tr (cons (- (nth 2 e) 60) (+ (nth 1 e) 50)))
        ('bl (cons (+ (nth 0 e) 60) (- (nth 3 e) 50)))
        ('br (cons (- (nth 2 e) 60) (- (nth 3 e) 50)))
        ('compose (cons (+ (nth 0 e) 60)   ; the foot's middle; in the chat the box is at the end
                        (if foot (/ (+ (nth 1 e) (nth 3 e)) 2) (- (nth 3 e) 50))))
        ('pointer (and (numberp (cadr pos)) (cons (cadr pos) (cddr pos))))))))

(defun neomoon-presence--persona-shape (id mood spot)
  "The recipe in force for the resting wisp ID, as (MOOD . SPOT).
A wisp that is not at rest, or has no recipe, keeps MOOD and SPOT."
  (when-let* (((and neomoon-presence-whimsy (eql mood 0)))
              (cell (cdr (assoc id neomoon-presence--persona-active)))
              ((> (cdr cell) (float-time))))
    (cons (plist-get (car cell) :mood)
          (or (neomoon-presence--persona-place (plist-get (car cell) :spot)) spot))))

(defun neomoon-presence-persona-run (id recipe &optional seconds reason)
  "Hold the wisp ID to RECIPE for SECONDS (default 120, 20 to 600).
REASON is noted in the history.  Return RECIPE, or nil when it is invalid."
  (when (neomoon-presence-recipe-check recipe)
    (let ((secs (min 600 (max 20 (or seconds 120)))))
      (setf (alist-get id neomoon-presence--persona-active nil nil #'equal)
            (cons recipe (+ (float-time) secs)))
      (push (list (float-time) id (plist-get recipe :name) (or reason ""))
            neomoon-presence--persona-history)
      (setq neomoon-presence--persona-history (seq-take neomoon-presence--persona-history 10))
      (neomoon-defer #'neomoon-presence-wisp-refresh (+ secs 0.1) (list 'neomoon-presence-persona id))
      (neomoon-presence-wisp-refresh)
      recipe)))

(defun neomoon-presence-persona-validate (text)
  "The recipe the reply TEXT asks for as (RECIPE SECONDS REASON), or nil.
TEXT is one JSON object with a \"preset\" or a \"recipe\", at most
\"seconds\" 20 to 600 and a \"reason\" of 120 characters; else nil."
  (condition-case nil
      (let* ((obj (json-parse-string (string-trim (replace-regexp-in-string "```[a-z]*" "" text))
                                     :object-type 'plist))
             (secs (plist-get obj :seconds)) (why (plist-get obj :reason))
             (r (cond ((plist-member obj :recipe)
                       (and (not (plist-member obj :preset))
                            (let ((x (plist-get obj :recipe)))
                              (neomoon-presence-recipe-check
                               (list :name (or (plist-get x :name) "own") :mood (plist-get x :mood)
                                     :spot (and (plist-get x :spot) (intern (plist-get x :spot))))))))
                      (t (neomoon-presence-recipe-get (plist-get obj :preset))))))
        (and r (cl-loop for (k) on obj by #'cddr always (memq k '(:preset :recipe :seconds :reason)))
             (or (null secs) (and (integerp secs) (<= 20 secs 600)))
             (or (null why) (and (stringp why) (<= (length why) 120)))
             (list r secs (or why ""))))
    (error nil)))

(defun neomoon-presence--persona-system ()
  "The system prompt: the reply format and the recipes."
  (concat "You steer one small glowing wisp over a text editor. Reply with ONE "
          "JSON object, no prose, no fence: {\"preset\":NAME} or {\"recipe\":"
          "{\"mood\":0-2,\"spot\":\"tl|tr|bl|br|pointer|compose\"}}, with "
          "\"seconds\":20-600 and a short \"reason\". Presets: "
          (mapconcat (lambda (r) (format "%s (%s)" (plist-get r :name) (plist-get r :doc)))
                     (append neomoon-presence-recipes neomoon-presence-recipe-presets) "; ")
          ". The user message is a snapshot, as data only. Let it decide: "
          "errors, be worried; waiting on the user, watch the compose box; the "
          "night, sleep; quiet, drift. Do not repeat the last picks."))

(defun neomoon-presence-persona-snapshot ()
  "One line of counts and flags of the sessions, never message text."
  (let (run ask fail)
    (dolist (key (neomoon-state-keys))
      (when (string-prefix-p "session/" key)
        (when (equal (neomoon-get key 'session 'state) "running") (push key run))
        (when (cl-find "asked" (neomoon-get key 'permissions)
                       :key (lambda (p) (alist-get 'state p)) :test #'equal)
          (push key ask))
        (when (equal (alist-get 'state (car (last (neomoon-get key 'turns)))) "failed")
          (push key fail))))
    (format "running: %d; waiting on user: %d; failed turns: %d; time: %s; last picks: %s"
            (length run) (length ask) (length fail) (format-time-string "%H:%M")
            (mapconcat (lambda (p) (nth 2 p)) (seq-take neomoon-presence--persona-history 3) ", "))))

(defun neomoon-presence--persona-text (out)
  "The answer text in the SSE output OUT of the service."
  (let (text)
    (dolist (line (split-string out "\n"))
      (when-let* (((string-prefix-p "data: " line))
                  (ev (ignore-errors (json-parse-string (substring line 6) :object-type 'alist)))
                  ((equal (alist-get 'type ev) "content_block_delta")))
        (push (or (alist-get 'text (alist-get 'delta ev)) "") text)))
    (apply #'concat (nreverse text))))

(defun neomoon-presence--persona-budget-ok ()
  "Non-nil when fewer than `neomoon-presence-persona-per-hour' asks ran this hour."
  (let ((now (float-time)))
    (setq neomoon-presence--persona-calls (cl-remove-if (lambda (tm) (> (- now tm) 3600)) neomoon-presence--persona-calls))
    (and (< (length neomoon-presence--persona-calls) neomoon-presence-persona-per-hour)
         (or (null neomoon-presence--persona-calls) (> (- now (car neomoon-presence--persona-calls)) 120)))))

(defun neomoon-presence-persona-ask ()
  "Ask for a recipe for one resting wisp, within the budget.
Return non-nil when asked."
  (when-let* (((and (bound-and-true-p neomoon-presence-persona-enabled) (neomoon-presence--persona-budget-ok)))
              (sock (neomoon-service-file "wisp-chat/socket"))
              ((file-exists-p sock))
              (cands (cl-remove-if (lambda (w) (or (plist-get w :fade) (not (eql 0 (plist-get w :mood)))
                                                   (> (or (cddr (assoc (plist-get w :id) neomoon-presence--persona-active)) 0) (float-time))))
                                   (bound-and-true-p neomoon-presence--wisps)))
              ((consp cands))
              (id (plist-get (nth (random (length cands)) cands) :id)))
    (push (float-time) neomoon-presence--persona-calls)
    (let ((body (make-temp-file "wisp-persona" nil ".json")))
      (neomoon-file-write body (json-serialize `((id . "wisp-persona") (system . ,(neomoon-presence--persona-system))
                                                 (text . ,(format "Situation: %s. Choose a behaviour."
                                                                  (neomoon-presence-persona-snapshot)))))
                         #o600)
      (neomoon-proc-run (list "curl" "-sN" "--max-time" "60" "--unix-socket" sock
                         "--data-binary" (concat "@" body) "http://wisp-chat/chat")
                   (lambda (code out)
                     (ignore-errors (delete-file body))
                     (when-let* (((eql code 0))
                                 (v (neomoon-presence-persona-validate (neomoon-presence--persona-text out))))
                       (neomoon-presence-persona-run id (nth 0 v) (nth 1 v) (nth 2 v))))
                   70)
      t)))

(defun neomoon-presence--persona-event (paths)
  "A session changed in PATHS: maybe ask for a pick."
  (when (cl-some (lambda (p) (and (string-prefix-p "session/" (car p)) (not (neomoon-presence--stream-p p)))) paths)
    (neomoon-presence-persona-ask)))

;;;; Moments
;; One-shot marks found in a state flush; there is no timer.

(defconst neomoon-presence-moments-kinds
  '((send glow accent 0.5 0.25)
    (agent-done pulse done 1.0 0.35)
    (landing pulse done 1.4 0.45)
    (ci-green glow done 0.9 0.35)
    (alert pulse bad 1.2 0.4))
  "Each moment: (NAME MARK COLOUR SECONDS STRENGTH).")

(defconst neomoon-presence--moments-green '("landed" "released")
  "Gate states of the trains data that mean the gate passed.")
(defvar neomoon-presence--moments-seen (make-hash-table :test #'equal) "What each watched value was last flush.")
(defvar neomoon-presence--moments-sub nil "The subscription of the app.")

(defun neomoon-presence--moments-edge ()
  "The top edge of the main region as a frame rect, or nil."
  (when-let* ((win (neomoon-region-window 'main)))
    (let ((e (window-inside-pixel-edges win)))
      (list (nth 0 e) (nth 1 e) (- (nth 2 e) (nth 0 e)) 4))))

(defun neomoon-presence-moments-fire (name &optional role)
  "Draw the moment NAME, on ROLE's transcript head when it is on screen."
  (pcase-let ((`(,_ ,mark ,color ,secs ,strength) (assq name neomoon-presence-moments-kinds))
              (buf (and role (get-buffer (format "*nm:transcript %s*" role)))))
    (unless neomoon-reduced-motion
      (neomoon-fx-mark (list 'moment name) mark
                  (if (and buf (get-buffer-window buf t)) (list buf "head" 'node) #'neomoon-presence--moments-edge)
                  (neomoon-fx-rgb color) :duration secs :strength strength :restart t))))

(defun neomoon-presence--moments-grew (key value)
  "Non-nil when the number VALUE under KEY is above the last one seen."
  (prog1 (let ((old (gethash key neomoon-presence--moments-seen))) (and old (> value old)))
    (puthash key value neomoon-presence--moments-seen)))

(defun neomoon-presence--moments-running (key)
  "The ids of the running subagents of the session document KEY."
  (cl-loop for a in (neomoon-get key 'agents)
           when (equal (alist-get 'state a) "running") collect (alist-get 'id a)))

(defun neomoon-presence--moments-session (key)
  "Look at the session document KEY for a send or an agent that finished."
  (let* ((role (substring key 8)) (now (neomoon-presence--moments-running key))
         (was (gethash (list 'agents key) neomoon-presence--moments-seen 'none)))
    (puthash (list 'agents key) now neomoon-presence--moments-seen)
    (when (neomoon-presence--moments-grew (list 'turns key) (length (neomoon-get key 'turns)))
      (neomoon-presence-moments-fire 'send role))
    (when (and (listp was) (cl-set-difference was now :test #'equal))
      (neomoon-presence-moments-fire 'agent-done role))))

(defun neomoon-presence--moments-green-count ()
  "How many gates of \"trains\" are green."
  (cl-count-if (lambda (g) (member (alist-get 'state g) neomoon-presence--moments-green)) (neomoon-get "trains" 'gates)))

(defun neomoon-presence--moments-closed-count ()
  "How many entries of the tracker are closed."
  (cl-count-if (lambda (e) (alist-get 'closed (cdr e))) (neomoon-get "tracker" 'tracker)))

(defun neomoon-presence--moments-event (paths)
  "The documents of PATHS changed: fire the moments they hold."
  (dolist (key (delete-dups (mapcar #'car (seq-remove #'neomoon-presence--stream-p paths))))
    (cond ((string-prefix-p "session/" key) (neomoon-presence--moments-session key))
          ((equal key "tracker")
           (when (neomoon-presence--moments-grew key (neomoon-presence--moments-closed-count))
             (neomoon-presence-moments-fire 'landing)
             (neomoon-presence--react-resting 'lift)))
          ((equal key "trains")
           (when (neomoon-presence--moments-grew key (neomoon-presence--moments-green-count)) (neomoon-presence-moments-fire 'ci-green))))))

(defun neomoon-presence--moments-alert (_record)
  "A new error signature: the alert moment."
  (neomoon-presence-moments-fire 'alert))

(defun neomoon-presence-moments-start ()
  "Follow the documents; learn their present values first."
  (unless neomoon-presence--moments-sub
    (clrhash neomoon-presence--moments-seen)
    (dolist (key (neomoon-state-keys))
      (cond ((string-prefix-p "session/" key)
             (puthash (list 'turns key) (length (neomoon-get key 'turns)) neomoon-presence--moments-seen)
             (puthash (list 'agents key) (neomoon-presence--moments-running key) neomoon-presence--moments-seen))
            ((equal key "tracker") (puthash key (neomoon-presence--moments-closed-count) neomoon-presence--moments-seen))
            ((equal key "trains") (puthash key (neomoon-presence--moments-green-count) neomoon-presence--moments-seen))))
    (setq neomoon-presence--moments-sub (neomoon-subscribe nil #'neomoon-presence--moments-event))))


;;;; Mark kinds
;; The one-shot marks of the wisps, drawn by the marks layer on the GPU clock
;; (`neomoon-fx-defkind'): each sets k, the light at a pixel of its rect.

;; ink: light that is strongest at the right end, the newest text, and drains away
(neomoon-fx-defkind 'ink "    let g = q.x / size.x;
    k = select(0.0, (1.0 - x) * (1.0 - x) * g * g, x >= 0.0 && x < 1.0);\n")

;; The looks of an edge a wisp goes through.  o: the pixel from where it goes
;; through, o.x away from the edge; the value is 1 when it leaves, 2 when it comes.
(pcase-dolist
    (`(,kind . ,wgsl)
     '((gate-ripple . "    let d = length(o);
    let f = x * 180.0;
    let ring = sin((d - f) / 5.0) * exp(-(d - f) * (d - f) / 420.0) * (1.0 - x) * live;
    let dir = vec2<f32>(o.x * side, o.y) / max(d, 1.0);
    px = shot(p + dir * ring * 5.0 * s);
    k = max(ring, 0.0) * 0.25 + exp(-d * d / 500.0) * (1.0 - x) * (1.0 - x) * live * 0.3;\n")
       (gate-dust . "    for (var i = 0; i < 16; i = i + 1) {
      let h1 = fract(sin(f32(i) * 12.9898 + 1.0) * 43758.5453);
      let h2 = fract(sin(f32(i) * 78.233 + 2.0) * 24634.6345);
      let xi = clamp(x * 1.6 - h1 * 0.6, 0.0, 1.0);
      let e = select(1.0 - xi, xi, out);
      let at = mix(vec2<f32>(40.0 + 90.0 * h2, (h1 - 0.5) * 120.0), vec2<f32>(-4.0, (h2 - 0.5) * 24.0), e * e * (3.0 - 2.0 * e));
      let m = o - at - vec2<f32>(0.0, sin(xi * 6.0 + h1 * 6.3) * 7.0);
      k = k + exp(-dot(m, m) / 3.5) * sin(3.14159 * xi) * live;
    }\n")
       (gate-trace . "    let soft = smoothstep(0.0, 0.06, x) * (1.0 - smoothstep(0.93, 1.0, x));
    k = exp(-o.x / 9.0) * exp(-o.y * o.y / 1500.0) * (0.5 + 0.12 * sin(t * 1.6)) * soft * live;\n")))
  (neomoon-fx-defkind kind (concat "    let left = a.x < 1.0;
    let side = select(-1.0, 1.0, left);
    let o = vec2<f32>(select(size.x - q.x, q.x, left), q.y - size.y * 0.5) / s;
    let out = b.w < 1.5;
    // all of it is gone before the rect ends, so no look has a hard edge
    let rim = smoothstep(0.0, 70.0, size.x / s - o.x) * smoothstep(0.0, 70.0, size.y * 0.5 / s - abs(o.y));
    let live = select(0.0, rim, x >= 0.0 && x < 1.0);
    w = 1.0;\n" wgsl)))

;; nibble: twelve motes from all over the rect stream into a point; spill: out
;; of it.  Their value is the point, x + 4096 y in frame pixels.
(pcase-dolist (`(,kind . ,way) '((nibble . "e") (spill . "1.0 - e")))
  (neomoon-fx-defkind kind (format "    w = 0.7;
    let to = vec2<f32>(b.w %% 4096.0, floor(b.w / 4096.0)) * s - a.xy * s;
    for (var i = 0; i < 12; i = i + 1) {
      let h1 = fract(sin(f32(i) * 12.9898 + 1.0) * 43758.5453);
      let h2 = fract(sin(f32(i) * 78.233 + 2.0) * 24634.6345);
      let xi = clamp(x * 1.5 - h1 * 0.5, 0.0, 1.0);
      let e = xi * xi * (3.0 - 2.0 * xi);
      let d = (q - mix(vec2<f32>(h1, h2) * size, to, %s)) / s;
      k = k + exp(-dot(d, d) / 2.5) * sin(3.14159 * xi);
    }
    k = select(0.0, k, x >= 0.0 && x < 1.0);\n" way)))


;;;; Work
;; A subagent's wisp goes to the thing its brief names, a role's to the fault it
;; repairs (`errors repair'): a function of
;; `neomoon-presence-work-functions' turns the brief into a target, one
;; resolver into a place.  Edit flights use the same resolver.

(defvar neomoon-health-warning-cleared-functions)
(defvar neomoon-presence-work-functions nil
  "Functions called with a wisp's id, brief (a subagent's) and fault signature.
One returns the target of its work, (BUFFER . POS) or (BUFFER NODE-KEY), or nil;
the first answer wins.")

(defun neomoon-presence--work-spot (target)
  "The place beside TARGET, (BUFFER . POS) or (BUFFER NODE-KEY), or nil.
A position scrolled out of its window is the window's top or bottom edge
nearest it; a buffer no window shows is nil."
  (if (consp (cdr target)) (neomoon-presence--node-spot (car target) (cadr target) 'line)
    (when-let* ((win (and (buffer-live-p (car target)) (get-buffer-window (car target) t)))
                (e (window-inside-pixel-edges win)))
      (let ((xy (posn-x-y (or (posn-at-point (cdr target) win) (cons nil nil)))))
        (cons (+ (nth 0 e) (or (car xy) 0) 14)
              (+ (if (car xy) (+ (nth 1 e) (cdr xy)) (if (< (cdr target) (window-start win)) (nth 1 e) (- (nth 3 e) 16))) 8))))))

(defun neomoon-presence--work-brief (id)
  "The brief of the subagent wisp ID, from the block that started it, or nil."
  (when-let* ((parts (split-string id "/")) ((cdr parts))
              (key (concat "session/" (car parts)))
              (a (cl-find (cadr parts) (neomoon-get key 'agents) :key (lambda (a) (alist-get 'id a)) :test #'equal))
              (b (cl-find (alist-get 'parent_block a) (neomoon-get key 'blocks) :key (lambda (b) (alist-get 'id b)) :test #'equal)))
    (alist-get 'prompt (alist-get 'input b))))

(defun neomoon-presence--work-sig (brief)
  "The signature of the line `error: SIG' (8 hex digits) of BRIEF, or nil."
  (and (stringp brief) (string-match "^error: \\([0-9a-f]\\{8\\}\\)" brief) (match-string 1 brief)))

(defun neomoon-presence--work-target (id)
  "The target of the work of wisp ID, or nil."
  (let* ((brief (neomoon-presence--work-brief id))
         (sig (if brief (neomoon-presence--work-sig brief) (and (fboundp 'neomoon-health-repair-of) (neomoon-health-repair-of id)))))
    (when (or brief sig) (run-hook-with-args-until-success 'neomoon-presence-work-functions id brief sig))))

(defun neomoon-presence--work-rect (target)
  "The frame rect of the line of TARGET, as `neomoon-presence--work-spot', or nil."
  (if (consp (cdr target)) (neomoon-fx-node-rect (car target) (cadr target) 'line)
    (when-let* ((win (and (buffer-live-p (car target)) (get-buffer-window (car target) t))))
      (with-current-buffer (car target)
        (save-excursion (goto-char (cdr target)) (neomoon-fx--box win (line-beginning-position) (line-end-position) 'line))))))

(defun neomoon-presence--work-shape (id mood _spot)
  "Hold a working subagent wisp ID at its work target: (MOOD . SPOT) or nil.
A `spin' mark in its colour sits on the target's line meanwhile."
  (let* ((key (list 'neomoon-presence-work id)) (target (and (memq mood '(1 5)) (not neomoon-reduced-motion) (neomoon-presence--work-target id)))
         (at (and target (neomoon-presence--work-spot target))))
    (if (not at) (progn (neomoon-fx-unmark key) nil)
      (neomoon-fx-mark key 'spin (lambda () (neomoon-presence--work-rect (neomoon-presence--work-target id)))
                       (neomoon-fx-rgb (neomoon-role-colour (car (split-string id "/")))))
      (cons mood at))))

(defun neomoon-presence--work-cleared (sig &optional role)
  "The warning SIG was cleared: end its wisps' spin and lift them.
ROLE is the one that repaired it, when it said so."
  (neomoon-presence-wisp-refresh)
  (dolist (w (copy-sequence neomoon-presence--wisps))
    (let ((id (plist-get w :id)))
      (when (or (equal id role) (equal sig (neomoon-presence--work-sig (neomoon-presence--work-brief id))))
        (neomoon-fx-unmark (list 'neomoon-presence-work id))
        (neomoon-presence--react id 'lift)))))

;; at load, so a live reload registers them too; both only act while wisps are on
(add-hook 'neomoon-presence-wisp-shape-functions #'neomoon-presence--work-shape 50)
(add-hook 'neomoon-health-warning-cleared-functions #'neomoon-presence--work-cleared)


;;;; Edits
;; A buffer reverted from disk flashes what changed, and the wisp of whoever
;; wrote the file flies there; when it leaves, a dim mark stays.

(defface neomoon-presence-edit-flash '((t :inherit highlight))
  "The lines a live edit changed, until the next command or revert."
  :group 'neomoon-presence)
(defface neomoon-presence-edit-mark '((t :weight light))
  "The mark a wisp leaves where it worked."
  :group 'neomoon-presence)

(defconst neomoon-presence--edit-tools '("Edit" "Write" "MultiEdit" "NotebookEdit")
  "The tools whose calls write a file.")
(defconst neomoon-presence--edit-hold 20 "Seconds a wisp stays at the spot of its edit.")

(defvar neomoon-presence--edit-snapshot nil "(BUFFER . TEXT) taken before a revert.")
(defvar neomoon-presence--edit-flash nil "The overlay of the current flash.")
(defvar neomoon-presence--edit-marks nil "Alist of ((ID . BUFFER) . OVERLAY).")

(defun neomoon-presence-edit-region (old new)
  "The changed region of NEW against OLD as (START . END), or nil.
The common prefix and suffix are stripped; positions count from 1."
  (unless (equal old new)
    (let* ((lo (length old)) (ln (length new)) (cmp (compare-strings old nil nil new nil nil))
           (pre (if (eq cmp t) (min lo ln) (1- (abs cmp)))) (suf 0))
      (while (and (< suf (- (min lo ln) pre)) (eq (aref old (- lo suf 1)) (aref new (- ln suf 1))))
        (setq suf (1+ suf)))
      (cons (1+ pre) (1+ (- ln suf))))))

(defun neomoon-presence-edit-writer (file)
  "The wisp id of whoever wrote FILE last, or nil.
The newest call of an editing tool on FILE in any session, by when its turn
began; a subagent's call is its own wisp's."
  (let (best)
    (dolist (key (neomoon-state-keys) (cdr best))
      (when-let* (((and (string-prefix-p "session/" key) (not (neomoon-role-host (substring key 8))))) ; its files are not ours
                  (b (cl-find-if (lambda (b)
                                   (and (equal (alist-get 'type b) "tool_use")
                                        (member (alist-get 'tool b) neomoon-presence--edit-tools)
                                        (equal file (or (alist-get 'file_path (alist-get 'input b))
                                                        (alist-get 'notebook_path (alist-get 'input b))))))
                                 (neomoon-get key 'blocks) :from-end t))
                  (turn (cl-find (alist-get 'turn b) (neomoon-get key 'turns)
                                 :key (lambda (x) (alist-get 'id x)) :test #'equal))
                  (at (or (alist-get 'started turn) 0))
                  ((or (null best) (> at (car best)))))
        (setq best (cons at (concat (substring key 8) (and (alist-get 'agent b) (concat "/" (alist-get 'agent b))))))))))

(defun neomoon-presence--edit-text ()
  "The whole text of the current buffer."
  (save-restriction (widen) (buffer-substring-no-properties (point-min) (point-max))))

(defun neomoon-presence--edit-unflash ()
  "Remove the flash and stop watching commands."
  (when neomoon-presence--edit-flash (delete-overlay neomoon-presence--edit-flash))
  (setq neomoon-presence--edit-flash nil)
  (remove-hook 'pre-command-hook #'neomoon-presence--edit-unflash))

(defun neomoon-presence--edit-flash (region)
  "Flash the lines of REGION in the current buffer until the next command."
  (neomoon-presence--edit-unflash)
  (save-excursion
    (let ((beg (progn (goto-char (car region)) (line-beginning-position)))
          (end (progn (goto-char (max (car region) (min (point-max) (cdr region)))) (line-end-position))))
      (setq neomoon-presence--edit-flash (make-overlay beg (min (point-max) (1+ end))))
      (overlay-put neomoon-presence--edit-flash 'face 'neomoon-presence-edit-flash)))
  (add-hook 'pre-command-hook #'neomoon-presence--edit-unflash))

(defconst neomoon-presence--glow-lines 60 "Lines at most that glow after one edit.")
(defconst neomoon-presence--glow-secs 5.0 "Seconds an edit's glow takes to fade, on the GPU clock.")

(defun neomoon-presence--glow-rect (buf region)
  "The frame rect of REGION's visible lines in BUF, capped at 60 lines."
  (when-let* (((buffer-live-p buf)) (win (get-buffer-window buf t)))
    (with-current-buffer buf
      (save-excursion
        (let* ((beg (progn (goto-char (max (car region) (window-start win) (point-min))) (line-beginning-position)))
               (cap (progn (forward-line neomoon-presence--glow-lines) (point)))
               (end (min (cdr region) (window-end win t) cap (point-max))))
          (and (< beg end) (neomoon-fx--box win beg end 'node)))))))

(defun neomoon-presence--glow (id buf region)
  "Glow REGION of BUF in the colour of wisp ID, fading on the GPU clock.
Non-nil when drawn; nil (no GPU, reduced motion) leaves the flash."
  (neomoon-fx-mark (list 'neomoon-presence-glow id buf)
                   'glow (lambda () (neomoon-presence--glow-rect buf region))
                   (neomoon-fx-rgb (neomoon-role-colour (car (split-string id "/"))))
                   :duration neomoon-presence--glow-secs :strength 0.35 :restart t))

(defun neomoon-presence--motes-grow (r spot)
  "The frame rect R grown to hold SPOT and 24 px around it; nil without R."
  (when r
    (let ((x0 (min (nth 0 r) (- (car spot) 24))) (y0 (min (nth 1 r) (- (cdr spot) 24))))
      (list x0 y0 (- (max (+ (nth 0 r) (nth 2 r)) (+ (car spot) 24)) x0) (- (max (+ (nth 1 r) (nth 3 r)) (+ (cdr spot) 24)) y0)))))

(defun neomoon-presence--motes-at (id spot rect nibble spill)
  "Wisp ID, at SPOT, nibbles and spills over the frame rect RECT returns.
With NIBBLE motes stream from all over the rect into the wisp; with SPILL
out of it over the rect: one second each, on the GPU clock."
  (when (and spot neomoon-presence-nibble-spill (not neomoon-reduced-motion))
    (pcase-dolist (`(,kind . ,on) `((nibble . ,nibble) (spill . ,spill)))
      (when on
        (neomoon-fx-mark (list 'neomoon-presence-motes kind id) kind
                         (lambda () (neomoon-presence--motes-grow (funcall rect) spot))
                         (neomoon-fx-rgb (neomoon-role-colour (car (split-string id "/"))))
                         :duration 1.0 :restart t ; the point the motes go to, exact in f32
                         :value (+ (max 0 (min 4095 (car spot))) (* 4096 (max 0 (min 4095 (cdr spot))))))))))

(defun neomoon-presence--motes (id buf region removed)
  "Wisp ID, held at its edit of REGION in BUF, nibbles and spills.
With REMOVED characters gone it nibbles the lines, with text put in it
spills over them; an empty REGION (a deletion) is the line it is on."
  (neomoon-presence--motes-at
   id (nth 4 (assoc id neomoon-presence--edit-held))
   (lambda () (neomoon-presence--glow-rect
               buf (cons (car region) (max (cdr region) (min (1+ (car region)) (1+ (buffer-size buf)))))))
   (> removed 0) (< (car region) (cdr region))))

(defun neomoon-presence--edit-unmark (id buf)
  "Remove ID's mark in BUF."
  (when-let* ((cell (assoc (cons id buf) neomoon-presence--edit-marks)))
    (delete-overlay (cdr cell))
    (setq neomoon-presence--edit-marks (delq cell neomoon-presence--edit-marks))))

(defun neomoon-presence--edit-mark (id buf pos time)
  "Leave ID's one mark in BUF at POS, for the work of TIME."
  (neomoon-presence--edit-unmark id buf)
  (when (buffer-live-p buf)
    (let ((ov (make-overlay pos pos buf t)))
      (overlay-put ov 'before-string
                   (propertize "•" 'face (list 'neomoon-presence-edit-mark
                                               (list :foreground (neomoon-role-colour (car (split-string id "/")))))
                               'help-echo (format "%s left off here at %s" id (format-time-string "%H:%M" time))))
      (push (cons (cons id buf) ov) neomoon-presence--edit-marks))))

(defun neomoon-presence--edit-release (id)
  "Wisp ID leaves its edit: mark the spot and let it go."
  (when-let* ((h (assoc id neomoon-presence--edit-held)))
    (setq neomoon-presence--edit-held (delq h neomoon-presence--edit-held))
    (when (buffer-live-p (nth 1 h)) (neomoon-presence--edit-mark id (nth 1 h) (marker-position (nth 2 h)) (nth 3 h)))))

(defun neomoon-presence--edit-hold-at (id buf pos)
  "Send wisp ID to its edit at POS in BUF and hold it there; nil if it cannot go.
With `neomoon-presence-fishing-line' it hangs a little off the place, tied
to it by a thread.  With reduced motion only the mark is left."
  (let ((spot (neomoon-presence--work-spot (cons buf pos))))
    (cond (neomoon-reduced-motion (neomoon-presence--edit-mark id buf pos (float-time)) nil)
          (spot (neomoon-presence--edit-release id)
                (neomoon-presence--edit-unmark id buf)
                (push (if neomoon-presence-fishing-line ; it hangs up and to the right, the line runs down to the text
                          (list id buf (copy-marker pos) (float-time) (cons (+ (car spot) 26) (- (cdr spot) 22))
                                (cons (- (car spot) 14) (cdr spot)))
                        (list id buf (copy-marker pos) (float-time) spot))
                      neomoon-presence--edit-held)
                (neomoon-presence-wisp-refresh)
                t))))

;; A wisp finishes what it acts out: its edits are jobs, done in turn.  It
;; flies to one, works there once it has arrived, stays a moment, and only
;; then goes to the next; edits close together are one job.

(defconst neomoon-presence--edit-dwell 1.5 "Seconds a wisp works at an edit before it goes to its next.")
(defconst neomoon-presence--edit-near 3 "Lines between two edits that still are one job.")
(defconst neomoon-presence--edit-most 4 "Jobs that wait for a wisp at most; the oldest is dropped.")
(defconst neomoon-presence--edit-late 8 "Seconds after which a wisp that did not arrive works all the same.")
(defvar neomoon-presence--edit-jobs nil
  "Alist of wisp id to its jobs, the one it is at first.
A job is a plist: :buf, :beg and :end (markers), :removed (characters), :at
when it was begun and :done once it was played.")

(defun neomoon-presence--edit-soon (id fn secs)
  "Call FN with ID in SECS seconds, in place of what wisp ID was to do next."
  (let ((name (list 'neomoon-presence-edit id)))
    (neomoon-sched-cancel name)
    (neomoon-defer (lambda () (funcall fn id)) secs name)))

(defun neomoon-presence--edit-near-p (job region)
  "Non-nil when REGION of the current buffer is close to JOB, one not played yet."
  (and (eq (plist-get job :buf) (current-buffer)) (not (plist-get job :done))
       (let ((beg (max (car region) (plist-get job :beg))) (end (min (cdr region) (plist-get job :end))))
         (or (<= beg end) (<= (count-lines end beg) neomoon-presence--edit-near)))))

(defun neomoon-presence--edit-add (id region removed)
  "Wisp ID changed REGION of the current buffer, REMOVED characters gone.
It is part of a job close by that it has not played yet, else its last one."
  (let* ((cell (assoc id neomoon-presence--edit-jobs))
         (job (cl-find-if (lambda (j) (neomoon-presence--edit-near-p j region)) (cdr cell))))
    (if job
        (progn (set-marker (plist-get job :beg) (min (car region) (plist-get job :beg)))
               (set-marker (plist-get job :end) (max (cdr region) (plist-get job :end)))
               (plist-put job :removed (+ (max 0 removed) (plist-get job :removed))))
      (setq job (list :buf (current-buffer) :beg (copy-marker (car region)) :end (copy-marker (cdr region) t)
                      :removed (max 0 removed) :at nil :done nil))
      (if (not cell)
          (progn (push (list id job) neomoon-presence--edit-jobs)
                 (neomoon-presence--edit-start id))
        (setcdr (last cell) (list job))
        (when (> (length (cddr cell)) neomoon-presence--edit-most) (pop (cddr cell)))))))

(defun neomoon-presence--edit-start (id)
  "Send wisp ID to its first job; past one that is not shown any more."
  (let* ((job (cadr (assoc id neomoon-presence--edit-jobs))) (buf (plist-get job :buf)))
    (plist-put job :at (float-time))
    (if (and (buffer-live-p buf)
             (neomoon-presence--edit-hold-at
              id buf (with-current-buffer buf (min (point-max) (max (plist-get job :beg) (1- (plist-get job :end)))))))
        (neomoon-presence--edit-play id)
      (neomoon-presence--edit-next id))))

(defun neomoon-presence--edit-play (id)
  "Wisp ID works at its first job if it is there, else once it is.
One that made way for the user's typing is waited for too."
  (when-let* ((job (cadr (assoc id neomoon-presence--edit-jobs))))
    (let* ((w (neomoon-presence--wisp-find id))
           (left (cond ((or (null w) (plist-get w :fade)) 0)
                       ((equal (plist-get w :to) (nth 4 (assoc id neomoon-presence--edit-held))) (neomoon-presence--wisp-flight-left w))
                       (t 0.5))))
      (if (and (> left 0) (< (- (float-time) (plist-get job :at)) neomoon-presence--edit-late))
          (neomoon-presence--edit-soon id #'neomoon-presence--edit-play left)
        (plist-put job :done t)
        (when (buffer-live-p (plist-get job :buf))
          (neomoon-presence--motes id (plist-get job :buf)
                                   (cons (marker-position (plist-get job :beg)) (marker-position (plist-get job :end)))
                                   (plist-get job :removed)))
        (neomoon-presence--edit-soon id #'neomoon-presence--edit-next neomoon-presence--edit-dwell)))))

(defun neomoon-presence--edit-next (id)
  "Wisp ID is done with its first job: the next, else it rests there a while."
  (when-let* ((cell (assoc id neomoon-presence--edit-jobs)))
    (pop (cdr cell))
    (if (cdr cell) (neomoon-presence--edit-start id)
      (setq neomoon-presence--edit-jobs (delq cell neomoon-presence--edit-jobs))
      (when (assoc id neomoon-presence--edit-held)
        (neomoon-presence--edit-soon id #'neomoon-presence--edit-leave neomoon-presence--edit-hold)))))

(defun neomoon-presence--edit-leave (id)
  "Wisp ID leaves its last edit."
  (neomoon-presence--edit-release id)
  (neomoon-presence-wisp-refresh))

(defun neomoon-presence--edit-forget ()
  "Drop every job, and let go of the wisps held at an edit."
  (dolist (id (delete-dups (mapcar #'car (append neomoon-presence--edit-jobs neomoon-presence--edit-held))))
    (neomoon-sched-cancel (list 'neomoon-presence-edit id))
    (neomoon-presence--edit-release id))
  (setq neomoon-presence--edit-jobs nil))

(defun neomoon-presence--edit-shape (id mood _spot)
  "Hold the wisp ID at its edit: (MOOD . SPOT), else nil."
  (when-let* ((h (assoc id neomoon-presence--edit-held))) (cons mood (nth 4 h))))

(defun neomoon-presence--edit-before-revert ()
  "Snapshot the text of a file buffer a window shows."
  (setq neomoon-presence--edit-snapshot
        (and buffer-file-name (get-buffer-window (current-buffer) t)
             (cons (current-buffer) (neomoon-presence--edit-text)))))

(defun neomoon-presence--edit-after-revert ()
  "Flash what the revert changed and send its writer's wisp there."
  (when-let* ((snap neomoon-presence--edit-snapshot) ((eq (car snap) (current-buffer)))
              (new (neomoon-presence--edit-text))
              (region (neomoon-presence-edit-region (cdr snap) new)))
    (setq neomoon-presence--edit-snapshot nil)
    (let ((id (neomoon-presence-edit-writer buffer-file-name)))
      (unless (and id (neomoon-presence--glow id (current-buffer) region))
        (neomoon-presence--edit-flash region))
      (when id
        (neomoon-presence--edit-add id region (+ (- (length (cdr snap)) (length new)) (- (cdr region) (car region))))))))

(define-minor-mode neomoon-presence-edit-mode
  "Wisps fly to the edits made to the files shown, and flash them.
It turns on `global-auto-revert-mode', as the old tree's init did."
  :global t :group 'neomoon-presence
  (dolist (h '((before-revert-hook . neomoon-presence--edit-before-revert)
               (after-revert-hook . neomoon-presence--edit-after-revert)
               (neomoon-presence-wisp-shape-functions . neomoon-presence--edit-shape)))
    (if neomoon-presence-edit-mode (add-hook (car h) (cdr h)) (remove-hook (car h) (cdr h))))
  (when neomoon-presence-edit-mode (global-auto-revert-mode 1)))


;;;; Make way
;; A wisp near point backs off while the user types and comes back when they
;; have stopped for a while.  The two command hooks do nothing with no wisp
;; out, and measure only after a command that changed the text.

(defconst neomoon-presence--way-near 80 "Pixels from point within which a wisp is in the way.")
(defconst neomoon-presence--way-off 130 "Pixels from point a wisp that made way waits at.")
(defconst neomoon-presence--way-secs 2.0 "Seconds without typing before the wisps come back.")
(defvar neomoon-presence--way nil "The wisps that made way: an alist of id to where each waits.")
(defvar neomoon-presence--way-tick nil "(BUFFER . TICK), the text before the command that runs, or nil.")

(defun neomoon-presence--way-before ()
  "Before a command: note the buffer and its text tick, when a wisp is out."
  (setq neomoon-presence--way-tick
        (and neomoon-presence--wisps neomoon-presence-make-way (cons (current-buffer) (buffer-chars-modified-tick)))))

(defun neomoon-presence--way-after ()
  "After a command that changed the text: the wisps near point back off.
The note is used once: a transcript runs no `pre-command-hook', and one left
from another buffer made each command there measure and draw the wisps."
  (pcase-let ((`(,buf . ,tick) (prog1 neomoon-presence--way-tick (setq neomoon-presence--way-tick nil))))
    (when (and (eq buf (current-buffer)) (/= tick (buffer-chars-modified-tick)))
      (neomoon-presence--way-make))))

(defun neomoon-presence--way-make ()
  "Send each wisp drawn near point away from it, and arm their return."
  (when-let* ((v (pos-visible-in-window-p (point) nil t)) ((consp v)) (e (window-inside-pixel-edges)))
    (let ((px (+ (nth 0 e) (car v))) (py (+ (neomoon-fx-top (selected-window)) (cadr v))) moved)
      (dolist (w neomoon-presence--wisps)
        (let* ((at (neomoon-presence--wisp-drawn-at w)) (dx (- (car at) px)) (dy (- (cdr at) py))
               (d (sqrt (+ (* dx dx) (* dy dy)))))
          (when (and (< d neomoon-presence--way-near) (not (plist-get w :fade)))
            (let ((ux (if (< d 1) 0.7 (/ dx d))) (uy (if (< d 1) -0.7 (/ dy d))))
              (setf (alist-get (plist-get w :id) neomoon-presence--way nil nil #'equal)
                    (neomoon-presence--wisp-clamp (cons (+ px (* ux neomoon-presence--way-off))
                                                        (+ py (* uy neomoon-presence--way-off)))))
              (setq moved t)))))
      (when moved (neomoon-presence-wisp-refresh))
      (when neomoon-presence--way          ; still typing: the return waits again
        (neomoon-sched-cancel 'neomoon-presence-way)
        (neomoon-defer #'neomoon-presence--way-back neomoon-presence--way-secs 'neomoon-presence-way)))))

(defun neomoon-presence--way-back ()
  "The user stopped typing: the wisps that made way come back."
  (when neomoon-presence--way
    (setq neomoon-presence--way nil)
    (neomoon-presence-wisp-refresh)))

(defun neomoon-presence--way-shape (id mood _spot)
  "Keep the wisp ID where it made way: (MOOD . SPOT), else nil."
  (when-let* ((at (cdr (assoc id neomoon-presence--way)))) (cons mood at)))

;; at load, as the work shape; before every other shape: the user's typing wins
(add-hook 'neomoon-presence-wisp-shape-functions #'neomoon-presence--way-shape -90)


;;;; Vibe
;; A layer that dims every region but main and foot: the shader does it.

(defun neomoon-presence--behavior-rect (region)
  "REGION's window as a frame rect vector, or zeros."
  (if-let* ((win (neomoon-region-window region)))
      (let ((e (window-inside-pixel-edges win)))
        (vector (nth 0 e) (nth 1 e) (- (nth 2 e) (nth 0 e)) (- (nth 3 e) (nth 1 e))))
    [0 0 0 0]))

(defun neomoon-presence--behavior-vibe-uniforms ()
  "The rects Vibe leaves bright and its dimming, or `:idle'."
  (if (not neomoon-presence-vibe) :idle
    `((va . ,(neomoon-presence--behavior-rect 'main)) (vb . ,(neomoon-presence--behavior-rect 'foot))
      (vc . ,(vector (float neomoon-presence-vibe-dim) 0 0 0)))))

(neomoon-deffx vibe
  :layer "
fn vibe_in(p: vec2<f32>, r: vec4<f32>, s: f32) -> bool {
  let q = p - r.xy * s;
  return q.x >= 0.0 && q.y >= 0.0 && q.x < r.z * s && q.y < r.w * s;
}

fn layer_vibe(p: vec2<f32>, base: vec4<f32>) -> vec4<f32> {
  let s = max(u.iResolution.z, 1.0);
  if (vibe_in(p, u_va(), s) || vibe_in(p, u_vb(), s)) { return base; }
  return vec4<f32>(base.rgb * u_vc().x, base.a);
}
"
  :uniforms #'neomoon-presence--behavior-vibe-uniforms
  :reads '(("ui/regions")))

(defun neomoon-presence--behavior-vibe-sync (&rest _)
  "Switch the Vibe layer to match `neomoon-presence-vibe'."
  (if neomoon-presence-vibe (progn (neomoon-fx-on 'vibe) (neomoon-fx-update 'vibe)) (neomoon-fx-off 'vibe)))

(defvar neomoon-presence--behavior-sub nil "The subscription to the settings.")

(defun neomoon-presence--behavior-vibe-resize (&optional _frame)
  "The frame changed size: move the bright rects."
  (when neomoon-presence-vibe (neomoon-fx-update 'vibe)))

(defun neomoon-presence--behavior-flip (var)
  "Flip the boolean setting VAR."
  (neomoon-settings-set var (not (symbol-value var))))

(defun neomoon-presence--behavior-mark (on) "ON as on or off." (if on "on" "off"))


;;;; User functions
;; The commands and the starts of the apps below.

(defun neomoon-presence-wisp-label (w)
  "The label of wisp W: who and what it does, +N while N have no slot."
  (format "%s: %s%s" (plist-get w :id) (nth (plist-get w :mood) '("resting" "working" "asking" "done" "failed" "paused"))
          (if (> (or neomoon-presence--overflow 0) 0) (format " +%d" neomoon-presence--overflow) "")))

(defun neomoon-presence-wisp-talk ()
  "Talk to the wisp under the pointer: say its label.
Then `neomoon-presence-wisp-talk-functions' run, else its transcript is
selected."
  (interactive)
  (when-let* ((w (neomoon-presence--wisp-under-pointer)) (role (plist-get w :role)))
    (message "%s" (neomoon-presence-wisp-label w))
    (unless (run-hook-with-args-until-success 'neomoon-presence-wisp-talk-functions role)
      (when-let* ((win (get-buffer-window (format "*nm:transcript %s*" role) t))) (select-window win)))))

(defun neomoon-presence-wisp-open ()
  "Show the transcript of the asking wisp under the pointer, as gt steps to a role."
  (interactive)
  (when-let* ((w (neomoon-presence--wisp-asking-under-pointer)))
    (neomoon-preset-role-show (plist-get w :role))))

(defun neomoon-presence-wisp-grab (_event)
  "Hold the wisp under the pointer, drag it, fling it on release.
The right button's.  A press that moves under `neomoon-presence--wisp-slop'
pixels is a click: the wisp talks.  A fling may land up to half a
frame off screen; the wisp then ambles back in by itself."
  (interactive "e")
  (when-let* ((w (neomoon-presence--wisp-under-pointer)) (p0 (cdr (mouse-pixel-position)))
              (id (plist-get w :id)) (start (neomoon-presence--wisp-hop-from w (plist-get w :mood) 'keep)))
    (let (moved samples)
      (track-mouse
        (while (mouse-movement-p (read-event))
          (when-let* ((p (cdr (mouse-pixel-position))) ((car p)))
            (setq moved (or moved (> (max (abs (- (car p) (car p0)))
                                          (abs (- (cdr p) (cdr p0))))
                                     neomoon-presence--wisp-slop)))
            (when-let* ((moved) (w (neomoon-presence--wisp-find id)))
              (neomoon-presence--wisp-hold w (neomoon-presence--wisp-clamp
                                (cons (+ (car start) (- (car p) (car p0)))
                                      (+ (cdr start) (- (cdr p) (cdr p0))))))
              (push (cons (float-time) p) samples)
              (setq samples (seq-take samples 8))))))
      (if (not moved)
          (neomoon-presence-wisp-talk)
        (when-let* ((w (neomoon-presence--wisp-find id)))
        (let* ((pos (plist-get w :to)) (v (neomoon-presence--wisp-velocity samples))
               (to (neomoon-presence--wisp-clamp (cons (round (+ (car pos) (* neomoon-presence--wisp-throw (car v))))
                                                       (round (+ (cdr pos) (* neomoon-presence--wisp-throw (cdr v)))))
                                                 0.5)))
          (setf (alist-get (plist-get w :id) neomoon-presence--wisp-put nil nil #'equal) to)
          (neomoon-presence--wisp-hold w pos to)
          (neomoon-presence--wisp-rest (plist-get w :id) to)))))))

(defconst neomoon-presence--wisp-areas
  '(nil tab-bar tab-line header-line mode-line vertical-line vertical-scroll-bar
    left-fringe right-fringe left-margin right-margin right-divider bottom-divider)
  "Every place of a frame a click lands in: text (nil) and the chrome around it.")

(defun neomoon-presence-wisp-right (event)
  "A right press: hold the wisp under the pointer, else nothing at all.
Right-click belongs to the wisps everywhere (the user, 12-19), so the menus
of the tab bar, the borders and the mode lines never open."
  (interactive "e")
  (when (neomoon-presence--wisp-under-pointer) (neomoon-presence-wisp-grab event)))

(defvar neomoon-presence-wisp-mode-map (make-sparse-keymap)
  "Right-click is the wisps' everywhere; mouse-1 opens an asking one.")

;; filled at every load, so a live reload changes the map the mode already holds
(let ((map neomoon-presence-wisp-mode-map) (press (lambda (area key) (vconcat (and area (list area)) (list key)))))
  (define-key map [mouse-1] '(menu-item "" neomoon-presence-wisp-open
                                        :filter (lambda (cmd) (and (neomoon-presence--wisp-asking-under-pointer) cmd))))
  (dolist (area neomoon-presence--wisp-areas)
    (define-key map (funcall press area 'down-mouse-3) #'neomoon-presence-wisp-right)
    (dolist (k '(mouse-3 double-mouse-3 triple-mouse-3 C-down-mouse-3 S-down-mouse-3 M-down-mouse-3))
      (define-key map (funcall press area k) #'ignore))))

(define-minor-mode neomoon-presence-wisp-mode "Wisps: agents as lights on the frame."
  :global t :group 'neomoon-presence :keymap neomoon-presence-wisp-mode-map
  (if neomoon-presence-wisp-mode (neomoon-presence-wisp-start) (neomoon-presence-wisp-stop)))

(defun neomoon-presence-wisp-start ()
  "Follow the sessions: one subscription, one resize hook, no timer."
  (unless neomoon-presence--wisp-sub (setq neomoon-presence--wisp-sub (neomoon-subscribe nil #'neomoon-presence--wisp-event)))
  (add-hook 'neomoon-presence-wisp-shape-functions #'neomoon-presence--trip-shape 90)
  (add-hook 'window-size-change-functions #'neomoon-presence--wisp-sync)
  (add-hook 'pre-command-hook #'neomoon-presence--way-before)
  (add-hook 'post-command-hook #'neomoon-presence--way-after)
  (setq neomoon-presence--wisp-asleep nil)
  (neomoon-presence--wisp-sync)
  (neomoon-presence--wisp-learn))

(defun neomoon-presence-wisp-stop ()
  "Put every wisp away."
  (when neomoon-presence--wisp-sub (neomoon-unsubscribe neomoon-presence--wisp-sub) (setq neomoon-presence--wisp-sub nil))
  (remove-hook 'window-size-change-functions #'neomoon-presence--wisp-sync)
  (remove-hook 'pre-command-hook #'neomoon-presence--way-before)
  (remove-hook 'post-command-hook #'neomoon-presence--way-after)
  (when neomoon-presence-game (funcall (plist-get neomoon-presence-game :drop)))
  (neomoon-presence--mail-forget)
  (neomoon-presence--edit-forget)
  (neomoon-sched-cancel 'neomoon-presence-way)
  (setq neomoon-presence--way nil)
  (remove-hook 'neomoon-presence-wisp-shape-functions #'neomoon-presence--trip-shape)
  (dolist (c neomoon-presence--trips) (neomoon-sched-cancel (list 'neomoon-presence-trip (car c))))
  (dolist (w neomoon-presence--wisps)
    (neomoon-sched-cancel (list 'neomoon-presence-ink (plist-get w :role))))
  (setq neomoon-presence--trips nil neomoon-presence--ink-at nil)
  (mapc #'neomoon-sched-cancel '(neomoon-presence-pace neomoon-presence-pace-late neomoon-presence-pace-return))
  (setq neomoon-presence--hidden nil neomoon-presence--pace-last nil neomoon-presence--pace-slow 0 neomoon-presence--pace-rested nil)
  (neomoon-sched-cancel 'neomoon-presence-wisp-sync)
  (setq neomoon-presence--wisp-changed nil)
  (neomoon-sched-cancel 'neomoon-presence-wisp-free)
  (neomoon-sched-cancel 'neomoon-presence-temper-save)
  (neomoon-presence--temper-save)
  (neomoon-sched-cancel 'neomoon-presence-wisp-doze)
  (dolist (m neomoon-fx--marks) ; a spin has no end of its own and keeps the shader drawing
    (when (eq (car-safe (car m)) 'neomoon-presence-work) (neomoon-fx-unmark (car m))))
  (setq neomoon-presence--wisps nil)
  (neomoon-fx-off 'wisp))

(defun neomoon-presence-behave (id name &optional seconds)
  "Give the wisp ID the recipe NAME for SECONDS."
  (interactive
   (list (completing-read "Wisp: " (mapcar (lambda (w) (plist-get w :id)) neomoon-presence--wisps) nil t)
         (completing-read "Recipe: " (mapcar (lambda (r) (plist-get r :name))
                                             (append neomoon-presence-recipes neomoon-presence-recipe-presets))
                          nil t)
         nil))
  (unless (neomoon-presence-persona-run id (neomoon-presence-recipe-get name) seconds "asked")
    (user-error "No recipe %s" name)))

(define-minor-mode neomoon-presence-persona-mode "Recipes for wisps, and Haiku's picks."
  :global t :group 'neomoon-presence
  (remove-hook 'neomoon-presence-wisp-shape-functions #'neomoon-presence--persona-shape)
  (when neomoon-presence--persona-sub (neomoon-unsubscribe neomoon-presence--persona-sub) (setq neomoon-presence--persona-sub nil))
  (when neomoon-presence-persona-mode
    (add-hook 'neomoon-presence-wisp-shape-functions #'neomoon-presence--persona-shape)
    (setq neomoon-presence--persona-sub (neomoon-subscribe nil #'neomoon-presence--persona-event))))

(defun neomoon-presence-behavior-start ()
  "Follow the settings and the frame's size for Vibe."
  (unless neomoon-presence--behavior-sub
    (setq neomoon-presence--behavior-sub (neomoon-subscribe '("ui/settings")#'neomoon-presence--behavior-vibe-sync)))
  (add-hook 'window-size-change-functions #'neomoon-presence--behavior-vibe-resize)
  (neomoon-presence--behavior-vibe-sync))

(defun neomoon-presence-behavior-vibe () "Vibe on or off." (interactive) (neomoon-presence--behavior-flip 'neomoon-presence-vibe))

(defun neomoon-presence-behavior-whimsy () "Whimsy (wisp recipes) on or off." (interactive)
       (neomoon-presence--behavior-flip 'neomoon-presence-whimsy) (neomoon-presence-wisp-refresh))

(defun neomoon-presence-behavior-reduced-motion () "Reduced motion on or off." (interactive)
       (neomoon-presence--behavior-flip 'neomoon-reduced-motion))

(defun neomoon-presence-behavior-agent () "The behaviour agent on or off." (interactive)
       (neomoon-presence--behavior-flip 'neomoon-presence-persona-enabled))

(defun neomoon-presence-behavior-wisps () "Wisps on or off." (interactive)
       (neomoon-presence-wisp-mode (if neomoon-presence-wisp-mode -1 1)))

(defun neomoon-presence-behavior-rate (per-hour)
  "Ask the behaviour agent at most PER-HOUR times an hour."
  (interactive (list (read-number "Behaviour agent calls an hour: " neomoon-presence-persona-per-hour)))
  (neomoon-settings-set 'neomoon-presence-persona-per-hour (max 1 (round per-hour))))

(defun neomoon-presence-behavior-calm ()
  "Stop every recipe a wisp runs, so each goes back to its usual ways."
  (interactive)
  (setq neomoon-presence--persona-active nil)
  (neomoon-presence-wisp-refresh)
  (message "Everyone is calm"))

(transient-define-prefix neomoon-presence-behavior ()
  "How the wisps and the frame behave (SPC t v)."
  [["Wisps"
    ("w" (lambda () (format "Wisps: %s" (neomoon-presence--behavior-mark neomoon-presence-wisp-mode))) neomoon-presence-behavior-wisps :transient t)
    ("a" (lambda () (format "Behaviour agent: %s" (neomoon-presence--behavior-mark neomoon-presence-persona-enabled)))
     neomoon-presence-behavior-agent :transient t)
    ("r" (lambda () (format "  rate: %d an hour" neomoon-presence-persona-per-hour)) neomoon-presence-behavior-rate :transient t)
    ("c" "Calm everyone" neomoon-presence-behavior-calm)]
   ["Mood"
    ("v" (lambda () (format "Vibe: %s" (neomoon-presence--behavior-mark neomoon-presence-vibe))) neomoon-presence-behavior-vibe :transient t)
    ("y" (lambda () (format "Whimsy: %s" (neomoon-presence--behavior-mark neomoon-presence-whimsy))) neomoon-presence-behavior-whimsy :transient t)
    ("m" (lambda () (format "Reduced motion: %s" (neomoon-presence--behavior-mark neomoon-reduced-motion)))
     neomoon-presence-behavior-reduced-motion :transient t)]])

(transient-append-suffix 'neomoon-preset-toggle-menu "f" '("v" "Behaviour" neomoon-presence-behavior))
(transient-append-suffix 'neomoon-preset-toggle-menu "v" '("W" "Wisps panel" neomoon-presence-wisps))


;;;; Panel
;; The switches of the wisps as a side panel in the manner of a Magit buffer:
;; headed sections that fold, one line a switch with its key, its state a
;; button.  Every switch is a setting: it applies at once and is kept.

(defun neomoon-presence-demo ()
  "Play each effect that waits for an agent once, in the main window.
Ink along a line, a nibble and a spill at
the first wisp, then a message from the second wisp to the first (with two
out): to see and tune them without waiting for work."
  (interactive)
  (let* ((win (or (neomoon-region-window 'main) (selected-window)))
         (e (window-inside-pixel-edges win)) (h (frame-char-height (window-frame win)))
         (x (+ (nth 0 e) 40)) (w (- (nth 2 e) (nth 0 e) 80)) (mid (/ (+ (nth 1 e) (nth 3 e)) 2))
         (w0 (car neomoon-presence--wisps))
         (rgb (neomoon-fx-rgb (if w0 (neomoon-role-colour (plist-get w0 :role)) 'accent)))
         (at (if w0 (neomoon-presence--wisp-drawn-at w0) (cons (+ x w) mid)))
         (to (+ (max 0 (min 4095 (round (car at)))) (* 4096 (max 0 (min 4095 (round (cdr at))))))))
    (dotimes (i 5)
      (neomoon-defer (lambda () (neomoon-fx-mark '(neomoon-presence-demo ink) 'ink (list (+ x (* 64 i)) mid (* 7 h) h) rgb
                                                 :duration 0.9 :strength 0.4 :restart t))
                     (+ 3.2 (* 0.3 i)) (list 'neomoon-presence-demo 'ink i)))
    (pcase-dolist (`(,kind . ,secs) '((nibble . 5.2) (spill . 6.6)))
      (neomoon-defer (lambda () (neomoon-fx-mark (list 'neomoon-presence-demo kind) kind (list x (- mid (* 2 h)) (min w 400) (* 2 h))
                                                 rgb :duration 1.0 :value to :restart t))
                     secs (list 'neomoon-presence-demo kind)))
    (when-let* ((w1 (cadr neomoon-presence--wisps)))
      (neomoon-defer (lambda () (clrhash neomoon-presence--mail-last)
                       (neomoon-presence--mail (plist-get w1 :id) (plist-get w0 :id) '(160 1 3 6 2 7 1 4 2 5 1 6 3)))
                     8.0 '(neomoon-presence-demo mail)))
    (message "Wisps: ink, nibble, spill, message")))

(defconst neomoon-presence--panel
  '(("Motion"
     (neomoon-presence-roam "r" "Roam from home")
     (neomoon-presence-edge-excursion "e" "Stray past an edge")
     (neomoon-presence-flight-speed "f" "Flight speed" 0.25 0.25 4.0)
     (neomoon-presence-make-way "m" "Make way while I type")
     (neomoon-presence-whimsy "y" "Whimsy")
     (neomoon-play "G" "Games in the white space")
     (neomoon-presence-mail "a" "Messages between agents")
     (neomoon-presence-swarm "b" "Born of tokens, ends in them"))
    ("Light"
     (neomoon-presence-lantern "L" "Lantern")
     (neomoon-presence-lantern-strength "s" "Lantern strength" 0.05 0.0 1.5)
     (neomoon-presence-lens "n" "Lens")
     (neomoon-presence-zap "z" "Zap its row")
     (neomoon-presence-tokens "T" "Flicker as it writes")
     (neomoon-presence-embers "E" "An ember a token"))
    ("Text"
     (neomoon-presence-ink "i" "Ink"))
    ("Edits"
     (neomoon-presence-nibble-spill "d" "Nibble and spill")
     (neomoon-presence-fishing-line "t" "Fishing line"))
    ("All"
     (neomoon-presence-wisp-mode "w" "Wisps")
     (neomoon-reduced-motion "M" "Reduced motion")
     (neomoon-presence-behavior-calm "c" "Calm everyone")
     (neomoon-presence-demo "p" "Play every effect once")
     (neomoon-play-now "P" "Play a game now")))
  "The panel: sections, each (NAME (SYMBOL KEY LABEL [STEP MIN MAX])...).
SYMBOL is a boolean setting, a number setting with its STEP and range, or
a command (a mode's state is shown).
A row of an app that is not loaded is left out.")

(defvar neomoon-presence--panel-folded nil "The names of the panel's folded sections.")
(defvar neomoon-presence--panel-before nil
  "What the stage region was before the panel took it: (PIN . HIDDEN).")

(defun neomoon-presence--panel-row (sym)
  "The row of SYM in `neomoon-presence--panel', or nil."
  (and (or (boundp sym) (commandp sym)) (cl-some (lambda (section) (assq sym (cdr section))) neomoon-presence--panel)))

(defun neomoon-presence--panel-nodes (_)
  "The panel's nodes: a header a section, then its rows with their values."
  (cl-loop for (name . rows) in neomoon-presence--panel
           for folded = (and (member name neomoon-presence--panel-folded) t)
           collect (cons name (list name folded))
           unless folded
           append (mapcar (lambda (r) (cons (car r) (list r (and (boundp (car r)) (symbol-value (car r))))))
                          (seq-filter (lambda (r) (neomoon-presence--panel-row (car r))) rows))))

(defun neomoon-presence--panel-draw (node _)
  "The text of NODE: a section's header, or a row with its key and state."
  (pcase node
    (`(,(and name (pred stringp)) ,folded)
     (concat (if (equal name (caar neomoon-presence--panel)) "" "\n")
             (neomoon-widget-button (if folded "▸" "▾") 'chip (lambda () (neomoon-presence--panel-fold name)))
             " " (propertize name 'face 'neomoon-title) "\n"))
    (`((,sym ,key ,label . ,range) ,value)
     (cl-flet ((act (&optional delta) (lambda () (neomoon-presence--panel-act sym delta))))
       (concat "  " (propertize key 'face 'transient-key) "  " (format "%-24s" label)
               (cond (range (concat (neomoon-widget-button "-" 'chip (act -1)) (format " %.2f " value)
                                    (neomoon-widget-button "+" 'chip (act 1))))
                     ((boundp sym) (neomoon-widget-button (if value "on" "off") (if value 'chip-on 'chip) (act)))
                     (t (neomoon-widget-button "now" 'secondary (act))))
               "\n")))))

(defun neomoon-presence--panel-fold (name)
  "Fold the section NAME of the panel, or open it."
  (setq neomoon-presence--panel-folded
        (if (member name neomoon-presence--panel-folded) (remove name neomoon-presence--panel-folded)
          (cons name neomoon-presence--panel-folded)))
  (neomoon-presence--panel-redraw))

(defun neomoon-presence--panel-redraw ()
  "Draw the panel again, where it is open."
  (when-let* ((buf (get-buffer "*nm:wisps*")))
    (with-current-buffer buf (neomoon-view-render))))

(defun neomoon-presence--panel-act (sym &optional delta)
  "Flip the switch SYM, run the command SYM, or change the number SYM.
A number moves DELTA of its steps within its range; without DELTA it is
read.  Settings are kept (`neomoon-settings-set') and apply at once."
  (pcase-let ((`(,_ ,_ ,label ,step ,min ,max) (or (neomoon-presence--panel-row sym) (user-error "No switch here"))))
    (cond (step (let ((new (if delta (+ (symbol-value sym) (* delta step))
                             (read-number (format "%s (%s to %s): " label min max) (symbol-value sym)))))
                  (neomoon-settings-set sym (/ (round (* 100 (max min (min max new)))) 100.0))))
          ((commandp sym) (call-interactively sym))
          (t (neomoon-settings-set sym (not (symbol-value sym)))))
    (neomoon-presence-wisp-refresh)
    (neomoon-presence--panel-redraw)))

(defun neomoon-presence--panel-section-at ()
  "The name of the section point is in, or nil."
  (let ((key (neomoon-view-key-at)))
    (if (stringp key) key
      (car (cl-find-if (lambda (section) (assq key (cdr section))) neomoon-presence--panel)))))

(defun neomoon-presence-panel-fold ()
  "Fold the section at point, or open it."
  (interactive)
  (neomoon-presence--panel-fold (or (neomoon-presence--panel-section-at) (user-error "No section here"))))

(defun neomoon-presence-panel-act ()
  "Flip the switch on this line, or fold the section of this header."
  (interactive)
  (let ((key (neomoon-view-key-at)))
    (if (stringp key) (neomoon-presence--panel-fold key) (neomoon-presence--panel-act key))))

(defun neomoon-presence-panel-more (&optional steps)
  "Raise the number on this line by STEPS of its steps (default 1)."
  (interactive "p")
  (let ((key (neomoon-view-key-at)))
    (unless (nth 3 (neomoon-presence--panel-row key)) (user-error "No number on this line"))
    (neomoon-presence--panel-act key (or steps 1))))

(defun neomoon-presence-panel-less (&optional steps)
  "Lower the number on this line by STEPS of its steps (default 1)."
  (interactive "p")
  (neomoon-presence-panel-more (- (or steps 1))))

(defun neomoon-presence-panel-refresh ()
  "Sync the wisps and draw the panel again."
  (interactive)
  (neomoon-presence-wisp-refresh)
  (neomoon-presence--panel-redraw))

(defvar neomoon-presence-panel-map (make-sparse-keymap)
  "The panel's keys: a letter a switch, TAB, RET, + and -, and g.
The q of every view hides its region.")

;; filled at every load, so a live reload brings a new row's key
(let ((map neomoon-presence-panel-map))
  (pcase-dolist (`(,key . ,cmd) '(("TAB" . neomoon-presence-panel-fold) ("RET" . neomoon-presence-panel-act)
                                  ("+" . neomoon-presence-panel-more) ("=" . neomoon-presence-panel-more)
                                  ("-" . neomoon-presence-panel-less) ("g" . neomoon-presence-panel-refresh)))
    (keymap-set map key cmd))
  (pcase-dolist (`(,_ . ,rows) neomoon-presence--panel)
    (pcase-dolist (`(,sym ,key . ,_) rows)
      (keymap-set map key (lambda () (interactive) (neomoon-presence--panel-act sym))))))

;; evil's normal and motion states own the letters: they get the keys on the same map
(declare-function evil-define-key* "evil-core")
(with-eval-after-load 'evil
  (let (keys)
    (map-keymap (lambda (event def) (push (cons (vector event) def) keys)) neomoon-presence-panel-map)
    (pcase-dolist (`(,key . ,def) keys)
      (evil-define-key* '(normal motion) neomoon-presence-panel-map key def))))

(neomoon-defview wisps
  :reads '(("ui/settings"))
  :nodes #'neomoon-presence--panel-nodes
  :draw #'neomoon-presence--panel-draw
  :keys neomoon-presence-panel-map)

(defun neomoon-presence-wisps ()
  "Show the wisps panel in the stage region, or close it when it is shown.
The panel has every switch of the wisps: a letter flips the one it names,
TAB folds a section, + and - change the number at point, g refreshes and
q hides the region.  Closing with this command gives the stage region
back what it showed, hidden again if it was.  Where the shape has no
stage region it is a window."
  (interactive)
  (let ((win (get-buffer-window "*nm:wisps*")))
    (cond ((and win (eq (window-parameter win 'neomoon-region) 'stage))
           (let* ((before neomoon-presence--panel-before) (spec (and (car before) (neomoon-region--parse (car before)))))
             (setq neomoon-presence--panel-before nil)
             (when (cdr before) (neomoon-region-hide win))
             (neomoon-region-pin 'stage (car spec) (cdr spec))))
          (win (quit-window nil win))
          ((memq 'stage (flatten-tree (neomoon-region-leaves)))
           (let ((pin (neomoon-get "ui/regions" 'stage)))
             (unless (equal pin "wisps")
               (setq neomoon-presence--panel-before (cons pin (and (memq 'stage neomoon-region--hidden) t)))))
           (neomoon-region-pin 'stage 'wisps)
           (neomoon-region-show 'stage)
           (when-let* ((w (get-buffer-window "*nm:wisps*"))) (select-window w)))
          (t (pop-to-buffer (neomoon-view-open 'wisps))))))


;;;; Apps
;; One form per switchable feature; :was is its id before the rename.

(neomoon-app neomoon-presence-wisp :was nm-wisp :fx (wisp)
  :offers (neomoon-presence-trip-functions)
  :points ((neomoon-start-hook . neomoon-presence-wisp-mode)))
(neomoon-app neomoon-presence-persona :was nm-wisp-persona
  :needs (files "talks to the wisp-chat service's socket")
  :points ((neomoon-start-hook . neomoon-presence-persona-mode)))
(neomoon-app neomoon-presence-moments :was nm-moments
  :points ((neomoon-start-hook . neomoon-presence-moments-start)
           (neomoon-heal-signal-functions . neomoon-presence--moments-alert)))
(neomoon-app neomoon-presence-edit
  :points ((neomoon-start-hook . neomoon-presence-edit-mode)))
(neomoon-app neomoon-presence-behavior :was nm-behavior
  :fx (vibe)
  :commands ((neomoon-presence-behavior "v" "view") (neomoon-presence-wisps "W" "view" stage))
  :points ((neomoon-start-hook . neomoon-presence-behavior-start)))

;; The variables before the rename: a host's init and its kept settings name them.
(dolist (old '((nm-wisp-recipes . neomoon-presence-recipes)
               (nm-wisp-persona-enabled . neomoon-presence-persona-enabled)
               (nm-wisp-persona-per-hour . neomoon-presence-persona-per-hour)
               (nm-wisp-whimsy . neomoon-presence-whimsy)
               (nm-vibe . neomoon-presence-vibe)
               (nm-vibe-dim . neomoon-presence-vibe-dim)
               (nm-wisp-mode . neomoon-presence-wisp-mode)
               (nm-wisp-persona-mode . neomoon-presence-persona-mode)))
  (defvaralias (car old) (cdr old)))

(provide 'neomoon-presence)
;;; neomoon-presence.el ends here
