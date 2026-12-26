;;; neomoon-widget-test.el --- the graphical parts of the Live rows, both renderers -*- lexical-binding: t -*-

(require 'ert)
(require 'neomoon-test-util)
(require 'neomoon-widget)
(require 'neomoon-board)

(defmacro neomoon-widget-test--with (renderer &rest body)
  `(let ((neomoon-widget-renderer ,renderer) (neomoon-widget--images (make-hash-table :test #'equal))) ,@body))

(defun neomoon-widget-test--data (string)
  "The SVG data a widget STRING shows, or nil when it is text."
  (let ((d (get-text-property 0 'display string))) (and (eq (car-safe d) 'image) (plist-get (cdr d) :data))))

(ert-deftest neomoon-widget-renderer-is-chosen-by-the-setting ()
  (neomoon-widget-test--with 'svg (should (neomoon-widget-svg-p)))
  (neomoon-widget-test--with 'text (should-not (neomoon-widget-svg-p)))
  (neomoon-widget-test--with 'auto (should-not (neomoon-widget-svg-p))))   ; batch has no graphic frame

(ert-deftest neomoon-widget-text-parts-take-the-cells-the-svg-ones-do ()
  (let (widths)
    (dolist (r '(text svg))
      (neomoon-widget-test--with r
        (push (list (string-width (neomoon-widget-chip "agent" :agent)) (string-width (neomoon-widget-meter 3 6))
                    (string-width (neomoon-widget-gutter :agent)))
              widths)))
    (should (equal (car widths) (cadr widths)))))

(ert-deftest neomoon-widget-text-renderer ()
  (neomoon-widget-test--with 'text
    (should-not (neomoon-widget-meter nil nil))
    (should-not (neomoon-widget-meter 1 0))))

;; a meter's estimate and the wait chip
(ert-deftest neomoon-widget-meter-estimate-and-wait-chip ()
  (neomoon-widget-test--with 'text
    (should (equal (substring-no-properties (neomoon-widget-meter 3 7 240)) (concat (substring-no-properties (neomoon-transcript-bar 3 7)) " 3/7 ~4m")))
    (should (string-suffix-p " ~1h" (substring-no-properties (neomoon-widget-meter 3 7 3600))))
    (should (string-suffix-p " ~1m" (substring-no-properties (neomoon-widget-meter 3 7 20))))
    (should (equal (substring-no-properties (neomoon-widget-meter 3 7 nil)) (concat (substring-no-properties (neomoon-transcript-bar 3 7)) " 3/7")))
    (should (equal (substring-no-properties (neomoon-widget-wait "user")) " you "))
    (should (equal (substring-no-properties (neomoon-widget-wait 'build)) " build ")))
  (dolist (r '(text svg))
    (neomoon-widget-test--with r
      (should (= (string-width (neomoon-widget-wait "lock")) (+ 2 (length "lock"))))
      (should (= (string-width (neomoon-widget-meter 3 6 90)) (+ (string-width (neomoon-widget-meter 3 6)) 4)))))
  (neomoon-widget-test--with 'svg
    (should (string-match-p (regexp-quote (neomoon-transcript-colour :pending)) (neomoon-widget-test--data (neomoon-widget-wait "agent"))))))

(ert-deftest neomoon-widget-svg-renderer-is-data-of-the-palette ()
  (neomoon-widget-test--with 'svg
    (let ((chip (neomoon-widget-test--data (neomoon-widget-chip "a<b" :agent)))
          (meter (neomoon-widget-test--data (neomoon-widget-meter 5 10)))
          (ring (neomoon-widget-test--data (neomoon-widget-gutter :command)))
          (line (neomoon-widget-test--data (neomoon-widget-gutter))))
      (should (string-match-p "<text [^>]*>a&lt;b</text>" chip))
      (should (string-match-p (regexp-quote (neomoon-transcript-colour :agent)) chip))
      (should (string-match-p (regexp-quote (neomoon-theme-color 'run)) meter))
      (should (string-match-p "width='5\\.0*'" meter))   ; half of ten cells at one pixel each
      (should (string-match-p "<circle[^>]*fill='none'" ring))
      (should (string-search (neomoon-transcript-colour :command) ring))
      (should (string-search (neomoon-transcript-colour :gutter) line))
      (should-not (string-search "<circle" line))
      ;; one image per data
      (should (eq (get-text-property 0 'display (neomoon-widget-gutter :agent))
                  (get-text-property 0 'display (neomoon-widget-gutter :agent)))))))

(ert-deftest neomoon-widget-room-stays-while-nobody-sees-the-buffer ()
  "The daemon's own frame does not count, and a hidden buffer keeps its width."
  (with-temp-buffer
    (should (= (neomoon-widget-room) 80))
    (let ((window (selected-window)) (mine t))
      (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (list window)))
                ((symbol-function 'neomoon-widget-nobodys-p) (lambda (_) (not mine)))
                ((symbol-function 'window-body-width) (lambda (&rest _) (if mine 170 40))))
        (should (= (neomoon-widget-room) 169))
        (setq mine nil)
        (should (= (neomoon-widget-room) 169))))))

(ert-deftest neomoon-widget-live-rows-never-wrap ()
  "Narrow and wide rows are cut to the window: no line is wider than the room."
  (neomoon-widget-test--with 'text
    (dolist (shape '(narrow wide))
      (let ((neomoon-region-shape shape) (long (make-string 200 ?x)))
        (dolist (row `((:kind agent :type "implementer" :label ,long :ago "12m" :kids 3 :step ,long :progress ((done . 6) (total . 10) (eta_s . 600))
                        :purpose ,(concat "p" long) :wait ,(concat "build: " long) :next ,long)
                       (:kind cmd :label ,long :ago "4m" :step ,long)))
          (dolist (line (split-string (neomoon-test-visible (neomoon-board-middle-draw row "r")) "\n"))
            (should (<= (string-width line) 80))))))))

;;; neomoon-widget-test.el ends here
