;;; neomoon-frame-test.el --- the room, regions and shapes, the GPU effects and the confirm gestures -*- lexical-binding: t -*-

(require 'ert)
(require 'cl-lib)
(require 'neomoon-view)
(require 'neomoon-frame)
(require 'neomoon-transcript)
(require 'neomoon)


;;;; Room

(ert-deftest neomoon-theme-room-is-the-desktops-on-a-wide-graphic-frame ()
  (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
            ((symbol-function 'frame-width) (lambda (&rest _) 200)))
    (should (eq (neomoon-frame--room) neomoon-frame-room-desk))
    (let ((neomoon-region-wide-cols most-positive-fixnum)) (should (eq (neomoon-frame--room) neomoon-frame-room))))
  (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
            ((symbol-function 'frame-width) (lambda (&rest _) 80)))
    (should (eq (neomoon-frame--room) neomoon-frame-room))))

(ert-deftest neomoon-frame-fixed-pitch-is-the-default-font ()
  "fixed-pitch inherits default, whatever family default gets later (12-12)."
  (should (eq (face-attribute 'fixed-pitch :inherit nil) 'default))
  (should (eq (face-attribute 'fixed-pitch :family nil) 'unspecified)))


;;;; Regions and shapes

(neomoon-defview neomoon-region-test-view
  :reads '(("r"))
  :nodes (lambda (arg) (list (cons 'k (format "%s:%s" arg (neomoon-get "r" 'v)))))
  :draw (lambda (d _) (concat d "\n"))
  :args (lambda () '("one" "two")))

(defmacro neomoon-region-test--with (&rest body)
  "Run BODY with a fresh replica and the frame to itself."
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
         (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-region--defaults nil)
         (neomoon-region--homes nil) (neomoon-region--hidden nil) (neomoon-region-start-hidden nil)
         (display-buffer-alist display-buffer-alist))
     (neomoon-state-load "r" '((v . "x")))
     (save-window-excursion
       (unwind-protect (progn (neomoon-region-apply 'wide) ,@body)
         (let ((ignore-window-parameters t)) (delete-other-windows))
         (mapc #'kill-buffer (seq-filter (lambda (b) (string-prefix-p "*nm:" (buffer-name b)))
                                         (buffer-list)))))))

(ert-deftest neomoon-region-menu-leaves-the-regions-alone ()
  "A transient menu gets its own window in every shape; closing it gives the rows back."
  (dolist (shape '(wide tall slim narrow))
    (neomoon-region-test--with
     (neomoon-region-apply shape)
     (let* ((main (neomoon-region-window 'main)) (foot (neomoon-region-window 'foot))
            (state (lambda () (mapcar (lambda (w) (list w (window-buffer w) (window-total-height w))) (list main foot))))
            (before (funcall state)) (menu (get-buffer-create " *transient*")))
       (unwind-protect
           (let ((w (display-buffer menu '(display-buffer-in-side-window
                                           (side . bottom) (dedicated . t) (inhibit-same-window . t)))))
             (should (window-live-p w))
             (should-not (memq w (list main foot)))
             (should-not (window-parameter w 'window-side))
             (should (eq (window-buffer main) (nth 1 (car before))))
             (should (equal (nth 1 (funcall state)) (nth 1 before)))
             (delete-window w)
             (should (equal (funcall state) before)))
         (kill-buffer menu))))))

(ert-deftest neomoon-region-a-file-opened-from-a-side-goes-to-main ()
  "find-file from a side region shows the file in the main window and splits nothing."
  (dolist (shape '(wide tall slim narrow))
    (dolist (from '(foot work stage))
      (neomoon-region-test--with
       (neomoon-region-apply shape)
       (when-let* ((side (neomoon-region-window from)) ((window-parameter side 'window-side)))
         (let ((windows (window-list nil 'no-minibuf (frame-first-window))) (main (neomoon-region-window 'main))
               (shown (window-buffer side)) (file (find-file-noselect "AGENTS.md")))
           (unwind-protect
               (progn (select-window side)
                      (pop-to-buffer-same-window file)
                      (should (eq (selected-window) main))
                      (should (eq (window-buffer main) file))
                      (should (eq (window-buffer side) shown))
                      (should (equal (window-list nil 'no-minibuf (frame-first-window)) windows)))
             (kill-buffer file))))))))

(ert-deftest neomoon-region-wide-lays-out-its-three-regions ()
  "Every shape has the foot, the compose box under the main window."
  (neomoon-region-test--with
   (should (equal (neomoon-region-leaves (alist-get 'wide neomoon-region--shapes))
                  '(work stage foot main)))
   (dolist (r '(work main stage foot)) (should (window-live-p (neomoon-region-window r))))
   (should (= 4 (length (window-list nil 'no-minibuf))))
   (dolist (r '(work stage))
     (should (window-parameter (neomoon-region-window r) 'window-side))
     (should (window-parameter (neomoon-region-window r) 'no-delete-other-windows)))
   (should-not (window-parameter (neomoon-region-window 'main) 'window-side))
   (let ((main (neomoon-region-window 'main)) (work (neomoon-region-window 'work)))
     (should (< (abs (- (window-total-width work) (round (* 0.19 (frame-width))))) 2))
     (should (>= (window-total-width main) (window-total-width work)))
     (should (< (abs (- (window-total-width (neomoon-region-window 'stage)) (round (* 0.32 (frame-width))))) 2)))))

(ert-deftest neomoon-region-shows-the-default-and-then-the-pin ()
  (neomoon-region-test--with
   (neomoon-region-default 'main (lambda () (get-buffer-create "*nm:default*")))
   (neomoon-region-update)
   (should (equal (buffer-name (window-buffer (neomoon-region-window 'main))) "*nm:default*"))
   (neomoon-region-pin 'main 'neomoon-region-test-view "two")
   (should (equal (buffer-name (window-buffer (neomoon-region-window 'main)))
                  "*nm:neomoon-region-test-view two*"))
   (should (equal (neomoon-get "ui/regions" 'main) "neomoon-region-test-view two"))
   (should (equal (with-current-buffer (window-buffer (neomoon-region-window 'main))
                    (substring-no-properties (buffer-string)))
                  "two:x\n"))
   (neomoon-region-pin 'main nil)
   (should (equal (buffer-name (window-buffer (neomoon-region-window 'main))) "*nm:default*"))))

(ert-deftest neomoon-region-a-closed-side-window-stays-closed-until-summoned ()
  (neomoon-region-test--with
   (let ((main (neomoon-region-window 'main)))
     (select-window main)
     (select-window (split-window-right))
     (delete-window)
     (should (= 4 (length (window-list nil 'no-minibuf))))
     (delete-window (neomoon-region-window 'stage))
     (neomoon-region-update)
     (should-not (neomoon-region-window 'stage))
     (should (= 3 (length (window-list nil 'no-minibuf))))
     (should (eq main (neomoon-region-window 'main)))
     (neomoon-region-show 'stage)
     (should (window-live-p (neomoon-region-window 'stage))))))

(ert-deftest neomoon-region-delete-other-windows-keeps-the-side-windows ()
  (neomoon-region-test--with
   (let ((main (neomoon-region-window 'main)))
     (select-window main)
     (split-window-right)
     (should (= 5 (length (window-list nil 'no-minibuf))))
     (delete-other-windows)
     (should (= 4 (length (window-list nil 'no-minibuf))))
     (dolist (r '(work stage)) (should (window-live-p (neomoon-region-window r))))
     (should (window-live-p (neomoon-region-window 'main))))))

(ert-deftest neomoon-region-a-view-opened-with-pop-to-buffer-lands-in-its-region ()
  (neomoon-region-test--with
   (neomoon-region-pin 'stage 'neomoon-region-test-view "one")
   (neomoon-region-pin 'stage nil)
   (should-not (equal (buffer-name (window-buffer (neomoon-region-window 'stage)))
                      "*nm:neomoon-region-test-view one*"))
   (let ((buf (pop-to-buffer (neomoon-view-open 'neomoon-region-test-view "one"))))
     (should (eq buf (window-buffer (neomoon-region-window 'stage))))
     (should (eq (selected-window) (neomoon-region-window 'stage))))
   ;; a buffer no region owns goes to the main area, never a side window
   (let ((other (get-buffer-create "*nm:unowned*")))
     (should-not (window-parameter (display-buffer other) 'window-side)))))

(ert-deftest neomoon-region-a-user-display-buffer-rule-wins ()
  (neomoon-region-test--with
   (neomoon-region-pin 'stage 'neomoon-region-test-view "one")
   (push '("\\`\\*nm:neomoon-region-test-view" display-buffer-pop-up-window) display-buffer-alist)
   (let ((win (display-buffer (neomoon-view-open 'neomoon-region-test-view "two"))))
     (should-not (window-parameter win 'window-side))
     (should-not (eq win (neomoon-region-window 'stage))))))

(ert-deftest neomoon-region-picker-pins-the-chosen-view-to-the-selected-region ()
  (neomoon-region-test--with
   (select-window (neomoon-region-window 'stage))
   (cl-letf (((symbol-function 'completing-read)
              (lambda (_p choices &rest _)
                (should (member "neomoon-region-test-view one" choices))
                "neomoon-region-test-view one")))
     (neomoon-region-pick))
   (should (equal (neomoon-get "ui/regions" 'stage) "neomoon-region-test-view one"))
   (select-window (neomoon-region-window 'work))
   (neomoon-region-pin 'work nil)
   (should-not (neomoon-get "ui/regions" 'work))))

(ert-deftest neomoon-region-pick-in-a-plain-window-leaves-the-pin ()
  (neomoon-region-test--with
   (select-window (neomoon-region-window 'main))
   (select-window (split-window-right))
   (set-window-parameter nil 'neomoon-region nil)
   (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "neomoon-region-test-view one")))
     (neomoon-region-pick))
   (should-not (neomoon-get "ui/regions" 'main))
   (should (equal (buffer-name (window-buffer)) "*nm:neomoon-region-test-view one*"))))

(ert-deftest neomoon-region-the-frame-size-picks-the-shape ()
  (should (eq (neomoon-region-shape-for 60 50) 'narrow))
  (should (eq (neomoon-region-shape-for 100 60) 'tall))
  (should (eq (neomoon-region-shape-for 120 70) 'tall))
  (should (eq (neomoon-region-shape-for 90 30) 'slim))
  (should (equal (neomoon-region-leaves (alist-get 'slim neomoon-region--shapes))
                 '(foot (one main work stage inbox))))
  (should (eq (neomoon-region-shape-for 200 60) 'wide))
  (let ((neomoon-region-narrow-cols most-positive-fixnum)) (should (eq (neomoon-region-shape-for 200 60) 'narrow)))
  (dolist (shape neomoon-region--shapes)
    (should (assq 'foot (cadr shape)))))

(ert-deftest neomoon-region-tall-puts-work-and-stage-on-top-and-narrow-drops-the-stage ()
  (neomoon-region-test--with
   (neomoon-region-apply 'tall)
   (let ((y (lambda (r) (nth 1 (window-edges (neomoon-region-window r))))))
     (should (< (funcall y 'work) (funcall y 'main)))
     (should (= (funcall y 'work) (funcall y 'stage))))
   (neomoon-region-apply 'narrow)
   (should (= 2 (length (window-list nil 'no-minibuf))))
   (should-not (neomoon-region-window 'stage))
   (neomoon-region-update)
   (should (= 2 (length (window-list nil 'no-minibuf))))))

(ert-deftest neomoon-region-narrow-shows-a-popping-buffer-in-the-main-window ()
  "A phone has one window: *Messages* or a warning takes the main window, no split (12-13)."
  (neomoon-region-test--with
   (neomoon-region-default 'main (lambda () (get-buffer-create "*nm:main*")))
   (neomoon-region-apply 'narrow)
   (let ((n (length (window-list nil 'no-minibuf))) (win (neomoon-region-window 'main)))
     (display-buffer (get-buffer-create "*Messages*"))
     (should (= n (length (window-list nil 'no-minibuf))))
     (should (equal (buffer-name (window-buffer win)) "*Messages*")))))

(ert-deftest neomoon-region-narrow-shows-its-regions-as-tabs-of-one-window ()
  "A phone has Talk and Settings as tabs; no Work or Inbox (12-13)."
  (neomoon-region-test--with
   (dolist (r '(main work inbox settings))
     (neomoon-region-default r (lambda () (get-buffer-create (format "*nm:%s*" r)))))
   (neomoon-region-apply 'narrow)
   (should (equal (neomoon-get "ui/shape" 'name) 'narrow))
   (let ((win (neomoon-region-window 'main)))
     (should (equal (buffer-name (window-buffer win)) "*nm:main*"))
     (should-not (neomoon-region-window 'work))
     ;; the tabs are the foot's mode line, the frame's bottom (thumb reach), not atop the window
     (should-not (window-parameter win 'tab-line-format))
     (should (window-parameter (neomoon-region-window 'foot) 'mode-line-format))
     (let ((neomoon-region-tabs-bottom nil))
       (neomoon-region-update)
       (should (window-parameter win 'tab-line-format))
       (should-not (window-parameter (neomoon-region-window 'foot) 'mode-line-format)))
     (neomoon-region-update)
     (with-selected-window win
       (should (string-match-p "Talk.*Settings" (neomoon-region--tabs (cadr (neomoon-region--layout))))))
     (should-not (neomoon-region-show 'work))
     (should-not (neomoon-region-show 'inbox))
     (should (neomoon-region-show 'settings))
     (should (eq win (neomoon-region-window 'settings)))
     (should (equal (buffer-name (window-buffer win)) "*nm:settings*"))
     (neomoon-region-next)
     (should (eq win (neomoon-region-window 'main)))
     ;; a region the shape does not have is not shown; the caller opens a window
     (should-not (neomoon-region-show 'stage)))
   (neomoon-region-apply 'wide)
   (should-not (window-parameter (neomoon-region-window 'main) 'tab-line-format))
   (should-not (window-parameter (neomoon-region-window 'foot) 'mode-line-format))
   (should-not (neomoon-region-show 'inbox))))

(ert-deftest neomoon-region-the-strip-is-beside-the-tabs-or-in-the-mode-line ()
  (neomoon-region-test--with
   (let ((neomoon-region-strip-functions (list (lambda () " 2 for you ") #'ignore))
         (global-mode-string nil))
     (should (equal (neomoon-region-strip) " 2 for you "))
     (should (equal (neomoon-region-strip t) ""))
     (neomoon-region-apply 'narrow)
     (should (equal (neomoon-region-strip) ""))
     (let ((hit nil))
       (funcall (lookup-key (get-text-property 1 'keymap (neomoon-region-tap " x " (lambda () (setq hit t))))
                            [tab-line mouse-1]))
       (should hit)))))

(ert-deftest neomoon-region-reset-forgets-pins-and-the-focus-shape ()
  (neomoon-region-test--with
   (neomoon-region-pin 'stage 'neomoon-region-test-view "one")
   (neomoon-region-focus-toggle)
   (neomoon-region-reset)
   (should-not (neomoon-get "ui/regions" 'stage))
   (should-not (neomoon-region-focused-p))
   (should (memq 'work (flatten-tree (neomoon-region-leaves))))))

(ert-deftest neomoon-region-focus-toggle-hides-the-sides-and-restores ()
  (neomoon-region-test--with
   (neomoon-region-focus-toggle)
   (should (eq neomoon-region-shape 'focus))
   (should (neomoon-region-window 'main))
   (should (neomoon-region-window 'foot))
   (should-not (neomoon-region-window 'work))
   (should-not (neomoon-region-window 'stage))
   (should (equal (neomoon-region--focus-strip) " [focus]"))
   (cl-letf (((symbol-function 'neomoon-region-shape-for) (lambda (&rest _) 'tall)))
     (let ((noninteractive nil)) (neomoon-region-resized (selected-frame))))
   (should (eq neomoon-region-shape 'focus))
   (neomoon-region-focus-toggle)
   (should-not (eq neomoon-region-shape 'focus))
   (should-not (neomoon-region--focus-strip))
   (should (memq 'work (flatten-tree (neomoon-region-leaves))))))

;; corfu's popup, a small child frame, was laid out as a phone: its window took the regions (2026-12-24)
(ert-deftest neomoon-region-a-popup-is-not-laid-out ()
  (let (applied (neomoon-region-shape 'tall))
    (cl-letf (((symbol-function 'frame-parent) (lambda (&rest _) 'parent))
              ((symbol-function 'neomoon-region-apply) (lambda (&optional shape) (push shape applied)))
              ((symbol-function 'neomoon-region-shape-for) (lambda (&rest _) 'narrow)))
      (let ((noninteractive nil)) (neomoon-region-resized (selected-frame)))
      (should-not applied)
      (fset 'frame-parent #'ignore)
      (let ((noninteractive nil)) (neomoon-region-resized (selected-frame)))
      (should (equal applied '(narrow))))))


;;;; Effects

;; The renderer is stubbed: the tests record what would reach the shader.  An
;; idle frame has no shader and no timer (P8, P9).

(defvar neomoon-fx-test--shader nil "The last shader source installed, or `off'.")

(defvar neomoon-fx-test--written nil "Uniform writes, newest first.")

(defmacro neomoon-fx-test--with (&rest body)
  "Run BODY with a stubbed renderer and fresh effect state."
  `(let ((neomoon-fx--on nil) (neomoon-fx--subs nil) (neomoon-fx--origin nil) (neomoon-fx--refused nil)
         (neomoon-fx--sent (make-hash-table :test #'eq)) (neomoon-fx--marks nil)
         (neomoon-sched--pending (make-hash-table :test #'equal))
         (neomoon-fx-test--shader nil) (neomoon-fx-test--written nil))
     (cl-letf (((symbol-function 'neomoon-fx-available-p) (lambda () (null neomoon-fx--refused)))
               ((symbol-function 'neomacs-frame-shader)
                (lambda (src &rest _) (setq neomoon-fx-test--shader (or src 'off)) 1.0))
               ((symbol-function 'neomacs-frame-shader-set-uniform)
                (lambda (n v) (push (cons n v) neomoon-fx-test--written))))
       ,@body)))

(ert-deftest neomoon-fx-installs-while-an-effect-is-on-and-removes-after-the-last ()
  (neomoon-fx-test--with
   (should (neomoon-fx-mark 'l 'led '(1 2 3 4) [1.0 1.0 1.0]))
   (should (stringp neomoon-fx-test--shader))
   (should (string-match-p "layer_marks" neomoon-fx-test--shader))
   (neomoon-fx-unmark 'l)
   (should (eq neomoon-fx-test--shader 'off))
   (should-not neomoon-fx--origin)))

(ert-deftest neomoon-fx-every-shader-is-held-to-the-rate-of-the-setting ()
  "Uncapped, the wisps redrew the whole frame at the display's rate: 60 to 70 % GPU."
  (neomoon-fx-test--with
   (let ((neomoon-fx-fps 30) (rates (lambda () (cl-loop for (n . v) in neomoon-fx-test--written when (eq n :fps) collect v))))
     (neomoon-fx-mark 'l 'led '(1 2 3 4) [1.0 1.0 1.0])
     (should (equal (funcall rates) '(30)))
     (neomoon-fx--refit)   ; a new shader starts uncapped
     (should (equal (funcall rates) '(30 30)))
     (funcall (get 'neomoon-fx-fps 'custom-set) 'neomoon-fx-fps nil)
     (should (equal (funcall rates) '(nil 30 30))))
   ;; a live reload: the setting is new, a shader is on, the function is not there yet
   (let ((file (locate-library "neomoon-frame.el")) (neomoon-fx--origin 1.0) (cap (symbol-function 'neomoon-fx--cap)))
     (unwind-protect
         (with-temp-buffer
           (insert-file-contents file)
           (search-forward "(defcustom neomoon-fx-fps") (goto-char (match-beginning 0))
           (makunbound 'neomoon-fx-fps) (fmakunbound 'neomoon-fx--cap)
           (eval (read (current-buffer)) t)
           (should (eql neomoon-fx-fps 30)))
       (fset 'neomoon-fx--cap cap)))
   ;; a build that knows no cap keeps its effects
   (setq neomoon-fx--on nil neomoon-fx--marks nil neomoon-fx--origin nil)
   (cl-letf (((symbol-function 'neomacs-frame-shader-set-uniform) (lambda (n _) (when (eq n :fps) (error "bad name")))))
     (should (neomoon-fx-mark 'l 'led '(1 2 3 4) [1.0 1.0 1.0]))
     (should-not neomoon-fx--refused))))

(ert-deftest neomoon-fx-writes-only-the-uniforms-that-changed ()
  (neomoon-fx-test--with
   (neomoon-fx-mark 'a 'led '(1 2 3 4) (neomoon-fx-rgb 'accent))
   (let ((n (length neomoon-fx-test--written)))
     (should (> n 0))
     (neomoon-fx-update 'marks)
     (should (= n (length neomoon-fx-test--written))))))

;; 12-24: each mark of a streaming reply was measured in every flush, before the display had caught up.
(ert-deftest neomoon-fx-a-mark-on-the-same-node-is-measured-by-the-place-job-not-again-in-the-flush ()
  (neomoon-fx-test--with
   (let* ((rect '(1 2 3 4)) (measured 0) (buf (current-buffer)) (rgb [1.0 1.0 1.0]))
     (cl-letf (((symbol-function 'neomoon-fx-node-rect) (lambda (&rest _) (cl-incf measured) rect)))
       (cl-flet ((at () (plist-get (alist-get 'c neomoon-fx--marks) :rect)))
         (neomoon-fx-mark 'c 'caret (list buf "k" 'end) rgb) ; a new one at once
         (should (= 1 measured))
         (setq rect '(5 6 7 8))
         (dotimes (_ 3) (neomoon-fx-mark 'c 'caret (list buf "k" 'end) rgb))
         (should (= 1 measured))
         (should (equal '(1 2 3 4) (at)))
         (let ((timer (gethash 'neomoon-fx-place neomoon-sched--pending)))
           (should timer)
           (cancel-timer timer)
           (funcall (timer--function timer)))
         (should (= 2 measured))
         (should (equal '(5 6 7 8) (at)))
         (setq rect '(9 9 9 9))
         (neomoon-fx-mark 'c 'caret (list buf "other" 'end) rgb) ; another node at once
         (should (equal '(9 9 9 9) (at))))))))

(ert-deftest neomoon-fx-a-one-shot-frees-its-slot-with-one-job-and-the-shader-goes ()
  (neomoon-fx-test--with
   (let ((timers (length timer-list)))
     (neomoon-fx-mark 'g 'glow '(1 2 3 4) (neomoon-fx-rgb 'warn) :duration 0.0)
     (should (= 1 (hash-table-count neomoon-sched--pending)))
     (setf (alist-get 'g neomoon-fx--marks nil nil #'equal)
           (plist-put (alist-get 'g neomoon-fx--marks nil nil #'equal) :end (- (float-time) 5)))
     (neomoon-fx--sweep)
     (should-not neomoon-fx--marks)
     (should (eq neomoon-fx-test--shader 'off))
     (neomoon-sched-cancel 'neomoon-fx-sweep)
     (should (= 0 (hash-table-count neomoon-sched--pending)))
     (should (= timers (length timer-list))))))

(ert-deftest neomoon-fx-a-persistent-mark-arms-no-job ()
  (neomoon-fx-test--with
   (let ((timers (length timer-list)) (idle (length timer-idle-list)))
     (neomoon-fx-mark 'c 'caret '(1 2 3 4) (neomoon-fx-rgb 'accent))
     (neomoon-fx-mark 's 'spin '(1 2 3 4) (neomoon-fx-rgb 'accent))
     (should (= 0 (hash-table-count neomoon-sched--pending)))
     (should (= timers (length timer-list)))
     (should (= idle (length timer-idle-list))))))

;; 12-25: a chat scrolled away from its running row kept the whole frame redrawn 30 times a second.
(ert-deftest neomoon-fx-marks-off-screen-take-their-layer-off-until-one-is-seen ()
  (neomoon-fx-test--with
   (let* ((rect '(1 2 3 4)) (spot (lambda () rect))
          (rest (lambda () (gethash 'neomoon-fx-rest neomoon-sched--pending))))
     (should (neomoon-fx-mark 's 'spin spot [1.0 1.0 1.0]))
     (setq rect nil)
     (neomoon-fx--place-now)
     (should (stringp neomoon-fx-test--shader))   ; a moment off screen builds no shader again
     (let ((timer (funcall rest)))
       (neomoon-fx--place-now)
       (should (eq timer (funcall rest)))         ; and a later draw does not put the end off
       (cancel-timer timer)
       (funcall (timer--function timer)))
     (should (eq neomoon-fx-test--shader 'off))
     (should (neomoon-fx-mark 's2 'led spot [1.0 1.0 1.0]))   ; kept, but nothing to draw
     (should (eq neomoon-fx-test--shader 'off))
     (setq rect '(5 6 7 8))
     (neomoon-fx--place-now)
     (should (stringp neomoon-fx-test--shader))
     (should-not (funcall rest))
     (should (= 2 (length neomoon-fx--marks))))))

(ert-deftest neomoon-fx-slots-are-limited-and-the-text-stands-alone ()
  (neomoon-fx-test--with
   (dotimes (i neomoon-fx-slots) (should (neomoon-fx-mark i 'led '(1 2 3 4) [1.0 1.0 1.0])))
   (should-not (neomoon-fx-mark 'extra 'led '(1 2 3 4) [1.0 1.0 1.0]))))

(ert-deftest neomoon-fx-a-refused-shader-turns-effects-off-once ()
  (neomoon-fx-test--with
   (cl-letf (((symbol-function 'neomacs-frame-shader) (lambda (&rest _) (error "no uniforms")))
             ((symbol-function 'display-warning) #'ignore))
     (should-not (neomoon-fx-on 'marks))
     (should-not (neomoon-fx-mark 'x 'led '(1 2 3 4) [1.0 1.0 1.0]))
     (should (memq 'marks neomoon-fx--refused)))))

(ert-deftest neomoon-fx-a-refused-shader-leaves-nothing-to-measure ()
  (neomoon-fx-test--with
   (let ((measured 0) (neomoon-reduced-motion nil))
     (cl-letf (((symbol-function 'neomoon-fx-node-rect) (lambda (&rest _) (cl-incf measured) '(1 2 3 4)))
               ((symbol-function 'display-warning) #'ignore))
       (should (neomoon-fx-mark 'x 'led (list (current-buffer) "k" 'node) [1.0 1.0 1.0]))
       (neomoon-fx--refuse "no uniforms")
       (setq measured 0)
       (neomoon-fx--place-now)
       (should-not (neomoon-fx-mark 'y 'led (list (current-buffer) "k" 'node) [1.0 1.0 1.0]))
       (should (= 0 measured))
       (should-not neomoon-fx--marks)))))

(ert-deftest neomoon-fx-transcript-wants-a-caret-and-an-led-while-running ()
  (neomoon-fx-test--with
   (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
         (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-transcript--asked (make-hash-table :test #'equal)))
     (neomoon-state-load "session/r"
                    '((session (state . "running")) (turns ((id . "t") (state . "running")))
                      (permissions ((id . "p") (state . "asked")))
                      (blocks ((id . "m1") (turn . "t") (type . "text") (state . "open") (text . "Hi"))
                              ((id . "m2") (turn . "t") (type . "tool_use") (tool . "Bash") (use_id . "u")
                               (state . "closed")))))
     (let ((buf (neomoon-transcript-open "r")))
       (unwind-protect
           (with-current-buffer buf
             (let ((want (neomoon-transcript--fx buf)))
               (should (equal (mapcar #'car want) '((caret "r") (led "r"))))
               (should (equal (mapcar #'cadr want) '(caret led)))
               (should (assoc '(ask "r") neomoon-fx--marks))
               (neomoon-state-load "session/r" '((session (state . "idle"))))
               (should-not (neomoon-transcript--fx buf))))
         (kill-buffer buf))))))

(ert-deftest neomoon-fx-writes-changed-uniforms-in-one-update-when-the-build-has-it ()
  (neomoon-fx-test--with
   (let ((updates nil))
     (cl-letf (((symbol-function 'neomacs-frame-shader-set-uniforms)
                (lambda (alist) (push (mapcar #'car alist) updates))))
       (neomoon-fx--write '((u1 . [1 2 3 4]) (u2 . [0 0 0 0])))
       (neomoon-fx--write '((u1 . [1 2 3 4]) (u2 . [5 5 5 5]))))
     (should (equal (nreverse updates) '((u1 u2) (u2))))
     (should-not neomoon-fx-test--written))))

(ert-deftest neomoon-fx-writes-per-uniform-on-an-older-build ()
  (neomoon-fx-test--with
   (cl-letf (((symbol-function 'neomacs-frame-shader-set-uniforms) nil))
     (neomoon-fx--write '((u1 . [1 2 3 4]) (u2 . [0 0 0 0])))
     (should (equal (mapcar #'car (reverse neomoon-fx-test--written)) '(u1 u2))))))

(ert-deftest neomoon-fx-a-refused-shader-degrades-quietly-and-once ()
  (neomoon-fx-test--with
   (let ((warned 0) (reports nil))
     (cl-letf (((symbol-function 'display-warning) (lambda (&rest _) (cl-incf warned)))
               ((symbol-function 'neomoon-report) (lambda (&rest a) (push a reports)))
               ((symbol-function 'neomacs-frame-shader)
                (lambda (&rest _) (error "too many uniforms: 12 given, 8 slots available"))))
       (should-not (neomoon-fx-mark 'a 'led '(1 2 3 4) [1.0 1.0 1.0]))
       (should-not (neomoon-fx-mark 'b 'led '(1 2 3 4) [1.0 1.0 1.0]))
       (should-not neomoon-fx--on)
       (should-not neomoon-fx--marks)
       (should (= 0 warned))
       (should (= 1 (length reports)))
       (should (string-match-p "refused" (nth 2 (car reports))))))))

(ert-deftest neomoon-fx-a-lost-shader-stops-the-uniform-writes ()
  (neomoon-fx-test--with
   (let ((warned 0) (reports nil) (tries 0))
     (cl-letf (((symbol-function 'display-warning) (lambda (&rest _) (cl-incf warned)))
               ((symbol-function 'neomoon-report) (lambda (&rest a) (push a reports)))
               ((symbol-function 'neomacs-frame-shader-set-uniform)
                (lambda (&rest _) (cl-incf tries) (error "no frame shader installed"))))
       (neomoon-fx-mark 'a 'led '(1 2 3 4) [1.0 1.0 1.0])
       (let ((n tries))
         (should (> n 0))
         (neomoon-fx-update 'marks)
         (neomoon-fx-mark 'b 'led '(1 2 3 4) [1.0 1.0 1.0])
         (should (= n tries)))
       (should (= 0 warned))
       (should (= 1 (length reports)))))))

(ert-deftest neomoon-fx-reduced-motion-skips-one-shots-and-keeps-leds ()
  (neomoon-fx-test--with
   (let ((neomoon-reduced-motion t))
     (should-not (neomoon-fx-mark 'g 'glow '(1 2 3 4) [1.0 1.0 1.0] :duration 1))
     (should (neomoon-fx-mark 'l 'led '(1 2 3 4) [1.0 1.0 1.0]))
     (should (equal (mapcar #'car neomoon-fx--marks) '(l))))))

(ert-deftest neomoon-fx-an-app-adds-a-one-shot-mark-kind-with-its-own-shader-and-value ()
  (neomoon-fx-test--with
   (let ((neomoon-fx--kinds-more nil))
     (neomoon-fx-defkind 'test-a "    k = 1.0 - x;\n")
     (neomoon-fx-defkind 'test-b "    w = 0.5;\n")
     (should (= 6 (floor (neomoon-fx--pack 'test-a [0.0 0.0 0.0]) 262144)))
     (should (= 7 (floor (neomoon-fx--pack 'test-b [0.0 0.0 0.0]) 262144)))
     (should (neomoon-fx-mark 'r 'test-a '(1 2 3 4) [1.0 1.0 1.0] :duration 4 :value 12.25))
     (let ((m (cdr (assq 'r neomoon-fx--marks))))
       (should (= 12.25 (plist-get m :strength)))
       (should (= 4 (round (- (plist-get m :end) (plist-get m :start))))))
     (should (string-match-p "else if (kind < 6.5) {\n    k = 1.0 - x;\n  }\n  else if (kind < 7.5) {" neomoon-fx-test--shader))
     ;; the kind drawn anew replaces the shader that is on, and keeps its number
     (neomoon-fx-defkind 'test-a "    k = x;\n")
     (should (string-match-p "kind < 6.5) {\n    k = x;" neomoon-fx-test--shader))
     (should (= 6 (floor (neomoon-fx--pack 'test-a [0.0 0.0 0.0]) 262144)))
     (let ((neomoon-reduced-motion t))
       (should-not (neomoon-fx-mark 'r2 'test-a '(1 2 3 4) [1.0 1.0 1.0]))))))

(ert-deftest neomoon-fx-a-row-under-a-header-line-is-lit-where-it-is ()
  "The header was counted twice: every mark was a header too low (12-26)."
  (with-temp-buffer
    (insert "one\ntwo\n")
    (cl-letf (((symbol-function 'window-pixel-edges) (lambda (&rest _) '(0 100 800 700)))
              ((symbol-function 'window-inside-pixel-edges) (lambda (&rest _) '(1 126 799 700)))
              ((symbol-function 'pos-visible-in-window-p) (lambda (&rest _) '(72 26))))   ; the first row, right below the header
      (should (= 126 (nth 1 (neomoon-fx--box (selected-window) 1 5 'node))))
      (should (= 126 (nth 1 (neomoon-fx--box (selected-window) 1 5 'line)))))))

(ert-deftest neomoon-fx-rgb-takes-any-colour-without-error ()
  (should (= 3 (length (neomoon-fx-rgb 'bad))))
  (should (= 3 (length (neomoon-fx-rgb 'no-such-role))))
  (should (= 3 (length (neomoon-fx-rgb "not a colour"))))
  (should (equal (neomoon-fx-rgb "#ffffff") [1.0 1.0 1.0]))
  ;; a graphical GNU Emacs has an error for nil where batch has none: a full hold did nothing on the phone (12-26)
  (cl-letf (((symbol-function 'color-name-to-rgb) (lambda (c &rest _) (should (stringp c)) '(0.5 0.5 0.5))))
    (should (equal (neomoon-fx-rgb 'no-such-role) [0.5 0.5 0.5]))))


;;;; Confirm

(defmacro neomoon-confirm-test--with (kind &rest body)
  "Run BODY with a KIND confirm button shown; `n' counts its actions."
  (declare (indent 1))
  `(save-window-excursion
     (with-temp-buffer
       (let ((n 0) (msgs nil) (neomoon-confirm-drag-distance 40) (neomoon-confirm--down nil))
         (insert "x " (neomoon-widget-button "Drop" 'danger (lambda () (cl-incf n)) :confirm ,kind))
         (set-window-buffer nil (current-buffer))
         (cl-letf (((symbol-function 'message)
                    (lambda (f &rest a) (push (apply #'format f a) msgs))))
           ,@body)))))

;; the drag of a divider whose window the layout took away (12-24)
(ert-deftest neomoon-frame-a-drag-of-a-dead-window-ends-at-its-first-error ()
  (let ((track-mouse 'dragging) (map (make-sparse-keymap)) (pre-command-hook nil) (this-command #'ignore)
        (dead (save-window-excursion (let ((w (split-window))) (delete-window w) w))))
    (define-key map [mouse-movement] (lambda () (interactive) nil))
    (set-transient-map map t (lambda () (setq track-mouse nil)))
    (let ((err (should-error (adjust-window-trailing-edge dead 3 t))))
      ;; another error, or the same with no drag under way, is not taken
      (should-not (neomoon-frame--drag-mend '(void-function foo) ""))
      (let ((track-mouse nil)) (should-not (neomoon-frame--drag-mend err "")))
      (should (neomoon-frame--drag-mend err "")))
    (run-hooks 'pre-command-hook)   ; the next command
    (should-not track-mouse)
    (should-not overriding-terminal-local-map)))

(defun neomoon-confirm-test--ev (type pos x ms &optional start)
  "A mouse event TYPE at POS, pixel X, time MS; START is a drag's start posn."
  (let ((posn `(,(selected-window) ,pos (,x . 0) ,ms nil ,pos nil nil nil nil)))
    (if start (list type start posn) (list type posn))))

(ert-deftest neomoon-confirm-a-hold-acts-only-when-held-long-enough ()
  (neomoon-confirm-test--with 'hold
    (should (eq (lookup-key (get-text-property 4 'keymap) [down-mouse-1]) #'neomoon-confirm-down))
    (neomoon-confirm-down (neomoon-confirm-test--ev 'down-mouse-1 4 30 1000))
    (neomoon-confirm-up (neomoon-confirm-test--ev 'mouse-1 4 30 1200))   ; 0.2 s: too short
    (should (= n 0))
    (should (string-match-p "▰.*Hold" (car msgs)))
    (neomoon-confirm-down (neomoon-confirm-test--ev 'down-mouse-1 4 30 2000))
    (neomoon-confirm-up (neomoon-confirm-test--ev 'mouse-1 5 30 2700))   ; 0.7 s
    (should (= n 1))))

;; The user, 12-24: a hold acts as soon as it is full; sliding off or letting go before cancels it.
(ert-deftest neomoon-confirm-a-hold-acts-when-full-without-a-release ()
  (neomoon-confirm-test--with 'hold
    (let* ((neomoon-sched--pending (make-hash-table :test #'equal)) (over 4) (waiting nil) (overriding-terminal-local-map nil)
           (press (lambda () (neomoon-confirm-down (neomoon-confirm-test--ev 'down-mouse-1 4 30 1000))))
           (full (lambda () (let ((timer (gethash 'neomoon-confirm neomoon-sched--pending)))
                              (cancel-timer timer) (funcall (timer--function timer))))))
      (cl-letf (((symbol-function 'mouse-pixel-position) (lambda () (cons (selected-frame) (cons 30 0))))
                ((symbol-function 'posn-at-x-y) (lambda (&rest _) (list (selected-window) over '(30 . 0) 0 nil over)))
                ((symbol-function 'input-pending-p) (lambda (&rest _) waiting)))
        (funcall press) (funcall full)
        (should (= n 1))
        (should (eq (key-binding [mouse-1]) #'ignore))   ; its release clicks nothing
        (neomoon-confirm-up (neomoon-confirm-test--ev 'mouse-1 4 30 2500))
        (should (= n 1))
        ;; let go before
        (funcall press)
        (neomoon-confirm-up (neomoon-confirm-test--ev 'mouse-1 4 30 1200))
        (should-not (gethash 'neomoon-confirm neomoon-sched--pending))
        ;; slid off
        (setq over 1) (funcall press) (funcall full)
        (should (= n 1))
        ;; a stall: the release of a short press still waits, and goes first
        (setq over 4 waiting t) (funcall press) (funcall full)
        (should (= n 1))
        (should (gethash 'neomoon-confirm neomoon-sched--pending))
        (neomoon-confirm-up (neomoon-confirm-test--ev 'mouse-1 4 30 1200))
        (should (= n 1))
        ;; another button came to its place meanwhile
        (setq waiting nil) (funcall press)
        (erase-buffer) (insert "x " (neomoon-widget-button "Else" 'danger (lambda () (cl-incf n)) :confirm 'hold))
        (funcall full)
        (should (= n 1))))))

(ert-deftest neomoon-confirm-a-drag-acts-only-when-dragged-far-left ()
  (neomoon-confirm-test--with 'drag
    (let ((s (car (cdr (neomoon-confirm-test--ev 'down-mouse-1 6 100 0)))))
      (neomoon-confirm-down (list 'down-mouse-1 s))
      (neomoon-confirm-up (neomoon-confirm-test--ev 'drag-mouse-1 3 80 900 s))   ; 20 px
      (should (= n 0))
      (neomoon-confirm-down (list 'down-mouse-1 s))
      (neomoon-confirm-up (neomoon-confirm-test--ev 'drag-mouse-1 8 150 900 s))  ; right
      (should (= n 0))
      (neomoon-confirm-down (list 'down-mouse-1 s))
      (neomoon-confirm-up (neomoon-confirm-test--ev 'drag-mouse-1 1 50 300 s))   ; 50 px left
      (should (= n 1)))))

;; A finger moves no mouse pointer: a hold on the phone filled and did nothing (the user, 12-26, #118).
;; What is drawn under it does not count: the hint opens the echo area's row and moves the text.
(ert-deftest neomoon-confirm-a-finger-holds-too ()
  (neomoon-confirm-test--with 'hold
    (let ((neomoon-sched--pending (make-hash-table :test #'equal)) finger (overriding-terminal-local-map nil))
      (cl-letf (((symbol-function 'mouse-pixel-position) (lambda () (list (selected-frame) nil)))
                ((symbol-function 'touch-screen-last-drag-position) (lambda () finger))
                ((symbol-function 'posn-at-x-y) #'ignore)
                ((symbol-function 'input-pending-p) #'ignore))
        (dolist (to '((32 . 1) (90 . 0) (30 . 9)))           ; on the button, slid off, slid down
          (setq finger '(30 . 0))
          (neomoon-confirm-down (neomoon-confirm-test--ev 'down-mouse-1 4 30 1000))
          (setq finger to)
          (let ((timer (gethash 'neomoon-confirm neomoon-sched--pending)))
            (cancel-timer timer) (funcall (timer--function timer)))
          (should (= n 1)))))))

(ert-deftest neomoon-confirm-a-drag-has-room-at-the-left-edge ()
  (neomoon-confirm-test--with 'drag
    (pcase-dolist (`(,from ,to ,want) '((30 4 1) (30 12 1) (10 0 1)))   ; 26 px; 18 px; under half the way
      (let ((s (cadr (neomoon-confirm-test--ev 'down-mouse-1 4 from 0))))
        (neomoon-confirm-down (list 'down-mouse-1 s))
        (neomoon-confirm-up (neomoon-confirm-test--ev 'drag-mouse-1 3 to 300 s))
        (should (= n want))))))

(ert-deftest neomoon-confirm-cancel-and-the-keyboard ()
  (neomoon-confirm-test--with 'hold
    ;; a hold released off the button cancels, however long
    (neomoon-confirm-down (neomoon-confirm-test--ev 'down-mouse-1 4 30 0))
    (neomoon-confirm-up (neomoon-confirm-test--ev 'mouse-1 1 0 5000))
    (should (= n 0))
    (should-not neomoon-confirm--down)
    ;; a release with no press on a button does nothing
    (neomoon-confirm-up (neomoon-confirm-test--ev 'mouse-1 4 30 9000))
    (should (= n 0))
    ;; RET arms, RET again confirms
    (goto-char 4)
    (neomoon-widget-press)
    (should (= n 0))
    (neomoon-widget-press)
    (should (= n 1))))

(ert-deftest neomoon-confirm-the-link-and-form-syntax-ask-for-it ()
  (should (eq (plist-get (neomoon-transcript--inline-link-spec "Rm" "neomoon:click/rm?confirm=drag") :confirm) 'drag))
  (should-not (plist-get (neomoon-transcript--inline-link-spec "Rm" "neomoon:click/rm?confirm=no") :confirm))
  (let ((neomoon-widget-context '("r" . "u1")))
    (cl-letf (((symbol-function 'neomoon-transcript--answers) #'ignore))
      (let ((s (neomoon-transcript--inline-form "(buttons :confirm hold (a \"A\") (b \"B\" ?confirm=drag))")))
        (should (string-match-p "Hold: A" s))
        (should (string-match-p "Drag: B" s))
        (should (eq (get-text-property (string-match "Drag" s) 'neomoon-widget-confirm s) 'drag))))))

(ert-deftest neomoon-frame-the-oled-ground-stays-black-over-other-themes ()
  "A reload, the desk or a look's theme enabled later leave the ground black (12-14)."
  (let ((neomoon-theme-oled t))
    (unwind-protect
        (progn (neomoon-theme-ground)
               (load (locate-library "neomoon-frame") nil t)
               (deftheme neomoon-test-look)
               (custom-theme-set-faces 'neomoon-test-look '(default ((t :background "#123456"))))
               (dolist (theme '(neomoon-desk neomoon-test-look))
                 (enable-theme theme)
                 (should (equal (face-background 'default) "#000000"))
                 (should (equal (face-background 'tab-bar) "#000000"))))
      (disable-theme 'neomoon-device) (disable-theme 'neomoon-test-look))))

(ert-deftest neomoon-theme-a-dark-ground-is-a-dark-background-mode ()
  "Emacs's own faces (code, prompts) take their colours for the ground they are on."
  (let ((frame-background-mode nil) ground)
    (cl-letf (((symbol-function 'face-background) (lambda (&rest _) ground)))
      (dolist (row '(("#14161a" . dark) ("#ffffff" . light) ("unspecified-bg" . light)))
        (setq ground (car row))
        (neomoon-theme-background-mode)
        (should (eq frame-background-mode (cdr row))))))
  (mapc #'frame-set-background-mode (frame-list)))

;;;; Scroll margin

(defmacro neomoon-frame-test--margin (lines &rest body)
  "Run BODY with a buffer of LINES numbered lines alone in the selected window.
`h' is its height and `m' the margin in force, 10 capped by the window."
  (declare (indent 1))
  `(save-window-excursion
     (delete-other-windows)
     (with-temp-buffer
       (dotimes (i ,lines) (insert (format "%d\n" (1+ i))))
       (set-window-buffer nil (current-buffer))
       (let* ((neomoon-scroll-margin 10) (maximum-scroll-margin 0.25) (neomoon-scroll--last nil)
              (h (floor (window-screen-lines))) (m (min 10 (floor (* h 0.25)))))
         (cl-flet ((at (line) (goto-char (point-min)) (forward-line (1- line)))
                   (top () (line-number-at-pos (window-start)))
                   (run (event &optional command)
                     (let ((last-command-event event) (this-command (or command 'next-line)))
                       ;; batch Emacs draws nothing: the end of what the window would show
                       (cl-letf (((symbol-function 'window-end)
                                  (lambda (&rest _) (save-excursion (goto-char (window-start)) (forward-line (1- h)) (point)))))
                         (neomoon-scroll-margin-keep)))))
           (ignore #'at #'top #'run h m)
           ,@body)))))

(ert-deftest neomoon-scroll-margin-follows-a-key-down-and-up ()
  (neomoon-frame-test--margin 200
    (set-window-start nil (point-min))
    (at (1- h)) (run ?j)
    (should (= (top) m))           ; m lines below line h-1
    (at 100) (set-window-start nil (point)) (run ?k)
    (should (= (top) (- 100 m)))))

(ert-deftest neomoon-scroll-margin-counts-no-rows-for-a-letter-and-few-in-the-middle ()
  "Each count is a layout: a long transcript stood still for a second a key (12-25)."
  (neomoon-frame-test--margin 200
    (set-window-start nil (point-min))
    (let ((motion (symbol-function 'vertical-motion)) counts)
      (cl-letf (((symbol-function 'vertical-motion) (lambda (n &rest r) (push (abs n) counts) (apply motion n r))))
        (at (/ h 2)) (run ?j)
        (should (equal counts (list m m)))
        (setq counts nil)
        (forward-char 1) (run ?a 'self-insert-command)
        (should-not counts)
        ;; at the end of the text, all of it on screen: where the message box is
        (goto-char (point-max)) (set-window-start nil (save-excursion (forward-line (- 3 h)) (point)))
        (run ?\d 'delete-backward-char)
        (should (equal counts (list m m)))))))

(ert-deftest neomoon-scroll-margin-leaves-the-wheel-and-scroll-commands-alone ()
  (neomoon-frame-test--margin 200
    (at 100) (set-window-start nil (point))
    (run '(wheel-up nil 1 (0.0 . 30.0)) 'pixel-scroll-precision)
    (should (= (top) 100))
    (run ?\C-e 'evil-scroll-line-down)
    (should (= (top) 100))
    (at 101)
    (run 'next 'scroll-up-command)
    (should (= (top) 100))))

(ert-deftest neomoon-scroll-margin-acts-only-when-a-key-moved-point ()
  "A key that moves nothing does not undo where the wheel left the window."
  (neomoon-frame-test--margin 200
    (at 100) (set-window-start nil (point))
    (run '(wheel-up nil 1 (0.0 . 30.0)) 'pixel-scroll-precision)
    (run ?z 'ignore)
    (should (= (top) 100))))

(ert-deftest neomoon-scroll-margin-shows-no-empty-space-past-the-end ()
  (neomoon-frame-test--margin 200
    (set-window-start nil (point-min))
    (goto-char (point-max)) (run ?G)
    (should (= (top) (- 201 (1- h))))
    (at 1) (run ?g)
    (should (= (top) 1))))

(ert-deftest neomoon-scroll-margin-is-kept-while-text-is-drawn-until-scrolled-by-hand ()
  (neomoon-frame-test--margin 200
    (let ((drawn 1) neomoon-scroll--held)
      (cl-letf (((symbol-function 'neomoon-view-drawn-at) (lambda (&rest _) drawn)) ((symbol-function 'neomoon-defer) #'ignore))
        (cl-flet ((kept () (neomoon-scroll--follow) (prog1 scroll-margin (neomoon-scroll--let-go (current-buffer)))))
          (should (= (kept) 0))                                    ; no key yet
          (at 50) (run ?j)
          (should (= (kept) neomoon-scroll-margin))
          (should (= scroll-margin 0))                             ; for that redisplay only
          (should (= (kept) 0))                                    ; nothing drawn since
          (setq drawn 2) (should (= (kept) neomoon-scroll-margin))
          (neomoon-scroll--follow)
          (at 60) (run '(wheel-up nil 1 (0.0 . 30.0)) 'pixel-scroll-precision)
          (should (= scroll-margin 0))
          (setq drawn 3) (should (= (kept) 0))                     ; the reader scrolled away
          (at 61) (run ?a 'self-insert-command)
          (setq drawn 4) (should (= (kept) neomoon-scroll-margin)))))))

(ert-deftest neomoon-scroll-margin-is-off-at-zero-and-small-in-a-small-window ()
  (neomoon-frame-test--margin 200
    (at 100) (set-window-start nil (point))
    (let ((neomoon-scroll-margin 0)) (run ?k))
    (should (= (top) 100)))
  (neomoon-frame-test--margin 200
    (split-window nil 4 'below)
    (at 100) (set-window-start nil (point)) (run ?k)
    (should (= (top) 100))))

(ert-deftest neomoon-scroll-margin-is-a-setting-and-setup-never-sets-scroll-margin ()
  "`scroll-margin' stays 0: with it the wheel cannot leave a line (12-13)."
  (let ((post-command-hook nil) (gc-cons-threshold gc-cons-threshold)
        (scroll-conservatively scroll-conservatively) (neomoon-setup-hook nil))
    (neomoon-setup)
    (neomoon-setup)
    (should (equal (seq-filter (lambda (f) (eq f #'neomoon-scroll-margin-keep)) (default-value 'post-command-hook))
                   (list #'neomoon-scroll-margin-keep)))
    (should (= (default-value 'scroll-margin) 0))
    (should (memq 'neomoon-scroll-margin (neomoon-settings-vars)))
    (should (= (default-value 'neomoon-scroll-margin) 15))))

(provide 'neomoon-frame-test)

;;; neomoon-frame-test.el ends here


;;;; Pointer

(defmacro neomoon-pointer-test--with (event keys at &rest body)
  "Run BODY after `neomoon-pointer-fix' on EVENT read as KEYS, with AT under every pixel."
  (declare (indent 3))
  `(let ((last-command-event ,event) (this-command 'mwheel-scroll))
     (cl-letf (((symbol-function 'this-command-keys-vector) (lambda () ,keys))
               ((symbol-function 'posn-at-x-y) (lambda (&rest _) ,at)))
       (neomoon-pointer-fix)
       ,@body)))

(ert-deftest neomoon-pointer-a-frame-position-becomes-the-window-under-it ()
  "mwheel-scroll and evil's drag got a frame for a window (12-12, #501)."
  (let* ((posn (list (selected-frame) nil '(40 . 30) 0))
         (event (list 'wheel-up posn)))
    (neomoon-pointer-test--with event (vector event) (list (selected-window) 1 '(0 . 0) 0)
      (should (eq (posn-window (event-start event)) (selected-window)))
      (should (eq this-command 'mwheel-scroll)))))

(ert-deftest neomoon-pointer-a-frame-position-with-no-window-drops-the-command ()
  "A press on the tab bar that reached a window command does nothing."
  (let ((event (list 'down-mouse-1 (list (selected-frame) 'tab-bar '(40 . 3) 0))))
    (neomoon-pointer-test--with event (vector event) nil
      (should (eq this-command #'ignore)))))

(ert-deftest neomoon-pointer-a-window-position-without-a-point-is-fixed-or-dropped ()
  "evil-mouse-drag-region got a window position with no buffer position:
number-or-marker-p nil (12-13, #501)."
  (let ((event (list 'down-mouse-1 (list (selected-window) nil '(40 . 30) 0))))
    (neomoon-pointer-test--with event (vector event) (list (selected-window) 7 '(0 . 0) 0)
      (should (eql (posn-point (event-start event)) 7))))
  (let ((event (list 'down-mouse-1 (list (selected-window) nil '(40 . 30) 0))))
    (neomoon-pointer-test--with event (vector event) (list (selected-window) nil '(0 . 0) 0)
      (should (eq this-command #'ignore)))))

(ert-deftest neomoon-pointer-a-position-past-the-text-is-read-again ()
  "A click that waited out a stall points past a buffer drawn shorter since:
evil-mouse-drag-region, Args out of range (12-23, #35)."
  (with-temp-buffer
    (insert "short")
    (save-window-excursion
      (set-window-buffer nil (current-buffer))
      (let ((click (lambda (pos) (list 'down-mouse-1 (list (selected-window) pos '(40 . 30) 0)))))
        (should-error (mouse-on-link-p (event-start (funcall click 57))) :type 'args-out-of-range)
        (dolist (case '((57 . 3) (6 . 6)))   ; 6 is the buffer's end, a good position
          (let ((event (funcall click (car case))))
            (neomoon-pointer-test--with event (vector event) (list (selected-window) 3 '(0 . 0) 0)
              (should (eql (posn-point (event-start event)) (cdr case)))
              (should (eq this-command 'mwheel-scroll)))))))))

(ert-deftest neomoon-pointer-takes-a-touchpad-step ()
  "The pixels that end a precise wheel event are no position: the fix failed on
them, and the error took it off `pre-command-hook' (12-24)."
  (let* ((posn (list (selected-window) 1 '(40 . 30) 0))
         (event (list 'wheel-up posn 1 3 '(0 . 113.0))))
    (neomoon-pointer-test--with event (vector event) nil
      (should (equal event (list 'wheel-up posn 1 3 '(0 . 113.0))))
      (should (eq this-command 'mwheel-scroll)))))

(ert-deftest neomoon-pointer-leaves-a-command-bound-for-the-area-alone ()
  "A tab bar command is bound under the tab-bar prefix and takes the frame."
  (let ((event (list 'mouse-1 (list (selected-frame) 'tab-bar '(40 . 3) 0))))
    (neomoon-pointer-test--with event (vector 'tab-bar event) nil
      (should (eq this-command 'mwheel-scroll))
      (should (framep (posn-window (event-start event)))))))


;;;; Windows

(ert-deftest neomoon-region-only-keeps-and-restores-the-side-windows ()
  (neomoon-region-test--with
   (let ((main (neomoon-region-window 'main)))
     (select-window main)
     (split-window main nil 'right)
     (should (= 5 (length (window-list nil 'no-minibuf))))
     (neomoon-region-only)
     (should (= 4 (length (window-list nil 'no-minibuf))))
     (neomoon-region-only)
     (should (= 1 (length (window-list nil 'no-minibuf))))
     (neomoon-region-only)
     (should (= 4 (length (window-list nil 'no-minibuf))))
     (should (window-live-p (neomoon-region-window 'stage))))))

(ert-deftest neomoon-region-the-sides-start-hidden-until-summoned ()
  "The user, 12-13: Emacs opens on the transcript and compose only; SPC W brings the board."
  (neomoon-region-test--with
   (let ((neomoon-region-start-hidden '(work stage)))
     (neomoon-region-apply 'tall) (neomoon-region-apply 'wide)
     (should-not (neomoon-region-window 'work)) (should-not (neomoon-region-window 'stage))
     (should (= 2 (length (window-list nil 'no-minibuf))))
     (neomoon-region-work)
     (should (window-live-p (neomoon-region-window 'work))))))

;; `server-after-make-frame-hook' runs for every client that opens a file, git's editor too
(ert-deftest neomoon-region-a-client-in-an-old-frame-keeps-the-windows ()
  (neomoon-region-test--with
   (cl-letf (((symbol-function 'display-graphic-p) #'always) (noninteractive nil)
             ((symbol-function 'neomoon-region-shape-for) (lambda (&rest _) 'wide)))
     (let ((main (neomoon-region-window 'main)) (status (get-buffer-create "a status")))
       (unwind-protect
           (progn
             (set-window-buffer main status)
             (neomoon-region-new-frame)
             (should (eq (window-buffer main) status))
             ;; focus stays on too
             (neomoon-region-apply 'focus)
             (neomoon-region-new-frame)
             (should (neomoon-region-focused-p))
             ;; a frame not laid out yet is
             (set-frame-parameter nil 'neomoon-region-laid-out nil)
             (neomoon-region-new-frame)
             (should (eq neomoon-region-shape 'wide))
             (should-not (eq (window-buffer (neomoon-region-window 'main)) status)))
         (kill-buffer status))))))

(ert-deftest neomoon-region-hide-lasts-until-summoned ()
  (neomoon-region-test--with
   (neomoon-region-hide (neomoon-region-window 'stage))
   (neomoon-region-update)
   (should-not (neomoon-region-window 'stage))
   (should-error (neomoon-region-hide (neomoon-region-window 'main)) :type 'user-error)
   (neomoon-region-show 'stage)
   (should (window-live-p (neomoon-region-window 'stage)))))

(ert-deftest neomoon-region-balance-restores-shape-sizes ()
  (neomoon-region-test--with
   (neomoon-region-apply 'narrow)
   (let ((foot (neomoon-region-window 'foot)))
     (window-resize foot 3)
     (neomoon-region-balance)
     (should (= (window-total-height (neomoon-region-window 'foot)) 5)))))

(ert-deftest neomoon-view-q-hides-the-region-without-killing-the-buffer ()
  (neomoon-region-test--with
   (neomoon-region-pin 'stage 'neomoon-region-test-view "q")
   (let* ((w (neomoon-region-window 'stage)) (buf (window-buffer w)))
     (with-current-buffer buf (should (derived-mode-p 'neomoon-view-mode)))
     (select-window w)
     (with-current-buffer buf (should (eq (key-binding "q") #'neomoon-view-hide)))
     (neomoon-view-hide)
     (should (buffer-live-p buf))
     (should-not (neomoon-region-window 'stage)))))

(ert-deftest neomoon-view-opens-in-evil-normal-and-q-does-not-record ()
  (skip-unless (require 'evil nil t))
  (neomoon-region-test--with
   (evil-mode 1)
   (unwind-protect
       (let ((buf (neomoon-view-open 'neomoon-region-test-view "evil")))
         (with-current-buffer buf
           (evil-local-mode 1)
           (neomoon-view--evil-keys)
           (should (eq evil-state 'normal))
           (evil-normalize-keymaps)
           (should (eq (key-binding "q") #'neomoon-view-hide))
           (should (eq (key-binding "gr") #'revert-buffer))
           (evil-motion-state)
           (should (eq (key-binding "q") #'neomoon-view-hide))))
     (evil-mode -1))))

(ert-deftest neomoon-region-update-replaces-the-windows-of-the-old-split-tree ()
  (neomoon-region-test--with
   (let ((ignore-window-parameters t)) (delete-other-windows))
   (set-window-parameter (selected-window) 'neomoon-leaf 'main)
   (select-window (split-window-right))
   (set-window-parameter nil 'neomoon-leaf 'work)
   (neomoon-region-update)
   (should (= 4 (length (window-list nil 'no-minibuf))))
   (should-not (cl-some (lambda (w) (window-parameter w 'neomoon-leaf)) (window-list)))))

;;;; Node positions and the fx flush

(ert-deftest neomoon-view-pos-follows-a-render-that-moves-a-node ()
  (neomoon-region-test--with
   (neomoon-state-load "r" '((v . "a")))
   (let ((buf (neomoon-view-open 'neomoon-region-test-view "pos")))
     (unwind-protect
         (with-current-buffer buf
           (let ((at (neomoon-view-pos 'k)))
             (should (= at (text-property-any (point-min) (point-max) 'neomoon-node (nth 2 (neomoon-view-cell 'k)))))
             ;; text inserted before the node moves it: the cached start must not be reused
             (let ((inhibit-read-only t)) (goto-char (point-min)) (insert "xxxx"))
             (should (= (neomoon-view-pos 'k) (+ at 4)))))
       (kill-buffer buf)))))

(ert-deftest neomoon-fx-flush-binds-only-a-view-that-rendered ()
  (neomoon-region-test--with
   (neomoon-state-load "r" '((v . "a")))
   (let ((buf (neomoon-view-open 'neomoon-region-test-view "flush")) (neomoon-fx--binds nil) (runs 0))
     (unwind-protect
         (cl-letf (((symbol-function 'neomoon-fx-available-p) (lambda () (null neomoon-fx--refused)))
                   ((symbol-function 'neomoon-fx--place) #'ignore))
           (set-window-buffer (selected-window) buf)
           (neomoon-fx-bind 'neomoon-region-test-view (lambda (_) (cl-incf runs) nil))
           (neomoon-fx--flush)
           (should (= runs 1))
           (neomoon-fx--flush)
           (should (= runs 1))
           (with-current-buffer buf (setq neomoon-view--at (1+ neomoon-view--at)))
           (neomoon-fx--flush)
           (should (= runs 2)))
       (kill-buffer buf)))))
;;;; Scrolling

(defun neomoon-scroll-test--wheel (y &optional type)
  "A precise wheel event of Y pixels in the selected window."
  (list (or type (if (> y 0) 'wheel-up 'wheel-down)) (list (selected-window) 1 '(5 . 5) 0) 1 1 (cons 0.0 (float y))))

(defun neomoon-scroll-test--run (events)
  "Run the wheel commands of EVENTS, all pending at once, as the command loop does.
The answer is (STEPS REDISPLAYS REST): the pixels of each step, the redisplays
that `post-command-hook' made, and the input that was left for others."
  (let ((unread-command-events (copy-sequence events)) (steps nil) (draws 0) (rest nil))
    (cl-letf (((symbol-function 'redisplay) (lambda (&rest _) (cl-incf draws)))
              ((symbol-function 'window-text-height) (lambda (&rest _) 500)))
      (while unread-command-events
        (let* ((last-command-event (pop unread-command-events))
               (this-command (if (consp last-command-event) 'pixel-scroll-precision 'self-insert-command)))
          (if (consp last-command-event) (push (cdr (nth 4 last-command-event)) steps) (push last-command-event rest))
          (run-hooks 'post-command-hook))))
    (list (nreverse steps) draws (nreverse rest))))

(ert-deftest neomoon-scroll-a-burst-of-wheel-events-is-one-step-after-the-first ()
  "Each small touchpad delta was a command and a redisplay: the text lagged behind the fingers (12-22)."
  (with-temp-buffer
    (pcase-let ((`(,steps ,draws ,_) (neomoon-scroll-test--run (make-list 40 (neomoon-scroll-test--wheel -6)))))
      (should (equal steps '(-6.0 -234.0)))    ; no distance is lost
      (should (= draws 1)))))

(ert-deftest neomoon-scroll-a-merge-keeps-direction-order-and-other-input ()
  (with-temp-buffer
    (let ((up (neomoon-scroll-test--wheel 5)) (down (neomoon-scroll-test--wheel -5)))
      ;; a turn of the fingers is a step of its own
      (should (equal (car (neomoon-scroll-test--run (list up up up down down))) '(5.0 10.0 -10.0)))
      ;; a key between two steps is read between them
      (should (equal (neomoon-scroll-test--run (list up up up ?x down down down)) '((5.0 10.0 -5.0 -10.0) 3 (?x))))
      ;; double-wheel-up is the same finger
      (should (equal (car (neomoon-scroll-test--run (list up up (neomoon-scroll-test--wheel 5 'double-wheel-up)))) '(5.0 10.0)))
      ;; another modifier is another command
      (should (equal (car (neomoon-scroll-test--run (list up up (neomoon-scroll-test--wheel 5 'C-wheel-up)))) '(5.0 5.0 5.0))))))

(ert-deftest neomoon-scroll-a-merged-step-stays-shorter-than-the-window ()
  "`pixel-scroll-precision' scrolls by lines, not pixels, when a step is longer than the window."
  (with-temp-buffer
    (let ((steps (car (neomoon-scroll-test--run (make-list 11 (neomoon-scroll-test--wheel 100))))))
      (should (= 1100 (apply #'+ steps)))
      (should (< (apply #'max steps) 500)))))

(ert-deftest neomoon-scroll-a-step-that-failed-undrawn-is-taken-again ()
  "Neomacs finds no text under the header line until the last step is drawn: integer-or-marker-p, nil."
  (let ((this-command 'pixel-scroll-precision) (last-command-event (neomoon-scroll-test--wheel -5))
        (data '(wrong-type-argument integer-or-marker-p nil)) did)
    (cl-letf (((symbol-function 'redisplay) (lambda (&rest _) (push 'drawn did)))
              ((symbol-function 'pixel-scroll-precision) (lambda (e) (push e did))))
      (should (run-hook-with-args-until-success 'neomoon-heal-mend-functions data ""))
      (should (equal did (list last-command-event 'drawn)))
      ;; any other error, and one of another command, is reported as before
      (should-not (run-hook-with-args-until-success 'neomoon-heal-mend-functions '(void-variable x) ""))
      (let ((this-command 'next-line))
        (should-not (run-hook-with-args-until-success 'neomoon-heal-mend-functions data ""))))))
