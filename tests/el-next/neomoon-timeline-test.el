;;; neomoon-timeline-test.el --- the messages of all agents in one flow by time -*- lexical-binding: t -*-

(require 'ert)
(require 'cl-lib)
(require 'neomoon-test-util)
(require 'neomoon-timeline)

(defun neomoon-timeline-test--session (role &rest messages)
  "Give ROLE a session of MESSAGES, each (ID TYPE STARTED TEXT), in one turn that began at 100."
  (neomoon-state-load (concat "session/" role)
                      `((session (state . "running") (read . "none")) (turns ((id . "t1") (state . "running") (started . 100.0)))
                        (blocks ,@(mapcar (pcase-lambda (`(,id ,type ,started ,text))
                                            `((id . ,id) (turn . "t1") (type . ,type) (text . ,text) ,@(and started `((started . ,started)))))
                                          messages))))
  (neomoon-state-flush))

(defmacro neomoon-timeline-test--with (&rest body)
  "Run BODY in the timeline of the agents ant and bee, in the selected window."
  (declare (indent 0))
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (neomoon-view--live nil) (neomoon-timeline--held nil) (neomoon-state-flush-hook nil))
     (neomoon-timeline-test--session "ant" '("u0" "user" 100.0 "to ant") '("a1" "text" 130.0 "ant one") '("a2" "text" 300.0 "ant two"))
     (neomoon-timeline-test--session "bee" '("u0" "user" 120.0 "to bee") '("b1" "text" 200.0 "bee one"))
     (save-window-excursion
       (delete-other-windows)
       (neomoon-timeline)
       (unwind-protect (progn ,@body) (kill-buffer "*nm:timeline*")))))

(defun neomoon-timeline-test--keys () (mapcar #'car neomoon-view--cells))

(ert-deftest neomoon-timeline-order-is-by-start-over-sessions-with-the-same-ids ()
  (neomoon-timeline-test--with
    (should (equal (neomoon-timeline-test--keys) '("ant/u0" "bee/u0" "ant/a1" "bee/b1" "ant/a2")))
    (let ((text (neomoon-test-visible (buffer-string))) (at 0))
      (should-not (string-match-p "Ant +to ant" text))
      (dolist (s '("to ant" "to bee" "ant one" "bee one" "ant two")) (should (setq at (string-search s text at))))
      (should (= 2 (cl-count-if (lambda (c) (memq 'to (nth 1 c))) neomoon-view--cells))))
    ;; one start: by agent, then by place; no start: the turn's
    (neomoon-timeline-test--session "bee" '("x" "text" 130.0 "x") '("y" "text" 130.0 "y") '("z" "text" 130.0 "z"))
    (should (equal (neomoon-timeline-test--keys) '("ant/u0" "ant/a1" "bee/x" "bee/y" "bee/z" "ant/a2")))
    (neomoon-timeline-test--session "bee" '("b" "text" nil "old daemon"))
    (should (equal (neomoon-timeline-test--keys) '("ant/u0" "bee/b" "ant/a1" "ant/a2")))))

(ert-deftest neomoon-timeline-a-late-whole-reply-goes-above-what-started-after-it ()
  (neomoon-timeline-test--with
    (let ((last (nth 2 (neomoon-view-cell "ant/a2"))))
      (should (= (point) (window-point) (point-max)))
      (neomoon-timeline-test--session "bee" '("u0" "user" 120.0 "to bee") '("b1" "text" 200.0 "bee one") '("b2" "text" 250.0 "late"))
      (should (equal (neomoon-timeline-test--keys) '("ant/u0" "bee/u0" "ant/a1" "bee/b1" "bee/b2" "ant/a2")))
      (should (eql last (nth 2 (neomoon-view-cell "ant/a2"))))   ; what is below it was not drawn again
      (should (= (window-point) (point-max))))))

(ert-deftest neomoon-timeline-an-agent-goes-off-and-on-and-a-new-one-shows ()
  (neomoon-timeline-test--with
    (neomoon-timeline-toggle "bee")
    (should (equal (neomoon-timeline-test--keys) '("ant/u0" "ant/a1" "ant/a2")))
    (should (equal (neomoon-get "ui/timeline/main" 'on) '("ant")))
    (should (string-match-p "without Bee" (neomoon-view-header)))
    (neomoon-timeline-toggle "ant")
    (should-not (neomoon-timeline-test--keys))
    (neomoon-timeline-toggle "ant")
    (neomoon-timeline-toggle "bee")
    (should (= 5 (length (neomoon-timeline-test--keys))))
    (neomoon-timeline-test--session "cat" '("u0" "user" 400.0 "to cat"))
    (should (equal (last (neomoon-timeline-test--keys)) '("cat/u0")))
    (neomoon-timeline-test--session "cat" '("u0" "user" 400.0 "to cat") '("c1" "text" 410.0 "cat one"))   ; it is read from now on
    (should (equal (last (neomoon-timeline-test--keys)) '("cat/c1")))
    (neomoon-timeline-test--session "host:dog" '("u0" "user" 500.0 "elsewhere"))
    (should (= 7 (length (neomoon-timeline-test--keys))))))

(ert-deftest neomoon-timeline-a-draw-keeps-the-readers-place-and-reads-nothing ()
  (neomoon-timeline-test--with
    (let ((neomoon-transcript-viewport 3) sent)
      (cl-letf (((symbol-function 'neomoon-shim-send) (lambda (&rest args) (push args sent))))
        (neomoon-view-render)
        (should (equal (neomoon-timeline-test--keys) '("more" "ant/a1" "bee/b1" "ant/a2")))
        (let ((at (1+ (neomoon-view-pos "ant/a1"))))
          (goto-char at) (set-window-point nil at) (set-window-start nil at)
          (neomoon-timeline-test--session "bee" '("u0" "user" 120.0 "to bee") '("b1" "text" 200.0 "bee one") '("b2" "text" 400.0 "new") '("b3" "text" 500.0 "newer"))
          (should (equal (neomoon-timeline-test--keys) '("more" "ant/a1" "bee/b1" "ant/a2" "bee/b2" "bee/b3")))
          (should (= (window-point) (1+ (neomoon-view-pos "ant/a1"))))
          (should (equal (neomoon-view-key-at (window-start)) "ant/a1")))
        ;; at the end again, the limit counts
        (neomoon-timeline-end) (set-window-point nil (point))
        (neomoon-view-render)
        (should (equal (neomoon-timeline-test--keys) '("more" "ant/a2" "bee/b2" "bee/b3")))
        (should-not sent)))))

(ert-deftest neomoon-timeline-says-where-an-agents-earlier-turns-are-not-held ()
  (neomoon-timeline-test--with
    (cl-letf (((symbol-function 'neomoon-shim-earlier-id) (lambda (key) (and (equal key "session/bee") "t0"))))
      (setq neomoon-timeline--held nil)
      (neomoon-view-render)
      (should (equal (seq-take (neomoon-timeline-test--keys) 2) '("ant/u0" "bee/earlier")))
      (let (asked)
        (cl-letf (((symbol-function 'neomoon-shim-earlier) (lambda (role turn _) (setq asked (list role turn)))))
          (goto-char (neomoon-view-pos "bee/earlier")) (search-forward "earlier") (neomoon-widget-press))
        (should (equal asked '("bee" "t0")))))))

(provide 'neomoon-timeline-test)
;;; neomoon-timeline-test.el ends here
