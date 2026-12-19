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
                    (string-width (neomoon-widget-state 'running :agent)))
              widths)))
    (should (equal (car widths) (cadr widths)))))

(ert-deftest neomoon-widget-text-renderer ()
  (neomoon-widget-test--with 'text
    (should-not (neomoon-widget-meter nil nil))
    (should-not (neomoon-widget-meter 1 0))
    (should (equal (substring-no-properties (neomoon-widget-tail "abcdefghij\nk" 6)) "abcde…"))
    (should-not (neomoon-widget-tail "" 20))
    (should-not (neomoon-widget-tail "x" 2))))

(ert-deftest neomoon-widget-svg-renderer-is-data-of-the-palette ()
  (neomoon-widget-test--with 'svg
    (let ((chip (neomoon-widget-test--data (neomoon-widget-chip "a<b" :agent)))
          (meter (neomoon-widget-test--data (neomoon-widget-meter 5 10)))
          (ring (neomoon-widget-test--data (neomoon-widget-state 'running :command)))
          (cross (neomoon-widget-test--data (neomoon-widget-state 'fail :command))))
      (should (string-match-p "<text [^>]*>a&lt;b</text>" chip))
      (should (string-match-p (regexp-quote (neomoon-transcript-colour :agent)) chip))
      (should (string-match-p (regexp-quote (neomoon-theme-color 'run)) meter))
      (should (string-match-p "width='5\\.0*'" meter))   ; half of ten cells at one pixel each
      (should (string-match-p "<circle[^>]*fill='none'" ring))
      (should (string-match-p (regexp-quote (neomoon-transcript-colour :error)) cross))
      ;; one image per data
      (should (eq (get-text-property 0 'display (neomoon-widget-state 'ok :agent))
                  (get-text-property 0 'display (neomoon-widget-state 'ok :agent)))))))

(ert-deftest neomoon-widget-live-rows-never-wrap ()
  "Narrow and wide rows are cut to the window: no line is wider than the room."
  (neomoon-widget-test--with 'text
    (dolist (shape '(narrow wide))
      (let ((neomoon-region-shape shape) (long (make-string 200 ?x)))
        (dolist (row `((:kind agent :type "implementer" :label ,long :ago "12m" :kids 3 :latest ,long :progress ((done . 6) (total . 10)))
                       (:kind cmd :label ,long :ago "4m" :latest ,long)))
          (dolist (line (split-string (neomoon-test-visible (neomoon-board-middle-draw row "r")) "\n"))
            (should (<= (string-width line) 80))))))))

;;; neomoon-widget-test.el ends here
