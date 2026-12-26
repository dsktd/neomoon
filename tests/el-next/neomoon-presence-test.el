;;; neomoon-presence-test.el --- the wisps, their recipes, moments and the behaviour menu -*- lexical-binding: t -*-

;; Four apps of one file: the wisps from session state, the recipes and the
;; replies that pick them, one-shot moments, and the behaviour menu.  The
;; renderer is stubbed.

(require 'ert)
(require 'neomoon-presence)
(require 'neomoon-health)


;;;; Wisps

;; The renderer is stubbed.  The plan's check for step 6: with wisps out, an
;; idle editor has no timer and no `neomoon-sched' job armed (P9), so it makes no
;; Lisp wakeup in a minute or in a year.

(defvar neomoon-presence-test--wisp-shader nil)
(defvar neomoon-presence-test--temper-file nil "Where the traits go in a test.")
(defvar neomoon-presence-test--wisp-uniforms nil "The last value written to each uniform, an alist.")

(defun neomoon-presence-test--catch-up ()
  "Run the sync a flush left for 50 ms later now: most tests look at what it does."
  (when-let* ((timer (gethash 'neomoon-presence-wisp-sync neomoon-sched--pending)))
    (cancel-timer timer)
    (funcall (timer--function timer))))

(defmacro neomoon-presence-test--wisp-with (&rest body)
  "Run BODY with the renderer stubbed and fresh state, effects and wisps."
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (neomoon-view--live nil) (neomoon-fx--on nil) (neomoon-fx--subs nil) (neomoon-fx--origin nil) (neomoon-fx--refused nil)
         (neomoon-fx--sent (make-hash-table :test #'eq)) (neomoon-fx--marks nil) (neomoon-presence--wisps nil) (neomoon-presence--wisp-sub nil)
         (neomoon-sched--pending (make-hash-table :test #'equal)) (neomoon-presence--wisp-changed nil)
         (neomoon-state-flush-hook (cons #'neomoon-presence-test--catch-up neomoon-state-flush-hook))
         (neomoon-presence--temper nil) (neomoon-presence--temper-dirty nil) (neomoon-presence--react-seen (make-hash-table :test #'equal))
         (neomoon-presence--trips nil) (neomoon-presence--trip-next 0) (neomoon-presence--play nil)
         (neomoon-presence--mail-now nil) (neomoon-presence--mail-seen (make-hash-table :test #'equal))
         (neomoon-presence--mail-last (make-hash-table :test #'equal))
         (neomoon-source--defs (copy-sequence neomoon-source--defs)) (neomoon-source--watches nil)
         (neomoon-presence-test--temper-file (make-temp-name (expand-file-name "neomoon-temper" temporary-file-directory)))
         (neomoon-presence-test--wisp-shader nil) (neomoon-presence-test--wisp-uniforms nil))
     (cl-letf (((symbol-function 'neomoon-fx-available-p) (lambda () (null neomoon-fx--refused)))
               ((symbol-function 'neomoon-presence--temper-file) (lambda () neomoon-presence-test--temper-file))
               ((symbol-function 'neomacs-frame-shader)
                (lambda (src &rest _) (setq neomoon-presence-test--wisp-shader (or src 'off)) (float-time)))
               ((symbol-function 'neomacs-frame-shader-set-uniform)
                (lambda (n v) (setf (alist-get n neomoon-presence-test--wisp-uniforms) v))))
       (unwind-protect (progn ,@body)
         (neomoon-presence-wisp-stop)
         (maphash (lambda (_ timer) (cancel-timer timer)) neomoon-sched--pending)))))

(defun neomoon-presence-test--wisp-session (role state &optional turns permissions)
  (neomoon-state-load (concat "session/" role)
                 `((session (state . ,state)) (turns . ,turns) (permissions . ,permissions) (blocks))))

(ert-deftest neomoon-presence-wisp-every-live-session-is-a-wisp-in-its-mood ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "a" "running")
   (neomoon-presence-test--wisp-session "b" "idle")
   (neomoon-presence-test--wisp-session "c" "ended")
   (neomoon-presence-wisp-start)
   (should (equal (mapcar (lambda (w) (plist-get w :id)) neomoon-presence--wisps) '("b" "a")))
   (should (eql 1 (plist-get (neomoon-presence--wisp-find "a") :mood)))
   (should (eql 0 (plist-get (neomoon-presence--wisp-find "b") :mood)))
   (should (string-match-p "layer_wisp" neomoon-presence-test--wisp-shader))
   (should (> (aref (alist-get 'wb0 neomoon-presence-test--wisp-uniforms) 3) 32768.0))
   (neomoon-presence-test--wisp-session "a" "waiting")
   (neomoon-state-flush)
   (should (eql 2 (plist-get (neomoon-presence--wisp-find "a") :mood)))
   (should (equal "a: asking" (neomoon-presence-wisp-label (neomoon-presence--wisp-find "a"))))))

(defun neomoon-presence-test--wisp-agents (&rest states)
  "Load session \"a\" running with one subagent per STATES, ids x0, x1..."
  (neomoon-state-load "session/a" `((session (state . "running")) (blocks) (permissions)
                                    (agents . ,(cl-loop for st in states for i from 0
                                                        collect `((id . ,(format "x%d" i)) (state . ,st)))))))

(ert-deftest neomoon-presence-wisp-five-live-agents-fill-four-slots-and-count-the-overflow ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-presence--overflow nil))
     (neomoon-presence-test--wisp-agents "running" "running" "running" "running")
     (neomoon-presence-wisp-start)
     (should (= 4 (length neomoon-presence--wisps)))
     (should (eql 1 neomoon-presence--overflow))
     (should (string-suffix-p " +1" (neomoon-presence-wisp-label (car neomoon-presence--wisps)))))))

(ert-deftest neomoon-presence-wisp-a-queued-agent-has-a-resting-wisp-and-a-lost-one-a-failed-wisp ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-presence--overflow nil))
     (neomoon-presence-test--wisp-agents "queued" "lost" "done")
     (neomoon-presence-wisp-start)
     (should (eql 0 (plist-get (neomoon-presence--wisp-find "a/x0") :mood)))
     (should (eql 4 (plist-get (neomoon-presence--wisp-find "a/x1") :mood)))
     (should-not (neomoon-presence--wisp-find "a/x2"))
     (should (eql 0 neomoon-presence--overflow)))))

(ert-deftest neomoon-presence-wisp-a-paused-agent-is-still-and-breathes-in-its-full-colour ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-agents "paused" "running")
   (neomoon-presence-wisp-start)
   (let ((p (neomoon-presence--wisp-find "a/x0")) (r (neomoon-presence--wisp-find "a/x1")))
     (should (eql 5 (plist-get p :mood)))
     (should (equal "a/x0: paused" (neomoon-presence-wisp-label p)))
     (should (equal (neomoon-presence--wisp-rgb (plist-put (copy-sequence p) :mood 1))
                    (neomoon-presence--wisp-rgb p)))
     (should (= 6 (/ (% (truncate (neomoon-presence--wisp-pack p)) 262144) 32768)))
     (should (= 2 (/ (% (truncate (neomoon-presence--wisp-pack r)) 262144) 32768))))))

(ert-deftest neomoon-presence-wisp-every-wisp-has-its-own-phase-in-the-fraction-of-its-place ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-agents "running" "running")
   (neomoon-presence-wisp-start)
   (let ((seeds (mapcar (lambda (w) (let ((a (aref (alist-get (intern (format "wa%d" (plist-get w :slot)))
                                                                neomoon-presence-test--wisp-uniforms) 0)))
                                      (* 8 (- a (floor a)))))
                        neomoon-presence--wisps)))
     (should (= 3 (length (delete-dups (mapcar (lambda (x) (round (* 100 x))) seeds)))))
     (should (cl-every (lambda (x) (and (>= x 0) (< x 4))) seeds)))
   (should-not (= (neomoon-presence--wisp-phase "a") (neomoon-presence--wisp-phase "a/x0")))))

(ert-deftest neomoon-presence-wisp-an-asking-wisp-with-no-card-on-screen-goes-where-the-user-looks ()
  (neomoon-presence-test--wisp-with
   (cl-letf (((symbol-function 'neomoon-presence--wisp-look) (lambda () '(321 . 123))))
     (neomoon-presence-test--wisp-session "a" "waiting")
     (neomoon-presence-wisp-start)
     (should (equal '(321 . 123) (plist-get (neomoon-presence--wisp-find "a") :to)))
     (neomoon-presence-test--wisp-session "a" "running")
     (neomoon-state-flush)
     (should-not (equal '(321 . 123) (plist-get (neomoon-presence--wisp-find "a") :to))))))

(ert-deftest neomoon-presence-wisp-writes-along-the-end-of-the-reply-being-streamed ()
  (neomoon-presence-test--wisp-with
   (let (asked)
     (cl-letf (((symbol-function 'neomoon-presence--wisp-row)
                (lambda (_role block &optional where) (push (list block where) asked) (and (eq where 'end) '(131 . 50)))))
       (neomoon-state-load "session/a" '((session (state . "running")) (permissions)
                                         (blocks ((id . "t1") (type . "text") (state . "closed"))
                                                 ((id . "t2") (type . "text") (state . "open")))))
       (neomoon-presence-wisp-start)
       (should (member '("t2" end) asked))
       (should (equal '(128 . 50) (plist-get (neomoon-presence--wisp-find "a") :to)))
       (neomoon-state-load "session/a" '((session (state . "idle")) (permissions)
                                         (blocks ((id . "t2") (type . "text") (state . "closed")))))
       (neomoon-state-flush)
       (should-not (equal '(128 . 50) (plist-get (neomoon-presence--wisp-find "a") :to)))))))

(ert-deftest neomoon-presence-wisp-a-finished-turn-rings-once-and-a-failed-one-shows ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "a" "running")
   (neomoon-presence-wisp-start)
   (neomoon-presence-test--wisp-session "a" "idle" '(((id . "t") (state . "done"))))
   (neomoon-state-flush)
   (should (eql 3 (plist-get (neomoon-presence--wisp-find "a") :mood)))
   (neomoon-presence-test--wisp-session "a" "idle")
   (neomoon-state-flush)
   (should (eql 3 (plist-get (neomoon-presence--wisp-find "a") :mood)))
   (neomoon-presence-test--wisp-session "f" "idle" '(((id . "t") (state . "failed"))))
   (neomoon-state-flush)
   (should (eql 4 (plist-get (neomoon-presence--wisp-find "f") :mood)))))

;; 12-24: a sync in every flush measured each row before the display had caught up, 5 ms a row.
(ert-deftest neomoon-presence-wisp-changes-in-a-burst-are-one-sync-after-the-flushes ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-state-flush-hook nil) (syncs 0) (job 'neomoon-presence-wisp-sync))
     (neomoon-presence-test--wisp-session "a" "running")
     (neomoon-presence-test--wisp-session "b" "running")
     (neomoon-state-flush)
     (neomoon-presence-wisp-start)
     (cl-letf* ((sync (symbol-function 'neomoon-presence--wisp-sync))
                ((symbol-function 'neomoon-presence--wisp-sync) (lambda (&rest _) (cl-incf syncs) (funcall sync))))
       (neomoon-state-load "tasks" '((x . 1)))
       (neomoon-state-flush)
       (should-not (gethash job neomoon-sched--pending)) ; not a wisp's document
       (dolist (state '("idle" "running" "waiting"))
         (neomoon-presence-test--wisp-session "a" state)
         (neomoon-presence-test--wisp-session "b" "idle")
         (neomoon-state-flush))
       (should (= 0 syncs))
       (should (<= neomoon-presence--wisp-lag 0.1))
       (should (eql 1 (plist-get (neomoon-presence--wisp-find "a") :mood)))
       (neomoon-presence-test--catch-up)
       (should (= 1 syncs))
       (should (eql 2 (plist-get (neomoon-presence--wisp-find "a") :mood)))
       (should (eql 3 (plist-get (neomoon-presence--wisp-find "b") :mood)))
       (should-not (gethash job neomoon-sched--pending)) ; nothing re-arms itself
       (neomoon-presence-test--wisp-session "a" "idle")
       (neomoon-state-flush)
       (neomoon-presence-wisp-stop)
       (should-not (gethash job neomoon-sched--pending))
       (should-not neomoon-presence--wisp-changed)))))

(ert-deftest neomoon-presence-wisp-an-ended-session-fades-then-frees-its-slot-and-the-shader ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "a" "running")
   (neomoon-presence-wisp-start)
   (neomoon-presence-test--wisp-session "a" "ended")
   (neomoon-state-flush)
   (should (plist-get (neomoon-presence--wisp-find "a") :fade))
   (should (gethash 'neomoon-presence-wisp-free neomoon-sched--pending))
   (plist-put (neomoon-presence--wisp-find "a") :fade (- (float-time) 5))
   (neomoon-presence--wisp-free)
   (should-not neomoon-presence--wisps)
   (should (eq neomoon-presence-test--wisp-shader 'off))
   (neomoon-sched-cancel 'neomoon-presence-wisp-free)))

(ert-deftest neomoon-presence-wisp-idle-with-wisps-out-dozes-off-the-shader-and-arms-nothing ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "a" "idle")
   (neomoon-presence-test--wisp-session "b" "idle")
   (neomoon-presence-wisp-start)
   (neomoon-state-flush)
   (should (= 2 (length neomoon-presence--wisps)))
   (should (stringp neomoon-presence-test--wisp-shader))
   (should (equal '(neomoon-presence-wisp-doze) (hash-table-keys neomoon-sched--pending)))
   (dolist (w neomoon-presence--wisps) (plist-put w :hop (- (float-time) 100)))
   (neomoon-sched-cancel 'neomoon-presence-wisp-doze)
   (let ((timers (length timer-list)) (idle (length timer-idle-list)))
     (neomoon-presence--wisp-show)
     (should (eq neomoon-presence-test--wisp-shader 'off))
     (let ((at (neomoon-presence--wisp-drawn-at (car neomoon-presence--wisps))))
       (should-not (neomoon-presence--wisp-at (car at) (cdr at))))
     (should (= 0 (hash-table-count neomoon-sched--pending)))
     (should (= timers (length timer-list)))
     (should (= idle (length timer-idle-list))))
   (neomoon-presence-test--wisp-session "a" "running")
   (neomoon-state-flush)
   (should (stringp neomoon-presence-test--wisp-shader))
   (should (< (- (float-time) (plist-get (neomoon-presence--wisp-find "b") :born)) 5))))

(ert-deftest neomoon-presence-pace-slow-frames-hide-the-wisps-and-a-rest-brings-them-back ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-fx-fps 30) (neomoon-presence--hidden nil) (neomoon-presence--pace-last nil) (neomoon-presence--pace-slow 0)
         (neomoon-presence--pace-well 0) (neomoon-presence--pace-rested nil) (now 0) (count 0) (inhibit-message t))
     (cl-flet ((look (rate) (cl-incf now 5) (cl-incf count (* 5 rate)) (neomoon-presence--pace-take count now)))
       (neomoon-presence-test--wisp-session "a" "running")
       (neomoon-presence-wisp-start)
       (look 30) (look 10) (look 10) (look 29) (look 10) (look 10)
       (should-not neomoon-presence--hidden)     ; never three in a row
       (look 0) (look 1) (look 1) (look 1)
       (should-not neomoon-presence--hidden)     ; nobody sees the frame
       (look 10) (look 10) (look 10)
       (should neomoon-presence--hidden)
       (should (eql 60 neomoon-presence--pace-rested))
       (should (plist-get (neomoon-presence--wisp-find "a") :fade))
       (neomoon-presence--pace-return)
       (should-not (plist-get (neomoon-presence--wisp-find "a") :fade))
       (look 10) (look 10) (look 10) (look 10)
       (should (eql 120 neomoon-presence--pace-rested))   ; still slow: twice the rest
       (neomoon-presence--pace-return)
       (dotimes (_ 13) (look 30))
       (should-not neomoon-presence--pace-rested)))))

(ert-deftest neomoon-presence-pace-counts-the-frames-the-server-says ()
  (let* ((neomoon-sched--pending (make-hash-table :test #'equal)) (got 'none)
         (server (make-network-process :name "pace-test" :server t :host "127.0.0.1" :service t :noquery t
                                       :filter (lambda (p _)
                                                 (process-send-string p "HTTP/1.1 200 OK\r\n\r\n{\"frame\":{\"presents\":1234,\"scene_commits\":9}}")
                                                 (delete-process p))))
         (process-environment (cons (format "NEOMACS_DIAGNOSTICS_PORT=%d" (process-contact server :service)) process-environment)))
    (unwind-protect
        (progn (neomoon-presence--pace-fetch (lambda (n) (setq got n)))
               (with-timeout (3) (while (eq got 'none) (accept-process-output nil 0.05)))
               (should (eql got 1234)))
      (delete-process server))))

(defun neomoon-presence-test--wisp-drag (w moves)
  "Run `neomoon-presence-wisp-grab' on W as the pointer visits MOVES (X . Y), then lets go."
  (let* ((to (plist-get w :to)) (cur (cons nil to)) (events (append moves '(release))))
    (cl-letf (((symbol-function 'mouse-pixel-position) (lambda () cur))
              ((symbol-function 'read-event)
               (lambda ()
                 (let ((m (pop events)))
                   (if (eq m 'release) 'release
                     (setq cur (cons nil m)) '(mouse-movement))))))
      (neomoon-presence-wisp-grab nil))))

(ert-deftest neomoon-presence-wisp-a-right-drag-holds-and-flings-the-wisp-and-it-stays ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "r" "idle")
   (neomoon-presence-wisp-start)
   (let* ((w (car neomoon-presence--wisps)) (to (plist-get w :to)) talked
          (neomoon-presence-wisp-talk-functions (list (lambda (role) (setq talked role)))))
     (neomoon-presence-test--wisp-drag w (list (cons (+ (car to) 2) (cdr to))))
     (should (equal talked "r"))
     (should-not neomoon-presence--wisp-put)
     (neomoon-presence-test--wisp-drag w (list (cons (+ (car to) 30) (+ (cdr to) 20))))
     (should (assoc "r" neomoon-presence--wisp-put))
     (should-not (equal (plist-get w :to) to))
     (neomoon-presence--wisp-sync)
     (should (equal (plist-get (neomoon-presence--wisp-find "r") :to) (cdr (assoc "r" neomoon-presence--wisp-put)))))))

(ert-deftest neomoon-presence-wisp-a-fling-may-land-off-screen-and-the-wisp-ambles-back-in ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "r" "idle")
   (neomoon-presence-wisp-start)
   (cl-letf (((symbol-function 'frame-pixel-width) (lambda (&rest _) 1000))
             ((symbol-function 'frame-pixel-height) (lambda (&rest _) 600)))
     (should (equal '(0 . 0) (neomoon-presence--wisp-clamp '(-50 . -9))))
     (should (equal '(-500 . 100) (neomoon-presence--wisp-clamp '(-900 . 100) 0.5)))
     (let* ((w (car neomoon-presence--wisps)) (off '(-400 . 200)))
       (neomoon-presence--wisp-hold w '(10 . 200) off)
       (setf (alist-get "r" neomoon-presence--wisp-put nil nil #'equal) off)
       (neomoon-presence--wisp-rest "r" off)
       (should (gethash '(neomoon-presence-mosey "r") neomoon-sched--pending))
       (dolist (left '(3 2 1))
         (neomoon-presence--wisp-mosey "r" (plist-get w :to) left)
         (should (plist-get w :amble))
         (should (equal (plist-get w :to) (cdr (assoc "r" neomoon-presence--wisp-put)))))
       (should (>= (car (plist-get w :to)) 90))
       (let ((neomoon-reduced-motion t) (far '(-300 . 200)))
         (neomoon-presence--wisp-hold w far far)
         (neomoon-presence--wisp-mosey "r" far 3)
         (should-not (plist-get w :amble))
         (should (equal (plist-get w :to) '(90 . 200))))))))

(ert-deftest neomoon-presence-wisp-slots-are-limited-and-a-right-click-reaches-the-wisp-under-it ()
  (neomoon-presence-test--wisp-with
   (dotimes (i 6) (neomoon-presence-test--wisp-session (format "r%d" i) "idle"))
   (neomoon-presence-wisp-start)
   (should (= neomoon-presence-wisp-slots (length neomoon-presence--wisps)))
   (let* ((w (car neomoon-presence--wisps)) (to (plist-get w :to)) talked)
     (should (eq w (neomoon-presence--wisp-at (+ (car to) 10) (cdr to))))
     (should-not (neomoon-presence--wisp-at (+ (car to) 200) (cdr to)))
     (cl-letf (((symbol-function 'mouse-pixel-position) (lambda () (cons nil (cons (car to) (cdr to))))))
       (let ((neomoon-presence-wisp-talk-functions (list (lambda (role) (setq talked role)))))
         (neomoon-presence-wisp-talk)
         (should (equal talked (plist-get w :role))))))))

(ert-deftest neomoon-presence-wisp-reads-the-sent-message-until-the-reply-starts ()
  (neomoon-presence-test--wisp-with
   (cl-letf (((symbol-function 'neomoon-presence--wisp-row)
              (lambda (_role block) (and (equal block "u1") '(500 . 300)))))
     (neomoon-state-load "session/a" '((session (state . "running"))
                                  (blocks ((type . "text") (id . "t0"))
                                          ((type . "user") (id . "u1")))))
     (neomoon-presence-wisp-start)
     (should (equal '(500 . 300) (plist-get (neomoon-presence--wisp-find "a") :to)))
     (neomoon-state-load "session/a" '((session (state . "running"))
                                  (blocks ((type . "user") (id . "u1"))
                                          ((type . "text") (id . "t1")))))
     (neomoon-state-flush)
     ;; a reply with no place on screen yet: it stays, it does not fly home and back
     (should (equal '(500 . 300) (plist-get (neomoon-presence--wisp-find "a") :to)))
     (neomoon-state-load "session/a" '((session (state . "idle")) (blocks ((type . "user") (id . "u1")))))
     (neomoon-state-flush)
     (should (equal (neomoon-presence--wisp-corner) (plist-get (neomoon-presence--wisp-find "a") :to))))))

(ert-deftest neomoon-presence-wisp-reduced-motion-puts-every-wisp-away ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-reduced-motion nil))
     (neomoon-presence-test--wisp-session "a" "running")
     (neomoon-presence-wisp-start)
     (should neomoon-presence--wisps)
     (setq neomoon-reduced-motion t)
     (neomoon-state-load "ui/settings" '((neomoon-reduced-motion . t)))
     (neomoon-state-flush)
     (should (cl-every (lambda (w) (plist-get w :fade)) neomoon-presence--wisps)))))

;; Off is off: nothing the wisps keep runs, and nothing else brings them back.

(defmacro neomoon-presence-test--counting-syncs (&rest body)
  "Run BODY; how often the wisps were synced meanwhile."
  `(let* ((n 0) (count (lambda (&rest _) (cl-incf n))))
     (advice-add 'neomoon-presence--wisp-sync :before count)
     (unwind-protect (progn ,@body n) (advice-remove 'neomoon-presence--wisp-sync count))))

(ert-deftest neomoon-presence-wisp-off-ends-the-spin-at-a-work-target ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "a" "running")
   (neomoon-presence-wisp-start)
   (neomoon-fx-mark '(neomoon-presence-work "a/x0") 'spin '(10 10 20 20) [1.0 1.0 1.0])
   (should (assoc '(neomoon-presence-work "a/x0") neomoon-fx--marks))
   (neomoon-presence-wisp-stop)
   (should-not neomoon-fx--marks)))

(ert-deftest neomoon-presence-wisp-off-stays-off-when-a-shape-changes ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "a" "running")
   (neomoon-presence-wisp-start)
   (neomoon-presence-wisp-stop)
   (neomoon-presence-wisp-refresh)
   (should-not neomoon-presence--wisps)
   (should-not (memq 'wisp neomoon-fx--on))))

(ert-deftest neomoon-presence-wisp-not-drawn-does-no-work-and-comes-back ()
  (dolist (off '(motion hidden screen refused))
    (neomoon-presence-test--wisp-with
     (let ((neomoon-reduced-motion nil) (neomoon-presence--hidden nil) (screen t))
       (cl-letf (((symbol-function 'neomoon-fx-available-p) (lambda () (and screen (null neomoon-fx--refused)))))
         (cl-flet ((switch (on)
                     (pcase off
                       ('motion (setq neomoon-reduced-motion (not on)))
                       ('hidden (setq neomoon-presence--hidden (not on)))
                       ('screen (setq screen on))
                       ('refused (setq neomoon-fx--refused (and (not on) '(wisp)))))))
           (neomoon-presence-test--wisp-session "a" "running")
           (neomoon-presence-wisp-start)
           (should neomoon-presence--wisps)
           (switch nil)
           (neomoon-presence-test--wisp-session "a" "waiting")
           (neomoon-state-flush)            ; the one that puts them away
           (should (cl-every (lambda (w) (plist-get w :fade)) neomoon-presence--wisps))
           (should (eql 0 (neomoon-presence-test--counting-syncs
                           (dolist (state '("running" "waiting" "running"))
                             (neomoon-presence-test--wisp-session "a" state)
                             (neomoon-state-flush)))))
           (switch t)
           (neomoon-presence-test--wisp-session "a" "waiting")
           (neomoon-state-flush)
           (let ((w (neomoon-presence--wisp-find "a")))
             (should (and w (not (plist-get w :fade)) (eql 2 (plist-get w :mood)))))))))))

;;;; Messages

(defun neomoon-presence-test--mail-doc (role agents &optional blocks)
  "Load session ROLE running with AGENTS, each (ID STATE . MORE), and BLOCKS."
  (neomoon-state-load (concat "session/" role)
                      `((session (state . "running")) (permissions)
                        (blocks ((id . "b0") (type . "user")) ,@blocks)
                        (agents . ,(cl-loop for (id state . more) in agents
                                            collect `((id . ,id) (state . ,state) ,@more)))))
  (neomoon-state-flush))

(defun neomoon-presence-test--mail-pairs ()
  "The messages under way as (FROM . TO), oldest first."
  (reverse (mapcar (lambda (m) (cons (plist-get m :from) (plist-get m :to))) neomoon-presence--mail-now)))

(defun neomoon-presence-test--mail-code (id)
  "The message code and start in the uniform of wisp ID."
  (let ((u (alist-get (intern (format "wc%d" (plist-get (neomoon-presence--wisp-find id) :slot)))
                      neomoon-presence-test--wisp-uniforms)))
    (cons (floor (aref u 2) 2) (aref u 3))))

(defun neomoon-presence-test--mail-end ()
  "Make every message over and run the job of the messages."
  (neomoon-sched-cancel 'neomoon-presence-mail)
  (dolist (m neomoon-presence--mail-now) (plist-put m :at (- (plist-get m :at) 10)))
  (neomoon-presence--mail-step))

(ert-deftest neomoon-presence-mail-a-brief-and-a-report-run-between-parent-and-child ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--mail-doc "a" nil)
   (neomoon-presence-wisp-start)
   (neomoon-presence-test--mail-doc "a" '(("x0" "running")))
   (should (equal '(("a" . "a/x0")) (neomoon-presence-test--mail-pairs)))
   ;; drawn in the child's slot: the parent's slot, dots towards it, the family thread there
   (should (= (car (neomoon-presence-test--mail-code "a/x0")) (+ 1 0 4 8)))
   (should (gethash 'neomoon-presence-mail neomoon-sched--pending))
   (neomoon-presence-test--mail-end)
   (should-not neomoon-presence--mail-now)
   (should (= 0 (car (neomoon-presence-test--mail-code "a/x0"))))
   (clrhash neomoon-presence--mail-last)
   (neomoon-presence-test--mail-doc "a" '(("x0" "done")))
   (should (equal '(("a/x0" . "a")) (neomoon-presence-test--mail-pairs)))
   ;; the child fades, so its thread does too: a passing one, dots towards the parent
   (should (= (car (neomoon-presence-test--mail-code "a/x0")) (+ 1 0)))
   ;; the child stays until the message is over
   (plist-put (neomoon-presence--wisp-find "a/x0") :fade (- (float-time) 10))
   (neomoon-presence--wisp-free)
   (should (neomoon-presence--wisp-find "a/x0"))
   (neomoon-presence-test--mail-end)
   (neomoon-presence--wisp-free)
   (should-not (neomoon-presence--wisp-find "a/x0"))))

(ert-deftest neomoon-presence-mail-the-receiver-flickers-as-the-dots-arrive ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--mail-doc "a" nil)
   (neomoon-presence-test--mail-doc "b" nil)
   (neomoon-presence-wisp-start)
   (should (neomoon-presence--mail "a" "b"))
   ;; between roles: a passing thread in the sender's slot
   (should (= (car (neomoon-presence-test--mail-code "a"))
              (1+ (plist-get (neomoon-presence--wisp-find "b") :slot))))
   (plist-put (neomoon-presence--wisp-find "b") :hop (- (float-time) 100))
   (neomoon-presence--mail-step)
   (should-not (plist-get (neomoon-presence--wisp-find "b") :react))
   (plist-put (car neomoon-presence--mail-now) :at (- (float-time) 1.3))
   (neomoon-presence--mail-step)
   (should (eql 1 (plist-get (neomoon-presence--wisp-find "b") :react)))
   (should neomoon-presence--mail-now)))

(ert-deftest neomoon-presence-mail-a-send-message-finds-its-agent-and-main ()
  (neomoon-presence-test--wisp-with
   (let ((agents '(("x0" "running" (task_id . "t0") (parent_block . "p0"))
                   ("x1" "running" (task_id . "t1") (parent_block . "p1"))))
         (start '(((id . "p0") (type . "tool_use") (tool . "Agent"))
                  ((id . "p1") (type . "tool_use") (tool . "Agent") (input (name . "scout"))))))
     (neomoon-presence-test--mail-doc "a" agents start)
     (neomoon-presence-wisp-start)
     (should-not neomoon-presence--mail-now)
     (neomoon-presence-test--mail-doc
      "a" agents (append start '(((id . "s0") (type . "tool_use") (tool . "SendMessage") (input (to . "t0")))
                                 ((id . "s1") (type . "tool_use") (tool . "SendMessage") (agent . "x1") (input (to . "main")))
                                 ((id . "s2") (type . "tool_use") (tool . "SendMessage") (input (to . "nobody"))))))
     (should (equal '(("a" . "a/x0") ("a/x1" . "a")) (neomoon-presence-test--mail-pairs)))
     (should (equal "a/x1" (neomoon-presence--mail-to "session/a" "scout"))))))

(ert-deftest neomoon-presence-mail-a-burst-is-one-and-a-few-at-most ()
  (neomoon-presence-test--wisp-with
   (dolist (r '("a" "b" "c" "d")) (neomoon-presence-test--mail-doc r nil))
   (neomoon-presence-wisp-start)
   (should-not (neomoon-presence--mail "a" "nobody"))
   (should-not (neomoon-presence--mail "a" "a"))
   (should (neomoon-presence--mail "a" "b"))
   (should-not (neomoon-presence--mail "a" "b"))
   (should-not (neomoon-presence--mail "b" "a"))
   (should (neomoon-presence--mail "c" "d"))
   ;; both ends draw one already
   (should-not (neomoon-presence--mail "a" "c"))
   (should (neomoon-presence--mail "b" "c"))
   (should-not (neomoon-presence--mail "d" "a"))))

(ert-deftest neomoon-presence-mail-nothing-with-the-switch-off-or-reduced-motion ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--mail-doc "a" nil)
   (neomoon-presence-test--mail-doc "b" nil)
   (neomoon-presence-wisp-start)
   (let ((neomoon-presence-mail nil)) (should-not (neomoon-presence--mail "a" "b")))
   (let ((neomoon-reduced-motion t)) (should-not (neomoon-presence--mail "a" "b")))
   (should-not (gethash 'neomoon-presence-mail neomoon-sched--pending))))

(ert-deftest neomoon-presence-mail-wakes-dozing-wisps-and-lets-them-doze-again ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-presence-wisp-doze 60))
     (neomoon-presence-test--wisp-session "a" "idle")
     (neomoon-presence-test--wisp-session "b" "idle")
     (neomoon-state-flush)
     (neomoon-presence-wisp-start)
     (dolist (w neomoon-presence--wisps) (plist-put w :hop (- (float-time) 100)))
     (neomoon-presence--wisp-show)
     (should neomoon-presence--wisp-dozed)
     (should (neomoon-presence--mail "a" "b"))
     (should-not neomoon-presence--wisp-dozed)
     (neomoon-presence-test--mail-end)
     ;; long after the flicker's hop
     (dolist (w neomoon-presence--wisps) (plist-put w :hop (- (float-time) 100)))
     (neomoon-presence--wisp-show)
     (should neomoon-presence--wisp-dozed)
     (should-not (gethash 'neomoon-presence-mail neomoon-sched--pending)))))

(defun neomoon-presence-test--mail-line (root to id from)
  "Append a bus line ID from FROM to TO under ROOT."
  (let ((dir (expand-file-name (format ".services/bus/%s/" to) root)))
    (make-directory dir t)
    (write-region (format "{\"id\":\"%s\",\"ts\":1,\"from\":\"%s\",\"to\":\"%s\",\"alarm\":\"x\",\"msg\":\"secret words\"}\n" id from to)
                  nil (concat dir "inbox.jsonl") t 'quiet)))

(ert-deftest neomoon-presence-mail-a-new-bus-line-between-two-roles-is-a-message ()
  (neomoon-presence-test--wisp-with
   (let* ((root (make-temp-file "neomoon-mail" t))
          (neomoon-root root))
     (unwind-protect
         (progn
           (neomoon-presence-test--mail-line root "a" "1" "b")
           (neomoon-presence-test--wisp-session "a" "idle")
           (neomoon-presence-test--wisp-session "b" "idle")
           (neomoon-state-flush)
           (neomoon-presence-wisp-start)
           (should-not neomoon-presence--mail-now)
           (neomoon-presence-test--mail-line root "a" "2" "a")
           (neomoon-presence-test--mail-line root "a" "3" "host")
           (neomoon-source-read "mail/a")
           (should-not neomoon-presence--mail-now)
           (neomoon-presence-test--mail-line root "a" "4" "b")
           (neomoon-source-read "mail/a")
           (should (equal '(("b" . "a")) (neomoon-presence-test--mail-pairs)))
           (should-not (string-match-p "secret" (format "%S" (neomoon-get "mail/a")))))
       (neomoon-source-stop)
       (delete-directory root t)))))

(ert-deftest neomoon-presence-mail-an-inbox-is-followed-once-even-with-nothing-in-it ()
  (neomoon-presence-test--wisp-with
   (let* ((root (make-temp-file "neomoon-mail" t))
          (neomoon-root root) (watched 0))
     (unwind-protect
         (cl-letf (((symbol-function 'neomoon-source-watch) (lambda (_) (cl-incf watched))))
           (neomoon-presence-test--mail-line root "a" "1" "a")
           (neomoon-presence-test--wisp-session "a" "idle")
           (neomoon-state-flush)
           (neomoon-presence-wisp-start)
           (neomoon-presence--mail-follow)
           (should (= 1 watched)))
       (delete-directory root t)))))

(ert-deftest neomoon-presence-mail-without-host-files-reads-no-inbox ()
  (neomoon-presence-test--wisp-with
   (let* ((root (make-temp-file "neomoon-mail" t))
          (neomoon-root root))
     (unwind-protect
         (cl-letf (((symbol-function 'neomoon-can) (lambda (c) (not (eq c 'files)))))
           (neomoon-presence-test--mail-line root "a" "1" "b")
           (neomoon-presence-test--wisp-session "a" "idle")
           (neomoon-state-flush)
           (neomoon-presence-wisp-start)
           (should-not (assoc "mail/a" neomoon-source--defs)))
       (delete-directory root t)))))

(ert-deftest neomoon-presence-mail-is-a-switch-of-the-panel-and-dots-mean-only-that ()
  (should (equal "a" (cadr (neomoon-presence--panel-row 'neomoon-presence-mail))))
  (let ((keys (cl-loop for (_ . rows) in neomoon-presence--panel append (mapcar #'cadr rows))))
    (should (= (length keys) (length (delete-dups (copy-sequence keys))))))
  (let ((wgsl (plist-get (alist-get 'wisp neomoon-fx--defs) :layer)))
    (should (string-match-p "wmail(p / s - h" wgsl))
    (should-not (string-match-p "mood - 1\\.0) < 0\\.5 && along" wgsl))))

;;;; Temperament

(ert-deftest neomoon-presence-temper-starts-from-the-role-and-a-subagent-has-its-roles ()
  (neomoon-presence-test--wisp-with
   (dolist (tr neomoon-presence--temper-traits)
     (should (<= 0.2 (neomoon-presence-temper "a" tr) 0.8))
     (should (= (neomoon-presence-temper "a" tr) (neomoon-presence-temper "a/x1" tr))))
   (should (cl-notevery (lambda (tr) (= (neomoon-presence-temper "a" tr) (neomoon-presence-temper "b" tr)))
                        neomoon-presence--temper-traits))))

(ert-deftest neomoon-presence-temper-drifts-with-events-and-comes-back-over-days ()
  (neomoon-presence-test--wisp-with
   (let ((seed (neomoon-presence-temper "a" 'energy)) (now (float-time)))
     (dotimes (_ 5) (neomoon-presence--temper-nudge "a" 'energy 0.01))
     (should (< (abs (- (neomoon-presence-temper "a" 'energy) (+ seed 0.05))) 0.001))
     (should (= (neomoon-presence-temper "a" 'curiosity) (neomoon-presence--temper-seed "a" 'curiosity)))
     (cl-letf (((symbol-function 'float-time) (lambda (&rest _) (+ now (* 3 86400.0)))))
       (should (< (abs (- (neomoon-presence-temper "a" 'energy) (+ seed 0.025))) 0.002))))))

(ert-deftest neomoon-presence-temper-is-kept-in-a-file-and-read-back ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence--temper-nudge "a" 'steadiness -0.2)
   (let ((v (neomoon-presence-temper "a" 'steadiness)))
     (neomoon-presence--temper-save)
     (should (file-exists-p neomoon-presence-test--temper-file))
     (setq neomoon-presence--temper nil)
     (should (< (abs (- v (neomoon-presence-temper "a" 'steadiness))) 1e-6))
     (delete-file neomoon-presence-test--temper-file))))

;;;; Reactions

(defun neomoon-presence-test--react-blocks (&rest blocks)
  "Load session \"a\" running, a run of idle second away, with BLOCKS."
  (neomoon-state-load "session/a" `((session (state . "running")) (turns) (permissions) (blocks . ,blocks)))
  (neomoon-state-flush))

(defun neomoon-presence-test--react-kind (id)
  "The reaction kind in the last uniform of wisp ID, 0 for none."
  (let ((w (neomoon-presence--wisp-find id)))
    (- -1 (aref (alist-get (intern (format "wb%d" (plist-get w :slot))) neomoon-presence-test--wisp-uniforms) 2))))

(defun neomoon-presence-test--react-settled (id)
  "Let wisp ID have been at rest for long, so it may react now."
  (let ((w (neomoon-presence--wisp-find id)))
    (plist-put w :hop (- (float-time) 60)) (plist-put w :react-at nil)))

(ert-deftest neomoon-presence-react-a-new-tool-call-flickers-the-wisp-once ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-reduced-motion nil))
     (neomoon-presence-test--react-blocks '((type . "user") (id . "u1")))
     (neomoon-presence-wisp-start)
     (should (= 0 (neomoon-presence-test--react-kind "a")))
     (neomoon-presence-test--react-settled "a")
     (neomoon-presence-test--react-blocks '((type . "user") (id . "u1")) '((type . "tool_use") (id . "t1") (tool . "Bash")))
     (should (= 1 (neomoon-presence-test--react-kind "a")))
     (should (> (neomoon-presence-temper "a" 'energy) (neomoon-presence--temper-seed "a" 'energy)))
     (plist-put (neomoon-presence--wisp-find "a") :react-at nil)
     (neomoon-presence-test--react-blocks '((type . "tool_use") (id . "t1") (tool . "Bash")))
     (should (= 1 (neomoon-presence-test--react-kind "a")))
     (should-not (neomoon-presence--react-fresh "session/a" 'use '((type . "tool_use") (id . "t1")))))))

(ert-deftest neomoon-presence-react-an-error-shivers-an-unsteady-wisp-and-a-steady-one-the-second-time ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-reduced-motion nil) (bad '((type . "tool_result") (id . "r1") (tool_use . "t1") (ok . :false))))
     (neomoon-presence-test--react-blocks)
     (neomoon-presence-wisp-start)
     (neomoon-presence--temper-nudge "a" 'steadiness 1.0)          ; steady: 0.95
     (neomoon-presence-test--react-settled "a")
     (neomoon-presence-test--react-blocks bad)
     (should (< (neomoon-presence-temper "a" 'steadiness) 0.95))
     (should (= 0 (neomoon-presence-test--react-kind "a")))
     (neomoon-presence-test--react-settled "a")
     (neomoon-presence-test--react-blocks bad '((type . "tool_result") (id . "r2") (tool_use . "t2") (ok . :false)))
     (should (= 2 (neomoon-presence-test--react-kind "a"))))))

(ert-deftest neomoon-presence-react-nothing-under-reduced-motion-or-while-the-wisp-travels ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-reduced-motion nil))
     (neomoon-presence-test--react-blocks)
     (neomoon-presence-wisp-start)
     (let ((w (neomoon-presence--wisp-find "a")))
       (plist-put w :from '(0 . 0)) (plist-put w :hop (float-time))     ; just moved
       (should-not (neomoon-presence--react "a" 'flicker))
       (should (gethash (list 'neomoon-presence-react "a" 'flicker) neomoon-sched--pending))
       (plist-put w :from (plist-get w :to)) (plist-put w :hop (- (float-time) 60))
       (let ((neomoon-reduced-motion t)) (should-not (neomoon-presence--react "a" 'lift)))
       (should (neomoon-presence--react "a" 'lift))))))

(ert-deftest neomoon-presence-react-a-landing-lifts-the-resting-wisps-only ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-reduced-motion nil))
     (neomoon-presence-test--wisp-session "r" "idle")
     (neomoon-presence-test--wisp-session "w" "running")
     (neomoon-presence-wisp-start)
     (neomoon-presence-test--react-settled "r") (neomoon-presence-test--react-settled "w")
     (neomoon-presence--react-resting 'lift)
     (should (= 3 (neomoon-presence-test--react-kind "r")))
     (should (= 0 (neomoon-presence-test--react-kind "w"))))))

;;;; Idle trips

(ert-deftest neomoon-presence-trip-a-long-rested-wisp-looks-towards-the-pointer-and-comes-home ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-reduced-motion nil) (neomoon-presence-whimsy t))
     (neomoon-presence-test--wisp-session "a" "idle")
     (neomoon-presence-wisp-start)
     (let ((home (neomoon-presence--wisp-corner)) (w (neomoon-presence--wisp-find "a")))
       (cl-letf (((symbol-function 'random) (lambda (&optional _) 0))
                 ((symbol-function 'mouse-pixel-position) (lambda () (cons nil (cons 10 10)))))
         (neomoon-presence--trip-maybe)
         (should-not (assoc "a" neomoon-presence--trips))              ; rested a moment only
         (plist-put w :rest (- (float-time) 400))
         (neomoon-presence--trip-maybe))
       (should (assoc "a" neomoon-presence--trips))
       (should (equal (plist-get (neomoon-presence--wisp-find "a") :to) (cadr (assoc "a" neomoon-presence--trips))))
       (should (< (car (plist-get (neomoon-presence--wisp-find "a") :to)) (car home)))
       (should (= 0 (plist-get (neomoon-presence--wisp-find "a") :mood)))
       (should (> neomoon-presence--trip-next (float-time)))
       (should (gethash (list 'neomoon-presence-trip "a") neomoon-sched--pending))
       (setcdr (cdr (assoc "a" neomoon-presence--trips)) (- (float-time) 1))
       (neomoon-presence-wisp-refresh)
       (should (equal home (plist-get (neomoon-presence--wisp-find "a") :to)))))))

(ert-deftest neomoon-presence-trip-never-with-reduced-motion-without-whimsy-or-for-a-wisp-the-user-put ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-reduced-motion nil))
     (neomoon-presence-test--wisp-session "a" "idle")
     (neomoon-presence-wisp-start)
     (plist-put (neomoon-presence--wisp-find "a") :rest (- (float-time) 400))
     (cl-letf (((symbol-function 'random) (lambda (&optional _) 0))
               ((symbol-function 'mouse-pixel-position) (lambda () (cons nil (cons 10 10)))))
       (let ((neomoon-presence-whimsy nil)) (neomoon-presence--trip-maybe))
       (let ((neomoon-reduced-motion t)) (neomoon-presence--trip-maybe))
       (let ((neomoon-presence-whimsy t) (neomoon-presence--wisp-put '(("a" 1 . 1)))) (neomoon-presence--trip-maybe))
       (should-not neomoon-presence--trips)
       (let ((neomoon-presence-whimsy t)) (neomoon-presence--trip-maybe))
       (should neomoon-presence--trips)))))


(ert-deftest neomoon-presence-trip-once-over-the-wisps-may-doze-again-without-another-event ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-reduced-motion nil) (neomoon-presence-wisp-doze 60))
     (neomoon-presence-test--wisp-session "a" "idle")
     (neomoon-presence-wisp-start)
     (setq neomoon-presence--trips (list (cons "a" (cons '(5 . 5) (- (float-time) 0.1)))))
     (neomoon-presence-wisp-refresh)
     (should-not neomoon-presence--trips)
     (should (neomoon-presence--wisp-dozing-p (+ (float-time) 100)))
     ;; one still under way holds them awake
     (setq neomoon-presence--trips (list (cons "a" (cons '(5 . 5) (+ (float-time) 200)))))
     (neomoon-presence-wisp-refresh)
     (should-not (neomoon-presence--wisp-dozing-p (+ (float-time) 100))))))


;;;; Play

(defconst neomoon-presence-test--play-page
  (mapconcat #'identity
             '("The first paragraph runs well over half of the window's width here"
               "and its second line is a little shorter than that"
               "" "A paragraph of one line, with a gap above it and one below it"
               "" "" "    An indented one that stands a little further in"
               "    and goes on for a second line of about this length"
               "" "name      a column      another column"
               "one       two           three"
               "" "The last paragraph ends the page, and nothing at all is under it.")
             "\n")
  "Text with gaps between its paragraphs and white space beside them.")

(defmacro neomoon-presence-test--play-with (text &rest body)
  "Run BODY with TEXT in the main window, at 8 by 16 px a character.
The window is (0 0 800 480); session \"a\" is at rest and its wisp is out."
  (declare (indent 1))
  `(neomoon-presence-test--wisp-with
    (with-temp-buffer
      (insert ,text)
      (goto-char (point-min))
      (let ((neomoon-presence--play nil) (neomoon-reduced-motion nil) (neomoon-presence-whimsy t) (neomoon-presence-play t)
            (neomoon-presence-flight-speed 1.0) (buf (current-buffer)) (start 1))
        (cl-letf (((symbol-function 'neomoon-region-window) (lambda (&rest _) (selected-window)))
                  ((symbol-function 'window-buffer) (lambda (&rest _) buf))
                  ((symbol-function 'window-start) (lambda (&rest _) start))
                  ((symbol-function 'window-end) (lambda (&rest _) (point-max)))
                  ((symbol-function 'window-inside-pixel-edges) (lambda (&rest _) (list 0 0 800 480)))
                  ((symbol-function 'frame-char-height) (lambda (&rest _) 16))
                  ((symbol-function 'frame-pixel-width) (lambda (&rest _) 800))
                  ((symbol-function 'frame-pixel-height) (lambda (&rest _) 480))
                  ((symbol-function 'vertical-motion) (lambda (&rest _) (if (and (zerop (forward-line 1)) (bolp)) 1 0)))
                  ((symbol-function 'pos-visible-in-window-p)
                   (lambda (pos &rest _) (save-excursion (goto-char pos) (list (* 8 (- pos (line-beginning-position)))
                                                                               (* 16 (1- (line-number-at-pos pos))))))))
          (neomoon-presence-test--wisp-session "a" "idle")
          (neomoon-presence-wisp-start)
          ,@body)))))

(defun neomoon-presence-test--play-wisp () (neomoon-presence--wisp-find "a"))

(ert-deftest neomoon-presence-play-the-text-of-a-window-is-its-runs-of-words ()
  (neomoon-presence-test--play-with "one two\n\n  in    apart\nend"
    (let ((rects (neomoon-presence--play-text (selected-window))))
      (should (member '(0 0 56 16) rects))
      (should (member '(16 32 32 48) rects))      ; three blanks part two runs
      (should (member '(64 32 104 48) rects))
      (should (cl-find-if (lambda (r) (and (= 0 (nth 0 r)) (= 48 (nth 1 r)) (= 800 (nth 2 r)))) rects)) ; not measured: to the edge
      (should-not (cl-find-if (lambda (r) (= 16 (nth 1 r))) rects)))
    ;; what is drawn over blanks fills its row
    (let ((o (make-overlay 9 9))) (overlay-put o 'after-string "shown")
         (should (equal '((0 . 800)) (neomoon-presence--play-runs (selected-window) 9 10 0 800)))
         (overlay-put o 'after-string (propertize "x" 'display '((margin left-margin) "x")))
         (should-not (neomoon-presence--play-runs (selected-window) 9 10 0 800)))))

(ert-deftest neomoon-presence-play-the-grid-is-blocked-under-the-text-and-free-beside-it ()
  (let ((grid (neomoon-presence--play-grid '(100 50 180 130) '((100 66 124 82)) 8)))
    (should (equal '(100 50 8 10 10) (seq-take grid 5)))
    (cl-flet ((at (c r) (aref (nth 5 grid) (+ c (* r 10)))))
      (should (at 0 2)) (should (at 2 3))
      (should (at 3 2))                                       ; the pad beside it
      (should-not (at 4 2)) (should-not (at 0 1)) (should-not (at 0 4)))
    (should (equal '(104 . 54) (neomoon-presence--play-xy grid 0)))
    (should-not (neomoon-presence--play-open-p grid 0 50))
    (should (neomoon-presence--play-open-p grid 5 55))))

(ert-deftest neomoon-presence-play-the-way-never-crosses-the-text ()
  (neomoon-presence-test--play-with neomoon-presence-test--play-page
    (let ((rects (neomoon-presence--play-text (selected-window))) (seen 0) (deep 0))
      (dotimes (i 15)
        (random (format "play %d" i))
        (when-let* ((points (neomoon-presence--play-path (selected-window) '(400 . 240)))
                    (length (neomoon-presence--play-length points)))
          (cl-incf seen)
          (should (<= 2 (length points) neomoon-presence--play-points))
          (should (> length neomoon-presence--play-least))
          (cl-loop for d from 0 to length by 3
                   for p = (neomoon-presence--play-at points length d)
                   do (should-not (cl-find-if (lambda (r) (and (< (nth 0 r) (car p) (nth 2 r)) (< (nth 1 r) (cdr p) (nth 3 r)))) rects)))
          ;; it goes into a gap: some of the way is between two lines of text, left of where they end
          (when (cl-some (lambda (p) (< (car p) 300)) points) (cl-incf deep))))
      (random t)
      (should (> seen 11))
      (should (> deep (* 0.8 seen))))
    ;; a path over the text is told apart
    (should-not (neomoon-presence--play-clear-p '((4 . 100) (4 . 4) (700 . 4)) '((0 0 500 16))))))

(ert-deftest neomoon-presence-play-a-window-full-of-text-has-no-room ()
  (neomoon-presence-test--play-with (mapconcat (lambda (_) (make-string 100 ?x)) (number-sequence 1 30) "\n")
    (should-not (neomoon-presence--play-start (neomoon-presence-test--play-wisp)))
    (should-not neomoon-presence--play)
    (should-not neomoon-presence--trips)
    (should-error (neomoon-presence-play-now) :type 'user-error)))

(ert-deftest neomoon-presence-play-the-shader-gets-the-path-and-the-twin-follows-it-to-its-end ()
  (neomoon-presence-test--play-with neomoon-presence-test--play-page
    (random "play")
    (let ((at (neomoon-presence--wisp-drawn-at (neomoon-presence-test--play-wisp))))
      (should (neomoon-presence--play-start (neomoon-presence-test--play-wisp)))
      (random t)
      (let* ((w (neomoon-presence-test--play-wisp)) (play (plist-get w :play)) (points (plist-get play :points))
             (wg (alist-get 'wg neomoon-presence-test--wisp-uniforms)) (hop (plist-get w :hop)))
        (should (= 7 (% (/ (truncate (neomoon-presence--wisp-pack w)) 32768) 8)))
        (should (= (length points) (aref wg 3)))
        (should (= (plist-get play :length) (aref wg 2)))
        (cl-loop for p in points for i from 0
                 for v = (truncate (aref (alist-get (intern (format "wp%d" (/ i 4))) neomoon-presence-test--wisp-uniforms) (% i 4)))
                 do (should (equal p (cons (% v 4096) (/ v 4096)))))
        ;; from where it was drawn, onto the path once it slid over, to the path's end
        (let ((p (neomoon-presence--play-pos w hop)))
          (should (< (abs (- (car p) (car at))) 1)) (should (< (abs (- (cdr p) (cdr at))) 1)))
        (let ((p (neomoon-presence--play-pos w (+ hop neomoon-presence--play-entry))))
          (should (< (neomoon-presence--wisp-dist2 (car p) (cdr p) (caar points) (cdar points)) 40)))
        (let ((p (neomoon-presence--play-pos w (+ hop 1000))) (end (car (last points))))
          (should (< (neomoon-presence--wisp-dist2 (car p) (cdr p) (car end) (cdr end)) 40)))
        ;; the clock of the shader starts again and a tool call flickers: neither touches the game
        (neomoon-presence--wisp-rebase 'before) (neomoon-presence--wisp-rebase 'after)
        (should-not (neomoon-presence--react "a" 'flicker))
        (should (eq play (plist-get w :play)))
        (should (= hop (plist-get w :hop)))
        ;; over: home again, and the uniforms are empty
        (neomoon-presence-test--run 'neomoon-presence-play)
        (should-not (plist-get (neomoon-presence-test--play-wisp) :play))
        (should-not neomoon-presence--trips)
        (should (equal (neomoon-presence--wisp-corner) (plist-get (neomoon-presence-test--play-wisp) :to)))
        (should (equal [0 0 0 0] (alist-get 'wg neomoon-presence-test--wisp-uniforms)))))))

(ert-deftest neomoon-presence-play-the-shader-names-nothing-by-a-reserved-word ()
  ;; naga refuses the whole shader for one, and with it every effect
  (with-temp-buffer
    (insert (plist-get (alist-get 'wisp neomoon-fx--defs) :layer))
    (goto-char (point-min))
    (let ((n 0))
      (while (re-search-forward "\\_<\\(?:let\\|var\\|fn\\) \\([a-z_0-9]+\\)" nil t)
        (cl-incf n)
        (should-not (member (match-string 1) '("from" "of" "ref" "final" "in" "out" "move" "target" "self" "with" "where"
                                               "active" "common" "filter" "get" "set" "new" "pass" "resource" "smooth" "type" "yield"))))
      (should (> n 20)))))

(ert-deftest neomoon-presence-play-ends-when-the-text-moves-or-the-wisp-is-held-or-has-work ()
  (dolist (what '(type scroll grab work))
    (neomoon-presence-test--play-with neomoon-presence-test--play-page
      (random "play")
      (should (neomoon-presence--play-start (neomoon-presence-test--play-wisp)))
      (random t)
      (neomoon-presence--play-check)
      (should (plist-get (neomoon-presence-test--play-wisp) :play))
      (pcase what
        ('type (goto-char (point-max)) (insert "x") (neomoon-presence--play-check))
        ('scroll (setq start 20) (neomoon-presence--play-check))
        ('grab (neomoon-presence--wisp-hold (neomoon-presence-test--play-wisp) '(30 . 40)))
        ('work (neomoon-presence-test--wisp-session "a" "running") (neomoon-state-flush) (neomoon-presence--play-check)))
      (should-not (plist-get (neomoon-presence-test--play-wisp) :play))
      (should-not neomoon-presence--play)
      (should-not neomoon-presence--trips)
      (should-not (gethash 'neomoon-presence-play neomoon-sched--pending)))))

(ert-deftest neomoon-presence-play-is-a-trip-of-a-rested-wisp-with-a-switch ()
  (neomoon-presence-test--play-with neomoon-presence-test--play-page
    (plist-put (neomoon-presence-test--play-wisp) :rest (- (float-time) 400))
    (let ((asked 0))
      (cl-letf (((symbol-function 'random) (lambda (&optional _) 0))
                ((symbol-function 'neomoon-presence--trip-spot) (lambda (&rest _) nil))
                ((symbol-function 'neomoon-presence--play-start) (lambda (_) (cl-incf asked) t)))
        (let ((neomoon-presence-play nil)) (neomoon-presence--trip-maybe))
        (let ((neomoon-presence-whimsy nil)) (neomoon-presence--trip-maybe))
        (let ((neomoon-reduced-motion t)) (neomoon-presence--trip-maybe))
        (should (= 0 asked))
        (neomoon-presence--trip-maybe)
        (should (= 1 asked))
        (should (> neomoon-presence--trip-next (float-time)))
        (neomoon-presence--trip-maybe)                      ; not again so soon
        (should (= 1 asked))))
    (let ((neomoon-reduced-motion t))
      (should-not (neomoon-presence--play-start (neomoon-presence-test--play-wisp)))
      (should-error (neomoon-presence-play-now) :type 'user-error))))


;;;; The persona

(ert-deftest neomoon-presence-persona-every-preset-is-valid ()
  (dolist (r neomoon-presence-recipe-presets)
    (should (neomoon-presence-recipe-check r))))

(ert-deftest neomoon-presence-persona-recipe-check-refuses-the-odd ()
  (should-not (neomoon-presence-recipe-check '(:name "x" :mood 5)))
  (should-not (neomoon-presence-recipe-check '(:name "x" :mood 0 :spot nowhere)))
  (should-not (neomoon-presence-recipe-check '(:name "x" :mood 0 :eval t)))
  (should (neomoon-presence-recipe-check '(:name "x" :mood 1 :spot tl))))

(ert-deftest neomoon-presence-persona-validate-reads-only-a-checked-object ()
  (let ((v (neomoon-presence-persona-validate "```json\n{\"preset\":\"sleepy\",\"seconds\":60,\"reason\":\"night\"}\n```")))
    (should (equal "sleepy" (plist-get (nth 0 v) :name)))
    (should (equal '(60 "night") (cdr v))))
  (should (neomoon-presence-persona-validate "{\"recipe\":{\"mood\":2,\"spot\":\"tr\"}}"))
  (should-not (neomoon-presence-persona-validate "{\"preset\":\"nope\"}"))
  (should-not (neomoon-presence-persona-validate "{\"preset\":\"calm\",\"seconds\":5}"))
  (should-not (neomoon-presence-persona-validate "{\"preset\":\"calm\",\"x\":1}"))
  (should-not (neomoon-presence-persona-validate "(delete-file \"x\")")))

(ert-deftest neomoon-presence-persona-text-joins-the-deltas ()
  (should (equal "ab" (neomoon-presence--persona-text
                       (concat "data: {\"type\":\"content_block_delta\",\"delta\":{\"text\":\"a\"}}\n"
                               "data: {\"type\":\"ping\"}\n"
                               "data: {\"type\":\"content_block_delta\",\"delta\":{\"text\":\"b\"}}\n")))))

(ert-deftest neomoon-presence-persona-shapes-only-a-resting-wisp-until-it-lapses ()
  (let ((neomoon-presence--persona-active nil) (neomoon-presence--persona-history nil)
        (neomoon-sched--pending (make-hash-table :test #'equal)))
    (cl-letf (((symbol-function 'neomoon-presence-wisp-refresh) #'ignore))
      (neomoon-presence-persona-run "a" (neomoon-presence-recipe-get "busy") 30 "t")
      (should (equal '(1 . (1 . 2)) (neomoon-presence--persona-shape "a" 0 '(1 . 2))))
      (should-not (neomoon-presence--persona-shape "a" 2 '(1 . 2)))
      (should-not (neomoon-presence--persona-shape "b" 0 '(1 . 2)))
      (setf (cdr (cdr (assoc "a" neomoon-presence--persona-active))) (- (float-time) 1))
      (should-not (neomoon-presence--persona-shape "a" 0 '(1 . 2)))
      (neomoon-sched-cancel (list 'neomoon-presence-persona "a")))))

(ert-deftest neomoon-presence-persona-ask-needs-the-service-and-a-budget ()
  (let ((neomoon-presence--persona-calls nil) (neomoon-presence--wisps nil))
    (should-not (neomoon-presence-persona-ask))
    (setq neomoon-presence--persona-calls (make-list 6 (float-time)))
    (should-not (neomoon-presence--persona-budget-ok))))


;;;; Moments

(defmacro neomoon-presence-test--moments-with (&rest body)
  "Run BODY with fresh state, `neomoon-presence-moments-fire' recording its moments."
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (neomoon-presence--moments-seen (make-hash-table :test #'equal)) (neomoon-presence--moments-sub nil)
         (neomoon-reduced-motion nil) fired)
     (cl-letf (((symbol-function 'neomoon-presence-moments-fire) (lambda (name &optional _role) (push name fired))))
       (progn ,@body))))

(defun neomoon-presence-test--moments-session (turns agents)
  (neomoon-state-load "session/a" `((turns . ,turns) (agents . ,agents))))

(ert-deftest neomoon-presence-moments-start-fires-nothing-then-send-and-agent-done-fire ()
  (neomoon-presence-test--moments-with
   (neomoon-presence-test--moments-session '(((state . "done"))) '(((id . "x") (state . "running"))))
   (neomoon-presence-moments-start)
   (neomoon-state-flush)
   (should-not fired)
   (neomoon-presence-test--moments-session '(((state . "done")) ((state . "open"))) '(((id . "x") (state . "done"))))
   (neomoon-state-flush)
   (should (equal (sort (mapcar #'symbol-name fired) #'string<) '("agent-done" "send")))))

(ert-deftest neomoon-presence-moments-landing-and-ci-green-fire-on-growth ()
  (neomoon-presence-test--moments-with
   (neomoon-state-load "queue-done" '(((id . "1"))))
   (neomoon-state-load "trains" '((gates . (((state . "red"))))))
   (neomoon-presence-moments-start)
   (neomoon-state-load "queue-done" '(((id . "1")) ((id . "2"))))
   (neomoon-state-load "trains" '((gates . (((state . "landed"))))))
   (neomoon-state-flush)
   (should (equal (sort (mapcar #'symbol-name fired) #'string<) '("ci-green" "landing")))))

(ert-deftest neomoon-presence-moments-reduced-motion-draws-nothing ()
  (let ((neomoon-reduced-motion t) (neomoon-fx--marks nil))
    (should-not (neomoon-presence-moments-fire 'send))
    (should-not neomoon-fx--marks)))


;;;; Behaviour

;; The renderer is stubbed; each switch goes through `neomoon-settings-set'.

(defmacro neomoon-presence-test--behavior-with (&rest body)
  "Run BODY with fresh state and settings, the renderer stubbed."
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (neomoon-fx--on nil) (neomoon-fx--subs nil) (neomoon-fx--origin nil) (neomoon-fx--refused nil)
         (neomoon-fx--sent (make-hash-table :test #'eq)) (neomoon-fx--marks nil)
         (neomoon-sched--pending (make-hash-table :test #'equal))
         (neomoon-presence--wisps nil) (neomoon-presence--wisp-sub nil) (neomoon-presence--behavior-sub nil)
         (neomoon-presence-vibe nil) (neomoon-reduced-motion nil) (neomoon-presence-whimsy t)
         (neomoon-presence-persona-enabled t) (neomoon-presence-persona-per-hour 6) (neomoon-presence--persona-active nil))
     (cl-letf (((symbol-function 'neomoon-fx-available-p) (lambda () (null neomoon-fx--refused)))
               ((symbol-function 'neomacs-frame-shader) (lambda (&rest _) (float-time)))
               ((symbol-function 'neomacs-frame-shader-set-uniform) #'ignore))
       (unwind-protect (progn (neomoon-presence-behavior-start) ,@body)
         (when neomoon-presence--behavior-sub (neomoon-unsubscribe neomoon-presence--behavior-sub))
         (remove-hook 'window-size-change-functions #'neomoon-presence--behavior-vibe-resize)))))

(ert-deftest neomoon-presence-behavior-vibe-switches-the-layer-and-is-kept ()
  (neomoon-presence-test--behavior-with
   (neomoon-presence-behavior-vibe)
   (should neomoon-presence-vibe)
   (should (memq 'vibe neomoon-fx--on))
   (should (eq (alist-get 'neomoon-presence-vibe (neomoon-get "ui/settings")) t))
   (neomoon-presence-behavior-vibe)
   (should-not (memq 'vibe neomoon-fx--on))))

(ert-deftest neomoon-presence-behavior-vibe-layer-is-idle-when-off ()
  (neomoon-presence-test--behavior-with
   (should (eq (neomoon-presence--behavior-vibe-uniforms) :idle))
   (setq neomoon-presence-vibe t)
   (should (assq 'va (neomoon-presence--behavior-vibe-uniforms)))))

(ert-deftest neomoon-presence-behavior-whimsy-off-stops-recipes ()
  (neomoon-presence-test--behavior-with
   (setq neomoon-presence--persona-active `(("a" (:name "busy" :mood 1) . ,(+ (float-time) 60))))
   (should (neomoon-presence--persona-shape "a" 0 '(1 . 1)))
   (neomoon-presence-behavior-whimsy)
   (should-not neomoon-presence-whimsy)
   (should-not (neomoon-presence--persona-shape "a" 0 '(1 . 1)))))

(ert-deftest neomoon-presence-behavior-reduced-motion-flips-the-one-switch ()
  (neomoon-presence-test--behavior-with
   (neomoon-presence-behavior-reduced-motion)
   (should neomoon-reduced-motion)
   (should (eq (alist-get 'neomoon-reduced-motion (neomoon-get "ui/settings")) t))))

(ert-deftest neomoon-presence-behavior-agent-and-rate ()
  (neomoon-presence-test--behavior-with
   (neomoon-presence-behavior-agent)
   (should-not neomoon-presence-persona-enabled)
   (neomoon-presence-behavior-rate 0.2)
   (should (= neomoon-presence-persona-per-hour 1))))

(ert-deftest neomoon-presence-behavior-calm-drops-every-recipe ()
  (neomoon-presence-test--behavior-with
   (setq neomoon-presence--persona-active '(("a" (:name "busy" :mood 1) . 1e12)))
   (neomoon-presence-behavior-calm)
   (should-not neomoon-presence--persona-active)))

(ert-deftest neomoon-presence-behavior-wisps-toggles-the-mode ()
  (neomoon-presence-test--behavior-with
   (let ((was neomoon-presence-wisp-mode))
     (unwind-protect
         (progn (neomoon-presence-behavior-wisps) (should (eq neomoon-presence-wisp-mode (not was))))
       (neomoon-presence-wisp-mode (if was 1 -1))))))

(ert-deftest neomoon-presence-behavior-is-under-the-toggle-menu ()
  (should (transient-get-suffix 'neomoon-preset-toggle-menu "v")))


(ert-deftest neomoon-presence-wisp-a-subagent-packs-its-parent-and-size-exactly ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-agents "running")
   (neomoon-presence-wisp-start)
   (let* ((kid (neomoon-presence--wisp-find "a/x0")) (mum (neomoon-presence--wisp-find "a"))
          (w (truncate (neomoon-presence--wisp-pack kid))))
     (should (equal "a" (plist-get kid :parent)))
     (should (= (plist-get mum :slot) (1- (/ (% w 2097152) 262144))))
     (should (= 2 (/ (% w 262144) 32768)))     ; mood 1, plus one
     (should (= 1 (% (/ w 2097152) 2)))        ; small
     (should (= 0 (% (/ (truncate (neomoon-presence--wisp-pack mum)) 2097152) 2)))
     (should (< w (expt 2 24)))
     (let ((neomoon-presence-wisp-family nil))
       (should (= 0 (/ (% (truncate (neomoon-presence--wisp-pack kid)) 2097152) 262144)))))))

(ert-deftest neomoon-presence-glow-caps-lines-and-falls-back-to-the-flash ()
  (with-temp-buffer
    (insert (mapconcat #'number-to-string (number-sequence 1 200) "\n"))
    (let (box)
      (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) 'win))
                ((symbol-function 'window-start) (lambda (&rest _) 1))
                ((symbol-function 'window-end) (lambda (&rest _) (point-max)))
                ((symbol-function 'neomoon-fx--box) (lambda (_w b e _k) (setq box (cons b e)))))
        (neomoon-presence--glow-rect (current-buffer) (cons 1 (point-max)))
        (should (= 60 (1- (line-number-at-pos (cdr box)))))))
    (let ((neomoon-reduced-motion t))
      (should-not (neomoon-presence--glow "manager" (current-buffer) '(1 . 5))))))

(ert-deftest neomoon-presence-edit-region-strips-prefix-and-suffix ()
  (should-not (neomoon-presence-edit-region "abc" "abc"))
  (should (equal '(3 . 5) (neomoon-presence-edit-region "abcdef" "abXYcdef")))
  (should (equal '(2 . 2) (neomoon-presence-edit-region "abc" "ac")))
  (should (equal '(4 . 6) (neomoon-presence-edit-region "abc" "abcde"))))

(ert-deftest neomoon-presence-edit-writer-is-the-newest-edit-of-the-file ()
  (neomoon-presence-test--wisp-with
   (let ((blk (lambda (id tool file &optional agent)
                `((id . ,id) (type . "tool_use") (tool . ,tool) (turn . "t") (agent . ,agent)
                  (input (file_path . ,file))))))
     (neomoon-state-load "session/a" `((session (state . "running")) (turns ((id . "t") (started . 100)))
                                       (blocks ,(funcall blk "1" "Edit" "/x") ,(funcall blk "2" "Write" "/y" "g7"))))
     (neomoon-state-load "session/b" `((session (state . "running")) (turns ((id . "t") (started . 200)))
                                       (blocks ,(funcall blk "3" "Read" "/x") ,(funcall blk "4" "Edit" "/y"))))
     (should (equal "a" (neomoon-presence-edit-writer "/x")))
     (should (equal "b" (neomoon-presence-edit-writer "/y")))
     (neomoon-state-load "session/b" `((session (state . "running")) (turns ((id . "t") (started . 50)))
                                       (blocks ,(funcall blk "4" "Edit" "/y"))))
     (should (equal "a/g7" (neomoon-presence-edit-writer "/y")))
     (should-not (neomoon-presence-edit-writer "/z")))))

(ert-deftest neomoon-presence-wisp-trail-keeps-an-asking-wisp-within-the-maximum-of-the-cursor ()
  (should (equal '(10 . 10) (neomoon-presence--wisp-trail '(10 . 10) '(0 . 0) 72)))
  (should (equal '(72 . 0) (neomoon-presence--wisp-trail '(500 . 0) '(0 . 0) 72)))
  (should (equal '(130 . 140) (neomoon-presence--wisp-trail '(130 . 340) '(130 . 68) 72))))

(ert-deftest neomoon-presence-wisp-a-left-click-on-an-asking-wisp-shows-its-transcript ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "a" "waiting")
   (neomoon-presence-wisp-start)
   (let* (shown (w (neomoon-presence--wisp-find "a")) (to (plist-get w :to)))
     (cl-letf (((symbol-function 'neomoon-preset-role-show) (lambda (role) (push role shown)))
               ((symbol-function 'mouse-pixel-position) (lambda () (cons nil to))))
       (neomoon-presence-wisp-open)
       (should (equal shown '("a")))
       (plist-put w :mood 1)
       (neomoon-presence-wisp-open)
       (should (equal shown '("a")))))))

(ert-deftest neomoon-presence-wisp-a-retarget-starts-the-spring-where-the-wisp-is-drawn ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "a" "running")
   (neomoon-presence-wisp-start)
   (let* ((w (neomoon-presence--wisp-find "a")) (now (float-time)))
     (plist-put w :from '(100 . 100)) (plist-put w :to '(700 . 300)) (plist-put w :hop (- now 0.2)) (plist-put w :roam nil)
     (let* ((tn (neomoon-fx-time now)) (mid (neomoon-presence--wisp-pos "a" '(100 . 100) '(700 . 300) 1 nil (- tn 0.2) tn))
            (from (neomoon-presence--wisp-hop-from w 2))
            (after (neomoon-presence--wisp-pos "a" from '(50 . 50) 2 nil tn tn)))
       (should (< (abs (- (car mid) (car after))) 2.5))
       (should (< (abs (- (cdr mid) (cdr after))) 2.5))
       (should (> (car from) 100))))))

(ert-deftest neomoon-presence-wisp-a-shader-clock-restart-keeps-the-wisp-where-it-is-drawn ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "a" "running")
   (neomoon-presence-wisp-start)
   (let* ((w (neomoon-presence--wisp-find "a")) (neomoon-fx--origin (- (float-time) 500.0))
          (at (progn (neomoon-presence--wisp-rebase 'before) (cdar neomoon-presence--wisp-drawn))))
     (setq neomoon-fx--origin (float-time))
     (neomoon-presence--wisp-rebase 'after)
     (let ((now (neomoon-presence--wisp-drawn-at w)))
       (should (< (abs (- (car now) (car at))) 2.5))
       (should (< (abs (- (cdr now) (cdr at))) 2.5))))))

(ert-deftest neomoon-presence-wisp-a-fading-wisp-wanted-again-is-kept-and-retargeted ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "a" "running")
   (neomoon-presence-wisp-start)
   (let ((w (neomoon-presence--wisp-find "a")))
     (plist-put w :fade (float-time))
     (neomoon-presence--wisp-sync)
     (should (eq w (neomoon-presence--wisp-find "a")))
     (should-not (plist-get w :fade)))))

(ert-deftest neomoon-presence-wisp-right-click-is-the-wisps-everywhere ()
  ;; the tab bar, borders and mode lines open no menu: right-click grabs a wisp or does nothing
  (dolist (area '(tab-bar mode-line vertical-line header-line right-divider nil))
    (let ((press (vconcat (and area (list area)) '(down-mouse-3)))
          (click (vconcat (and area (list area)) '(mouse-3))))
      (should (eq #'neomoon-presence-wisp-right (lookup-key neomoon-presence-wisp-mode-map press)))
      (should (eq #'ignore (lookup-key neomoon-presence-wisp-mode-map click)))))
  (cl-letf (((symbol-function 'neomoon-presence--wisp-under-pointer) #'ignore)
            ((symbol-function 'neomoon-presence-wisp-grab) (lambda (_) (error "grabbed"))))
    (should-not (neomoon-presence-wisp-right nil))))

(ert-deftest neomoon-presence-wisp-at-home-roams ()
  ;; a resting wisp is at home and roams: the bit tells the shader, the twin wanders too
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "a" "idle")
   (neomoon-presence-wisp-start)
   (let ((w (neomoon-presence--wisp-find "a")))
     (should (plist-get w :roam))
     (should (>= (neomoon-presence--wisp-pack w) 8388608.0))
     (should-not (equal (neomoon-presence--wisp-bob 0 1.0 50.0 0.0 t) (neomoon-presence--wisp-bob 0 1.0 50.0 0.0))))))

(ert-deftest neomoon-presence-wisp-pos-follows-the-shader-flight ()
  ;; mood 5 has no drift: the flight alone, as the WGSL `at' draws it
  (should (equal '(100.0 . 100.0) (neomoon-presence--wisp-pos "a" '(100 . 100) '(700 . 300) 5 nil 10.0 9.0)))
  (let ((p (neomoon-presence--wisp-pos "a" '(100 . 100) '(700 . 300) 5 nil 10.0 40.0)))
    (should (< (abs (- (car p) 700)) 0.01)) (should (< (abs (- (cdr p) 300)) 0.01)))
  ;; it never passes its target along the way (no overshoot)
  (dolist (now '(10.5 11.0 12.0 13.0 15.0))
    (let ((p (neomoon-presence--wisp-pos "a" '(100 . 100) '(700 . 300) 5 nil 10.0 now)))
      (should (< (/ (+ (* 600 (- (car p) 100)) (* 200 (- (cdr p) 100))) 400000.0) 1.0))))
  ;; an amble is halfway along its way at half its 2.4 s, wherever its arc takes it aside
  (let ((p (neomoon-presence--wisp-pos "a" '(100 . 100) '(700 . 300) 5 t 10.0 11.2)))
    (should (< (abs (- (/ (+ (* 600 (- (car p) 100)) (* 200 (- (cdr p) 100))) 400000.0) 0.5)) 0.001)))
  (should (equal '(0.0 . 0.0) (neomoon-presence--wisp-bob 5 1.0 5.0 0.0)))
  (should (= 0.0 (cdr (neomoon-presence--wisp-bob 2 0.0 0.0 0.0)))))

(ert-deftest neomoon-presence-wisp-a-click-finds-the-wisp-where-it-is-drawn ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "a" "running")
   (neomoon-presence-wisp-start)
   (let* ((w (neomoon-presence--wisp-find "a")) (at (neomoon-presence--wisp-drawn-at w)))
     (plist-put w :from '(0 . 0)) (plist-put w :to '(900 . 900)) (plist-put w :hop (float-time))
     (should-not (neomoon-presence--wisp-at 900 900))
     (setq at (neomoon-presence--wisp-drawn-at w))
     (should (eq w (neomoon-presence--wisp-at (round (car at)) (round (cdr at))))))))


;;;; Work targets

(defun neomoon-presence-test--work-agent (prompt)
  "Load session \"a\" with a running subagent x0 whose brief is PROMPT."
  (neomoon-state-load "session/a" `((session (state . "running")) (permissions)
                                    (blocks ((id . "p1") (type . "tool_use") (tool . "Agent") (input (prompt . ,prompt))))
                                    (agents ((id . "x0") (state . "running") (parent_block . "p1"))))))

(ert-deftest neomoon-presence-work-spot-is-beside-the-line-at-the-edge-or-nil ()
  (with-temp-buffer
    (insert "one\ntwo\n")
    (should-not (neomoon-presence--work-spot (cons (current-buffer) 1)))
    (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) 'win))
              ((symbol-function 'window-inside-pixel-edges) (lambda (_) '(10 20 410 320)))
              ((symbol-function 'window-start) (lambda (_) 5))
              ((symbol-function 'posn-at-point) (lambda (pos _) (and (>= pos 5) '(nil nil (30 . 40))))))
      (should (equal '(54 . 68) (neomoon-presence--work-spot (cons (current-buffer) 6))))
      (should (equal '(24 . 28) (neomoon-presence--work-spot (cons (current-buffer) 1)))))
    (cl-letf (((symbol-function 'neomoon-fx-node-rect) (lambda (_b key _w) (and (equal key "n") '(100 200 16 16)))))
      (should (equal '(130 . 208) (neomoon-presence--work-spot (list (current-buffer) "n"))))
      (should-not (neomoon-presence--work-spot (list (current-buffer) "m"))))))

(ert-deftest neomoon-presence-work-a-subagent-wisp-goes-to-the-target-its-brief-names ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--work-agent "fix it\nerror: abcd1234")
   (let ((neomoon-presence-work-functions
          (list (lambda (id prompt sig) (and (equal id "a/x0") (equal sig "abcd1234") (string-match-p "fix it" prompt)
                                             (cons (current-buffer) 1))))))
     (cl-letf (((symbol-function 'neomoon-presence--work-spot) (lambda (_) '(400 . 300))))
       (neomoon-presence-wisp-start)
       (should (equal '(400 . 300) (plist-get (neomoon-presence--wisp-find "a/x0") :to)))
       (should-not (equal '(400 . 300) (plist-get (neomoon-presence--wisp-find "a") :to)))))))

(ert-deftest neomoon-presence-work-a-target-that-is-not-shown-leaves-the-wisp-at-its-row ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--work-agent "error: abcd1234")
   (let ((neomoon-presence-work-functions (list (lambda (&rest _) (cons (current-buffer) 1)))))
     (neomoon-presence-wisp-start)
     (should (equal (plist-get (neomoon-presence--wisp-find "a") :to) (plist-get (neomoon-presence--wisp-find "a/x0") :to))))))

(ert-deftest neomoon-presence-work-the-error-line-of-a-brief-is-its-signature ()
  (should (equal "abcd1234" (neomoon-presence--work-sig "fix\nerror: abcd1234\nmore")))
  (should-not (neomoon-presence--work-sig "error: abcd12"))
  (should-not (neomoon-presence--work-sig "see error: abcd1234"))
  (should-not (neomoon-presence--work-sig nil)))

(ert-deftest neomoon-presence-work-a-linked-wisp-sits-beside-the-warning-and-without-a-window-at-its-row ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--work-agent "error: abcd1234")
   (let ((neomoon-presence-work-functions '(neomoon-health--warning-work)) (buf (get-buffer-create "*Warnings*")))
     (unwind-protect
         (progn
           (with-current-buffer buf
             (let ((inhibit-read-only t))
               (insert (propertize "bad thing\n" 'neomoon-health-warning (cons "abcd1234" 1.0)))))
           (neomoon-presence-wisp-start)
           (should (equal (plist-get (neomoon-presence--wisp-find "a") :to) (plist-get (neomoon-presence--wisp-find "a/x0") :to)))
           (cl-letf (((symbol-function 'neomoon-presence--work-spot) (lambda (_) '(400 . 300))))
             (neomoon-presence--wisp-sync)
             (should (equal '(400 . 300) (plist-get (neomoon-presence--wisp-find "a/x0") :to)))))
       (kill-buffer buf)))))

(ert-deftest neomoon-presence-work-the-wisp-spins-at-its-line-and-lifts-when-the-warning-is-cleared ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--work-agent "error: abcd1234")
   (let* ((there t) (key '(neomoon-presence-work "a/x0"))
          (neomoon-presence-work-functions (list (lambda (&rest _) (and there (cons (current-buffer) 1))))))
     (cl-letf (((symbol-function 'neomoon-presence--work-spot) (lambda (_) '(400 . 300)))
               ((symbol-function 'neomoon-presence--work-rect) (lambda (_) '(390 290 16 16))))
       (neomoon-presence-wisp-start)
       (should (eq 'spin (plist-get (alist-get key neomoon-fx--marks nil nil #'equal) :kind)))
       (let ((w (neomoon-presence--wisp-find "a/x0")))
         (plist-put w :hop (- (float-time) 5))
         (neomoon-presence--work-cleared "ffffffff")
         (should (alist-get key neomoon-fx--marks nil nil #'equal))
         (setq there nil)
         (neomoon-presence--work-cleared "abcd1234")
         (should-not (alist-get key neomoon-fx--marks nil nil #'equal))
         ;; it is still travelling back: the lift waits for it (once)
         (should (gethash '(neomoon-presence-react "a/x0" lift) neomoon-sched--pending)))))))

(defun neomoon-presence-test--run (name)
  "Run the queued job NAME now."
  (let ((timer (gethash name neomoon-sched--pending)))
    (should timer)
    (cancel-timer timer)
    (apply (timer--function timer) (timer--args timer))))

(ert-deftest neomoon-presence-ink-follows-the-end-of-a-streamed-reply-four-times-a-second-at-most ()
  (neomoon-presence-test--wisp-with
   (let ((end '(131 . 50)) (neomoon-presence--ink-at nil) (neomoon-reduced-motion nil) (neomoon-presence-ink t)
         (key '(neomoon-presence-ink "a")))
     (cl-letf (((symbol-function 'neomoon-presence--wisp-row) (lambda (_role _block &optional where) (and (eq where 'end) end)))
               ((symbol-function 'frame-char-height) (lambda (&rest _) 16)))
       (neomoon-presence-wisp-start)
       (cl-flet ((write (state &optional session)
                   (neomoon-state-load "session/a" `((session (state . ,(or session "running"))) (permissions) (stream (block . ""))
                                                     (blocks ((id . "t2") (type . "text") (state . ,state) (text . "")))))
                   (neomoon-state-flush))
                 (mark () (alist-get key neomoon-fx--marks nil nil #'equal)))
         ;; a change arms the one job; the light comes when it runs, after the transcript drew
         (write "open")
         (should-not (mark))
         (neomoon-state-apply "session/a" 'append '("blocks" "0" "text") "more")
         (neomoon-state-flush)
         (should (= 1 (cl-count key (hash-table-keys neomoon-sched--pending) :test #'equal)))
         (neomoon-presence-test--run key)
         (should (eq 'ink (plist-get (mark) :kind)))
         ;; the rect ends at the wisp's place, seven lines' height wide and one line high
         (should (equal '(5 42 112 16) (plist-get (mark) :rect)))
         (should-not (gethash key neomoon-sched--pending)) ; nothing re-arms itself
         (let ((start (plist-get (mark) :start)))
           ;; the reply did not grow: the same light
           (plist-put (mark) :start (- start 5))
           (neomoon-presence--ink "a")
           (should (= (- start 5) (plist-get (mark) :start)))
           ;; it grew, by a `stream' path too: light again, where it ends now
           (setq end '(150 . 50))
           (neomoon-state-apply "session/a" 'set '("stream" "block") "t2")
           (neomoon-state-flush)
           (neomoon-presence-test--run key)
           (should (> (plist-get (mark) :start) (- start 1)))
           (should (equal '(24 42 112 16) (plist-get (mark) :rect))))
         (write "closed")
         (neomoon-presence-test--run key)
         (should-not neomoon-presence--ink-at)
         ;; a session at rest, the switch off or reduced motion arm nothing
         (write "closed" "idle")
         (let ((neomoon-presence-ink nil)) (write "open") (should-not (neomoon-presence--ink "a")))
         (let ((neomoon-reduced-motion t)) (write "open") (should-not (neomoon-presence--ink "a")))
         (should-not (gethash key neomoon-sched--pending)))))))

(ert-deftest neomoon-presence-motes-a-deletion-is-nibbled-and-new-text-spills-at-the-held-wisp ()
  (neomoon-presence-test--wisp-with
   (with-temp-buffer
     (let ((neomoon-presence--edit-held nil) (neomoon-presence--edit-marks nil) (neomoon-reduced-motion nil)
           (buffer-file-name "/x") (buf (current-buffer)))
       (cl-letf (((symbol-function 'neomoon-presence-edit-writer) (lambda (_) "a"))
                 ((symbol-function 'neomoon-presence--work-spot) (lambda (_) '(100 . 60)))
                 ((symbol-function 'neomoon-presence--glow-rect) (lambda (&rest _) '(0 50 400 16))))
         (cl-flet ((revert (old new)
                     (setq neomoon-fx--marks nil)
                     (erase-buffer) (insert new)
                     (setq neomoon-presence--edit-snapshot (cons buf old))
                     (neomoon-presence--edit-after-revert)
                     (cl-loop for (key) in neomoon-fx--marks when (eq (car key) 'neomoon-presence-motes) collect (cadr key))))
           (should (equal '(nibble) (revert "one\ntwo\nthree\n" "one\nthree\n")))
           (let ((m (alist-get '(neomoon-presence-motes nibble "a") neomoon-fx--marks nil nil #'equal)))
             ;; the wisp hangs off the edit on its line: the motes go to it there
             (should (equal '(0 14 400 52) (plist-get m :rect)))
             (should (= (+ 126 (* 4096 38)) (plist-get m :strength)))
             (should (= 1 (round (- (plist-get m :end) (plist-get m :start))))))
           (should (equal '(spill) (revert "one\nthree\n" "one\nNEW\nthree\n")))
           (should (equal '(nibble spill) (sort (revert "one\ntwo\n" "one\nTWO\n") #'string<)))
           (let ((neomoon-presence-nibble-spill nil)) (should-not (revert "one\ntwo\n" "one\n")))
           (let ((neomoon-reduced-motion t)) (should-not (revert "one\n" "one\ntwo\n")))))))))

(ert-deftest neomoon-presence-edit-a-held-wisp-hangs-off-its-edit-on-a-fishing-line ()
  (neomoon-presence-test--wisp-with
   (with-temp-buffer
     (insert "one\ntwo\n")
     (let ((neomoon-presence--edit-held nil) (neomoon-presence--edit-marks nil) (neomoon-reduced-motion nil))
       (neomoon-presence-test--react-blocks '((type . "user") (id . "u1")))
       (add-hook 'neomoon-presence-wisp-shape-functions #'neomoon-presence--edit-shape)
       (unwind-protect
           (cl-letf (((symbol-function 'neomoon-presence--work-spot) (lambda (_) '(100 . 60))))
             (neomoon-presence-wisp-start)
             (cl-flet ((line () (alist-get (intern (format "wc%d" (plist-get (neomoon-presence--wisp-find "a") :slot)))
                                           neomoon-presence-test--wisp-uniforms)))
               (should (equal [0 0 0 0] (line)))
               (neomoon-presence--edit-arrive "a" 5)
               (should (equal '(126 . 38) (plist-get (neomoon-presence--wisp-find "a") :to)))
               (should (equal [86 60 1 0] (line)))
               (neomoon-presence--edit-release "a")
               (should (equal [0 0 0 0] (line)))
               (let ((neomoon-presence-fishing-line nil))
                 (neomoon-presence--edit-arrive "a" 5)
                 (should (equal '(100 . 60) (plist-get (neomoon-presence--wisp-find "a") :to)))
                 (should (equal [0 0 0 0] (line))))))
         (remove-hook 'neomoon-presence-wisp-shape-functions #'neomoon-presence--edit-shape))))))

(ert-deftest neomoon-presence-way-a-wisp-near-point-backs-off-while-the-user-types-and-comes-back ()
  (neomoon-presence-test--wisp-with
   (with-temp-buffer
     (let ((neomoon-presence--way nil) (neomoon-reduced-motion nil) (drawn '(70 . 50)))
       (neomoon-presence-test--wisp-session "a" "idle")
       (cl-letf (((symbol-function 'pos-visible-in-window-p) (lambda (&rest _) '(50 50)))
                 ((symbol-function 'window-inside-pixel-edges) (lambda (&rest _) '(0 0 800 600)))
                 ((symbol-function 'frame-pixel-width) (lambda (&rest _) 800))
                 ((symbol-function 'frame-pixel-height) (lambda (&rest _) 600))
                 ((symbol-function 'neomoon-presence--wisp-drawn-at) (lambda (_) drawn)))
         (neomoon-presence-wisp-start)
         (should (memq #'neomoon-presence--way-after post-command-hook))
         (let ((home (plist-get (neomoon-presence--wisp-find "a") :to)))
           ;; a command that changes no text moves nobody, nor one with no note of its own (a
           ;; transcript runs no `pre-command-hook'): text that streams in is not typing
           (insert "s") (neomoon-presence--way-after)
           (neomoon-presence--way-before)
           (with-temp-buffer (insert "other") (neomoon-presence--way-after))
           (insert "t") (neomoon-presence--way-after)
           (should-not neomoon-presence--way)
           (neomoon-presence--way-before) (neomoon-presence--way-after)
           (should-not neomoon-presence--way)
           (neomoon-presence--way-before) (insert "x") (neomoon-presence--way-after)
           (should (equal '(180 . 50) (plist-get (neomoon-presence--wisp-find "a") :to)))
           (should (gethash 'neomoon-presence-way neomoon-sched--pending))
           ;; a wisp far from point stays; the one that made way stays away
           (setq drawn '(400 . 300))
           (neomoon-presence--way-before) (insert "y") (neomoon-presence--way-after)
           (should (equal '(180 . 50) (plist-get (neomoon-presence--wisp-find "a") :to)))
           (neomoon-presence--way-back)
           (should (equal home (plist-get (neomoon-presence--wisp-find "a") :to)))
           (let ((neomoon-presence-make-way nil))
             (setq drawn '(70 . 50))
             (neomoon-presence--way-before) (insert "z") (neomoon-presence--way-after)
             (should-not neomoon-presence--way))))))))

(ert-deftest neomoon-presence-wisp-switches-reach-the-shader-in-one-uniform-and-the-lisp-twin ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-reduced-motion nil) (neomoon-presence-roam t) (neomoon-presence-edge-excursion t)
         (neomoon-presence-lantern t) (neomoon-presence-lantern-strength 0.55) (neomoon-presence-lens t)
         (neomoon-presence-flight-speed 1.0))
     (neomoon-presence-test--wisp-session "a" "idle")
     (neomoon-presence-wisp-start)
     (cl-flet ((wk () (alist-get 'wk neomoon-presence-test--wisp-uniforms)))
       (should (equal [1 0.55 1.0 1] (wk)))
       (should (plist-get (neomoon-presence--wisp-find "a") :roam))
       ;; a switch flipped: the next sync tells the shader, and a wisp at home stops roaming
       (setq neomoon-presence-roam nil neomoon-presence-lantern nil neomoon-presence-lens nil
             neomoon-presence-edge-excursion nil neomoon-presence-flight-speed 2.0)
       (neomoon-presence-wisp-refresh)
       (should (equal [0 0 2.0 0] (wk)))
       (should-not (plist-get (neomoon-presence--wisp-find "a") :roam))
       (should (= 0 (/ (truncate (neomoon-presence--wisp-pack (neomoon-presence--wisp-find "a"))) 8388608))))
     ;; the twin: a faster flight is further along, and without the excursion the roam is smaller
     (let ((slow (let ((neomoon-presence-flight-speed 1.0)) (neomoon-presence--wisp-pos "a" '(0 . 0) '(1000 . 0) 5 nil 0.0 0.5)))
           (fast (let ((neomoon-presence-flight-speed 2.0)) (neomoon-presence--wisp-pos "a" '(0 . 0) '(1000 . 0) 5 nil 0.0 0.5))))
       (should (> (car fast) (car slow))))
     (cl-letf (((symbol-function 'frame-pixel-width) (lambda (&rest _) 1000))
               ((symbol-function 'frame-pixel-height) (lambda (&rest _) 500)))
       (let ((out (let ((neomoon-presence-edge-excursion t)) (neomoon-presence--wisp-bob 5 1.0 30.0 0.0 t)))
             (in (let ((neomoon-presence-edge-excursion nil)) (neomoon-presence--wisp-bob 5 1.0 30.0 0.0 t))))
         (should (equal out in)))         ; a paused wisp is still
       (let ((out (let ((neomoon-presence-edge-excursion t)) (neomoon-presence--wisp-bob 3 1.0 30.0 30.0 t)))
             (rest (neomoon-presence--wisp-bob 3 1.0 30.0 30.0 nil))
             (in (let ((neomoon-presence-edge-excursion nil)) (neomoon-presence--wisp-bob 3 1.0 30.0 30.0 t))))
         (should (< (abs (- (* 0.8 (- (car out) (car rest))) (- (car in) (car rest)))) 1e-6)))))))


;;;; Reading

(defmacro neomoon-presence-test--read-with (&rest body)
  "Run BODY in a buffer of 200 lines visiting /r, lines 11 to 30 in a window.
Session \"a\" runs and its wisp is out; the text's rect is (0 Y 800 H) of
16 px lines."
  `(neomoon-presence-test--wisp-with
    (with-temp-buffer
      (insert (mapconcat #'number-to-string (number-sequence 1 200) "\n"))
      (let* ((buf (current-buffer)) (neomoon-presence--read-held nil) (neomoon-reduced-motion nil)
             (top (progn (goto-char (point-min)) (forward-line 10) (point)))
             (bot (progn (forward-line 20) (point))))
        (cl-letf (((symbol-function 'get-file-buffer) (lambda (f) (and (equal f "/r") buf)))
                  ((symbol-function 'get-buffer-window) (lambda (b &rest _) (and (eq b buf) 'win)))
                  ((symbol-function 'window-start) (lambda (&rest _) top))
                  ((symbol-function 'window-end) (lambda (&rest _) bot))
                  ((symbol-function 'neomoon-fx--box)
                   (lambda (_w b e _k) (list 0 (* 16 (- (line-number-at-pos b) 11)) 800 (* 16 (count-lines b e))))))
          (neomoon-presence-test--react-blocks '((type . "user") (id . "u1")))
          (neomoon-presence-wisp-start)
          ,@body)))))

(defun neomoon-presence-test--read (id &rest input)
  "Session \"a\" calls Read, block ID, with INPUT (a plist of its fields)."
  (neomoon-presence-test--react-blocks
   `((type . "tool_use") (id . ,id) (tool . "Read")
     (input . ,(cl-loop for (k v) on input by #'cddr collect (cons k v))))))

(ert-deftest neomoon-presence-read-a-read-of-a-shown-file-holds-the-wisp-on-its-lines-under-a-band ()
  (neomoon-presence-test--read-with
   (neomoon-presence-test--read "t1" 'file_path "/r" 'offset 21 'limit 5)
   (let ((h (assoc "a" neomoon-presence--read-held))
         (m (alist-get '(neomoon-presence-read "a") neomoon-fx--marks nil nil #'equal)))
     (should (= 5 (nth 3 h)))
     (should (= 1.5 (nth 5 h)))
     (should (eq 'read (plist-get m :kind)))
     (should (equal '(0 160 800 80) (plist-get m :rect)))
     (should (= 5 (floor (plist-get m :strength))))
     (should (< 0.0 (- (plist-get m :strength) 5) 1.0))
     ;; the wisp is beside the band, between the first and the last line read
     (let ((to (plist-get (neomoon-presence--wisp-find "a") :to)))
       (should (= 14 (car to)))
       (should (<= 168 (cdr to) 232)))
     (should (gethash '(neomoon-presence-read "a") neomoon-sched--pending))
     ;; its time is up: the step lets it go
     (setf (nth 4 h) (- (float-time) 2))
     (neomoon-presence--read-step "a")
     (should-not neomoon-presence--read-held)
     (should-not (gethash '(neomoon-presence-read "a") neomoon-sched--pending))
     (should-not (alist-get '(neomoon-presence-read "a") neomoon-fx--marks nil nil #'equal))
     (should-not (neomoon-presence--read-shape "a" 1 nil)))))

(ert-deftest neomoon-presence-read-the-whole-file-is-the-lines-in-the-window-at-the-reading-pace ()
  (neomoon-presence-test--read-with
   (neomoon-presence-test--read "t1" 'file_path "/r")
   (let ((h (assoc "a" neomoon-presence--read-held)))
     (should (= 20 (nth 3 h)))
     (should (= (/ 20 neomoon-presence--read-pace) (nth 5 h))))))

(ert-deftest neomoon-presence-read-a-new-read-replaces-the-old-and-one-out-of-sight-ends-it ()
  (neomoon-presence-test--read-with
   (neomoon-presence-test--read "t1" 'file_path "/r" 'offset 12 'limit 3)
   (neomoon-presence-test--read "t2" 'file_path "/r" 'offset 25 'limit 2)
   (should (= 1 (length neomoon-presence--read-held)))
   (should (= 2 (nth 3 (car neomoon-presence--read-held))))
   (should (= 1 (length neomoon-fx--marks)))
   ;; lines no window shows, then a file no buffer visits
   (neomoon-presence-test--read "t3" 'file_path "/r" 'offset 100 'limit 5)
   (should-not neomoon-presence--read-held)
   (should-not neomoon-fx--marks)
   (neomoon-presence-test--read "t4" 'file_path "/r" 'offset 12)
   (should neomoon-presence--read-held)
   (neomoon-presence-test--read "t5" 'file_path "/elsewhere")
   (should-not neomoon-presence--read-held)))

(ert-deftest neomoon-presence-read-nothing-with-reduced-motion-switched-off-or-for-another-tool ()
  (neomoon-presence-test--read-with
   (neomoon-presence-test--react-blocks '((type . "tool_use") (id . "t0") (tool . "Grep") (input (file_path . "/r"))))
   (should-not neomoon-presence--read-held)
   (let ((neomoon-presence-reading-band nil)) (neomoon-presence-test--read "t1" 'file_path "/r"))
   (should-not neomoon-presence--read-held)
   (let ((neomoon-reduced-motion t)) (neomoon-presence-test--read "t2" 'file_path "/r"))
   (should-not neomoon-presence--read-held)
   (should-not neomoon-fx--marks)))

(ert-deftest neomoon-presence-read-a-subagents-read-moves-its-own-wisp ()
  (neomoon-presence-test--read-with
   (neomoon-state-load "session/a" '((session (state . "running")) (turns) (permissions)
                                     (blocks ((id . "p1") (type . "tool_use") (tool . "Agent") (input (prompt . "x")))
                                             ((id . "t1") (type . "tool_use") (tool . "Read") (agent . "x0")
                                              (input (file_path . "/r") (offset . 11) (limit . 4))))
                                     (agents ((id . "x0") (state . "running") (parent_block . "p1")))))
   (neomoon-state-flush)
   (should (equal '("a/x0") (mapcar #'car neomoon-presence--read-held)))
   (should (= 14 (car (plist-get (neomoon-presence--wisp-find "a/x0") :to))))
   (should-not (= 14 (car (plist-get (neomoon-presence--wisp-find "a") :to))))))

;; A call no file buffer plays, over its row of the transcript.

(defmacro neomoon-presence-test--row-with (&rest body)
  "Run BODY as `neomoon-presence-test--read-with', the transcript of \"a\" open.
Its rows whose key starts with t are on screen, each (0 96 800 16); the
first line of each ends in the square (300 96 16 16)."
  `(neomoon-presence-test--read-with
    (let ((tr (get-buffer-create "*nm:transcript a*")) (neomoon-presence-reading-band t)
          (neomoon-presence-nibble-spill t) (neomoon-presence-fishing-line t))
      (unwind-protect
          (cl-letf (((symbol-function 'neomoon-fx-node-rect)
                     (lambda (_buf key where)
                       (and (string-prefix-p "t" key) (if (eq where 'node) '(0 96 800 16) '(300 96 16 16))))))
            ,@body)
        (kill-buffer tr)))))

(defun neomoon-presence-test--tool (id tool &rest input)
  "Session \"a\" calls TOOL, block ID, with INPUT (a plist of its fields)."
  (neomoon-presence-test--react-blocks
   `((type . "tool_use") (id . ,id) (tool . ,tool) (input . ,(cl-loop for (k v) on input by #'cddr collect (cons k v))))))

(defun neomoon-presence-test--mark (&rest key) (alist-get key neomoon-fx--marks nil nil #'equal))

(ert-deftest neomoon-presence-row-a-read-no-file-shows-plays-the-band-over-its-row-of-the-transcript ()
  (neomoon-presence-test--row-with
   (let ((job '(neomoon-presence-row "a")))
     ;; a call the stream opened has no input yet: nothing
     (neomoon-presence-test--tool "t0" "Grep")
     (should-not (gethash job neomoon-sched--pending))
     ;; its input came: the row plays once the transcript drew it
     (neomoon-presence-test--tool "t0" "Grep" 'pattern "x")
     (should-not neomoon-presence--read-held)
     (neomoon-presence-test--run job)
     (let ((h (assoc "a" neomoon-presence--read-held)) (m (neomoon-presence-test--mark 'neomoon-presence-read "a")))
       (should (equal "t0" (nth 2 h)))
       (should (eq 'read (plist-get m :kind)))
       (should (equal '(0 96 800 16) (plist-get m :rect)))
       ;; no lines in its value: the shader crosses the row
       (should (= 0 (floor (plist-get m :strength))))
       ;; the wisp is held beside the row, and let go when the band is through
       (should (equal '(1 330 . 104) (neomoon-presence--read-shape "a" 1 nil)))
       (should (equal [0 0 0 0] (alist-get 'wc0 neomoon-presence-test--wisp-uniforms)))
       (setf (nth 4 h) (- (float-time) 2))
       (neomoon-presence--read-step "a")
       (should-not neomoon-presence--read-held)
       (should-not neomoon-fx--marks))
     ;; a Read of a file no window shows and a Glob play over their rows too
     (neomoon-presence-test--tool "t1" "Read" 'file_path "/elsewhere")
     (neomoon-presence-test--run job)
     (should (equal "t1" (nth 2 (assoc "a" neomoon-presence--read-held))))
     (neomoon-presence-test--tool "t2" "Glob" 'pattern "*.el")
     (neomoon-presence-test--run job)
     (should (equal '("t2") (mapcar (lambda (h) (nth 2 h)) neomoon-presence--read-held)))
     ;; the file is shown: it wins, and no row is asked for
     (neomoon-presence-test--tool "t3" "Read" 'file_path "/r" 'offset 12 'limit 3)
     (should (consp (nth 2 (assoc "a" neomoon-presence--read-held))))
     (should-not (gethash job neomoon-sched--pending)))))

(ert-deftest neomoon-presence-row-nothing-off-screen-switched-off-or-with-reduced-motion ()
  (neomoon-presence-test--row-with
   (let ((job '(neomoon-presence-row "a")))
     (neomoon-presence-test--tool "u9" "Grep" 'pattern "x") ; a row the window does not show
     (neomoon-presence-test--run job)
     (let ((neomoon-presence-reading-band nil))
       (neomoon-presence-test--tool "t1" "Grep" 'pattern "x")
       (neomoon-presence-test--run job))
     (let ((neomoon-presence-nibble-spill nil) (neomoon-presence-fishing-line nil))
       (neomoon-presence-test--tool "t3" "Edit" 'file_path "/e" 'old_string "a" 'new_string "b")
       (neomoon-presence-test--run job))
     (let ((neomoon-reduced-motion t)) ; not even looked at
       (neomoon-presence-test--tool "t2" "Edit" 'file_path "/e" 'old_string "a" 'new_string "b")
       (should-not (gethash job neomoon-sched--pending)))
     (should-not neomoon-presence--read-held)
     (should-not neomoon-fx--marks)
     (should-not (gethash '(neomoon-presence-read "a") neomoon-sched--pending)))))

(ert-deftest neomoon-presence-row-an-edit-no-file-shows-nibbles-and-spills-at-its-row-on-a-fishing-line ()
  (neomoon-presence-test--row-with
   (let ((job '(neomoon-presence-row "a")))
     (cl-flet ((motes () (sort (cl-loop for (key) in neomoon-fx--marks
                                        when (eq (car key) 'neomoon-presence-motes) collect (cadr key))
                               #'string<))
               (edit (id tool &rest input)
                 (setq neomoon-fx--marks nil)
                 (apply #'neomoon-presence-test--tool id tool input)
                 (when (gethash job neomoon-sched--pending) (neomoon-presence-test--run job))))
       (edit "t1" "Edit" 'file_path "/e" 'old_string "old" 'new_string "new")
       (should (equal '(nibble spill) (motes)))
       ;; the wisp hangs up and to the right of the row, its line down to the row's end
       (should (equal '(356 . 82) (plist-get (neomoon-presence--wisp-find "a") :to)))
       (should (equal [316 104 1 0] (alist-get 'wc0 neomoon-presence-test--wisp-uniforms)))
       (let ((m (neomoon-presence-test--mark 'neomoon-presence-motes 'nibble "a")))
         ;; the motes go to the wisp, over the row grown to hold it
         (should (= (+ 356 (* 4096 82)) (plist-get m :strength)))
         (should (equal '(0 58 800 54) (plist-get m :rect))))
       (should-not (neomoon-presence-test--mark 'neomoon-presence-read "a"))
       ;; only what the call holds: a new file spills, a deletion of a MultiEdit is nibbled
       (edit "t2" "Write" 'file_path "/e" 'content "text")
       (should (equal '(spill) (motes)))
       (edit "t3" "MultiEdit" 'file_path "/e" 'edits '(((old_string . "gone") (new_string . ""))))
       (should (equal '(nibble) (motes)))
       ;; each switch gates its own effect
       (let ((neomoon-presence-fishing-line nil))
         (edit "t4" "Edit" 'file_path "/e" 'old_string "a" 'new_string "")
         (should (equal '(nibble) (motes)))
         (should (equal '(330 . 104) (plist-get (neomoon-presence--wisp-find "a") :to)))
         (should (equal [0 0 0 0] (alist-get 'wc0 neomoon-presence-test--wisp-uniforms))))
       (let ((neomoon-presence-nibble-spill nil))
         (edit "t5" "Edit" 'file_path "/e" 'old_string "a" 'new_string "b")
         (should-not (motes))
         (should (equal "t5" (nth 2 (assoc "a" neomoon-presence--read-held)))))
       ;; a window shows the file: its revert plays the edit, the row does not
       (neomoon-presence-test--tool "t6" "Edit" 'file_path "/r" 'old_string "a" 'new_string "b")
       (should-not (gethash job neomoon-sched--pending))))))


;;;; Panel

(defmacro neomoon-presence-test--panel-with (&rest body)
  "Run BODY with fresh state, settings and regions, the panel's switches on."
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (neomoon-view--live nil) (neomoon-region--defaults nil) (neomoon-region--homes nil)
         (neomoon-region--hidden (list 'stage)) (neomoon-region-start-hidden nil) (display-buffer-alist display-buffer-alist)
         (neomoon-presence--wisp-sub nil) (neomoon-presence--panel-folded nil) (neomoon-presence--panel-before nil)
         (neomoon-presence-roam t) (neomoon-presence-flight-speed 1.0) (neomoon-presence-lantern-strength 0.55)
         (neomoon-presence-ink t))
     (save-window-excursion
       (unwind-protect (progn ,@body)
         (let ((ignore-window-parameters t)) (delete-other-windows))
         (mapc #'kill-buffer (seq-filter (lambda (b) (string-prefix-p "*nm:" (buffer-name b))) (buffer-list)))))))

(ert-deftest neomoon-presence-panel-every-switch-has-a-line-a-key-of-its-own-and-is-a-setting ()
  (let ((rows (mapcan (lambda (section) (copy-sequence (cdr section))) neomoon-presence--panel)))
    (should (equal (mapcar #'cadr rows) (delete-dups (mapcar #'cadr rows))))
    (pcase-dolist (`(,sym ,key . ,_) rows)
      (should (commandp (keymap-lookup neomoon-presence-panel-map key)))
      (should-not (member key '("g" "q" "+" "-" "=" "h" "j" "k" "l")))
      (should (or (commandp sym) (memq sym (neomoon-settings-vars)))))
    ;; every effect switch of the group is on the panel
    (dolist (sym '(neomoon-presence-roam neomoon-presence-edge-excursion neomoon-presence-lantern neomoon-presence-lens
                   neomoon-presence-reading-band neomoon-presence-ink neomoon-presence-nibble-spill
                   neomoon-presence-fishing-line neomoon-presence-make-way))
      (should (assq sym rows))
      (should (eq t (default-value sym))))))

(ert-deftest neomoon-presence-panel-draws-sections-a-letter-flips-a-switch-and-it-is-kept ()
  (neomoon-presence-test--panel-with
   (with-current-buffer (neomoon-view-open 'wisps)
     (cl-flet ((text () (substring-no-properties (buffer-string))))
       (should (string-match-p "^ ▾ +Motion\n  r  Roam from home +on" (text)))
       (should (string-match-p "^  f  Flight speed + - + 1\\.00 + \\+" (text)))
       (should (string-match-p "^ ▾ +Edits\n" (text)))
       ;; the letter of a switch flips it, at once and kept
       (funcall (keymap-lookup neomoon-presence-panel-map "r"))
       (should-not neomoon-presence-roam)
       (should (assq 'neomoon-presence-roam (neomoon-get "ui/settings")))
       (should-not (alist-get 'neomoon-presence-roam (neomoon-get "ui/settings")))
       (should (string-match-p "^  r  Roam from home +off" (text)))
       ;; RET on its line too
       (goto-char (neomoon-view-pos 'neomoon-presence-ink))
       (neomoon-presence-panel-act)
       (should-not neomoon-presence-ink)
       ;; + and - move the number on the line by its step, within its range
       (goto-char (neomoon-view-pos 'neomoon-presence-flight-speed))
       (neomoon-presence-panel-more)
       (should (= 1.25 neomoon-presence-flight-speed))
       (should (= 1.25 (alist-get 'neomoon-presence-flight-speed (neomoon-get "ui/settings"))))
       (neomoon-presence-panel-less 9)
       (should (= 0.25 neomoon-presence-flight-speed))
       (should (string-match-p "Flight speed + - + 0\\.25 " (text)))
       (goto-char (neomoon-view-pos 'neomoon-presence-roam))
       (should-error (neomoon-presence-panel-more) :type 'user-error)
       ;; TAB folds the section of the line, and opens it from its header
       (neomoon-presence-panel-fold)
       (should (string-match-p "^ ▸ +Motion\n\n ▾ +Light" (text)))
       (should-not (neomoon-view-pos 'neomoon-presence-roam))
       (goto-char (neomoon-view-pos "Motion"))
       (neomoon-presence-panel-fold)
       (should (neomoon-view-pos 'neomoon-presence-roam))))))

(ert-deftest neomoon-presence-panel-takes-the-stage-region-and-gives-it-back ()
  (neomoon-presence-test--panel-with
   (neomoon-region-apply 'wide)
   (when (neomoon-region-window 'stage) (neomoon-region-hide (neomoon-region-window 'stage)))
   (neomoon-region-pin 'stage 'settings)
   (should-not (neomoon-region-window 'stage))
   (neomoon-presence-wisps)
   (let ((win (get-buffer-window "*nm:wisps*")))
     (should (eq win (neomoon-region-window 'stage)))
     (should (eq win (selected-window)))
     (should (eq 'right (window-parameter win 'window-side))))
   (neomoon-presence-wisps)
   (should-not (get-buffer-window "*nm:wisps*"))
   (should (equal "settings" (neomoon-get "ui/regions" 'stage)))
   (should-not (neomoon-region-window 'stage))
   ;; a shape without a stage region: a window of its own
   (neomoon-region-apply 'focus)
   (neomoon-presence-wisps)
   (should (get-buffer-window "*nm:wisps*"))
   (neomoon-presence-wisps)
   (should-not (get-buffer-window "*nm:wisps*"))))

(ert-deftest neomoon-presence-panel-is-on-the-leader-and-under-the-toggle-menu ()
  (should (eq 'neomoon-presence-wisps (keymap-lookup neomoon-keys-map "W")))
  (should (transient-get-suffix 'neomoon-preset-toggle-menu "W")))

(provide 'neomoon-presence-test)
;;; neomoon-presence-test.el ends here
