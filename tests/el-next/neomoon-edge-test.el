;;; neomoon-edge-test.el --- the bar on one edge: its pieces, its switch, its prompts -*- lexical-binding: t -*-

(require 'ert)
(require 'cl-lib)
(require 'tab-bar)
(require 'neomoon)
(require 'neomoon-edge)

(defmacro neomoon-edge-test--with (side &rest body)
  "Run BODY with the bar at SIDE and one session, t, in focus; all is put back."
  (declare (indent 1))
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-region-shape 'wide)
         (neomoon-roles '("t")) (neomoon-edge--message nil) (neomoon-preset--role-tabs-items nil)
         (neomoon-context-elsewhere nil) (neomoon-preset-tab-bar-format neomoon-preset-tab-bar-format) (tab-bar-format nil)
         (set-message-functions nil) (minibuffer-setup-hook nil) (neomoon-state-flush-hook nil))
     (cl-letf (((symbol-function 'neomoon-defer) #'ignore) ((symbol-function 'tab-bar-mode) (lambda (arg) (setq tab-bar-mode (> arg 0)))))
       (let ((tab-bar-mode t))
         (neomoon-state-load "session/t" (list '(session . ((v . 1) (state . "idle"))) '(usage . ((context_tokens . 312000)))))
         (neomoon-state-load "ui/edge" '((side . ,side)))
         (neomoon-edge--apply)
         (unwind-protect (progn ,@body) (neomoon-edge--row ""))))))

(ert-deftest neomoon-edge-the-top-bar-has-the-message-and-the-meter ()
  (neomoon-edge-test--with top
    (should (memq 'neomoon-edge-meter-tab tab-bar-format))
    (should (string-match-p "31% · 312k" (nth 2 (car (neomoon-edge-meter-tab)))))
    (should-not (neomoon-context-header "t"))   ; not a second time in its header
    (should (run-hook-with-args-until-success 'set-message-functions "Saved"))
    (should (string-match-p "Saved" (nth 2 (car (neomoon-edge-message-tab)))))
    ;; what does not fit stays in the echo area
    (should-not (neomoon-edge--message-set "two\nlines"))
    (should-not (neomoon-edge--message-set (make-string 200 ?x)))
    (neomoon-edge--message-end)
    (should-not (neomoon-edge-message-tab))))

(ert-deftest neomoon-edge-the-bottom-bar-is-the-minibuffers-row ()
  (neomoon-edge-test--with bottom
    (should-not tab-bar-mode)
    (let ((row (lambda () (with-current-buffer " *Minibuf-0*" (buffer-string)))))
      (should (string-match-p "31% · 312k" (funcall row)))
      (neomoon-edge--message-set "Saved")
      (should (string-match-p "Saved.*312k" (funcall row)))
      (should (text-property-not-all 0 (length (funcall row)) 'keymap nil (funcall row))))))

(ert-deftest neomoon-edge-off-and-on-a-phone-nothing-is-changed ()
  (neomoon-edge-test--with nil
    (should (equal tab-bar-format '(neomoon-preset-role-tabs-format tab-bar-format-align-right neomoon-preset-slot-tab)))
    (should-not (or set-message-functions minibuffer-setup-hook neomoon-context-elsewhere)))
  (neomoon-edge-test--with top
    (let ((neomoon-region-shape 'narrow))
      (should-not (neomoon-edge-side))
      (should-not (neomoon-edge--message-set "Saved")))))

(ert-deftest neomoon-edge-it-is-the-top-until-the-user-chooses-and-off-stays-off ()
  (neomoon-edge-test--with top
    (neomoon-state-drop "ui/edge")
    (should (eq (neomoon-edge-side) 'top))
    (cl-letf (((symbol-function 'neomoon-ui-set) (lambda (name value) (neomoon-state-load (concat "ui/" name) value))))
      (should (equal (cl-loop repeat 3 do (neomoon-edge) collect (neomoon-edge-side)) '(bottom nil top))))
    (let ((neomoon-preset-tab-bar nil)) (should-not (neomoon-edge-side)))))   ; no bar to say it in

(ert-deftest neomoon-edge-a-searchs-prompt-stays-while-it-runs ()
  (neomoon-edge-test--with top
    (neomoon-edge--message-set "I-search: word")
    (let ((isearch-mode t)) (neomoon-edge--message-end) (should neomoon-edge--message))
    (neomoon-edge--message-end)
    (should-not neomoon-edge--message)))

(ert-deftest neomoon-edge-a-prompts-window-leaves-the-others-as-they-were ()
  (neomoon-edge-test--with top
    (save-window-excursion
      (delete-other-windows)
      (split-window-below)
      (let* ((sizes (lambda () (mapcar #'window-total-height (window-list nil 'no-minibuf (frame-first-window))))) (before (funcall sizes)))
        (with-temp-buffer
          (cl-letf (((symbol-function 'minibufferp) (lambda (&rest _) t)))
            (setq neomoon-edge--window (neomoon-edge--open (current-buffer) nil)))
          (should (eq neomoon-edge--window (frame-first-window)))
          (should (= (window-total-width neomoon-edge--window) (frame-width)))
          (neomoon-edge--close))
        (should (equal (funcall sizes) before))))))

(provide 'neomoon-edge-test)
;;; neomoon-edge-test.el ends here
