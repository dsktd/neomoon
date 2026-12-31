;;; neomoon-play.el --- a rested wisp's game in the white space -*- lexical-binding: t -*-

;;; Commentary:
;; A wisp that has rested long now and then slides through the white space of the main window, into the gaps
;; between paragraphs and out again, around the text.  Lisp looks once: it measures the text, lays a grid over the
;; window, blocks the cells the text covers and searches a way from gap to gap.  That is the work of a tenth of a
;; second or more, so it is a list of small jobs done in slices of `neomoon-play--slice', with the editor's own work
;; between them, and given up as soon as the text moves.  The shader then moves the wisp along the way's points on
;; its own clock; Lisp ends the game when it is over, or once the text under it changed or scrolled.
;;
;; An app of its own: with `neomoon-play' in `neomoon-apps-disabled' none of this is loaded, and the wisps have
;; neither its shader code nor its uniforms.  It joins them at `neomoon-presence-game' and at the point
;; `neomoon-presence-trip-functions'.

;;; Code:

(require 'cl-lib)
(require 'neomoon-core)
(require 'neomoon-frame)
(require 'neomoon)
(require 'neomoon-presence)

(defcustom neomoon-play t
  "Non-nil: a long-rested wisp now and then slides through the white space.
It threads the gaps between paragraphs of the main window, around the text."
  :type 'boolean :group 'neomoon-presence)

(defconst neomoon-play--slice 0.004 "Seconds of planning at a time.")
(defconst neomoon-play--pause 0.01 "Seconds between two slices, the editor's own.")
(defconst neomoon-play--points 16 "Points of a path at most: four of the layer's uniforms.")
(defconst neomoon-play--gaps 3 "Gaps a game visits at most.")
(defconst neomoon-play--entry 2.4 "Seconds a wisp takes to slide over to its path, as the shader has it.")
(defconst neomoon-play--speed 220.0 "Pixels a second along the path, at flight speed 1.")
(defconst neomoon-play--round 6.0 "Pixels before and after a corner that round it, as the shader has it.")
(defconst neomoon-play--pad 8 "Pixels kept free beside the text.")
(defconst neomoon-play--least 300 "Pixels a path has at least to be worth a game.")

(defvar neomoon-play--plan nil
  "The game being planned, (SEEN PIECE JOBS), or nil.
PIECE does a little work and is non-nil while there is more; each of JOBS
returns the next piece, or nil when it did all itself.")
(defvar neomoon-play--game nil
  "What the game under way was measured on, as `neomoon-play--seen', or nil.
The wisp's own :play is (:start :secs :length :points).")

(defun neomoon-play--seen (id win)
  "What a game of wisp ID in WIN stands on: (ID WINDOW BUFFER TICK START EDGES)."
  (let ((buf (window-buffer win)))
    (list id win buf (buffer-chars-modified-tick buf) (window-start win) (window-inside-pixel-edges win))))

(defun neomoon-play--same-p (seen)
  "Non-nil while the text of SEEN stands where it was."
  (and (window-live-p (nth 1 seen)) (equal seen (neomoon-play--seen (car seen) (nth 1 seen)))))


;;;; The text

(defun neomoon-play--drawn-p (string)
  "Non-nil when the overlay STRING draws something in the text area."
  (and (stringp string) (not (string-blank-p string))
       (not (eq 'margin (car-safe (car-safe (get-text-property 0 'display string)))))))

(defun neomoon-play--opaque-p (beg end)
  "Non-nil when BEG to END shows more than its characters tell.
That is an overlay's string, or an image or a string in place of blanks."
  (or (cl-some (lambda (o) (or (neomoon-play--drawn-p (overlay-get o 'before-string)) (neomoon-play--drawn-p (overlay-get o 'after-string))))
               (overlays-in beg end))
      (cl-loop with p = beg while (< p end)
               for d = (get-char-property p 'display) for q = (next-single-char-property-change p 'display nil end)
               thereis (and (or (stringp d) (eq (car-safe d) 'image) (eq (car-safe (car-safe d)) 'slice))
                            (string-match-p "\\`[ \t\n\u00a0]*\\'" (buffer-substring-no-properties p q)))
               do (setq p q))))

(defun neomoon-play--spans (beg end)
  "The stretches of text (B . E) in the row BEG to END, or t for all of it.
Three blanks part two stretches."
  (or (neomoon-play--opaque-p beg end)
      (save-excursion
        (goto-char beg)
        (cl-loop while (re-search-forward "[^ \t\n]+\\(?:[ \t]\\{1,2\\}[^ \t\n]+\\)*" end t)
                 collect (cons (match-beginning 0) (match-end 0))))))

(defun neomoon-play--children (win)
  "The rects of the child frames over WIN, as the compose box."
  (cl-loop for f in (frame-list)
           when (and (eq (frame-parameter f 'parent-frame) (window-frame win)) (eq t (frame-visible-p f)))
           collect (let ((at (frame-position f)))
                     (list (car at) (cdr at) (+ (car at) (frame-pixel-width f)) (+ (cdr at) (frame-pixel-height f))))))

(defun neomoon-play--measure (win done)
  "A piece that measures the text in WIN, a row or a stretch of one at a time.
DONE gets the rects (X0 Y0 X1 Y1) of the frame that it covers; what cannot
be measured reaches to the edge."
  (pcase-let ((`(,left ,top ,right ,bottom) (window-inside-pixel-edges win)) (h (frame-char-height (window-frame win)))
              (pos (window-start win)) (end (window-end win t)) (row nil) (spans nil) (rects nil))
    (cl-flet ((x (at edge) (let ((v (and at (pos-visible-in-window-p at win t)))) (if (consp v) (+ left (car v)) edge))))
      (lambda ()
        (with-current-buffer (window-buffer win)
          (pcase (pop spans)
            (`(,b ,e ,y0 ,y1) (push (list (x b left) y0 (x e right) y1) rects) t)
            (_ (let* ((v (and (< pos end) (pos-visible-in-window-p pos win t))) (y (if (consp v) (+ (neomoon-fx-top win) (cadr v)) top)))
                 ;; a row ends where the next one starts
                 (pcase row
                   (`(,beg ,y0)
                    (let* ((found (neomoon-play--spans beg pos)) (all (eq found t))
                           (y1 (cond ((< pos end) y) (all bottom) (t (min bottom (+ y0 (* 2 h)))))))
                      (if all (push (list left y0 right y1) rects)
                        (setq spans (cl-loop for (b . e) in found collect (list b (and (< e pos) e) y0 y1)))))))
                 (if (>= pos end) (setq row nil)
                   (setq row (list pos y)
                         pos (save-excursion (goto-char pos) (if (and (= 1 (vertical-motion 1 win)) (> (point) pos)) (point) end))))
                 (or row spans (progn (funcall done (append (neomoon-play--children win) rects)) nil))))))))))


;;;; The way

(defun neomoon-play--grid (edges rects cell)
  "A grid of CELL pixel squares over EDGES, blocked where RECTS are.
\(LEFT TOP CELL COLUMNS ROWS BLOCKED), BLOCKED a bool-vector by row."
  (pcase-let* ((`(,left ,top ,right ,bottom) edges)
               (cols (max 0 (/ (- right left) cell))) (rows (max 0 (/ (- bottom top) cell))) (blocked (make-bool-vector (* cols rows) nil)))
    (pcase-dolist (`(,x0 ,y0 ,x1 ,y1) rects)
      (cl-loop for r from (max 0 (floor (- y0 top) cell)) to (min (1- rows) (floor (- y1 top 1) cell)) do
               (cl-loop for c from (max 0 (floor (- x0 left neomoon-play--pad) cell))
                        to (min (1- cols) (floor (+ (- x1 left 1) neomoon-play--pad) cell))
                        do (aset blocked (+ c (* r cols)) t))))
    (list left top cell cols rows blocked)))

(defun neomoon-play--xy (grid i)
  "The middle (X . Y) of cell I of GRID on the frame."
  (pcase-let ((`(,left ,top ,cell ,cols) grid))
    (cons (+ left (* cell (% i cols)) (/ cell 2)) (+ top (* cell (/ i cols)) (/ cell 2)))))

(defun neomoon-play--over (n fn)
  "A piece that calls FN with 0 to N-1, some at a time."
  (let ((i 0))
    (lambda ()
      (let ((stop (min n (+ i 64))))
        (while (< i stop) (funcall fn i) (setq i (1+ i)))
        (< i n)))))

(defun neomoon-play--flood (grid from to done)
  "A piece that finds the shortest ways in GRID from the cell FROM.
DONE gets a vector: for each cell the one before it on the way, nil where
none leads.  With TO it stops once it is there."
  (let* ((cols (nth 3 grid)) (blocked (nth 5 grid)) (n (* cols (nth 4 grid)))
         (prev (make-vector n nil)) (queue (make-vector n 0)) (head 0) (end 1))
    (aset prev from from)
    (aset queue 0 from)
    (lambda ()
      (let ((left 64))
        (while (and (> left 0) (< head end) (not (and to (aref prev to))))
          (let* ((i (aref queue head)) (c (% i cols)) (k 0))
            (setq head (1+ head) left (1- left))
            (while (< k 4)
              (let ((j (cond ((= k 0) (if (> c 0) (1- i) -1)) ((= k 1) (if (< c (1- cols)) (1+ i) -1)) ((= k 2) (- i cols)) (t (+ i cols)))))
                (when (and (>= j 0) (< j n) (not (aref prev j)) (not (aref blocked j)))
                  (aset prev j i)
                  (aset queue end j)
                  (setq end (1+ end))))
              (setq k (1+ k)))))
        (or (= left 0) (progn (funcall done prev) nil))))))

(defun neomoon-play--open-p (grid a b)
  "Non-nil when the straight line from cell A to cell B of GRID is free."
  (pcase-let* ((`(,_ ,_ ,_ ,cols ,_ ,blocked) grid) (ca (% a cols)) (ra (/ a cols)) (dc (- (% b cols) ca)) (dr (- (/ b cols) ra))
               (n (* 4 (max 1 (abs dc) (abs dr)))))
    (cl-loop for i from 0 to n
             never (aref blocked (+ (floor (+ ca 0.5 (/ (* dc i 1.0) n))) (* cols (floor (+ ra 0.5 (/ (* dr i 1.0) n)))))))))

(defun neomoon-play--way (grid prev to done)
  "A piece that pulls the way to cell TO of GRID straight, a corner at a time.
PREV is the flood that found it; DONE gets its corners, without the first."
  (let ((cells (list to)) (corners nil) (i 0) way last)
    (while (/= (car cells) (aref prev (car cells))) (push (aref prev (car cells)) cells))
    (setq way (vconcat cells) last (1- (length way)))
    (lambda ()
      (if (>= i last) (progn (funcall done (nreverse corners)) nil)
        ;; the next corner: strides that double while the line is free and halve when it is not
        (let ((far (1+ i)) (stride 1))
          (while (> stride 0)
            (if (and (<= (+ far stride) last) (neomoon-play--open-p grid (aref way i) (aref way (+ far stride))))
                (setq far (+ far stride) stride (* 2 stride))
              (setq stride (/ stride 2))))
          (push (aref way far) corners)
          (setq i far))
        t))))

(defun neomoon-play--gap-p (grid i)
  "Non-nil when the free cell I of GRID is the inner end of a gap in the text.
It has text a line above and below, and text or the edge at its left."
  (pcase-let ((`(,_ ,_ ,_ ,cols ,rows ,blocked) grid))
    (cl-flet ((text (i) (and (>= i 0) (< i (* cols rows)) (aref blocked i))))
      (and (or (zerop (% i cols)) (text (1- i)))
           (cl-loop for k from 1 to 3 thereis (text (- i (* k cols))))
           (cl-loop for k from 1 to 3 thereis (text (+ i (* k cols))))))))

(defun neomoon-play--goals (grid from)
  "Some of the cells FROM of GRID to visit, down the window or up.
Each is the one furthest left of five picked at random, so it is seldom a
mere notch between two line ends."
  (let ((cols (nth 3 grid)) goals)
    (while (and from (< (length goals) neomoon-play--gaps))
      (let ((g (car (sort (cl-loop repeat 5 collect (nth (random (length from)) from)) (lambda (a b) (< (% a cols) (% b cols)))))))
        (push g goals)
        (setq from (cl-remove-if (lambda (i) (< (abs (- (/ i cols) (/ g cols))) 3)) from))))
    (sort goals (if (zerop (random 2)) #'< #'>))))

(defun neomoon-play--length (points)
  "The length of the way along POINTS, in pixels."
  (cl-loop for (a b) on points while b sum (sqrt (neomoon-presence--wisp-dist2 (car a) (cdr a) (car b) (cdr b)))))

(defun neomoon-play--along (points d)
  "The place D pixels along POINTS."
  (cl-loop for (a b) on points while b
           for len = (sqrt (neomoon-presence--wisp-dist2 (car a) (cdr a) (car b) (cdr b)))
           when (<= d len) return (let ((f (if (> len 0) (/ d len) 0.0)))
                                    (cons (+ (car a) (* f (- (car b) (car a)))) (+ (cdr a) (* f (- (cdr b) (cdr a))))))
           do (setq d (- d len))
           finally return (let ((end (car (last points)))) (cons (float (car end)) (float (cdr end))))))

(defun neomoon-play--at (points length d)
  "Where the shader draws a wisp D pixels along POINTS of LENGTH in all.
The Lisp twin of `wplay': the middle of the places a little behind and
ahead, which rounds the corners."
  (let ((a (neomoon-play--along points (max 0.0 (- d neomoon-play--round))))
        (b (neomoon-play--along points (min length (+ d neomoon-play--round)))))
    (cons (/ (+ (car a) (car b)) 2.0) (/ (+ (cdr a) (cdr b)) 2.0))))

(defun neomoon-play--hit-p (points length rects d)
  "Non-nil when a wisp D pixels along POINTS of LENGTH is on one of RECTS."
  (let ((p (neomoon-play--at points length d)))
    (cl-some (lambda (r) (and (< (nth 0 r) (car p) (nth 2 r)) (< (nth 1 r) (cdr p) (nth 3 r)))) rects)))


;;;; Planning

(defun neomoon-play--jobs (win at begin)
  "The jobs that plan a game in WIN for a wisp at AT; BEGIN gets its points.
One throws nil to `neomoon-play' when there is no room."
  (let ((edges (window-inside-pixel-edges win)) (cell (max 6 (/ (frame-char-height (window-frame win)) 2)))
        rects grid near least prev gaps free goals cells points length)
    (append
     (list (lambda () (neomoon-play--measure win (lambda (r) (setq rects r))))
           (lambda ()
             (setq grid (neomoon-play--grid edges rects cell))
             (neomoon-play--over (length (nth 5 grid))
                                 (lambda (i)
                                   (unless (aref (nth 5 grid) i)
                                     (let* ((p (neomoon-play--xy grid i)) (d (neomoon-presence--wisp-dist2 (car p) (cdr p) (car at) (cdr at))))
                                       (when (or (null least) (< d least)) (setq least d near i)))))))
           (lambda ()
             (unless near (throw 'neomoon-play nil))
             (setq cells (list near))
             (neomoon-play--flood grid near nil (lambda (p) (setq prev p))))
           (lambda ()
             (neomoon-play--over (length prev)
                                 (lambda (i)
                                   (when (aref prev i)
                                     (when (zerop (% i 7)) (push i free))   ; without a gap any cells do
                                     (when (neomoon-play--gap-p grid i) (push i gaps))))))
           (lambda () (setq goals (neomoon-play--goals grid (or gaps free))) nil))
     (cl-loop repeat neomoon-play--gaps append
              (list (lambda ()
                      (when (and goals (< (length cells) neomoon-play--points))
                        (neomoon-play--way grid prev (car goals) (lambda (way) (setq cells (append cells way))))))
                    (lambda () (when (cdr goals) (neomoon-play--flood grid (car goals) (cadr goals) (lambda (p) (setq prev p)))))
                    (lambda () (pop goals) nil)))
     (list (lambda ()
             (setq points (mapcar (lambda (i) (neomoon-play--xy grid i)) (seq-take cells neomoon-play--points)) length (neomoon-play--length points))
             (unless (and (> length neomoon-play--least) (cl-every (lambda (p) (and (< -1 (car p) 4096) (< -1 (cdr p) 4096))) points))
               (throw 'neomoon-play nil))
             (neomoon-play--over (1+ (floor length 4))
                                 (lambda (i) (when (neomoon-play--hit-p points length rects (* 4 i)) (throw 'neomoon-play nil)))))
           (lambda () (funcall begin points) nil)))))

(defun neomoon-play--step ()
  "Plan for one slice, then again soon; give up once the text moved.
A key waiting ends the slice at once."
  (pcase (prog1 neomoon-play--plan (setq neomoon-play--plan nil))   ; an error ends the plan too
    ((and `(,seen ,piece ,jobs) (guard (and (not neomoon-reduced-motion) (neomoon-play--same-p seen))))
     (let ((until (+ (float-time) neomoon-play--slice)))
       (when (catch 'neomoon-play
               (while (and (or piece jobs) (< (float-time) until) (not (input-pending-p)))
                 (if piece (unless (funcall piece) (setq piece nil)) (setq piece (funcall (pop jobs)))))
               (or piece jobs))
         (setq neomoon-play--plan (list seen piece jobs))
         (neomoon-defer #'neomoon-play--step neomoon-play--pause 'neomoon-play-plan))))))

(defun neomoon-play--start (w)
  "Plan a game of the resting wisp W in the main window; non-nil when it may.
It begins by itself once planned, if there is room."
  (when-let* (((not (or neomoon-reduced-motion neomoon-play--game neomoon-play--plan)))
              (win (or (neomoon-region-window 'main) (selected-window)))
              ((eq (window-frame win) (neomoon-presence--wisp-frame)))
              (id (plist-get w :id)) (seen (neomoon-play--seen id win)))
    (setq neomoon-play--plan
          (list seen nil (neomoon-play--jobs win (neomoon-presence--wisp-drawn-at w) (lambda (points) (neomoon-play--begin seen points)))))
    (neomoon-defer #'neomoon-play--step neomoon-play--pause 'neomoon-play-plan)
    t))

(defun neomoon-play--trip (w)
  "Maybe have the rested wisp W play instead of a stroll; non-nil when it does."
  (and neomoon-play (< (random 100) (* 60 (neomoon-presence-temper (plist-get w :id) 'energy))) (neomoon-play--start w)))


;;;; The game

(defconst neomoon-play--hooks '(post-command-hook neomoon-scroll-functions window-size-change-functions)
  "Where a game looks whether its text moved, only while there is one.")

(defun neomoon-play--begin (seen points)
  "Send the wisp of SEEN along POINTS, unless it has something else to do now."
  (when-let* ((id (car seen)) (w (neomoon-presence--wisp-find id)) ((memql (plist-get w :mood) '(0 3))))
    (let* ((now (float-time)) (at (neomoon-presence--wisp-drawn-at w)) (length (neomoon-play--length points)) (end (car (last points)))
           (secs (max 5.0 (/ length (* neomoon-play--speed (max 0.1 neomoon-presence-flight-speed)))))
           (whole (+ neomoon-play--entry secs)))
      ;; the trip holds the wisp at the path's end, so whatever else claims it ends the game
      (setf (alist-get id neomoon-presence--trips nil nil #'equal) (cons end (+ now whole 1)))
      (setq neomoon-play--game seen)
      (neomoon-presence-wisp-refresh)
      (setq w (neomoon-presence--wisp-find id))
      (if (not (and w (equal end (plist-get w :to)) (eql 0 (plist-get w :mood)) (not (plist-get w :fade))))
          (neomoon-play--end)
        (plist-put w :from (cons (round (car at)) (round (cdr at))))
        (plist-put w :hop now)
        (plist-put w :play (list :start (+ now neomoon-play--entry) :secs secs :length length :points points))
        (dolist (hook neomoon-play--hooks) (add-hook hook #'neomoon-play--check))
        (neomoon-presence--wisp-show)
        (neomoon-defer #'neomoon-play--end whole 'neomoon-play)))))

(defun neomoon-play--place (w)
  "Where the shader draws the playing wisp W now."
  (cl-flet ((ease (x) (let ((x (max 0.0 (min 1.0 x)))) (* x x (- 3 (* 2 x))))))
    (let* ((now (float-time)) (play (plist-get w :play)) (length (plist-get play :length)) (from (plist-get w :from))
           (at (neomoon-play--at (plist-get play :points) length
                                 (* length (ease (/ (- now (plist-get play :start)) (plist-get play :secs))))))
           (y (ease (/ (- now (plist-get w :hop)) neomoon-play--entry))))
      (cons (+ (car from) (* y (- (car at) (car from)))) (+ (cdr from) (* y (- (cdr at) (cdr from))))))))

(defun neomoon-play--forget ()
  "Drop the game under way or planned, and the trip that holds its wisp."
  (mapc #'neomoon-sched-cancel '(neomoon-play neomoon-play-plan))
  (dolist (hook neomoon-play--hooks) (remove-hook hook #'neomoon-play--check))
  (setq neomoon-presence--trips (cl-remove (car neomoon-play--game) neomoon-presence--trips :key #'car :test #'equal)
        neomoon-play--game nil neomoon-play--plan nil))

(defun neomoon-play--end ()
  "End the game under way: its wisp goes home from where it is."
  (when neomoon-play--game
    (neomoon-play--forget)
    (neomoon-presence-wisp-refresh)))

(defun neomoon-play--check (&rest _)
  "End the game when the text it was measured on moved, or its wisp left it."
  (when neomoon-play--game
    (unless (and (neomoon-play--same-p neomoon-play--game) (plist-get (neomoon-presence--wisp-find (car neomoon-play--game)) :play))
      (neomoon-play--end))))

(defun neomoon-play-now ()
  "Let a resting wisp play in the white space of the main window now."
  (interactive)
  (when neomoon-reduced-motion (user-error "Reduced motion is on"))
  (neomoon-play--end)
  (neomoon-play--forget)
  (neomoon-play--start (or (cl-find-if (lambda (w) (and (memql (plist-get w :mood) '(0 3)) (not (plist-get w :fade)))) neomoon-presence--wisps)
                           (user-error "No wisp is at rest"))))


;;;; The shader

(defun neomoon-play--uniforms ()
  "The path of the wisp that plays, or zeros.
wg is (start, seconds, length, points); wp0 to wp3 hold the points."
  (let* ((play (cl-some (lambda (w) (plist-get w :play)) neomoon-presence--wisps)) (points (plist-get play :points)))
    (cons (cons 'wg (if play (vector (neomoon-fx-time (plist-get play :start)) (plist-get play :secs) (plist-get play :length) (length points))
                      [0 0 0 0]))
          (cl-loop for i below (/ neomoon-play--points 4)
                   collect (cons (intern (format "wp%d" i))
                                 (cl-loop with v = (make-vector 4 0) for k below 4 for p = (nth (+ k (* 4 i)) points)
                                          when p do (aset v k (float (+ (car p) (* 4096 (cdr p)))))
                                          finally return v))))))

(defconst neomoon-play--wgsl "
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
" "WGSL: where the wisp that plays is.")

(setq neomoon-presence-game
      (list :wgsl neomoon-play--wgsl :uniforms #'neomoon-play--uniforms :place #'neomoon-play--place :drop #'neomoon-play--forget))

(neomoon-app neomoon-play
  :points ((neomoon-presence-trip-functions . neomoon-play--trip)))

(provide 'neomoon-play)
;;; neomoon-play.el ends here
