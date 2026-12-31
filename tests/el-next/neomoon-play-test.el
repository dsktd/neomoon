;;; neomoon-play-test.el --- a rested wisp's game in the white space -*- lexical-binding: t -*-

;; The renderer and the window's geometry are stubbed: 8 by 16 px a character in a window (0 0 800 480).

(require 'ert)
(require 'neomoon-play)

(defvar neomoon-play-test--uniforms nil "The last value written to each uniform, an alist.")

(defconst neomoon-play-test--page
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

(defmacro neomoon-play-test--with (text &rest body)
  "Run BODY with TEXT in the main window; session \"a\" is at rest and its wisp is out."
  (declare (indent 1))
  `(with-temp-buffer
     (insert ,text)
     (goto-char (point-min))
     (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
           (neomoon-fx--on nil) (neomoon-fx--subs nil) (neomoon-fx--origin nil) (neomoon-fx--refused nil) (neomoon-fx--marks nil)
           (neomoon-fx-compile 0) (neomoon-fx--held 0)
           (neomoon-fx--sent (make-hash-table :test #'eq)) (neomoon-sched--pending (make-hash-table :test #'equal))
           (neomoon-presence--wisps nil) (neomoon-presence--wisp-sub nil) (neomoon-presence--wisp-changed nil) (neomoon-presence--trips nil)
           (neomoon-presence--trip-next 0) (neomoon-presence--temper (make-hash-table :test #'equal)) (neomoon-presence--temper-dirty nil)
           (neomoon-presence-trip-functions '(neomoon-play--trip)) (neomoon-play--game nil) (neomoon-play--plan nil) (neomoon-play t)
           (neomoon-reduced-motion nil) (neomoon-presence-whimsy t) (neomoon-presence-flight-speed 1.0) (neomoon-presence-mail nil)
           (neomoon-play-test--uniforms nil) (buf (current-buffer)) (start 1))
       (cl-letf (((symbol-function 'neomoon-fx-available-p) #'always)
                 ((symbol-function 'neomoon-presence--temper-save) #'ignore)
                 ((symbol-function 'neomacs-frame-shader) (lambda (&rest _) (float-time)))
                 ((symbol-function 'neomacs-frame-shader-set-uniform) (lambda (n v) (setf (alist-get n neomoon-play-test--uniforms) v)))
                 ((symbol-function 'neomoon-region-window) (lambda (&rest _) (selected-window)))
                 ((symbol-function 'window-buffer) (lambda (&rest _) buf))
                 ((symbol-function 'window-start) (lambda (&rest _) start))
                 ((symbol-function 'window-end) (lambda (&rest _) (point-max)))
                 ((symbol-function 'window-inside-pixel-edges) (lambda (&rest _) (list 0 0 800 480)))
                 ((symbol-function 'window-pixel-edges) (lambda (&rest _) (list 0 0 800 480)))
                 ((symbol-function 'frame-char-height) (lambda (&rest _) 16))
                 ((symbol-function 'frame-pixel-width) (lambda (&rest _) 800))
                 ((symbol-function 'frame-pixel-height) (lambda (&rest _) 480))
                 ((symbol-function 'vertical-motion) (lambda (&rest _) (if (and (zerop (forward-line 1)) (bolp)) 1 0)))
                 ((symbol-function 'pos-visible-in-window-p)
                  (lambda (pos &rest _) (save-excursion (goto-char pos) (list (* 8 (- pos (line-beginning-position)))
                                                                              (* 16 (1- (line-number-at-pos pos))))))))
         (unwind-protect
             (progn
               (neomoon-play-test--session "idle")
               (neomoon-presence-wisp-start)
               ,@body)
           (neomoon-presence-wisp-stop)
           (maphash (lambda (_ timer) (cancel-timer timer)) neomoon-sched--pending))))))

(defun neomoon-play-test--session (state)
  (neomoon-state-load "session/a" `((session (state . ,state)) (turns) (permissions) (blocks))))

(defun neomoon-play-test--wisp () (neomoon-presence--wisp-find "a"))

(defun neomoon-play-test--run (name)
  "Run the queued job NAME now."
  (let ((timer (gethash name neomoon-sched--pending)))
    (should timer)
    (cancel-timer timer)
    (funcall (timer--function timer))))

(defun neomoon-play-test--begin (w)
  "Plan a game of W to its end; non-nil when it then plays."
  (when (neomoon-play--start w)
    (while neomoon-play--plan (neomoon-play-test--run 'neomoon-play-plan))
    (and neomoon-play--game (plist-get (neomoon-play-test--wisp) :play) t)))

(defun neomoon-play-test--rects ()
  "The rects of the text in the window."
  (let* (rects (piece (neomoon-play--measure (selected-window) (lambda (r) (setq rects r)))))
    (while (funcall piece))
    rects))

(ert-deftest neomoon-play-the-text-of-a-window-is-its-runs-of-words ()
  (neomoon-play-test--with "one two\n\n  in    apart\nend"
    (let ((rects (neomoon-play-test--rects)))
      (should (member '(0 0 56 16) rects))
      (should (member '(16 32 32 48) rects))      ; three blanks part two runs
      (should (member '(64 32 104 48) rects))
      (should (cl-find-if (lambda (r) (and (= 0 (nth 0 r)) (= 48 (nth 1 r)) (= 800 (nth 2 r)))) rects)) ; not measured: to the edge
      (should-not (cl-find-if (lambda (r) (= 16 (nth 1 r))) rects)))
    ;; what is drawn over blanks fills its row
    (let ((o (make-overlay 9 9))) (overlay-put o 'after-string "shown")
         (should (eq t (neomoon-play--spans 9 10)))
         (overlay-put o 'after-string (propertize "x" 'display '((margin left-margin) "x")))
         (should-not (neomoon-play--spans 9 10)))))

(ert-deftest neomoon-play-the-grid-is-blocked-under-the-text-and-free-beside-it ()
  (let ((grid (neomoon-play--grid '(100 50 180 130) '((100 66 124 82)) 8)))
    (should (equal '(100 50 8 10 10) (seq-take grid 5)))
    (cl-flet ((at (c r) (aref (nth 5 grid) (+ c (* r 10)))))
      (should (at 0 2)) (should (at 2 3))
      (should (at 3 2))                                       ; the pad beside it
      (should-not (at 4 2)) (should-not (at 0 1)) (should-not (at 0 4)))
    (should (equal '(104 . 54) (neomoon-play--xy grid 0)))
    (should-not (neomoon-play--open-p grid 0 50))
    (should (neomoon-play--open-p grid 5 55))))

(ert-deftest neomoon-play-the-way-never-crosses-the-text ()
  (let ((seen 0) (deep 0))
    (dotimes (i 15)
      (neomoon-play-test--with neomoon-play-test--page
        (random (format "play %d" i))
        (let ((rects (neomoon-play-test--rects)))
          (when (neomoon-play-test--begin (neomoon-play-test--wisp))
            (let* ((play (plist-get (neomoon-play-test--wisp) :play)) (points (plist-get play :points)) (length (plist-get play :length)))
              (cl-incf seen)
              (should (<= 2 (length points) neomoon-play--points))
              (should (> length neomoon-play--least))
              (cl-loop for d from 0 to length by 3 do (should-not (neomoon-play--hit-p points length rects d)))
              ;; it goes into a gap: some of the way is between two lines of text, left of where they end
              (when (cl-some (lambda (p) (< (car p) 300)) points) (cl-incf deep)))))))
    (random t)
    (should (> seen 11))
    (should (> deep (* 0.8 seen)))
    ;; a path over the text is told apart
    (should (neomoon-play--hit-p '((4 . 100) (4 . 4) (700 . 4)) 792 '((0 0 500 16)) 200))))

(ert-deftest neomoon-play-a-window-full-of-text-has-no-room ()
  (neomoon-play-test--with (mapconcat (lambda (_) (make-string 100 ?x)) (number-sequence 1 30) "\n")
    (should-not (neomoon-play-test--begin (neomoon-play-test--wisp)))
    (should-not neomoon-play--game)
    (should-not neomoon-presence--trips)))

(ert-deftest neomoon-play-planning-gives-way-to-a-key-and-ends-when-the-text-moves ()
  (neomoon-play-test--with neomoon-play-test--page
    (should (neomoon-play--start (neomoon-play-test--wisp)))
    (should-not (neomoon-play--start (neomoon-play-test--wisp)))   ; one at a time
    ;; with a key waiting a slice does nothing, and the next one is queued
    (let ((jobs (length (nth 2 neomoon-play--plan))))
      (cl-letf (((symbol-function 'input-pending-p) #'always)) (neomoon-play-test--run 'neomoon-play-plan))
      (should (= jobs (length (nth 2 neomoon-play--plan))))
      (should (gethash 'neomoon-play-plan neomoon-sched--pending)))
    (goto-char (point-max)) (insert "x")
    (neomoon-play-test--run 'neomoon-play-plan)
    (should-not neomoon-play--plan)
    (should-not (gethash 'neomoon-play-plan neomoon-sched--pending))
    (should-not neomoon-play--game)))

(ert-deftest neomoon-play-the-shader-gets-the-path-and-the-twin-follows-it-to-its-end ()
  (neomoon-play-test--with neomoon-play-test--page
    (random "play")
    (should (neomoon-play-test--begin (neomoon-play-test--wisp)))
    (random t)
    (let* ((w (neomoon-play-test--wisp)) (play (plist-get w :play)) (points (plist-get play :points))
           (wg (alist-get 'wg neomoon-play-test--uniforms)) (hop (plist-get w :hop)))
      (cl-flet ((near (at p) (< (neomoon-presence--wisp-dist2 (car p) (cdr p) (car at) (cdr at)) 40))
                (place (at) (cl-letf (((symbol-function 'float-time) (lambda (&rest _) at))) (neomoon-presence--wisp-drawn-at w))))
        (should (= 7 (% (/ (truncate (neomoon-presence--wisp-pack w)) 32768) 8)))
        (should (= (length points) (aref wg 3)))
        (should (= (plist-get play :length) (aref wg 2)))
        (cl-loop for p in points for i from 0
                 for v = (truncate (aref (alist-get (intern (format "wp%d" (/ i 4))) neomoon-play-test--uniforms) (% i 4)))
                 do (should (equal p (cons (% v 4096) (/ v 4096)))))
        ;; from where it was, onto the path once it slid over, to the path's end
        (should (near (plist-get w :from) (place hop)))
        (should (near (car points) (place (+ hop neomoon-play--entry))))
        (should (near (car (last points)) (place (+ hop 1000)))))
      ;; the clock of the shader starts again and a tool call flickers: neither touches the game
      (neomoon-presence--wisp-rebase 'before) (neomoon-presence--wisp-rebase 'after)
      (should-not (neomoon-presence--react "a" 'flicker))
      (should (eq play (plist-get w :play)))
      (should (= hop (plist-get w :hop)))
      (should (memq #'neomoon-play--check post-command-hook))
      ;; over: home again, the uniforms are empty and nothing looks any more
      (neomoon-play-test--run 'neomoon-play)
      (should-not (plist-get (neomoon-play-test--wisp) :play))
      (should-not neomoon-presence--trips)
      (should-not (memq #'neomoon-play--check post-command-hook))
      (should (equal (neomoon-presence--wisp-corner) (plist-get (neomoon-play-test--wisp) :to)))
      (should (equal [0 0 0 0] (alist-get 'wg neomoon-play-test--uniforms))))))

(ert-deftest neomoon-play-ends-when-the-text-moves-or-the-wisp-is-held-or-has-work ()
  (dolist (what '(type scroll grab work))
    (neomoon-play-test--with neomoon-play-test--page
      (random "play")
      (should (neomoon-play-test--begin (neomoon-play-test--wisp)))
      (random t)
      (neomoon-play--check)
      (should (plist-get (neomoon-play-test--wisp) :play))
      (pcase what
        ('type (goto-char (point-max)) (insert "x") (neomoon-play--check))
        ('scroll (setq start 20) (neomoon-play--check))
        ('grab (neomoon-presence--wisp-hold (neomoon-play-test--wisp) '(30 . 40)))
        ('work (neomoon-play-test--session "running") (neomoon-presence--wisp-sync) (neomoon-play--check)))
      (should-not (plist-get (neomoon-play-test--wisp) :play))
      (should-not neomoon-play--game)
      (should-not neomoon-presence--trips)
      (should-not (gethash 'neomoon-play neomoon-sched--pending)))))

(ert-deftest neomoon-play-is-a-trip-of-a-rested-wisp-with-a-switch ()
  (neomoon-play-test--with neomoon-play-test--page
    (plist-put (neomoon-play-test--wisp) :rest (- (float-time) 400))
    (cl-letf (((symbol-function 'random) (lambda (&optional _) 0))
              ((symbol-function 'neomoon-presence--trip-spot) (lambda (&rest _) nil)))
      (let ((neomoon-play nil)) (neomoon-presence--trip-maybe))
      (let ((neomoon-presence-whimsy nil)) (neomoon-presence--trip-maybe))
      (let ((neomoon-reduced-motion t)) (neomoon-presence--trip-maybe))
      (should-not neomoon-play--plan)
      (neomoon-presence--trip-maybe)
      (should neomoon-play--plan)
      (should (> neomoon-presence--trip-next (float-time))))
    (let ((neomoon-reduced-motion t)) (should-error (neomoon-play-now) :type 'user-error))))

(ert-deftest neomoon-play-the-wisps-have-its-code-only-with-it ()
  (let ((layer (plist-get (alist-get 'wisp neomoon-fx--defs) :layer)))
    (should (string-search "u_wp0" (funcall layer)))
    (let ((neomoon-presence-game nil))
      (should-not (string-search "u_wp0" (funcall layer)))
      (should (string-search "fn wplay(" (funcall layer))))))

(provide 'neomoon-play-test)
;;; neomoon-play-test.el ends here
