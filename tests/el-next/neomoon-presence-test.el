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

(defconst neomoon-presence-test--wisp-clock (symbol-function 'neomoon-presence--wisp-clock)
  "The real clock of the drift: the tests hold it still, else they hang on the time of day.")

(defmacro neomoon-presence-test--wisp-with (&rest body)
  "Run BODY with the renderer stubbed and fresh state, effects and wisps."
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (neomoon-view--live nil) (neomoon-fx--on nil) (neomoon-fx--subs nil) (neomoon-fx--origin nil) (neomoon-fx--refused nil)
         (neomoon-fx--sent (make-hash-table :test #'eq)) (neomoon-fx--marks nil) (neomoon-fx-compile 0) (neomoon-fx--held 0)
         (neomoon-presence--wisps nil) (neomoon-presence--wisp-sub nil)
         (neomoon-sched--pending (make-hash-table :test #'equal)) (neomoon-presence--wisp-changed nil)
         (neomoon-state-flush-hook (cons #'neomoon-presence-test--catch-up neomoon-state-flush-hook))
         (neomoon-presence--temper nil) (neomoon-presence--temper-dirty nil) (neomoon-presence--react-seen (make-hash-table :test #'equal))
         (neomoon-presence--trips nil) (neomoon-presence--trip-next 0) (neomoon-presence-trip-functions nil)
         (neomoon-presence--mail-now nil) (neomoon-presence--mail-seen (make-hash-table :test #'equal))
         (neomoon-presence--mail-last (make-hash-table :test #'equal)) (neomoon-presence--travels nil)
         (neomoon-source--defs (copy-sequence neomoon-source--defs)) (neomoon-source--watches nil)
         (neomoon-presence-test--temper-file (make-temp-name (expand-file-name "neomoon-temper" temporary-file-directory)))
         (neomoon-presence-test--wisp-shader nil) (neomoon-presence-test--wisp-uniforms nil))
     (cl-letf (((symbol-function 'neomoon-fx-available-p) (lambda () (null neomoon-fx--refused)))
               ((symbol-function 'neomoon-presence--wisp-clock) (lambda () 0.0))
               ((symbol-function 'neomoon-presence--temper-file) (lambda () neomoon-presence-test--temper-file))
               ((symbol-function 'neomacs-frame-shader)
                (lambda (src &optional _ uniforms)
                  (pcase-dolist (`(,n . ,v) uniforms) (setf (alist-get n neomoon-presence-test--wisp-uniforms) v))
                  (setq neomoon-presence-test--wisp-shader (or src 'off)) (float-time)))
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

(ert-deftest neomoon-presence-wisp-a-session-that-is-gone-has-none-until-it-is-back ()
  "A stopped container leaves its session running in the document (12-26)."
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "a" "running")
   (neomoon-presence-test--wisp-session "b" "idle")
   (neomoon-presence-wisp-start)
   (cl-flet ((out () (sort (cl-loop for w in neomoon-presence--wisps unless (plist-get w :fade) collect (plist-get w :id)) #'string<))
             (link (state) (neomoon-state-load "ui/shim/a" `((state . ,state))) (neomoon-state-flush)))
     (link 'live) (should (equal (out) '("a" "b")))
     (link 'down) (should (equal (out) '("b")))
     (link 'live) (should (equal (out) '("a" "b")))
     (link 'absent) (should (equal (out) '("b"))))))

(defun neomoon-presence-test--wisp-agents (&rest states)
  "Load session \"a\" running with one subagent per STATES, ids x0, x1..."
  (neomoon-state-load "session/a" `((session (state . "running")) (blocks) (permissions)
                                    (agents . ,(cl-loop for st in states for i from 0
                                                        collect `((id . ,(format "x%d" i)) (state . ,st)))))))

(ert-deftest neomoon-presence-wisp-one-agent-more-than-the-slots-is-counted-as-overflow ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-presence--overflow nil))
     (apply #'neomoon-presence-test--wisp-agents (make-list neomoon-presence-wisp-slots "running"))
     (neomoon-presence-wisp-start)
     (should (= neomoon-presence-wisp-slots (length neomoon-presence--wisps)))
     (should (eql 1 neomoon-presence--overflow))
     (should (string-suffix-p " +1" (neomoon-presence-wisp-label (car neomoon-presence--wisps)))))))

(ert-deftest neomoon-presence-wisp-an-agent-that-waits-on-its-own-command-stays-out ()
  "The document has such an agent as done, and one woken again too; the board shows both (116)."
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--mail-doc "a" '(("x0" "done" (task_id . "t0")) ("x1" "done" (task_id . "t1")) ("x2" "done" (task_id . "t2"))))
   (cl-letf (((symbol-function 'neomoon-board--open-jobs)
              (lambda (_) '(((id . "b0") (agent . "t0")) ((id . "t1"))))))
     (neomoon-presence-wisp-start)
     (cl-flet ((mood (id) (plist-get (neomoon-presence--wisp-find id) :mood)))
       (should (equal '(5 1 nil) (mapcar #'mood '("a/x0" "a/x1" "a/x2"))))))))

(ert-deftest neomoon-presence-wisp-an-asking-wisp-with-no-card-on-screen-goes-where-the-user-looks ()
  (neomoon-presence-test--wisp-with
   (cl-letf (((symbol-function 'neomoon-presence--wisp-look) (lambda () '(321 . 123))))
     (neomoon-presence-test--wisp-session "a" "waiting")
     (neomoon-presence-wisp-start)
     (should (equal '(321 . 123) (plist-get (neomoon-presence--wisp-find "a") :to)))
     (neomoon-presence-test--wisp-session "a" "running")
     (neomoon-state-flush)
     (should-not (equal '(321 . 123) (plist-get (neomoon-presence--wisp-find "a") :to))))))

(ert-deftest neomoon-presence-zap-goes-once-to-the-row-the-agent-turns-to-and-the-wisp-stays-home ()
  (neomoon-presence-test--wisp-with
   (let ((rows (list (cons "u1" '(114 . 20)) (cons "p1" '(214 . 30)) (cons "t2" '(314 . 40)))) (neomoon-presence-zap t))
     (cl-letf (((symbol-function 'neomoon-presence--wisp-row) (lambda (_role block &optional _where) (cdr (assoc block rows)))))
       (cl-flet ((show (state &rest blocks)
                   (neomoon-state-load "session/a" `((session (state . ,state)) (permissions) (blocks . ,blocks)
                                                     (agents ((id . "x0") (state . "running") (parent_block . "p1")))))
                   (neomoon-state-flush))
                 (zap (id) (let ((u (alist-get (intern (format "wc%d" (plist-get (neomoon-presence--wisp-find id) :slot)))
                                               neomoon-presence-test--wisp-uniforms)))
                             (and (= 62 (mod (truncate (aref u 2)) 64)) (cons (aref u 0) (aref u 1)))))
                 (at () (plist-get (neomoon-presence--wisp-find "a") :zap-at))
                 (home () (should (equal (neomoon-presence--wisp-corner) (plist-get (neomoon-presence--wisp-find "a") :to)))))
         (neomoon-presence-wisp-start)
         ;; the message just sent, then the reply being written; a subagent's is the call that started it
         (show "running" '((id . "u1") (type . "user")))
         (should (equal '(100 . 20) (zap "a")))
         (should (equal '(200 . 30) (zap "a/x0")))
         (home)
         (show "running" '((id . "u1") (type . "user")) '((id . "t2") (type . "text") (state . "open")))
         (should (equal '(300 . 40) (zap "a")))
         (home)
         ;; the row moves as the text grows: no other zap
         (let ((at (at)))
           (setf (alist-get "t2" rows nil nil #'equal) '(314 . 24))
           (neomoon-presence--wisp-sync)
           (should (equal at (at)))
           ;; nor to a row off screen, or with the switch off
           (show "running" '((id . "t3") (type . "text") (state . "open")))
           (push (cons "t3" '(414 . 50)) rows)
           (let ((neomoon-presence-zap nil)) (neomoon-presence--wisp-sync))
           (should (equal at (at)))
           (neomoon-presence--wisp-sync)
           (should (equal '(400 . 50) (zap "a"))))
         ;; the shader's clock starts again: an old zap is not played again
         (setq neomoon-fx--origin (+ (float-time) 1))
         (neomoon-fx-update 'wisp)
         (should-not (zap "a"))
         (home))))))

(ert-deftest neomoon-presence-embers-are-a-ring-one-for-each-token-and-none-without-room ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-presence-embers t) (room nil) (neomoon-presence--ember-next 0)
         (neomoon-presence--embers (make-vector (* 2 neomoon-presence--ember-uniforms) nil)))
     (cl-letf (((symbol-function 'neomoon-presence--ember-room-p) (lambda () room)))
       (neomoon-state-load "session/a" '((session (state . "running")) (permissions)
                                         (blocks ((id . "t1") (type . "text") (state . "open") (text . "")))))
       (neomoon-presence-wisp-start)
       (cl-flet ((write (n) (neomoon-state-apply "session/a" 'append '("blocks" "0" "text") (make-string n ?x)) (neomoon-state-flush))
                 (later () (let ((at (plist-get (neomoon-presence--wisp-find "a") :written))) (when at (setcar at (- (car at) 1))))))
         ;; no room: no code, no uniform
         (write 40)
         (should (= 0 neomoon-presence--ember-next))
         (should-not (string-match-p "embers" neomoon-presence-test--wisp-shader))
         (should-not (alist-get 'em0 neomoon-presence-test--wisp-uniforms))
         (setq room t)
         (neomoon-fx--refit)
         (should (string-match-p "embers(p, u_wa0()" neomoon-presence-test--wisp-shader))
         (write 0) ; it learns what is there
         (later)
         (let ((n neomoon-presence--ember-next))
           (write 20)
           (should (= (+ n 5) neomoon-presence--ember-next))
           (write 20) ; too soon: counted at the next look
           (should (= (+ n 5) neomoon-presence--ember-next))
           (later)
           (write 4)
           (should (= (+ n 11) neomoon-presence--ember-next)))
         ;; a full ring: the new take the place of the oldest
         (dotimes (_ 8) (later) (write 400))
         (should (> neomoon-presence--ember-next (length neomoon-presence--embers)))
         (should (= 64 (length neomoon-presence--embers)))
         (let ((last (aref neomoon-presence--embers (mod (1- neomoon-presence--ember-next) 64))))
           (should (= (car last) (apply #'max (mapcar #'car (append neomoon-presence--embers nil)))))
           (should (= (plist-get (neomoon-presence--wisp-find "a") :slot) (mod (cdr last) 8))))
         (let ((n neomoon-presence--ember-next) (neomoon-presence-embers nil)) (later) (write 40) (should (= n neomoon-presence--ember-next))))))))

(ert-deftest neomoon-presence-tokens-flicker-the-wisp-eight-times-a-second-at-most ()
  (neomoon-presence-test--wisp-with
   (let ((neomoon-presence-tokens t))
     (neomoon-state-load "session/a" '((session (state . "running")) (permissions)
                                       (blocks ((id . "t1") (type . "text") (state . "open") (text . "")))))
     (neomoon-presence-wisp-start)
     (let ((w (neomoon-presence--wisp-find "a")))
       (cl-flet ((write () (neomoon-state-apply "session/a" 'append '("blocks" "0" "text") "more") (neomoon-state-flush))
                 (at () (plist-get w :token-at)))
         (setq neomoon-fx--origin (- (float-time) 100))
         (let ((hop (plist-get w :hop)))
           (write)
           (should (at))
           (should (< (aref (alist-get 'wb0 neomoon-presence-test--wisp-uniforms) 2) -100))
           (let ((first (at))) (write) (should (equal first (at))))
           (plist-put w :token-at (- (at) 1))
           (let ((old (at))) (write) (should (> (at) old)))
           (should (equal hop (plist-get w :hop)))) ; a flight goes on
         ;; a reaction after the last token is seen, and a change that is no text is no token
         (plist-put w :react-at (1+ (float-time)))
         (plist-put w :react 2)
         (should (= -3 (neomoon-presence--react-uniform w)))
         (plist-put w :token-at 0)
         (neomoon-state-apply "session/a" 'set '("blocks" "0" "state") "closed")
         (neomoon-state-flush)
         (should (= 0 (at))))))))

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
    (cons (% (floor (aref u 2) 2) 32) (aref u 3))))

(defun neomoon-presence-test--mail-end ()
  "Make every message over and run the job of the messages."
  (neomoon-sched-cancel 'neomoon-presence-mail)
  (dolist (m neomoon-presence--mail-now) (plist-put m :at (- (plist-get m :at) 10)))
  (neomoon-presence--mail-step))

(ert-deftest neomoon-presence-mail-each-dot-is-a-token-with-a-pause-between-the-parts ()
  (let ((para (lambda (tokens) (make-string (* 4 tokens) ?x))))
    (should (equal '(105 1 3 7) (neomoon-presence--mail-sizes (mapconcat para '(5 30 70) "\n\n"))))
    ;; one paragraph: its sentences
    (should (equal '(22 1 7 1) (neomoon-presence--mail-sizes (concat "Short. " (funcall para 20) ". End."))))
    (should-not (neomoon-presence--mail-sizes " \n"))
    (should-not (neomoon-presence--mail-sizes nil))
    ;; a long text has several paragraphs in a part, and no more dots than can be told apart
    (let ((dots (neomoon-presence--mail-sizes (mapconcat para (make-list 50 50) "\n\n"))))
      (should (= 600 (car dots)))
      (should (<= (length (cdr dots)) 12))))
  (should (equal (list (+ 105 (* 4096 (+ 1 (* 8 3) (* 64 7)))) 0) (neomoon-presence--mail-pack '(105 1 3 7))))
  ;; the most there can be is exact in a float of the shader
  (should (equal (list (+ 600 (* 4096 #o7777)) #o77777777) (neomoon-presence--mail-pack (cons 600 (make-list 12 7)))))
  ;; what the shader has for a wisp with a line
  (should (equal '(4120 0) (neomoon-presence--mail-pack neomoon-presence--mail-plain)))
  ;; the longest is over before a guest that tells it leaves
  (should (< (neomoon-presence--mail-secs (list :dots (cons 87 (make-list 12 7))))
             (- neomoon-presence--travel-stay neomoon-presence--travel-flight))))

(ert-deftest neomoon-presence-mail-the-dots-of-a-message-are-in-its-uniform ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--mail-doc "a" nil)
   (neomoon-presence-wisp-start)
   (neomoon-presence-test--mail-doc "a" '(("x0" "running" (parent_block . "p0")))
                                    `(((id . "p0") (type . "tool_use") (tool . "Agent")
                                       (input (prompt . ,(concat "Go.\n\n" (make-string 256 ?x)))))))
   (should (equal '(65 1 7) (plist-get (car neomoon-presence--mail-now) :dots)))
   (let ((u (alist-get (intern (format "wc%d" (plist-get (neomoon-presence--wisp-find "a/x0") :slot)))
                       neomoon-presence-test--wisp-uniforms)))
     (should (equal (list (+ 65 (* 4096 57)) 0) (list (aref u 0) (aref u 1)))))))

(ert-deftest neomoon-presence-mail-a-brief-and-a-report-run-between-parent-and-child ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--mail-doc "a" nil)
   (neomoon-presence-wisp-start)
   (neomoon-presence-test--mail-doc "a" '(("x0" "running")))
   (should (equal '(("a" . "a/x0")) (neomoon-presence-test--mail-pairs)))
   ;; drawn in the child's slot: the parent's slot, dots towards it, the family thread there
   (should (= (car (neomoon-presence-test--mail-code "a/x0")) (+ 1 0 8 16)))
   ;; the child gathers out of them: its light waits for the first
   (should (>= (aref (alist-get (intern (format "wc%d" (plist-get (neomoon-presence--wisp-find "a/x0") :slot))) neomoon-presence-test--wisp-uniforms) 2) 4096))
   (should (> (plist-get (neomoon-presence--wisp-find "a/x0") :born) (+ (float-time) 1)))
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

(ert-deftest neomoon-presence-a-subagent-disperses-into-the-tokens-it-used ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--mail-doc "a" '(("x0" "running" (tokens . 11000)) ("x1" "running")))
   (neomoon-presence-wisp-start)
   (neomoon-presence-test--mail-doc "a" '(("x0" "done" (tokens . 12400)) ("x1" "done")))
   (let* ((w (neomoon-presence--wisp-find "a/x0")) (plain (neomoon-presence--wisp-find "a/x1"))
          (born (lambda (w) (aref (alist-get (intern (format "wb%d" (plist-get w :slot))) neomoon-presence-test--wisp-uniforms) 1))))
     (should (= -10000012 (funcall born w)))
     (should (> (funcall born plain) -1e6))
     (should-not (plist-get plain :spent))
     ;; it is drawn until the last mote is out, the plain one only for its fade
     (neomoon-presence-test--mail-end)
     (dolist (x (list w plain)) (plist-put x :fade (- (float-time) 2)))
     (neomoon-presence--wisp-free)
     (should (neomoon-presence--wisp-find "a/x0"))
     (should-not (neomoon-presence--wisp-find "a/x1"))
     (plist-put w :fade (- (float-time) 3))
     (neomoon-presence--wisp-free)
     (should-not (neomoon-presence--wisp-find "a/x0")))))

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

(defun neomoon-presence-test--travel-at (seconds)
  "Make every travel SECONDS old and run its job."
  (neomoon-sched-cancel 'neomoon-presence-travel)
  (dolist (v neomoon-presence--travels) (plist-put v :at (- (float-time) seconds)))
  (neomoon-presence--travel-step))

(defun neomoon-presence-test--wisp-out-p (id)
  "Non-nil when the wisp ID is out and not fading."
  (and-let* ((w (neomoon-presence--wisp-find id))) (not (plist-get w :fade))))

(defun neomoon-presence-test--visit-load (self role turn &optional blocks)
  "Load the session of ROLE (HOST:ROLE) with TURN, as the editor of SELF has it."
  (let ((role (if (equal self (neomoon-role-host role)) (neomoon-role-key role) role)))
    (neomoon-state-load (concat "session/" role)
                        `((session (state . ,(if (equal (alist-get 'state turn) "running") "running" "idle")))
                          (turns ,turn) (blocks . ,blocks)))
    (neomoon-state-load (concat "ui/shim/" role) '((state . live)))
    (neomoon-state-flush)))

(defun neomoon-presence-test--visit-turn (id state started &optional ended)
  "A turn ID in STATE, STARTED and ENDED that many seconds ago."
  `((id . ,id) (state . ,state) (started . ,(- (float-time) started)) (ended . ,(and ended (- (float-time) ended)))))

(defun neomoon-presence-test--visit-both (before after)
  "What travels in each host's editor when AFTER follows BEFORE.
Both take the name of the editor's host.  The desktop's first."
  (cl-loop for (self . other) in '(("desktop" . "laptop") ("laptop" . "desktop"))
           collect (neomoon-presence-test--wisp-with
                    (neomoon-state-load "ui/hosts" `((self . ,self) (hosts (,(intern other) ((key . ,(if (equal other "laptop") "a" "b")))))))
                    (funcall before self)
                    (neomoon-presence-wisp-start)
                    (funcall after self)
                    (mapcar (lambda (v) (list (plist-get v :id) (plist-get v :host) (plist-get v :to) (plist-get v :why)))
                            neomoon-presence--travels))))

(ert-deftest neomoon-presence-visit-a-long-turn-that-is-done-is-shown-off-on-the-other-host ()
  (cl-flet ((both (secs)
              (neomoon-presence-test--visit-both
               (lambda (self)
                 (neomoon-presence-test--visit-load self "desktop:b" (neomoon-presence-test--visit-turn "t0" "done" 20 10))
                 (neomoon-presence-test--visit-load self "laptop:a" (neomoon-presence-test--visit-turn "t1" "running" secs)))
               (lambda (self)
                 (neomoon-presence-test--visit-load self "laptop:a" (neomoon-presence-test--visit-turn "t1" "done" secs 0))))))
    (should (equal '((("laptop:a" "laptop" "b" show)) (("a" "desktop" nil show))) (both 400)))
    (should (equal '(nil nil) (both 100)))))

(ert-deftest neomoon-presence-visit-the-same-file-on-two-hosts-brings-the-two-together ()
  (let ((edit (lambda (id path) `(((id . ,id) (turn . "t1") (type . "tool_use") (tool . "Edit") (input (file_path . ,path)))))))
    (should (equal '((("laptop:a" "laptop" "b" join)) (("a" "desktop" nil join)))
                   (neomoon-presence-test--visit-both
                    (lambda (self)
                      (neomoon-presence-test--visit-load self "desktop:b" (neomoon-presence-test--visit-turn "t1" "running" 90)
                                                         (funcall edit "e0" "/home/x/claude/one/neomoon/run.nu"))
                      (neomoon-presence-test--visit-load self "laptop:a" (neomoon-presence-test--visit-turn "t1" "running" 90)))
                    (lambda (self)
                      (neomoon-presence-test--visit-load self "laptop:a" (neomoon-presence-test--visit-turn "t1" "running" 90)
                                                         (funcall edit "e1" "/home/y/claude/two/neomoon/run.nu"))))))))

(ert-deftest neomoon-presence-visit-a-rested-wisp-drops-by-at-one-that-starts-a-turn ()
  (let ((id (cl-loop for i from 0 for id = (format "u%d" i)
                     when (= 0 (% (neomoon-presence--visit-hash id) neomoon-presence--visit-odds)) return id)))
    (cl-flet ((both (rest)
                (neomoon-presence-test--visit-both
                 (lambda (self)
                   (neomoon-presence-test--visit-load self "desktop:b" (neomoon-presence-test--visit-turn "t0" "done" 20 10))
                   (neomoon-presence-test--visit-load self "laptop:a" (neomoon-presence-test--visit-turn "t1" "done" (1+ rest) rest)))
                 (lambda (self)
                   (neomoon-presence-test--visit-load self "desktop:b" (neomoon-presence-test--visit-turn id "running" 0))))))
      (should (equal '((("laptop:a" "laptop" "b" idle)) (("a" "desktop" nil idle))) (both 400)))
      (should (equal '(nil nil) (both 100)))
      (let ((neomoon-presence-whimsy nil)) (should (equal '(nil nil) (both 400)))))))

(ert-deftest neomoon-presence-travel-a-role-of-another-host-has-its-wisp-there ()
  (neomoon-presence-test--wisp-with
   (neomoon-state-load "ui/hosts" '((self . "laptop") (hosts (desktop ((key . "b"))))))
   (neomoon-presence-test--wisp-session "a" "idle")
   (neomoon-presence-test--mail-doc "desktop:b" '(("x0" "running")))
   (neomoon-presence-wisp-start)
   (should (equal '("a") (mapcar (lambda (w) (plist-get w :id)) neomoon-presence--wisps)))))

(ert-deftest neomoon-presence-gate-each-look-plays-where-and-when-it-means-something ()
  (cl-flet ((looks (id to why age)
              (neomoon-presence-test--wisp-with
               (neomoon-state-load "ui/hosts" '((self . "laptop") (hosts (desktop ((key . "b"))))))
               (neomoon-presence-test--wisp-session "a" "idle")
               (neomoon-presence-wisp-start)
               (neomoon-presence--travel id to why)
               ;; a batch frame is too small for a place beside a wisp
               (cl-letf (((symbol-function 'neomoon-presence--travel-beside) (lambda (_) '(10 . 5))))
                 (when age (neomoon-presence-test--travel-at age)))
               (sort (cl-loop for key being the hash-keys of neomoon-sched--pending
                              when (eq (car-safe key) 'neomoon-presence-gate) collect (nth 2 key))
                     #'string<))))
    ;; ours leaves as dust and its trace stays; one that shows off ripples
    (should (equal '(dust trace) (looks "a" "desktop" nil nil)))
    (should (equal '(ripple trace) (looks "a" "desktop" 'show nil)))
    ;; a guest comes
    (should (equal '(dust) (looks "desktop:b" "a" nil 4)))
    (should (equal '(ripple) (looks "desktop:b" "a" 'show 4)))))

(ert-deftest neomoon-presence-travel-a-note-to-another-host-takes-the-wisp-away-and-back ()
  (neomoon-presence-test--wisp-with
   (neomoon-state-load "ui/hosts" '((self . "laptop") (hosts (desktop ((key . "b"))))))
   (neomoon-presence-test--mail-doc "a" nil)
   (neomoon-presence-wisp-start)
   (neomoon-presence-test--mail-doc
    "a" nil '(((id . "s0") (type . "tool_use") (tool . "Bash") (input (command . "bin/neom-msg send b@elsewhere \"x\"")))))
   (should-not neomoon-presence--travels)
   (neomoon-presence-test--mail-doc
    "a" nil '(((id . "s1") (type . "tool_use") (tool . "Bash") (input (command . "bin/neom-msg send b@desktop \"x\"")))))
   ;; desktop sorts before laptop: out by the left edge
   (should (< (car (plist-get (neomoon-presence--wisp-find "a") :to)) 0))
   (neomoon-presence-test--travel-at 4)
   (should-not (neomoon-presence-test--wisp-out-p "a"))
   (setq neomoon-presence--wisps nil) ; faded
   (neomoon-presence-test--travel-at 18)
   (should (neomoon-presence-test--wisp-out-p "a"))
   (should (< (car (plist-get (neomoon-presence--wisp-find "a") :from)) 0))
   (should-not neomoon-presence--travels)))

(ert-deftest neomoon-presence-travel-an-answer-brings-the-wisp-home-to-meet-it ()
  (neomoon-presence-test--wisp-with
   (neomoon-state-load "ui/hosts" '((self . "laptop") (hosts (desktop ((key . "b"))))))
   (neomoon-presence-test--wisp-session "a" "idle")
   (neomoon-presence-wisp-start)
   (neomoon-presence--travel "a" "desktop")
   (neomoon-presence-test--travel-at 5)
   (should-not (neomoon-presence-test--wisp-out-p "a"))
   (setq neomoon-presence--wisps nil) ; faded
   (neomoon-presence--travel "desktop:b" "a")
   (should (neomoon-presence-test--wisp-out-p "a"))
   (should (< (car (plist-get (neomoon-presence--wisp-find "a") :from)) 0))
   (should (equal '("desktop:b") (mapcar (lambda (v) (plist-get v :id)) neomoon-presence--travels)))))

(ert-deftest neomoon-presence-travel-a-note-from-another-host-brings-its-wisp-for-a-visit ()
  (neomoon-presence-test--wisp-with
   (let* ((root (make-temp-file "neomoon-mail" t)) (neomoon-root root)
          (file (expand-file-name ".services/bus/a/inbox.jsonl" root)))
     (unwind-protect
         (progn
           (neomoon-state-load "ui/hosts" '((self . "laptop") (hosts (desktop ((key . "b"))))))
           (neomoon-presence-test--mail-line root "a" "1" "a")
           (neomoon-presence-test--wisp-session "a" "idle")
           (neomoon-state-flush)
           (neomoon-presence-wisp-start)
           (write-region "{\"id\":\"2\",\"from\":\"host:desktop\",\"to\":\"a\",\"msg\":\"from a role that calls itself b (unproven): secret. Two. Three\"}\n"
                         nil file t 'quiet)
           (neomoon-source-read "mail/a")
           (should-not (string-match-p "secret" (format "%S" (neomoon-get "mail/a"))))
           ;; it is still on its way out at home
           (should-not (neomoon-presence--wisp-find "desktop:b"))
           (neomoon-presence-test--travel-at 4)
           (should (neomoon-presence-test--wisp-out-p "desktop:b"))
           (should (< (car (plist-get (neomoon-presence--wisp-find "desktop:b") :from)) 0))
           (should-not neomoon-presence--mail-now)
           (neomoon-presence-test--travel-at 7)
           (should (equal '(("desktop:b" . "a")) (neomoon-presence-test--mail-pairs)))
           ;; the dots are the note's own, without its fixed beginning
           (should (equal '(3 7 7 7) (plist-get (car neomoon-presence--mail-now) :dots)))
           (neomoon-presence-test--travel-at 13)
           (should (< (car (plist-get (neomoon-presence--wisp-find "desktop:b") :to)) 0))
           (neomoon-presence-test--travel-at 16)
           (should-not (neomoon-presence-test--wisp-out-p "desktop:b"))
           (should-not neomoon-presence--travels)
           (should-not (gethash 'neomoon-presence-travel neomoon-sched--pending)))
       (neomoon-source-stop)
       (delete-directory root t)))))

;;;; Temperament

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


;;;; The shader

(ert-deftest neomoon-presence-wisp-the-shader-names-nothing-by-a-reserved-word ()
  ;; naga refuses the whole shader for one, and with it every effect
  (with-temp-buffer
    (insert (funcall (plist-get (alist-get 'wisp neomoon-fx--defs) :layer)))
    (goto-char (point-min))
    (let ((n 0))
      (while (re-search-forward "\\_<\\(?:let\\|var\\|fn\\) \\([a-z_0-9]+\\)" nil t)
        (cl-incf n)
        (should-not (member (match-string 1) '("from" "of" "ref" "final" "in" "out" "move" "target" "self" "with" "where"
                                               "active" "common" "filter" "get" "set" "new" "pass" "resource" "smooth" "type" "yield"))))
      (should (> n 20)))))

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

(ert-deftest neomoon-presence-moments-start-fires-nothing-then-what-grew-fires ()
  (neomoon-presence-test--moments-with
   (neomoon-presence-test--moments-session '(((state . "done"))) '(((id . "x") (state . "running"))))
   (neomoon-state-load "tracker" '((tracker (\4 (closed . "[2026-01-02 Fri 03:04]")) (\9 (state . "DOING")))))
   (neomoon-presence-moments-start)
   (neomoon-state-flush)
   (should-not fired)
   (neomoon-presence-test--moments-session '(((state . "done")) ((state . "open"))) '(((id . "x") (state . "done"))))
   (neomoon-state-load "tracker" '((tracker (\4 (closed . "[2026-01-02 Fri 03:04]")) (\9 (closed . "[2026-01-03 Sat 03:04]")))))
   (neomoon-state-flush)
   (should (equal (sort (mapcar #'symbol-name fired) #'string<) '("agent-done" "landing" "send")))))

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

(ert-deftest neomoon-presence-wisp-looks-say-the-model-and-effort-and-guess-neither ()
  (neomoon-presence-test--wisp-with
   (neomoon-state-load "session/a" '((session (state . "running") (model . "claude-opus-5-6[1m]")) (permissions)
                                     (blocks ((id . "b1") (type . "tool_use") (input (model . "sonnet"))))
                                     (agents ((id . "x0") (state . "running") (parent_block . "b1"))
                                             ((id . "x1") (state . "running") (parent_block . "b1")
                                              (model . "claude-haiku-4-5") (effort . "max"))
                                             ((id . "x2") (state . "running")))))
   (neomoon-presence-wisp-start)
   (cl-flet ((looks (id)
               (let* ((w (neomoon-presence--wisp-find id))
                      (z (truncate (aref (alist-get (intern (format "wc%d" (plist-get w :slot)))
                                                    neomoon-presence-test--wisp-uniforms)
                                         2))))
                 (list (* 2 (% (/ z 64) 8))
                       (nth (/ z 512) neomoon-presence--wisp-efforts)))))
     (should (equal (looks "a") '(6 "medium")))      ; an older document says no effort
     (should (equal (looks "a/x0") '(4 "medium")))   ; no reply yet: what the call asked for
     (should (equal (looks "a/x1") '(2 "max")))      ; its replies beat the call
     (should (equal (looks "a/x2") '(0 "medium"))))  ; unknown: no rays
   (should (equal (mapcar (lambda (m) (neomoon-presence--wisp-looks
                                       (progn (neomoon-state-load "session/a" `((session (model . ,m) (effort . "low"))))
                                              '(:id "a" :role "a"))))
                          '("claude-fable-5-2" "claude-sonnet-5-6" "some-other-model" nil))
                  '(12 10 8 8)))))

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

(ert-deftest neomoon-presence-edit-a-wisp-arrives-works-and-only-then-goes-to-its-next-edit ()
  (neomoon-presence-test--wisp-with
   (with-temp-buffer
     (insert (mapconcat #'number-to-string (number-sequence 100 199) "\n"))   ; line N starts at 1 + 4 (N - 1)
     (let ((neomoon-presence--edit-held nil) (neomoon-presence--edit-jobs nil) (neomoon-presence--edit-marks nil)
           (neomoon-presence-fishing-line nil) (neomoon-reduced-motion nil) (job '(neomoon-presence-edit "a")) played)
       (add-hook 'neomoon-presence-wisp-shape-functions #'neomoon-presence--edit-shape)
       (unwind-protect
           (cl-letf (((symbol-function 'neomoon-presence--work-spot) (lambda (target) (cons 100 (* 10 (cdr target)))))
                     ((symbol-function 'neomoon-presence--motes) (lambda (_id _buf region removed) (push (list region removed) played))))
             (neomoon-presence-test--wisp-session "a" "running")
             (neomoon-presence-wisp-start)
             (cl-flet ((to () (plist-get (neomoon-presence--wisp-find "a") :to))
                       (arrive () (plist-put (neomoon-presence--wisp-find "a") :hop (- (float-time) 60)) (neomoon-presence-test--run job)))
               (neomoon-presence--edit-add "a" '(1 . 4) 2)
               (let ((hop (plist-get (neomoon-presence--wisp-find "a") :hop)))
                 (should (equal '(100 . 30) (to)))
                 ;; a burst: close by is the same job, far off waits; neither cuts the flight
                 (neomoon-presence--edit-add "a" '(5 . 8) 0)
                 (neomoon-presence--edit-add "a" '(201 . 204) 0)
                 (neomoon-presence--edit-add "a" '(205 . 212) 1)
                 (should (equal '(100 . 30) (to)))
                 (should (= hop (plist-get (neomoon-presence--wisp-find "a") :hop))))
               (neomoon-presence-test--run job)
               (should-not played)                       ; still flying
               (arrive)
               (should (equal '(((1 . 8) 2)) played))
               (should (equal '(100 . 30) (to)))         ; it stays a moment
               (neomoon-presence-test--run job)
               (should (equal '(100 . 2110) (to)))
               (arrive)
               (should (equal '((201 . 212) 1) (car played)))
               (neomoon-presence-test--run job)
               (should-not neomoon-presence--edit-jobs)
               (should (equal '(100 . 2110) (to)))       ; the last one it rests at
               (neomoon-presence--edit-add "a" '(1 . 4) 0)
               (dotimes (i 9) (neomoon-presence--edit-add "a" (cons (+ 41 (* 40 i)) (+ 44 (* 40 i))) 0))
               (should (= (1+ neomoon-presence--edit-most) (length (cdr (assoc "a" neomoon-presence--edit-jobs)))))
               (neomoon-presence-wisp-stop)
               (should-not (or neomoon-presence--edit-jobs neomoon-presence--edit-held (gethash job neomoon-sched--pending)))))
         (remove-hook 'neomoon-presence-wisp-shape-functions #'neomoon-presence--edit-shape))))))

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

;; 12-31: each new shader sent every wisp flying at once, as their paths began again.
(ert-deftest neomoon-presence-wisp-a-shader-clock-restart-leaves-the-wisp-on-its-path ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "a" "running")
   (neomoon-presence-wisp-start)
   (let* ((w (neomoon-presence--wisp-find "a")) (start (float-time)) (neomoon-fx--origin (- start 500.0)))
     (plist-put w :hop (- start 400)) (plist-put w :roam t)
     (fset 'neomoon-presence--wisp-clock neomoon-presence-test--wisp-clock)
     (cl-flet ((path () (cl-loop for s in '(0 3 60)
                                 collect (cl-letf (((symbol-function 'float-time) (lambda (&rest _) (+ start s))))
                                           (neomoon-presence--wisp-drawn-at w)))))
       (let ((before (path)))
         (setq neomoon-fx--origin start)
         (cl-loop for (x . y) in before for (x1 . y1) in (path)
                  do (should (< (abs (- x x1)) 0.1)) (should (< (abs (- y y1)) 0.1))))))))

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

(ert-deftest neomoon-presence-work-a-role-works-where-the-fault-it-repairs-is-seen ()
  (neomoon-presence-test--wisp-with
   (neomoon-presence-test--wisp-session "a" "running")
   (let ((neomoon-presence-work-functions '(neomoon-health--warning-work)) (neomoon-health--repairs nil) (neomoon-heal--seen (make-hash-table :test #'equal))
         (neomoon-heal-file (make-temp-file "errors")) (neomoon-heal-emit-function #'ignore) (key '(neomoon-presence-work "a")) sig)
     (unwind-protect
         (cl-letf (((symbol-function 'neomoon-presence--work-spot) (lambda (target) (and target '(400 . 300))))
                   ((symbol-function 'neomoon-presence--work-rect) (lambda (_) '(390 290 16 16)))
                   ((symbol-function 'get-buffer-window) (lambda (&rest _) 'win)))
           (let ((neomoon-report-where (lambda () (list (current-buffer) "n")))) (setq sig (plist-get (neomoon-heal-report 'fallback 'x "no font") :id)))
           (neomoon-presence-wisp-start)
           (should-not (equal '(400 . 300) (plist-get (neomoon-presence--wisp-find "a") :to)))
           (neomoon-api-call (list "errors" "repair" "sig" sig "role" "a"))
           (should (equal (list (current-buffer) "n") (neomoon-presence--work-target "a")))
           (should (equal '(400 . 300) (plist-get (neomoon-presence--wisp-find "a") :to)))
           (should (alist-get key neomoon-fx--marks nil nil #'equal))
           ;; resolved: it lifts and the mark is gone
           (neomoon-state-load "resolved" `((sigs (,(intern sig) (at . ,(+ 5 (float-time)))))))
           (neomoon-health-warnings-clear)
           (should-not neomoon-health--repairs)
           (should-not (alist-get key neomoon-fx--marks nil nil #'equal)))
       (delete-file neomoon-heal-file)))))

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

(ert-deftest neomoon-presence-way-a-wisp-near-point-backs-off-while-the-user-types-and-comes-back ()
  (neomoon-presence-test--wisp-with
   (with-temp-buffer
     (let ((neomoon-presence--way nil) (neomoon-reduced-motion nil) (drawn '(70 . 50)))
       (neomoon-presence-test--wisp-session "a" "idle")
       (cl-letf (((symbol-function 'pos-visible-in-window-p) (lambda (&rest _) '(50 50)))
                 ((symbol-function 'window-inside-pixel-edges) (lambda (&rest _) '(0 0 800 600)))
                 ((symbol-function 'window-pixel-edges) (lambda (&rest _) '(0 0 800 600)))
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
       (should (equal [1 0.55 1.0] (seq-take (wk) 3)))
       (should (>= (aref (wk) 3) 1))
       ;; the look of the dots goes the same way, held in its range
       (let ((neomoon-presence-mail-dot-size 2) (neomoon-presence-mail-clump 5) (neomoon-presence-mail-clump-tokens 0) (neomoon-presence-mail-spread 4))
         (neomoon-presence-wisp-refresh)
         (should (equal [2.0 3.0 2.0 4.0] (alist-get (quote wd) neomoon-presence-test--wisp-uniforms))))
       (should (plist-get (neomoon-presence--wisp-find "a") :roam))
       ;; a switch flipped: the next sync tells the shader, and a wisp at home stops roaming
       (setq neomoon-presence-roam nil neomoon-presence-lantern nil neomoon-presence-lens nil
             neomoon-presence-edge-excursion nil neomoon-presence-flight-speed 2.0)
       (neomoon-presence-wisp-refresh)
       (should (equal [0 0 2.0] (seq-take (wk) 3)))
       (should (<= (aref (wk) 3) -1))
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
      ;; the row of an app that is not loaded (neomoon-play) is not shown
      (should (or (commandp sym) (memq sym (neomoon-settings-vars)) (not (neomoon-presence--panel-row sym)))))
    ;; every effect switch of the group is on the panel
    (dolist (sym '(neomoon-presence-roam neomoon-presence-edge-excursion neomoon-presence-lantern neomoon-presence-lens
                   neomoon-presence-ink neomoon-presence-nibble-spill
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

(provide 'neomoon-presence-test)
;;; neomoon-presence-test.el ends here
