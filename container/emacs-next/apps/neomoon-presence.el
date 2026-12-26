;;; neomoon-presence.el --- Agents as wisps: bodies, moods, moments and motion -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; Every followed session and every running subagent is a wisp (MISSION 7): a
;; small light the frame shader moves.  It goes to where the agent works (the
;; row of the tool it runs, the tool that asks, else the corner of the main
;; region), breathes when it asks, circles while it works, rings once when a
;; turn ends well and goes dim red when one failed.  When one agent sends another
;; a message, dots run along a thread from the sender to the receiver, which
;; flickers as they arrive (P7, P12).  Right-click a wisp to talk
;; to it, hold it to drag and fling it (P7, P12: calm).  The hop, the wander,
;; the breath and the fade run in WGSL from a start time, so a wisp costs no
;; Lisp wakeup while it moves (P8, P9).  A session's wisp has its role's colour;
;; a subagent's is a lighter, smaller one tied to its parent by a faint thread.
;; The dots mean a message, never work.  Terms: see neomoon.el.


;;;; Structure:

;; Five apps, one `neomoon-app' form each, so each switches off alone; :was names
;; the id it had (`nm-wisp', `nm-wisp-persona', `nm-moments', `nm-behavior'),
;; which `neomoon-apps-disabled' still takes: wisp (four slots, one layer, and the
;; family threads), persona (recipes, and Haiku picking one), moments (one-shot
;; flourishes), edit (a wisp flies to the edit of a file shown, and leaves a mark)
;; and behavior (SPC t v, and Vibe's dimming layer).


;;;; Configuration:

;; `neomoon-presence-persona-enabled' and `-persona-per-hour': whether Haiku may
;; pick a recipe for a resting wisp, how many an hour; `-whimsy'; `-vibe' and
;; `-vibe-dim' dim every region but main and foot.  `neomoon-presence-play': the
;; game a rested wisp plays around the text.  `neomoon-presence-recipes':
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
(defcustom neomoon-presence-wisp-family '(tether)
  "How a subagent's wisp is tied to its parent's.
`tether': a faint thread.  A message runs along it as dots."
  :type '(set (const tether)) :group 'neomoon-presence)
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
(defcustom neomoon-presence-reading-band t
  "Non-nil: a wisp reads down the lines of a shown file its agent reads."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-ink t
  "Non-nil: the newest words of a reply fade in out of its wisp's light."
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
(defcustom neomoon-presence-play t
  "Non-nil: a long-rested wisp now and then slides through the white space.
It threads the gaps between paragraphs of the main window, around the text."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-mail t
  "Non-nil: a message between two agents runs as dots from wisp to wisp.
A brief to a subagent, a SendMessage, a subagent's report and a line one
role writes to another on the bus; never the text of one."
  :type 'boolean :group 'neomoon-presence)
(defcustom neomoon-presence-vibe-dim 0.45
  "How bright a dimmed region stays under Vibe, 0 to 1."
  :type 'number :group 'neomoon-presence)

;; Hooks and a host's own data, not settings.
(defvar neomoon-presence-wisp-shape-functions nil
  "Functions called with a wisp's id, mood and spot to reshape them.
One returns (MOOD . SPOT) to replace both, nil to leave them; the first
answer wins.  A function that changes its mind calls
`neomoon-presence-wisp-refresh'.")

(defvar neomoon-presence--read-held nil
  "Wisps held at a tool call: a list of (ID BUFFER REGION LINES START SECS LINE).
REGION is the lines read, (BEG . END) of a file's BUFFER, or the node key of
the call's row in a transcript BUFFER.  LINE is non-nil at an edit's row: the
frame point its fishing line ends at, once the row is placed.")

(defvar neomoon-presence--edit-held nil
  "Wisps held at an edit: a list of (ID BUFFER MARKER TIME SPOT LINE).
LINE is the frame point of the edit the wisp's fishing line ends at, or nil.")

(defvar neomoon-presence-wisp-talk-functions nil
  "Functions called with a role when its wisp is right-clicked.
They run until one returns non-nil.")
(defvar neomoon-presence-recipes nil
  "A host's own recipes, in the form of `neomoon-presence-recipe-presets'.")


;;;; The wisps
;; What is out, where each goes and what it feels, and the sync that makes the
;; wisps out the ones wanted.

(defconst neomoon-presence-wisp-slots 4
  "Wisps at a time.  Each takes three of the renderer's 40 vec4 uniforms.
The layer has one more for its switches, `wk', and five for a game's path.")
(defconst neomoon-presence--wisp-fade 1.3 "Seconds a wisp takes to fade out, as the shader has it.")
(defconst neomoon-presence--wisp-reach 56.0 "Pixels from a wisp's place within which a right-click is its.")
(defconst neomoon-presence--wisp-moods '(calm accent warn done bad)
  "The colour of each mood: 0 rest, 1 work, 2 ask, 3 done, 4 failed.
A paused agent (waiting on its own background work) is mood 5, in its role's
colour: still and breathing.")

(defvar neomoon-presence--wisps nil
  "The wisps on screen, each a plist:
:id :role :parent :slot :from :to :hop :born :fade :mood :rest :react :react-at.
Places are frame pixels (X . Y); times are `float-time'.")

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

(defun neomoon-presence--wisp-writing-end (role)
  "Where the reply being written in ROLE's transcript ends, or nil.
It is the end of the session's open text block."
  (when-let* ((b (cl-find-if (lambda (b) (and (equal (alist-get 'type b) "text") (equal (alist-get 'state b) "open")
                                              (not (alist-get 'agent b))))
                             (neomoon-get (concat "session/" role) 'blocks) :from-end t)))
    (neomoon-presence--wisp-row role (alist-get 'id b) 'end)))

(defun neomoon-presence--wisp-writing (role)
  "The end of the reply ROLE writes, its x snapped down to a 64 px step.
So the wisp hops along the line, not at every word; nil when none is written."
  (when-let* ((at (neomoon-presence--wisp-writing-end role)))
    (cons (* 64 (floor (car at) 64)) (cdr at))))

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
  (when (and neomoon-presence-ink (not neomoon-reduced-motion)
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
    (if (consp v) (cons (+ (nth 0 e) (car v) 14) (+ (nth 1 e) (cadr v)))
      (cons (/ (+ (nth 0 e) (nth 2 e)) 2) (/ (+ (nth 1 e) (nth 3 e)) 2)))))

(defun neomoon-presence--wisp-trail (from cursor max)
  "FROM (X . Y) pulled to within MAX pixels of CURSOR along the line to it."
  (let* ((dx (- (car from) (car cursor))) (dy (- (cdr from) (cdr cursor))) (d (sqrt (+ (* dx dx) (* dy dy)))))
    (if (<= d max) from
      (cons (round (+ (car cursor) (* dx (/ max d)))) (round (+ (cdr cursor) (* dy (/ max d))))))))

(defun neomoon-presence--wisp-spot (role mood)
  "Where the wisp of ROLE goes in MOOD.
Its asking tool's row, else where the user looks, so an answer is asked
for in sight; working, the message just sent (it reads it until the reply
starts), else its running tool's row, else the end of the reply it writes
(it writes along the text); else the corner.  A working wisp whose place
is off screen or between tools stays where it is: its transcript moves too
much for it to fly home and back each time (the user, 12-19)."
  (let* ((key (concat "session/" role))
         (block (cond ((eql mood 2) (alist-get 'block (cl-find "asked" (neomoon-get key 'permissions)
                                                               :key (lambda (p) (alist-get 'state p)) :test #'equal)))
                      ((eql mood 1) (or (neomoon-presence--wisp-sent key) (neomoon-presence--wisp-open-tool key))))))
    (or (and block (neomoon-presence--wisp-row role block))
        (and (eql mood 1) (neomoon-presence--wisp-writing role))
        (if (eql mood 2)
            (let ((look (neomoon-presence--wisp-look)) (w (neomoon-presence--wisp-find role)))
              (if w (neomoon-presence--wisp-trail (plist-get w :to) look neomoon-presence-wisp-trail) look))
          (neomoon-presence--wisp-stay role mood)))))

(defun neomoon-presence--wisp-stay (id mood)
  "The place wisp ID keeps while working (MOOD 1) and out, else the corner."
  (let ((w (neomoon-presence--wisp-find id)))
    (or (and w (eql mood 1) (eql (plist-get w :mood) 1) (plist-get w :to))
        (neomoon-presence--wisp-corner))))

(defun neomoon-presence--wisp-mood (key)
  "The mood of the session document KEY, or nil when it has ended."
  (let ((state (neomoon-get key 'session 'state)))
    (cond ((equal state "ended") nil)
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

(defun neomoon-presence--wisp-wanted ()
  "Who should be out, as (ID ROLE MOOD SPOT PARENT).
Each session first, then each live subagent in the mood of its state,
with its parent's id (the agent that started it, else the session);
none while `neomoon-presence--wisp-undrawn-p'."
  (let (roles agents)
    (dolist (key (and (not (neomoon-presence--wisp-undrawn-p)) (neomoon-state-keys)))
      (when (string-prefix-p "session/" key)
        (let ((role (substring key 8)) (mood (neomoon-presence--wisp-mood key)))
          (when mood
            (let ((s (neomoon-presence--wisp-shape role mood (neomoon-presence--wisp-spot role mood))))
              (push (list role role (car s) (cdr s) nil) roles))
            (dolist (a (neomoon-get key 'agents))
              (when-let* ((m (cdr (assoc (alist-get 'state a) '(("running" . 1) ("paused" . 5) ("queued" . 0) ("lost" . 4))))))
                (let* ((id (concat role "/" (alist-get 'id a)))
                       (s (neomoon-presence--wisp-shape id m (or (neomoon-presence--wisp-row role (alist-get 'parent_block a))
                                                   (neomoon-presence--wisp-corner)))))
                  (push (list id role (car s) (cdr s) (neomoon-presence--wisp-parent key a)) agents))))))))
    (append (nreverse roles) (nreverse agents))))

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
                                     :roam roam :hop now :born (plist-get w :born) :rest (and (eql mood 0) (or (plist-get w :rest) now))
                                     :mood (if (and (eql mood 0) (memq old '(1 2))) 3 mood))
                               (delq w neomoon-presence--wisps))))))
        (when-let* (((not (neomoon-presence--wisp-find id))) (slot (neomoon-presence--wisp-slot)))
          (push (list :id id :role role :parent parent :slot slot :from spot :to spot :hop now :born now :mood mood
                      :roam (neomoon-presence--wisp-roam-p spot)
                      :rest (and (eql mood 0) now))
                neomoon-presence--wisps))))
    (dolist (m neomoon-fx--marks) ; the spin of a wisp no longer wanted ends
      (when (and (eq (car-safe (car m)) 'neomoon-presence-work) (not (assoc (cadr (car m)) wanted))) (neomoon-fx-unmark (car m))))
    (setq neomoon-presence--overflow (cl-count-if-not (lambda (x) (neomoon-presence--wisp-find (car x))) wanted))
    (dolist (w neomoon-presence--wisps)
      (unless (or (plist-get w :fade) (assoc (plist-get w :id) wanted))
        (plist-put w :fade now)
        (neomoon-defer #'neomoon-presence--wisp-free (+ neomoon-presence--wisp-fade 0.2) 'neomoon-presence-wisp-free)))
    (setq neomoon-presence--wisp-put (cl-remove-if-not (lambda (p) (assoc (car p) wanted)) neomoon-presence--wisp-put))
    (neomoon-presence--wisp-show)))

(defun neomoon-presence-wisp-refresh ()
  "Sync the wisps now, for a shape that changed; nothing while they are off."
  (when neomoon-presence--wisp-sub (neomoon-presence--wisp-sync)))

(defun neomoon-presence--wisp-free ()
  "Free the slots of the wisps that finished fading.
Re-arm while one is still fading."
  (let ((now (float-time)))
    (setq neomoon-presence--wisps (cl-remove-if (lambda (w) (and (plist-get w :fade) (> now (+ (plist-get w :fade) neomoon-presence--wisp-fade))
                                                     (not (neomoon-presence--mail-tied-p (plist-get w :id)))))
                                       neomoon-presence--wisps))
    (when (cl-find-if (lambda (w) (plist-get w :fade)) neomoon-presence--wisps) (neomoon-defer #'neomoon-presence--wisp-free 0.5 'neomoon-presence-wisp-free))
    (neomoon-presence--wisp-show)))

;;;; Pace
;; While the wisps are drawn the renderer owes `neomoon-fx-fps' frames a second.  Its own count of
;; frames shown (Neomacs's diagnostics server, on the loopback) says whether it keeps up.  Frames
;; that stay slow send the wisps away, which stops the drawing they ask for; after a rest they
;; come back, and one that finds it slow again rests twice as long (the user, 12-25).

(defcustom neomoon-presence-pace 0.6
  "The share of `neomoon-fx-fps' below which frames are slow.
Nil: the wisps never hide."
  :type '(choice (const :tag "Never hide" nil) number) :group 'neomoon-presence)
(defcustom neomoon-presence-pace-every 5 "Seconds between two looks at the frames, while wisps are drawn."
  :type 'number :group 'neomoon-presence)
(defcustom neomoon-presence-pace-patience 3 "Slow looks in a row before the wisps hide."
  :type 'natnum :group 'neomoon-presence)
(defcustom neomoon-presence-pace-rest '(60 . 960)
  "Seconds hidden wisps rest, (FIRST . MOST).
Doubled each time they come back to slow frames."
  :type '(cons number number) :group 'neomoon-presence)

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
ambling, on a trip or held at an edit or a read."
  (and neomoon-presence-wisp-doze
       (not (or neomoon-presence--trips neomoon-presence--edit-held neomoon-presence--read-held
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
      (neomoon-presence--mail-session key t))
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
  (neomoon-presence--play-check)
  (dolist (key (delete-dups (mapcar #'car paths)))
    (when (string-prefix-p "mail/" key) (neomoon-presence--mail-bus (substring key 5))))
  (dolist (key (delete-dups (mapcar #'car paths)))
    (when (string-prefix-p "session/" key) (neomoon-presence--ink-soon (substring key 8))))
  (dolist (p (seq-remove #'neomoon-presence--stream-p paths))
    (when (or (string-prefix-p "session/" (car p)) (member (car p) '("ui/regions" "ui/settings")))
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
        (neomoon-presence--mail-session key)))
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
      (when (and (neomoon-presence--react-fresh ; nil between such calls, so the next one is new
                  key 'read (and use (neomoon-presence--tool-plays-p use) use))
                 (not quiet))
        (neomoon-presence--tool-arrive (owner use) role use))
      (when (and (neomoon-presence--react-fresh key 'bad bad) (not quiet))
        (let ((id (owner bad)) (now (float-time)) (at (gethash (cons key 'bad-at) neomoon-presence--react-seen 0)))
          (neomoon-presence--temper-nudge role 'steadiness -0.01)
          (puthash (cons key 'bad-at) now neomoon-presence--react-seen)
          (when (or (< (neomoon-presence-temper role 'steadiness) 0.65) (< (- now at) 90))
            (neomoon-presence--react id 'shiver)))))))

;;;; Messages
;; One agent tells another something: dots run along the thread between their
;; wisps, from the sender's to the receiver's, in the sender's colour, and the
;; receiver flickers as they arrive.  Two wisps with no thread between them get
;; a passing one.  Within a session they are found in its document; between
;; roles in the inboxes of the bus, followed as core's sources.  One deferred
;; job times the arrivals and the ends; the dots run on the GPU clock.

(defconst neomoon-presence--mail-travel 1.2 "Seconds until the dots reach the receiver.")
(defconst neomoon-presence--mail-secs 1.5 "Seconds a message is drawn, as the shader has it.")
(defconst neomoon-presence--mail-most 3 "Messages drawn at a time; the rest are dropped.")
(defconst neomoon-presence--mail-burst 2.0 "Seconds within which the same two wisps show one message.")
(defconst neomoon-presence--mail-lines 60 "Newest lines of an inbox that are looked at.")
(defconst neomoon-presence--mail-nobody '("host" "editor" "update") "Senders on the bus that are no agent.")
(defconst neomoon-presence--mail-live '("running" "paused" "queued") "The states of a subagent at work.")
(defvar neomoon-presence--mail-seen (make-hash-table :test #'equal)
  "What was there at the last look, under (KIND . NAME).")
(defvar neomoon-presence--mail-last (make-hash-table :test #'equal)
  "When each pair of wisps last showed a message, under their sorted ids.")

(defun neomoon-presence--mail-tied-p (id)
  "Non-nil when a message under way starts or ends at the wisp ID."
  (cl-some (lambda (m) (or (equal id (plist-get m :from)) (equal id (plist-get m :to)))) neomoon-presence--mail-now))

(defun neomoon-presence--mail-carrier (from to)
  "The wisp whose uniform draws a message from FROM to TO, or nil.
A subagent's before its parent's, else the sender's, else the receiver's:
each draws one at a time."
  (cl-find-if-not (lambda (id) (cl-find id neomoon-presence--mail-now :test #'equal
                                        :key (lambda (m) (plist-get m :carrier))))
                  (if (equal (plist-get (neomoon-presence--wisp-find to) :parent) from) (list to from) (list from to))))

(defun neomoon-presence--mail (from to)
  "Show a message from the wisp FROM to the wisp TO; non-nil when shown.
Nothing with the switch off or under reduced motion, without both wisps,
for a receiver that fades, within a burst, or with enough under way."
  (let* ((a (neomoon-presence--wisp-find from)) (b (neomoon-presence--wisp-find to))
         (now (float-time)) (pair (sort (list from to) #'string<))
         (carrier (and a b (neomoon-presence--mail-carrier from to))))
    (when (and neomoon-presence-mail (not neomoon-reduced-motion) carrier (not (equal from to)) (not (plist-get b :fade))
               (< (length neomoon-presence--mail-now) neomoon-presence--mail-most)
               (> (- now (gethash pair neomoon-presence--mail-last 0)) neomoon-presence--mail-burst))
      (puthash pair now neomoon-presence--mail-last)
      (push (list :from from :to to :carrier carrier :partner (if (equal carrier from) to from) :at now)
            neomoon-presence--mail-now)
      (neomoon-presence--mail-arm)
      (neomoon-presence--wisp-show) ; dozing wisps wake: a message is a change
      t)))

(defun neomoon-presence--mail-arm ()
  "Have the one job of the messages run at the next arrival or end."
  (when neomoon-presence--mail-now
    (neomoon-defer #'neomoon-presence--mail-step
                   (max 0.01 (- (cl-loop for m in neomoon-presence--mail-now
                                         minimize (+ (plist-get m :at) (if (plist-get m :done) neomoon-presence--mail-secs
                                                                         neomoon-presence--mail-travel)))
                                (float-time)))
                   'neomoon-presence-mail)))

(defun neomoon-presence--mail-step ()
  "Flicker the receivers the dots have reached, and drop the messages over."
  (let ((now (float-time)))
    (dolist (m neomoon-presence--mail-now)
      (when (and (not (plist-get m :done)) (>= now (+ (plist-get m :at) neomoon-presence--mail-travel)))
        (plist-put m :done t)
        (when neomoon-presence-mail (neomoon-presence--react (plist-get m :to) 'flicker))))
    (setq neomoon-presence--mail-now
          (cl-remove-if (lambda (m) (>= now (+ (plist-get m :at) neomoon-presence--mail-secs))) neomoon-presence--mail-now))
    (neomoon-presence--mail-arm)
    (neomoon-presence--wisp-show)))

(defun neomoon-presence--mail-uniform (w)
  "What wisp W's uniform says of the message it draws, as (CODE . START).
CODE is 0 with none, else 1 plus the other end's slot, 4 when the dots run
towards W and 8 when a family thread joins the two already."
  (let* ((id (plist-get w :id))
         (m (and neomoon-presence-mail
                 (cl-find id neomoon-presence--mail-now :key (lambda (m) (plist-get m :carrier)) :test #'equal)))
         (o (and m (neomoon-presence--wisp-find (plist-get m :partner)))))
    (if (not o) '(0 . 0)
      (cons (+ 1 (plist-get o :slot)
               (if (equal id (plist-get m :to)) 4 0)
               (if (and (memq 'tether neomoon-presence-wisp-family)
                        (not (plist-get w :fade)) (not (plist-get o :fade))
                        (or (equal (plist-get w :parent) (plist-get o :id)) (equal (plist-get o :parent) id)))
                   8 0))
            (neomoon-fx-time (plist-get m :at))))))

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
         (sends (cl-remove-if-not (lambda (b) (and (equal (alist-get 'tool b) "SendMessage")
                                                   (alist-get 'to (alist-get 'input b))))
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
                   (neomoon-presence--mail (neomoon-presence--wisp-parent key a) id))
                  ((and (member was neomoon-presence--mail-live) (equal state "done"))
                   (neomoon-presence--mail id (neomoon-presence--wisp-parent key a))))))
        (dolist (b sends)
          (unless (member (alist-get 'id b) (cdr old))
            (when-let* ((to (neomoon-presence--mail-to key (alist-get 'to (alist-get 'input b)))))
              (neomoon-presence--mail (concat role (and (alist-get 'agent b) (concat "/" (alist-get 'agent b)))) to))))))))

(defun neomoon-presence--mail-read (file)
  "Who wrote to another in the newest lines of the inbox FILE: ((id from to)...).
Nothing else of a line is kept, its text least of all."
  (let (rows)
    (dolist (line (last (split-string (neomoon-source-text file) "\n" t) neomoon-presence--mail-lines))
      (let* ((r (ignore-errors (neomoon-state-decode line)))
             (id (alist-get 'id r)) (from (alist-get 'from r)) (to (alist-get 'to r)))
        (when (and id (stringp from) (stringp to) (not (equal from to))
                   (not (member from neomoon-presence--mail-nobody)))
          (push `((id . ,id) (from . ,from) (to . ,to)) rows))))
    (nreverse rows)))

(defun neomoon-presence--mail-bus (role &optional quiet)
  "Send the new lines of ROLE's inbox.  With QUIET, or at first, only learn them."
  (let ((rows (neomoon-get (concat "mail/" role)))
        (old (gethash (cons 'bus role) neomoon-presence--mail-seen 'none)))
    (puthash (cons 'bus role) (mapcar (lambda (r) (alist-get 'id r)) rows) neomoon-presence--mail-seen)
    (unless (or quiet (eq old 'none))
      (dolist (r rows)
        (unless (member (alist-get 'id r) old)
          (neomoon-presence--mail (alist-get 'from r) role))))))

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

(defun neomoon-presence--mail-forget ()
  "Drop the messages under way and what was learnt."
  (neomoon-sched-cancel 'neomoon-presence-mail)
  (setq neomoon-presence--mail-now nil)
  (clrhash neomoon-presence--mail-seen)
  (clrhash neomoon-presence--mail-last))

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
  "Maybe send a wisp that has rested five minutes on a trip: play, look or visit.
Energy, curiosity and sociability weigh them; none under reduced motion,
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
                ((not (and neomoon-presence-play (< (random 100) (* 60 (neomoon-presence-temper id 'energy)))
                           (neomoon-presence--play-start w)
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
// point j of the path of the wisp that plays: four to a uniform, each x + 4096 y
fn wplay_pt(j: i32) -> vec2<f32> {
  var v = u_wp0();
  if (j > 11) { v = u_wp3(); } else if (j > 7) { v = u_wp2(); } else if (j > 3) { v = u_wp1(); }
  let k = j % 4;
  let c = select(select(select(v.x, v.y, k == 1), v.z, k == 2), v.w, k == 3);
  return vec2<f32>(c % 4096.0, floor(c / 4096.0));
}

// where along its path the playing wisp is: wg = (start, seconds, length, points).  It eases off and
// in, and the middle of the places 6 px behind and ahead rounds the corners
fn wplay(t: f32) -> vec2<f32> {
  let g = u_wg();
  let d = g.z * smoothstep(0.0, 1.0, (t - g.x) / max(g.y, 0.1));
  let lo = max(d - 6.0, 0.0);
  let hi = min(d + 6.0, g.z);
  var last = wplay_pt(0);
  var back = last;
  var fore = last;
  var gone = 0.0;
  for (var j = 1; j < 16; j = j + 1) {
    if (f32(j) > g.w - 0.5 || gone > hi) { break; }
    let next = wplay_pt(j);
    let len = distance(last, next);
    if (lo >= gone) { back = mix(last, next, clamp((lo - gone) / max(len, 0.001), 0.0, 1.0)); }
    fore = mix(last, next, clamp((hi - gone) / max(len, 0.001), 0.0, 1.0));
    gone = gone + len;
    last = next;
  }
  return (back + fore) * 0.5;
}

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
  // on the way it swoops along an arc of its own and flutters, both gone once it arrives
  let dv = a.zw - a.xy;
  let arc = sin(3.14159 * y) * (0.15 * (seed - 2.0) + 0.04) + 0.16 * y * (1.0 - y) * sin(s * 7.0 + ph);
  let fly = vec2<f32>(-dv.y, dv.x) * arc;
  let still = mood > 4.5;
  // rest: Lissajous terms at irrational ratios; work: a small circle; ask: a bob
  var o = vec2<f32>(sin(t * 0.37 + ph) * 30.0 + sin(t * 0.52 + ph * 1.7) * 16.0,
                    cos(t * 0.29 + ph * 2.3) * 20.0 + sin(t * 0.47 + ph) * 10.0);
  if (mood > 0.5 && mood < 1.5) { o = vec2<f32>(cos(t * 1.6 + ph), sin(t * 1.6 + ph) * 0.7) * 20.0; }
  // asking: a bob that grows from 3 to 8 px over three minutes of waiting
  if (mood > 1.5 && mood < 2.5) { o = vec2<f32>(0.0, sin(t * 2.6 + ph) * (3.0 + 5.0 * clamp((t - b.x) / 180.0, 0.0, 1.0))); }
  // at home (b.w bit 23) it roams the screen, slowly, on a path of its own; when its waves line
  // up it strays past an edge for a while (there is no wall), and they always bring it back;
  // without the excursion (wk.w 0) the path is a fifth smaller and stays inside
  if (floor(b.w / 8388608.0) > 0.5) {
    let fr = u.iResolution.xy / max(u.iResolution.z, 1.0) * mix(0.8, 1.0, u_wk().w);
    o = o + vec2<f32>(fr.x * (0.22 * sin(t * 0.07 + ph) + 0.12 * sin(t * 0.031 + ph * 2.1) + 0.2 * sin(t * 0.017 + ph * 3.1)),
                      fr.y * (0.2 * cos(t * 0.053 + ph * 1.3) + 0.1 * sin(t * 0.023 + ph * 0.7) + 0.22 * sin(t * 0.013 + ph * 1.9)));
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

// in from its birth at b.y, out from its fade at b.z
fn wfade(b: vec4<f32>, t: f32) -> f32 {
  var fade = clamp((t - b.y) / 0.8, 0.0, 1.0);
  if (b.z >= 0.0) { fade = fade * (1.0 - clamp((t - b.z) / 1.2, 0.0, 1.0)); }
  return fade;
}

// the switches, one uniform for all wisps: wk = (lens 0 or 1, the lantern's strength or 0, the
// flight's speed, the edge excursion 0 or 1)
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

// the message slot i draws, between it and slot m % 4: c.z is 2 (m + 1), c.w its start.  m has 4
// when the dots run towards this wisp, 8 when a family thread is there already, else a passing one
// is drawn.  The dots run from the sender in its colour, their front there in 1.2 s; all of it
// fades in and out in 1.5 s
fn wmail(pl: vec2<f32>, h: vec2<f32>, rgb: vec3<f32>, c: vec4<f32>, t: f32) -> vec3<f32> {
  let m = i32(floor(c.z / 2.0)) - 1;
  let age = t - c.w;
  if (m < 0 || age < 0.0 || age > 1.5) { return vec3<f32>(0.0); }
  let other = wisp_pos(m % 4, t);
  let ab = other.xy - h;
  let len = max(length(ab), 1.0);
  let th0 = wthread(pl, ab);
  let back = (m / 4) % 2 == 1;
  let along = select(th0.y, len - th0.y, back);
  var th = 0.0;
  if (m < 8) { th = exp(-th0.x * th0.x / 1.2) * 0.22; }
  if (along > 0.0 && along < len && along < len * smoothstep(0.0, 1.0, age / 1.2)) {
    let ph = fract((along - age * 90.0) / 18.0) - 0.5;
    th = th + exp(-ph * ph * 108.0) * exp(-th0.x * th0.x / 1.5) * 0.5;
  }
  let ink = select(rgb, wisp_ink(m % 4), back);
  return ink * th * other.z * min(1.0, age / 0.15) * (1.0 - smoothstep(1.2, 1.5, age));
}

// c: the frame point a wisp held at an edit is tied to (xy), when z is odd; the message (wmail)
fn wisp(p: vec2<f32>, a: vec4<f32>, b: vec4<f32>, c: vec4<f32>, s: f32) -> vec3<f32> {
  let seed = wseed(a);
  let mood = wmood(b.w);
  if (mood < -0.5) { return vec3<f32>(0.0); }
  let rgb = wcol(b);
  let pk = i32(floor(b.w / 262144.0) % 8.0) - 1;
  let sz = select(1.0, 1.55, floor(b.w / 2097152.0) % 2.0 > 0.5);
  let t = u.iTime;
  // b.z below -1 is a reaction, -1 minus its kind (1 flicker, 2 shiver, 3 lift, 4 settle), from b.x
  let rk = max(floor(0.5 - b.z) - 1.0, 0.0);
  let r = max(t - b.x, 0.0);
  var h = at(a, b, t, seed, mood);
  if (abs(rk - 2.0) < 0.5) { h.x = h.x + sin(r * 70.0) * 3.0 * exp(-r * 4.5); }
  if (abs(rk - 3.0) < 0.5) { h.y = h.y - 12.0 * sin(3.14159 * clamp(r / 1.4, 0.0, 1.0)); }
  let q = (p - h * s) / s;
  // the form: a change of mood wobbles it once; failed is flat
  let k = clamp((t - b.x) / 0.6, 0.0, 1.0);
  let wob = (1.0 - k) * sin(k * 18.0) * 0.35 * step(0.5, t - b.x) * select(1.0, 0.0, rk > 0.5);
  let d0 = length(q) * sz;
  var d = length(vec2<f32>(q.x * (1.0 + wob), q.y * (1.0 - wob)));
  if (abs(mood - 4.0) < 0.5) { d = length(vec2<f32>(q.x * 0.6, q.y * 1.8)); }
  d = d * sz;
  var tail = vec3<f32>(0.0);
  for (var j = 1; j <= 6; j = j + 1) {
    let g = at(a, b, t - 0.05 * f32(j), seed, mood);
    let gd = distance(p, g * s) / s;
    tail = tail + rgb * exp(-gd * gd / 8.0) * 0.22 * (1.0 - f32(j) / 7.0) * smoothstep(1.0, 6.0, distance(g, h));
  }
  let fade = wfade(b, t);
  var core = exp(-(d / 7.5) * (d / 7.5) * 4.0);
  if (mood > 1.5 && mood < 2.5) { core = exp(-((d - 7.0) / 3.5) * ((d - 7.0) / 3.5)); }
  let halo = 1.0 / pow(1.0 + (d / 12.0) * (d / 12.0), 1.5);
  var glow = 1.0 - exp(-(core * 1.5 + halo * 0.3));
  if (mood > 1.5 && mood < 2.5) { glow = glow * (0.65 + 0.35 * sin(t * 2.6 + seed)); }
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
  // outside the fade: the report of a subagent that fades out is still seen whole
  return col * fade * rg + wmail(p / s - h, h, rgb, c, t);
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

(defun neomoon-presence--wisp-switches ()
  "The switches of the wisp layer as its one uniform `wk'.
The lens (0 or 1), the lantern's strength (0 when off), the flight's
speed and the edge excursion (0 or 1)."
  (vector (if neomoon-presence-lens 1 0)
          (if neomoon-presence-lantern (float (max 0.0 (min 1.5 neomoon-presence-lantern-strength))) 0)
          (float (max 0.1 neomoon-presence-flight-speed))
          (if neomoon-presence-edge-excursion 1 0)))

(defun neomoon-presence--wisp-uniforms ()
  "The uniforms of every slot, or `:idle' with no wisp out."
  (if (null neomoon-presence--wisps) :idle
    (cl-loop for i below neomoon-presence-wisp-slots
             for w = (cl-find i neomoon-presence--wisps :key (lambda (w) (plist-get w :slot)))
             append (and (= i 0) (cons (cons 'wk (neomoon-presence--wisp-switches)) (neomoon-presence--play-uniforms)))
             append (list (cons (intern (format "wa%d" i))
                                (if w (let ((ph (neomoon-presence--wisp-phase (plist-get w :id))))
                                        (vector (+ ph (floor (car (plist-get w :from)))) (cdr (plist-get w :from))
                                                (+ ph (floor (car (plist-get w :to)))) (cdr (plist-get w :to))))
                                  [0 0 0 0]))
                          (cons (intern (format "wb%d" i))
                                (if w (vector (neomoon-fx-time (plist-get w :hop)) (neomoon-fx-time (plist-get w :born))
                                              (if (plist-get w :fade) (neomoon-fx-time (plist-get w :fade)) (- -1 (or (plist-get w :react) 0)))
                                              (neomoon-presence--wisp-pack w))
                                  [0 0 0 0]))
                          ;; the point a wisp held at an edit is tied to (in its file, else at its
                          ;; row), and the message this slot draws
                          (cons (intern (format "wc%d" i))
                                (let* ((id (and w (not (plist-get w :fade)) (plist-get w :id)))
                                       (to (and id (or (nth 5 (assoc id neomoon-presence--edit-held))
                                                       (nth 6 (assoc id neomoon-presence--read-held)))))
                                       (line (and (consp to) to))
                                       (mail (if w (neomoon-presence--mail-uniform w) '(0 . 0))))
                                  (vector (if line (car line) 0) (if line (cdr line) 0)
                                          (+ (if line 1 0) (* 2 (car mail))) (cdr mail))))))))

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

(neomoon-deffx wisp
  :layer (concat neomoon-presence--wisp-pos-wgsl neomoon-presence--wisp-wgsl
                 (mapconcat (lambda (i) (format "  { let l = wisp_lamp(p, u_wa%1$d(), u_wb%1$d(), s); off = off + l.xy; lit = lit + wcol(u_wb%1$d()) * l.z; }\n" i))
                            (number-sequence 0 (1- neomoon-presence-wisp-slots)) "")
                 ;; the text under the lenses, sampled again, then lit
                 "  if (dot(off, off) > 0.01) { rgb = textureSampleLevel(iChannel0, iChannel0Sampler, (p + off) / u.iResolution.xy, 0.0).rgb; }\n"
                 "  rgb = rgb + rgb * lit;\n"
                 (mapconcat (lambda (i) (format "  rgb = rgb + wisp(p, u_wa%1$d(), u_wb%1$d(), u_wc%1$d(), s);\n" i))
                            (number-sequence 0 (1- neomoon-presence-wisp-slots)) "")
                 "  return vec4<f32>(rgb, base.a);\n}\n")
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

(defun neomoon-presence--wisp-pos (id from to mood amble t0 now &optional roam)
  "Where the shader draws wisp ID at shader time NOW: the Lisp twin of `at'.
It hopped at T0 from FROM to TO (X . Y) in MOOD, ambling or not, roaming
from home with ROAM."
  (let* ((seed (* 8 (neomoon-presence--wisp-phase id))) (ph (* seed 3.7))
         (s (max (- now t0) 0.0)) (k (* (+ 1.5 (* 0.15 seed)) (max 0.1 neomoon-presence-flight-speed)))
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
  (let ((o (neomoon-presence--wisp-drift mood ph now t0)))
    (if (or (not roam) (eql mood 5)) o
      (let* ((in (if neomoon-presence-edge-excursion 1.0 0.8)) ; without the excursion the path stays inside
             (fw (* in (frame-pixel-width (neomoon-presence--wisp-frame)))) (fh (* in (frame-pixel-height (neomoon-presence--wisp-frame)))))
        (cons (+ (car o) (* fw (+ (* 0.22 (sin (+ (* now 0.07) ph))) (* 0.12 (sin (+ (* now 0.031) (* ph 2.1))))
                                  (* 0.2 (sin (+ (* now 0.017) (* ph 3.1)))))))
              (+ (cdr o) (* fh (+ (* 0.2 (cos (+ (* now 0.053) (* ph 1.3)))) (* 0.1 (sin (+ (* now 0.023) (* ph 0.7))))
                                  (* 0.22 (sin (+ (* now 0.013) (* ph 1.9))))))))))))

(defun neomoon-presence--wisp-drift (mood ph now t0)
  "The small motion of MOOD at shader time NOW, hopped at T0: swarm, circle or bob."
  (cond ((eql mood 5) '(0.0 . 0.0))
        ((eql mood 1) (cons (* 20 (cos (+ (* now 1.6) ph))) (* 14 (sin (+ (* now 1.6) ph)))))
        ((eql mood 2) (cons 0.0 (* (sin (+ (* now 2.6) ph)) (+ 3.0 (* 5.0 (max 0.0 (min 1.0 (/ (- now t0) 180.0))))))))
        (t (cons (+ (* 30 (sin (+ (* now 0.37) ph))) (* 16 (sin (+ (* now 0.52) (* ph 1.7)))))
                 (+ (* 20 (cos (+ (* now 0.29) (* ph 2.3)))) (* 10 (sin (+ (* now 0.47) ph))))))))

(defun neomoon-presence--wisp-drawn-at (w)
  "The place wisp W is drawn at now."
  (if (plist-get w :play) (neomoon-presence--play-pos w (float-time))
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

(defvar neomoon-presence--wisp-drawn nil "Each wisp's drawn place just before the shader's clock restarts.")

(defun neomoon-presence--wisp-rebase (when)
  "Keep every wisp where it is drawn across a restart of the shader's clock.
WHEN is `before' (note the places under the old clock) or `after' (hop
from them, as a new hop starts the drift again).  A wisp that plays has no
drift: its place follows from the wall clock, so it is left alone."
  (if (eq when 'before)
      (setq neomoon-presence--wisp-drawn
            (cl-loop for w in neomoon-presence--wisps unless (plist-get w :play)
                     collect (cons w (neomoon-presence--wisp-drawn-at w))))
    (pcase-dolist (`(,w . ,at) neomoon-presence--wisp-drawn)
      (let ((bob (neomoon-presence--wisp-bob (plist-get w :mood) (* 3.7 8 (neomoon-presence--wisp-phase (plist-get w :id)))
                                             (neomoon-fx-time (float-time)) (neomoon-fx-time (float-time)) (plist-get w :roam))))
        (plist-put w :from (cons (round (- (car at) (car bob))) (round (- (cdr at) (cdr bob)))))
        (plist-put w :hop (float-time))))
    (setq neomoon-presence--wisp-drawn nil)
    (neomoon-fx-update 'wisp)))

(defun neomoon-presence--wisp-refit (refit)
  "Around advice of `neomoon-fx--refit', which restarts the shader clock.
Keep each wisp where it is drawn across REFIT."
  (neomoon-presence--wisp-rebase 'before)
  (unwind-protect (funcall refit) (neomoon-presence--wisp-rebase 'after)))

(defun neomoon-presence--wisp-hold (w pos &optional to)
  "Put wisp W at POS at once, or send it from POS to TO on the shader's clock."
  (when (plist-get w :play) (neomoon-presence--play-forget) (plist-put w :play nil))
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


;;;; Play
;; A game for a rested wisp: it slides through the white space of the main
;; window, into the gaps between paragraphs and out again, around the text.
;; Lisp looks once: it lays a grid over the window, blocks the cells the text
;; covers and searches a way from gap to gap.  The shader then moves the wisp
;; along that way's points on its own clock; Lisp ends the game when it is
;; over, or as soon as the text under it changed or scrolled.

(defconst neomoon-presence--play-points 16 "Points of a path at most: four of the layer's uniforms.")
(defconst neomoon-presence--play-gaps 3 "Gaps a game visits at most.")
(defconst neomoon-presence--play-entry 2.4 "Seconds a wisp takes to slide over to its path, as the shader has it.")
(defconst neomoon-presence--play-speed 220.0 "Pixels a second along the path, at flight speed 1.")
(defconst neomoon-presence--play-round 6.0 "Pixels before and after a corner that round it, as the shader has it.")
(defconst neomoon-presence--play-pad 8 "Pixels kept free beside the text.")
(defconst neomoon-presence--play-least 300 "Pixels a path has at least to be worth a game.")
(defvar neomoon-presence--play nil
  "The game under way: (ID WINDOW BUFFER TICK START EDGES), or nil.
The rest is what its path was measured on; the wisp's own :play is
\(:start :secs :length :points).")

(defun neomoon-presence--play-drawn-p (string)
  "Non-nil when the overlay STRING draws something in the text area."
  (and (stringp string) (not (string-blank-p string))
       (not (eq 'margin (car-safe (car-safe (get-text-property 0 'display string)))))))

(defun neomoon-presence--play-opaque-p (beg end)
  "Non-nil when BEG to END shows more than its characters tell.
That is an overlay's string, or an image or a string in place of blanks."
  (or (cl-some (lambda (o) (or (neomoon-presence--play-drawn-p (overlay-get o 'before-string))
                               (neomoon-presence--play-drawn-p (overlay-get o 'after-string))))
               (overlays-in beg end))
      (cl-loop with p = beg while (< p end)
               for d = (get-char-property p 'display) for q = (next-single-char-property-change p 'display nil end)
               thereis (and (or (stringp d) (memq (car-safe d) '(image slice)))
                            (string-blank-p (buffer-substring-no-properties p q)))
               do (setq p q))))

(defun neomoon-presence--play-runs (win beg end left right)
  "The stretches of text (X0 . X1) in the row BEG to END of WIN, in pixels.
LEFT and RIGHT are WIN's edges.  Three blanks part two stretches; what
cannot be measured reaches to the edge."
  (if (neomoon-presence--play-opaque-p beg end) (list (cons left right))
    (goto-char beg)
    (cl-loop while (re-search-forward "[^ \t\n]+\\(?:[ \t]\\{1,2\\}[^ \t\n]+\\)*" end t)
             collect (let* ((b (match-beginning 0)) (e (match-end 0))
                            (x0 (pos-visible-in-window-p b win t)) (x1 (and (< e end) (pos-visible-in-window-p e win t))))
                       (goto-char e)
                       (cons (if (consp x0) (+ left (car x0)) left) (if (consp x1) (+ left (car x1)) right))))))

(defun neomoon-presence--play-text (win)
  "The rects (X0 Y0 X1 Y1) of the frame that the text in WIN covers.
A child frame over WIN, as the compose box, counts too."
  (pcase-let ((`(,left ,top ,right ,bottom) (window-inside-pixel-edges win)) (rows nil) (rects nil))
    (with-current-buffer (window-buffer win)
      (save-excursion
        (let ((end (window-end win t)) (more t))
          (goto-char (window-start win))
          (while (and more (< (point) end))
            (let ((beg (point)) (v (pos-visible-in-window-p (point) win t)))
              (setq more (and (= 1 (vertical-motion 1 win)) (> (point) beg)))
              (push (list beg (if more (point) end) (if (consp v) (+ top (cadr v)) top)) rows)))
          (setq rows (nreverse rows))
          (while rows
            (pcase-let* ((`(,beg ,end ,y) (pop rows)) (h (frame-char-height (window-frame win)))
                         (y1 (cond (rows (nth 2 (car rows))) ((neomoon-presence--play-opaque-p beg end) bottom) (t (min bottom (+ y (* 2 h)))))))
              (pcase-dolist (`(,x0 . ,x1) (neomoon-presence--play-runs win beg end left right))
                (push (list x0 y x1 y1) rects)))))))
    (dolist (f (frame-list))
      (when (and (eq (frame-parameter f 'parent-frame) (window-frame win)) (eq t (frame-visible-p f)))
        (let ((at (frame-position f)))
          (push (list (car at) (cdr at) (+ (car at) (frame-pixel-width f)) (+ (cdr at) (frame-pixel-height f))) rects))))
    rects))

(defun neomoon-presence--play-grid (edges rects cell)
  "A grid of CELL pixel squares over EDGES, blocked where RECTS are.
\(LEFT TOP CELL COLUMNS ROWS BLOCKED), BLOCKED a bool-vector by row."
  (pcase-let* ((`(,left ,top ,right ,bottom) edges)
               (cols (max 0 (/ (- right left) cell))) (rows (max 0 (/ (- bottom top) cell))) (blocked (make-bool-vector (* cols rows) nil)))
    (pcase-dolist (`(,x0 ,y0 ,x1 ,y1) rects)
      (cl-loop for r from (max 0 (floor (- y0 top) cell)) to (min (1- rows) (floor (- y1 top 1) cell)) do
               (cl-loop for c from (max 0 (floor (- x0 left neomoon-presence--play-pad) cell))
                        to (min (1- cols) (floor (+ (- x1 left 1) neomoon-presence--play-pad) cell))
                        do (aset blocked (+ c (* r cols)) t))))
    (list left top cell cols rows blocked)))

(defun neomoon-presence--play-xy (grid i)
  "The middle (X . Y) of cell I of GRID on the frame."
  (pcase-let ((`(,left ,top ,cell ,cols) grid))
    (cons (+ left (* cell (% i cols)) (/ cell 2)) (+ top (* cell (/ i cols)) (/ cell 2)))))

(defun neomoon-presence--play-flood (grid from &optional to)
  "For each cell of GRID the cell before it on the shortest way from FROM.
A vector; nil where no way leads.  With TO it stops once it is there."
  (let* ((cols (nth 3 grid)) (blocked (nth 5 grid)) (n (* cols (nth 4 grid)))
         (prev (make-vector n nil)) (queue (make-vector n 0)) (head 0) (end 1))
    (aset prev from from)
    (aset queue 0 from)
    (while (and (< head end) (not (and to (aref prev to))))
      (let* ((i (aref queue head)) (c (% i cols)) (k 0))
        (setq head (1+ head))
        (while (< k 4)
          (let ((j (cond ((= k 0) (if (> c 0) (1- i) -1)) ((= k 1) (if (< c (1- cols)) (1+ i) -1)) ((= k 2) (- i cols)) (t (+ i cols)))))
            (when (and (>= j 0) (< j n) (not (aref prev j)) (not (aref blocked j)))
              (aset prev j i)
              (aset queue end j)
              (setq end (1+ end))))
          (setq k (1+ k)))))
    prev))

(defun neomoon-presence--play-open-p (grid a b)
  "Non-nil when the straight line from cell A to cell B of GRID is free."
  (pcase-let* ((`(,_ ,_ ,_ ,cols ,_ ,blocked) grid) (ca (% a cols)) (ra (/ a cols)) (dc (- (% b cols) ca)) (dr (- (/ b cols) ra))
               (n (* 4 (max 1 (abs dc) (abs dr)))))
    (cl-loop for i from 0 to n
             never (aref blocked (+ (floor (+ ca 0.5 (/ (* dc i 1.0) n))) (* cols (floor (+ ra 0.5 (/ (* dr i 1.0) n)))))))))

(defun neomoon-presence--play-way (grid prev to)
  "The corners of the way to cell TO of GRID that the flood PREV found.
Its cells pulled straight wherever a line between two of them is free;
without the first."
  (let ((cells (list to)) corners)
    (while (/= (car cells) (aref prev (car cells))) (push (aref prev (car cells)) cells))
    (let* ((way (vconcat cells)) (last (1- (length way))) (i 0))
      (while (< i last)
        ;; the next corner: strides that double while the line is free and halve when it is not
        (let ((far (1+ i)) (stride 1))
          (while (> stride 0)
            (if (and (<= (+ far stride) last) (neomoon-presence--play-open-p grid (aref way i) (aref way (+ far stride))))
                (setq far (+ far stride) stride (* 2 stride))
              (setq stride (/ stride 2))))
          (push (aref way far) corners)
          (setq i far))))
    (nreverse corners)))

(defun neomoon-presence--play-gap-cells (grid prev)
  "The inner ends of the gaps in the text of GRID that the flood PREV reached.
A free cell with text a line above and below, and text or the edge at its
left."
  (pcase-let ((`(,_ ,_ ,_ ,cols ,rows ,blocked) grid))
    (cl-flet ((text (i) (and (>= i 0) (< i (* cols rows)) (aref blocked i))))
      (cl-loop for i below (* cols rows)
               when (and (aref prev i) (or (zerop (% i cols)) (text (1- i)))
                         (cl-loop for k from 1 to 3 thereis (text (- i (* k cols))))
                         (cl-loop for k from 1 to 3 thereis (text (+ i (* k cols)))))
               collect i))))

(defun neomoon-presence--play-goals (grid prev)
  "Some gaps to visit, down the window or up; without a gap any free cells.
Each is the one furthest left of five picked at random, so it is seldom a
mere notch between two line ends."
  (let* ((cols (nth 3 grid)) goals
         (from (or (neomoon-presence--play-gap-cells grid prev) (cl-loop for p across prev for i from 0 when p collect i))))
    (while (and from (< (length goals) neomoon-presence--play-gaps))
      (let ((g (car (sort (cl-loop repeat 5 collect (nth (random (length from)) from)) (lambda (a b) (< (% a cols) (% b cols)))))))
        (push g goals)
        (setq from (cl-remove-if (lambda (i) (< (abs (- (/ i cols) (/ g cols))) 3)) from))))
    (sort goals (if (zerop (random 2)) #'< #'>))))

(defun neomoon-presence--play-route (grid at)
  "The points (X . Y) of a way through GRID from near AT, gap to gap, or nil."
  (when-let* ((near (cl-loop with best = nil with least = nil for b across (nth 5 grid) for i from 0
                             unless b do (let* ((p (neomoon-presence--play-xy grid i))
                                                (d (neomoon-presence--wisp-dist2 (car p) (cdr p) (car at) (cdr at))))
                                           (when (or (null least) (< d least)) (setq least d best i)))
                             finally return best)))
    (let* ((prev (neomoon-presence--play-flood grid near)) (cells (list near)))
      (cl-loop for (g next) on (neomoon-presence--play-goals grid prev) while (< (length cells) neomoon-presence--play-points)
               do (setq cells (append cells (neomoon-presence--play-way grid prev g)))
               when next do (setq prev (neomoon-presence--play-flood grid g next)))
      (mapcar (lambda (i) (neomoon-presence--play-xy grid i)) (seq-take cells neomoon-presence--play-points)))))

(defun neomoon-presence--play-length (points)
  "The length of the way along POINTS, in pixels."
  (cl-loop for (a b) on points while b sum (sqrt (neomoon-presence--wisp-dist2 (car a) (cdr a) (car b) (cdr b)))))

(defun neomoon-presence--play-along (points d)
  "The place D pixels along POINTS."
  (cl-loop for (a b) on points while b
           for len = (sqrt (neomoon-presence--wisp-dist2 (car a) (cdr a) (car b) (cdr b)))
           when (<= d len) return (let ((f (if (> len 0) (/ d len) 0.0)))
                                    (cons (+ (car a) (* f (- (car b) (car a)))) (+ (cdr a) (* f (- (cdr b) (cdr a))))))
           do (setq d (- d len))
           finally return (let ((end (car (last points)))) (cons (float (car end)) (float (cdr end))))))

(defun neomoon-presence--play-at (points length d)
  "Where the shader draws a wisp D pixels along POINTS of LENGTH in all.
The Lisp twin of `wplay': the middle of the places a little behind and
ahead, which rounds the corners."
  (let ((a (neomoon-presence--play-along points (max 0.0 (- d neomoon-presence--play-round))))
        (b (neomoon-presence--play-along points (min length (+ d neomoon-presence--play-round)))))
    (cons (/ (+ (car a) (car b)) 2.0) (/ (+ (cdr a) (cdr b)) 2.0))))

(defun neomoon-presence--play-clear-p (points rects)
  "Non-nil when a wisp drawn along POINTS stays off every one of RECTS."
  (let ((length (neomoon-presence--play-length points)))
    (cl-loop for d from 0 to length by 4
             never (let ((p (neomoon-presence--play-at points length d)))
                     (cl-some (lambda (r) (and (< (nth 0 r) (car p) (nth 2 r)) (< (nth 1 r) (cdr p) (nth 3 r)))) rects)))))

(defun neomoon-presence--play-pos (w now)
  "Where the shader draws the playing wisp W at the wall time NOW."
  (cl-flet ((ease (x) (let ((x (max 0.0 (min 1.0 x)))) (* x x (- 3 (* 2 x))))))
    (let* ((play (plist-get w :play)) (length (plist-get play :length)) (from (plist-get w :from))
           (at (neomoon-presence--play-at (plist-get play :points) length
                                          (* length (ease (/ (- now (plist-get play :start)) (plist-get play :secs))))))
           (y (ease (/ (- now (plist-get w :hop)) neomoon-presence--play-entry))))
      (cons (+ (car from) (* y (- (car at) (car from)))) (+ (cdr from) (* y (- (cdr at) (cdr from))))))))

(defun neomoon-presence--play-uniforms ()
  "The path of the wisp that plays, or zeros.
wg is (start, seconds, length, points); wp0 to wp3 hold the points."
  (let* ((play (cl-some (lambda (w) (plist-get w :play)) neomoon-presence--wisps)) (points (plist-get play :points)))
    (cons (cons 'wg (if play (vector (neomoon-fx-time (plist-get play :start)) (plist-get play :secs) (plist-get play :length) (length points))
                      [0 0 0 0]))
          (cl-loop for i below (/ neomoon-presence--play-points 4)
                   collect (cons (intern (format "wp%d" i))
                                 (cl-loop with v = (make-vector 4 0) for k below 4 for p = (nth (+ k (* 4 i)) points)
                                          when p do (aset v k (float (+ (car p) (* 4096 (cdr p)))))
                                          finally return v))))))

(defun neomoon-presence--play-path (win at)
  "The points of a game in WIN for a wisp at AT, or nil when there is no room."
  (let* ((edges (window-inside-pixel-edges win)) (rects (neomoon-presence--play-text win))
         (points (neomoon-presence--play-route
                  (neomoon-presence--play-grid edges rects (max 6 (/ (frame-char-height (window-frame win)) 2))) at)))
    (and (cdr points) (cl-every (lambda (p) (and (< -1 (car p) 4096) (< -1 (cdr p) 4096))) points)
         (> (neomoon-presence--play-length points) neomoon-presence--play-least)
         (neomoon-presence--play-clear-p points rects)
         points)))

(defun neomoon-presence--play-start (w)
  "Let the resting wisp W play in the main window; non-nil when it does.
Nil too when the window has no room, or something else holds the wisp."
  (when-let* (((not neomoon-reduced-motion)) ((not neomoon-presence--play))
              (win (or (neomoon-region-window 'main) (selected-window)))
              ((eq (window-frame win) (neomoon-presence--wisp-frame)))
              (id (plist-get w :id)) (at (neomoon-presence--wisp-drawn-at w))
              (points (neomoon-presence--play-path win at)))
    (let* ((now (float-time)) (length (neomoon-presence--play-length points)) (end (car (last points)))
           (secs (max 5.0 (/ length (* neomoon-presence--play-speed (max 0.1 neomoon-presence-flight-speed)))))
           (whole (+ neomoon-presence--play-entry secs)))
      ;; the trip holds the wisp at the path's end, so whatever else claims it ends the game
      (setf (alist-get id neomoon-presence--trips nil nil #'equal) (cons end (+ now whole 1)))
      (setq neomoon-presence--play (list id win (window-buffer win) (buffer-chars-modified-tick (window-buffer win))
                                         (window-start win) (window-inside-pixel-edges win)))
      (neomoon-presence-wisp-refresh)
      (let ((w (neomoon-presence--wisp-find id)))
        (if (not (and w (equal end (plist-get w :to)) (eql 0 (plist-get w :mood)) (not (plist-get w :fade))))
            (progn (neomoon-presence--play-end) nil)
          (plist-put w :from (cons (round (car at)) (round (cdr at))))
          (plist-put w :hop now)
          (plist-put w :play (list :start (+ now neomoon-presence--play-entry) :secs secs :length length :points points))
          (neomoon-presence--wisp-show)
          (neomoon-defer #'neomoon-presence--play-end whole 'neomoon-presence-play)
          t)))))

(defun neomoon-presence--play-forget ()
  "Drop the game under way and the trip that holds its wisp."
  (neomoon-sched-cancel 'neomoon-presence-play)
  (setq neomoon-presence--trips (cl-remove (car neomoon-presence--play) neomoon-presence--trips :key #'car :test #'equal)
        neomoon-presence--play nil))

(defun neomoon-presence--play-end ()
  "End the game under way: its wisp goes home from where it is."
  (when neomoon-presence--play
    (neomoon-presence--play-forget)
    (neomoon-presence-wisp-refresh)))

(defun neomoon-presence--play-check (&rest _)
  "End the game when the text it was measured on moved, or its wisp left it."
  (pcase neomoon-presence--play
    (`(,id ,win ,buf ,tick ,start ,edges)
     (unless (and (window-live-p win) (eq buf (window-buffer win)) (= tick (buffer-chars-modified-tick buf))
                  (= start (window-start win)) (equal edges (window-inside-pixel-edges win))
                  (plist-get (neomoon-presence--wisp-find id) :play))
       (neomoon-presence--play-end)))))

(defun neomoon-presence-play-now ()
  "Let a resting wisp play in the white space of the main window now."
  (interactive)
  (when neomoon-reduced-motion (user-error "Reduced motion is on"))
  (neomoon-presence--play-end)
  (let ((w (or (cl-find-if (lambda (w) (and (memql (plist-get w :mood) '(0 3)) (not (plist-get w :fade)))) neomoon-presence--wisps)
               (user-error "No wisp is at rest"))))
    (unless (neomoon-presence--play-start w)
      (user-error "No room to play here, or the wisp is held"))))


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
    (let* ((win (neomoon-region-window (if (and (eq spot 'compose) (neomoon-region-window 'foot)) 'foot 'main)))
           (e (if win (window-inside-pixel-edges win)
                (list 0 0 (frame-pixel-width) (frame-pixel-height))))
           (pos (mouse-pixel-position)))
      (pcase spot
        ('tl (cons (+ (nth 0 e) 60) (+ (nth 1 e) 50)))
        ('tr (cons (- (nth 2 e) 60) (+ (nth 1 e) 50)))
        ('bl (cons (+ (nth 0 e) 60) (- (nth 3 e) 50)))
        ('br (cons (- (nth 2 e) 60) (- (nth 3 e) 50)))
        ('compose (cons (+ (nth 0 e) 60)   ; the foot's middle; in the chat the box is at the end
                        (if (neomoon-region-window 'foot) (/ (+ (nth 1 e) (nth 3 e)) 2) (- (nth 3 e) 50))))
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

(defun neomoon-presence--moments-event (paths)
  "The documents of PATHS changed: fire the moments they hold."
  (dolist (key (delete-dups (mapcar #'car (seq-remove #'neomoon-presence--stream-p paths))))
    (cond ((string-prefix-p "session/" key) (neomoon-presence--moments-session key))
          ((equal key "queue-done")
           (when (neomoon-presence--moments-grew key (length (neomoon-get key)))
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
            ((equal key "queue-done") (puthash key (length (neomoon-get key)) neomoon-presence--moments-seen))
            ((equal key "trains") (puthash key (neomoon-presence--moments-green-count) neomoon-presence--moments-seen))))
    (setq neomoon-presence--moments-sub (neomoon-subscribe nil #'neomoon-presence--moments-event))))


;;;; Mark kinds
;; The one-shot marks of the wisps, drawn by the marks layer on the GPU clock
;; (`neomoon-fx-defkind'): each sets k, the light at a pixel of its rect.

;; read: a band one line high goes down the rect; its value is lines + strength.
;; With no lines (a row of a transcript) the light crosses the rect twice instead.
(neomoon-fx-defkind 'read "    w = fract(b.w);
    let n = floor(b.w);
    let h = size.y / max(n, 1.0);
    let dy = (q.y - mix(h * 0.5, size.y - h * 0.5, clamp(x, 0.0, 1.0))) / h;
    let env = min(1.0, x / 0.08) * min(1.0, (1.0 - x) / 0.15);
    let dx = q.x / size.x - (fract(x * 2.0) * 1.3 - 0.15);
    let run = select(1.0 - 0.5 * q.x / size.x, exp(-40.0 * dx * dx), n < 0.5);
    k = select(0.0, exp(-1.4 * dy * dy) * env * run, x >= 0.0 && x < 1.0);\n")

;; ink: light that is strongest at the right end, the newest text, and drains away
(neomoon-fx-defkind 'ink "    let g = q.x / size.x;
    k = select(0.0, (1.0 - x) * (1.0 - x) * g * g, x >= 0.0 && x < 1.0);\n")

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
;; A subagent's wisp goes to the thing its brief names: a function of
;; `neomoon-presence-work-functions' turns the brief into a target, one
;; resolver into a place.  Edit flights use the same resolver.

(defvar neomoon-health-warning-cleared-functions)
(defvar neomoon-presence-work-functions nil
  "Functions called with a subagent wisp's id, brief and `error:' signature.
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
  (when-let* ((brief (neomoon-presence--work-brief id)))
    (run-hook-with-args-until-success 'neomoon-presence-work-functions id brief (neomoon-presence--work-sig brief))))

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

(defun neomoon-presence--work-cleared (sig)
  "The warning SIG was cleared: end its wisps' spin and lift them."
  (neomoon-presence-wisp-refresh)
  (dolist (w (copy-sequence neomoon-presence--wisps))
    (let ((id (plist-get w :id)))
      (when (equal sig (neomoon-presence--work-sig (neomoon-presence--work-brief id)))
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
      (when-let* (((string-prefix-p "session/" key))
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
    (when (buffer-live-p (nth 1 h)) (neomoon-presence--edit-mark id (nth 1 h) (marker-position (nth 2 h)) (nth 3 h)))
    (neomoon-presence-wisp-refresh)))

(defun neomoon-presence--edit-arrive (id pos)
  "Wisp ID worked at POS in the current buffer: hold it there for a while.
With `neomoon-presence-fishing-line' it hangs a little off the place, tied
to it by a thread.  With reduced motion only the mark is left."
  (let ((buf (current-buffer)) (spot (neomoon-presence--work-spot (cons (current-buffer) pos))))
    (neomoon-presence--edit-release id)
    (neomoon-presence--edit-unmark id buf)
    (cond (neomoon-reduced-motion (neomoon-presence--edit-mark id buf pos (float-time)))
          (spot (push (if neomoon-presence-fishing-line ; it hangs up and to the right, the line runs down to the text
                          (list id buf (copy-marker pos) (float-time) (cons (+ (car spot) 26) (- (cdr spot) 22))
                                (cons (- (car spot) 14) (cdr spot)))
                        (list id buf (copy-marker pos) (float-time) spot))
                      neomoon-presence--edit-held)
                (neomoon-defer (lambda () (neomoon-presence--edit-release id)) neomoon-presence--edit-hold
                               (list 'neomoon-presence-edit id))
                (neomoon-presence-wisp-refresh)))))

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
        (neomoon-presence--edit-arrive id (min (point-max) (max (car region) (1- (cdr region)))))
        (neomoon-presence--motes id (current-buffer) region
                                 (+ (- (length (cdr snap)) (length new)) (- (cdr region) (car region))))))))

(define-minor-mode neomoon-presence-edit-mode
  "Wisps fly to the edits made to the files shown, and flash them.
It turns on `global-auto-revert-mode', as the old tree's init did."
  :global t :group 'neomoon-presence
  (dolist (h '((before-revert-hook . neomoon-presence--edit-before-revert)
               (after-revert-hook . neomoon-presence--edit-after-revert)
               (neomoon-presence-wisp-shape-functions . neomoon-presence--edit-shape)))
    (if neomoon-presence-edit-mode (add-hook (car h) (cdr h)) (remove-hook (car h) (cdr h))))
  (when neomoon-presence-edit-mode (global-auto-revert-mode 1)))


;;;; Reading
;; An agent's Read of a file a window shows: its wisp goes to the lines read
;; and down them, under a band of light.  The band is one `read' mark, moved
;; by the shader; the wisp's flight has one fixed length in its uniform, so
;; its place is stepped once a second by one re-deferred job, to where the
;; band will be a step later.  The call itself ends in milliseconds: the
;; reading plays for its own time.
;;
;; A call no file buffer plays (the user mostly watches transcripts) plays over
;; its row of the transcript instead: a Read, Grep or Glob under the band, the
;; wisp beside the row; an edit with the wisp hung off the row on its fishing
;; line, nibbling what the edit deletes and spilling what it writes.

(defconst neomoon-presence--read-pace 6.0 "Lines a second a reading wisp covers.")
(defconst neomoon-presence--read-secs '(1.5 . 8.0) "The shortest and longest reading, in seconds.")
(defconst neomoon-presence--read-step 1.0 "Seconds between two steps of a reading wisp.")

(defun neomoon-presence--read-region (buf input)
  "The lines a Read with INPUT covers that BUF's window shows: (BEG . END).
Nil when no window shows BUF or none of them."
  (when-let* ((win (get-buffer-window buf t)))
    (with-current-buffer buf
      (save-excursion
        (save-restriction
          (widen)
          (let* ((offset (alist-get 'offset input)) (limit (alist-get 'limit input))
                 (from (progn (goto-char (point-min)) (forward-line (1- (max 1 (if (numberp offset) offset 1)))) (point)))
                 (to (progn (forward-line (if (numberp limit) (max 1 limit) 2000)) (point)))
                 (beg (max from (window-start win))) (end (min to (window-end win t))))
            (and (< beg end) (cons beg end))))))))

(defun neomoon-presence--read-release (id)
  "End the reading of wisp ID; non-nil when it had one."
  (when-let* ((h (assoc id neomoon-presence--read-held)))
    (setq neomoon-presence--read-held (delq h neomoon-presence--read-held))
    (neomoon-sched-cancel (list 'neomoon-presence-read id))
    (neomoon-fx-unmark (list 'neomoon-presence-read id))
    t))

(defun neomoon-presence--read-step (id)
  "Move the reading wisp ID on, or let it go when its time is up."
  (when-let* ((h (assoc id neomoon-presence--read-held)))
    (let ((left (- (+ (nth 4 h) (nth 5 h)) (float-time))))
      (if (< left 0.05) (neomoon-presence--read-release id)
        (neomoon-defer (lambda () (neomoon-presence--read-step id)) (min left neomoon-presence--read-step)
                       (list 'neomoon-presence-read id))))
    (neomoon-presence-wisp-refresh)))

(defun neomoon-presence--read-arrive (id input)
  "Wisp ID's agent reads a file with INPUT: read along where a window shows it.
A reading under way ends first.  Nothing with reduced motion, with
`neomoon-presence-reading-band' off, or when the band cannot be drawn;
non-nil when the wisp reads."
  (let ((was (neomoon-presence--read-release id)) (path (alist-get 'file_path input)))
    (when-let* (((and neomoon-presence-reading-band (not neomoon-reduced-motion) (stringp path)))
                (buf (get-file-buffer path))
                (region (neomoon-presence--read-region buf input))
                (lines (min neomoon-presence--glow-lines (with-current-buffer buf (count-lines (car region) (cdr region)))))
                (secs (max (car neomoon-presence--read-secs)
                           (min (cdr neomoon-presence--read-secs) (/ lines neomoon-presence--read-pace))))
                ((neomoon-fx-mark (list 'neomoon-presence-read id) 'read
                                  (lambda () (neomoon-presence--glow-rect buf region))
                                  (neomoon-fx-rgb (neomoon-role-colour (car (split-string id "/"))))
                                  :duration secs :value (+ lines 0.22) :restart t)))
      (push (list id buf region lines (float-time) secs) neomoon-presence--read-held)
      (setq was nil)
      (neomoon-presence--read-step id))
    (when was (neomoon-presence-wisp-refresh))
    (and (assoc id neomoon-presence--read-held) t)))

(defun neomoon-presence--read-shape (id mood _spot)
  "Hold the wisp ID beside the line its band is on a step from now.
\(MOOD . SPOT), or nil when it reads nothing or its lines left the window.
At a row of a transcript it is beside the row; at an edit's row it hangs
up and to the right of it, where its fishing line starts."
  (when-let* ((h (assoc id neomoon-presence--read-held)))
    (if (consp (nth 2 h))
        (when-let* ((r (neomoon-presence--glow-rect (nth 1 h) (nth 2 h))))
          (let ((line (/ (float (nth 3 r)) (nth 3 h)))
                (x (min 1.0 (/ (+ (- (float-time) (nth 4 h)) neomoon-presence--read-step) (nth 5 h)))))
            (cons mood (cons (+ (nth 0 r) 14) (round (+ (nth 1 r) (* 0.5 line) (* x (- (nth 3 r) line))))))))
      (let* ((at (and (buffer-live-p (nth 1 h)) (neomoon-presence--node-spot (nth 1 h) (nth 2 h) 'line)))
             (hung (and at (nth 6 h) neomoon-presence-fishing-line)))
        (when (nth 6 h) (setf (nth 6 h) (if hung (cons (- (car at) 14) (cdr at)) t)))
        (and at (cons mood (if hung (cons (+ (car at) 26) (- (cdr at) 22)) at)))))))

(defconst neomoon-presence--read-tools '("Read" "Grep" "Glob")
  "The tools whose calls read: the band plays over the row of each.")
(defconst neomoon-presence--row-wait 0.15 "Seconds a call waits for the transcript to draw its row.")

(defun neomoon-presence--tool-plays-p (b)
  "Non-nil when the tool call B reads or edits and its input has come.
A call the stream opens has no input until its message line closes it."
  (and (alist-get 'input b)
       (member (alist-get 'tool b) (append neomoon-presence--read-tools neomoon-presence--edit-tools)) t))

(defun neomoon-presence--tool-arrive (id role b)
  "Wisp ID's agent made the tool call B in ROLE's session: play it.
A file a window shows wins: a Read is read along there, an edit plays when
its buffer reverts.  Any other plays over its row of the transcript, a
moment later, when the row is drawn; the newest call of a wisp wins."
  (let* ((input (alist-get 'input b)) (path (or (alist-get 'file_path input) (alist-get 'notebook_path input)))
         (name (list 'neomoon-presence-row id)))
    (neomoon-sched-cancel name)
    (unless (if (member (alist-get 'tool b) neomoon-presence--edit-tools)
                (and (stringp path) (get-file-buffer path) (get-buffer-window (get-file-buffer path) t))
              (and (equal (alist-get 'tool b) "Read") (neomoon-presence--read-arrive id input)))
      (neomoon-defer (lambda () (neomoon-presence--row-arrive id role b)) neomoon-presence--row-wait name))))

(defun neomoon-presence--row-arrive (id role b)
  "Play the tool call B of wisp ID over its row of ROLE's transcript.
A read holds the wisp beside the row while the band crosses it.  An edit
hangs the wisp off the row on its fishing line; what it deletes streams
into the wisp, what it writes out of it.  Nothing when the row is off
screen, with reduced motion or with the effect's switches off."
  (let* ((key (alist-get 'id b)) (buf (get-buffer (format "*nm:transcript %s*" role))) (input (alist-get 'input b))
         (edit (and (member (alist-get 'tool b) neomoon-presence--edit-tools) t))
         (secs (car neomoon-presence--read-secs)))
    (cl-flet ((text (&rest fields) ; a field of the input, or of one of its edits, that has text
                (cl-some (lambda (e) (cl-some (lambda (f) (let ((v (alist-get f e))) (and (stringp v) (> (length v) 0)))) fields))
                         (cons input (seq-filter #'consp (ensure-list (alist-get 'edits input)))))))
      (when (and buf (not neomoon-reduced-motion) (neomoon-presence--node-spot buf key 'line)
                 (if edit (or neomoon-presence-nibble-spill neomoon-presence-fishing-line) neomoon-presence-reading-band))
        (neomoon-presence--read-release id)
        (when (or edit (neomoon-fx-mark (list 'neomoon-presence-read id) 'read (list buf key 'node)
                                        (neomoon-fx-rgb (neomoon-role-colour role)) :duration secs :value 0.22 :restart t))
          (push (list id buf key 1 (float-time) secs edit) neomoon-presence--read-held)
          (neomoon-presence--read-step id)
          (when edit
            (neomoon-presence--motes-at id (cdr (neomoon-presence--read-shape id 1 nil))
                                        (lambda () (neomoon-fx-node-rect buf key 'node))
                                        (text 'old_string) (text 'new_string 'content 'new_source))))))))

;; at load, as the work shape; before the edit hold, so a newer read wins
(add-hook 'neomoon-presence-wisp-shape-functions #'neomoon-presence--read-shape -10)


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
    (let ((px (+ (nth 0 e) (car v))) (py (+ (nth 1 e) (cadr v))) moved)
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
  (advice-add 'neomoon-fx--refit :around #'neomoon-presence--wisp-refit)
  (add-hook 'window-size-change-functions #'neomoon-presence--wisp-sync)
  (add-hook 'pre-command-hook #'neomoon-presence--way-before)
  (add-hook 'post-command-hook #'neomoon-presence--way-after)
  (add-hook 'post-command-hook #'neomoon-presence--play-check)
  (add-hook 'neomoon-scroll-functions #'neomoon-presence--play-check)
  (add-hook 'window-size-change-functions #'neomoon-presence--play-check)
  (setq neomoon-presence--wisp-asleep nil)
  (neomoon-presence--wisp-sync)
  (neomoon-presence--wisp-learn))

(defun neomoon-presence-wisp-stop ()
  "Put every wisp away."
  (when neomoon-presence--wisp-sub (neomoon-unsubscribe neomoon-presence--wisp-sub) (setq neomoon-presence--wisp-sub nil))
  (advice-remove 'neomoon-fx--refit #'neomoon-presence--wisp-refit)
  (remove-hook 'window-size-change-functions #'neomoon-presence--wisp-sync)
  (remove-hook 'pre-command-hook #'neomoon-presence--way-before)
  (remove-hook 'post-command-hook #'neomoon-presence--way-after)
  (remove-hook 'post-command-hook #'neomoon-presence--play-check)
  (remove-hook 'neomoon-scroll-functions #'neomoon-presence--play-check)
  (remove-hook 'window-size-change-functions #'neomoon-presence--play-check)
  (neomoon-presence--play-forget)
  (neomoon-presence--mail-forget)
  (neomoon-sched-cancel 'neomoon-presence-way)
  (setq neomoon-presence--way nil)
  (remove-hook 'neomoon-presence-wisp-shape-functions #'neomoon-presence--trip-shape)
  (dolist (c neomoon-presence--trips) (neomoon-sched-cancel (list 'neomoon-presence-trip (car c))))
  (dolist (w neomoon-presence--wisps)
    (neomoon-sched-cancel (list 'neomoon-presence-ink (plist-get w :role)))
    (neomoon-sched-cancel (list 'neomoon-presence-row (plist-get w :id))))
  (setq neomoon-presence--trips nil neomoon-presence--ink-at nil)
  (dolist (h (copy-sequence neomoon-presence--read-held)) (neomoon-presence--read-release (car h)))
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
A reading band down eight lines, ink along a line, a nibble and a spill at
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
    (neomoon-fx-mark '(neomoon-presence-demo read) 'read (list x (- mid (* 4 h)) w (* 8 h)) rgb
                     :duration 3.0 :value (+ 8 0.22) :restart t)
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
                       (neomoon-presence--mail (plist-get w1 :id) (plist-get w0 :id)))
                     8.0 '(neomoon-presence-demo mail)))
    (message "Wisps: reading band, ink, nibble, spill, message")))

(defconst neomoon-presence--panel
  '(("Motion"
     (neomoon-presence-roam "r" "Roam from home")
     (neomoon-presence-edge-excursion "e" "Stray past an edge")
     (neomoon-presence-flight-speed "f" "Flight speed" 0.25 0.25 4.0)
     (neomoon-presence-make-way "m" "Make way while I type")
     (neomoon-presence-whimsy "y" "Whimsy")
     (neomoon-presence-play "G" "Games in the white space")
     (neomoon-presence-mail "a" "Messages between agents"))
    ("Light"
     (neomoon-presence-lantern "L" "Lantern")
     (neomoon-presence-lantern-strength "s" "Lantern strength" 0.05 0.0 1.5)
     (neomoon-presence-lens "n" "Lens"))
    ("Text"
     (neomoon-presence-reading-band "b" "Reading band")
     (neomoon-presence-ink "i" "Ink"))
    ("Edits"
     (neomoon-presence-nibble-spill "d" "Nibble and spill")
     (neomoon-presence-fishing-line "t" "Fishing line"))
    ("All"
     (neomoon-presence-wisp-mode "w" "Wisps")
     (neomoon-reduced-motion "M" "Reduced motion")
     (neomoon-presence-behavior-calm "c" "Calm everyone")
     (neomoon-presence-demo "p" "Play every effect once")
     (neomoon-presence-play-now "P" "Play a game now")))
  "The panel: sections, each (NAME (SYMBOL KEY LABEL [STEP MIN MAX])...).
SYMBOL is a boolean setting, a number setting with its STEP and range, or
a command (a mode's state is shown).")

(defvar neomoon-presence--panel-folded nil "The names of the panel's folded sections.")
(defvar neomoon-presence--panel-before nil
  "What the stage region was before the panel took it: (PIN . HIDDEN).")

(defun neomoon-presence--panel-row (sym)
  "The row of SYM in `neomoon-presence--panel', or nil."
  (cl-some (lambda (section) (assq sym (cdr section))) neomoon-presence--panel))

(defun neomoon-presence--panel-nodes (_)
  "The panel's nodes: a header a section, then its rows with their values."
  (cl-loop for (name . rows) in neomoon-presence--panel
           for folded = (and (member name neomoon-presence--panel-folded) t)
           collect (cons name (list name folded))
           unless folded
           append (mapcar (lambda (r) (cons (car r) (list r (and (boundp (car r)) (symbol-value (car r)))))) rows)))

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
