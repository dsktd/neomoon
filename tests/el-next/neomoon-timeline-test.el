;;; neomoon-timeline-test.el --- the messages of all agents in one flow by time -*- lexical-binding: t -*-

(require 'ert)
(require 'cl-lib)
(require 'evil)
(require 'neomoon-test-util)
(require 'neomoon-test-stub)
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
         (neomoon-root (make-temp-file "nmtimeline" t)) (neomoon-embed-on t)
         (neomoon-view--live nil) (neomoon-timeline--held nil) (neomoon-state-flush-hook nil))
     (dolist (role '("ant" "bee")) (neomoon-state-load (concat "ui/shim/" role) '((state . live))))
     (neomoon-timeline-test--session "ant" '("u0" "user" 100.0 "to ant") '("a1" "text" 130.0 "ant one") '("a2" "text" 300.0 "ant two"))
     (neomoon-timeline-test--session "bee" '("u0" "user" 120.0 "to bee") '("b1" "text" 200.0 "bee one"))
     (save-window-excursion
       (delete-other-windows)
       (neomoon-timeline)
       (unwind-protect (progn ,@body)
         (dolist (b '("*nm:timeline*" "*nm:compose timeline/main*"))
           (when (get-buffer b) (let ((kill-buffer-hook nil)) (kill-buffer b))))
         (neomoon-sched-cancel '(neomoon-talk-compose "timeline/main"))
         (delete-directory neomoon-root t)))))

(defun neomoon-timeline-test--keys () (remove "compose:room" (mapcar #'car neomoon-view--cells)))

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

;; The card you answer on

(defun neomoon-timeline-test--type (keys) (execute-kbd-macro (kbd keys)) (set-buffer (window-buffer)))

(defun neomoon-timeline-test--card ()
  "What the open card names and says, (NAME TEXT), or nil when it is closed."
  (when-let* ((bounds (neomoon-embed--bounds)) (margin (neomoon-test-visible (get-text-property (car bounds) 'line-prefix))))
    (list (and (string-match "You › \\(\\w+\\)" margin) (match-string 1 margin)) (neomoon-embed--text))))

(defmacro neomoon-timeline-test--saying (&rest body)
  "Run BODY in the timeline with evil on; `said' has what was sent, (ROLE . TEXT), the last first."
  (declare (indent 0))
  `(neomoon-timeline-test--with
     (evil-local-mode 1)
     (let (said)
       (cl-letf (((symbol-function 'neomoon-op-say) (lambda (role text &rest _) (push (cons role text) said))))
         ,@body))))

(ert-deftest neomoon-timeline-the-card-is-for-who-wrote-the-message-or-got-it ()
  "With an empty draft; text keeps its receiver, wherever the card opens, and survives a restart."
  (neomoon-timeline-test--saying
    (pcase-dolist (`(,key ,name) '(("bee/b1" "Bee") ("ant/a1" "Ant") ("bee/u0" "Bee") ("ant/u0" "Ant")))
      (goto-char (neomoon-view-pos key))
      (neomoon-timeline-test--type "r")
      (should (equal (neomoon-timeline-test--card) (list name "")))
      (should (equal (cadr (member key (neomoon-timeline-test--keys))) "compose:head"))
      (should (eq evil-state 'insert))
      (neomoon-timeline-test--type "<escape>")
      (should (neomoon-embed--bounds))
      (neomoon-timeline-test--type "r")
      (should-not (neomoon-timeline-test--card)))
    (goto-char (neomoon-view-pos "bee/b1"))
    (neomoon-timeline-test--type "r h a l f <escape> r")
    (goto-char (neomoon-view-pos "ant/a1"))
    (neomoon-timeline-test--type "r")
    (should (equal (neomoon-timeline-test--card) '("Bee" "half")))
    (neomoon-timeline-test--type "<escape> r")
    (kill-buffer "*nm:compose timeline/main*")
    (neomoon-timeline-test--type "r")
    (should (equal (neomoon-timeline-test--card) '("Bee" "half")))
    ;; the chat's own draft is another
    (should (equal (neomoon-talk--compose-draft "bee") ""))))

(ert-deftest neomoon-timeline-a-message-goes-to-the-name-on-the-card ()
  "What arrives or is toggled meanwhile changes neither; where it cannot go it stays on the card."
  (neomoon-timeline-test--saying
    (goto-char (neomoon-view-pos "bee/b1"))
    (neomoon-timeline-test--type "r y e s")
    (neomoon-timeline-test--session "ant" '("u0" "user" 100.0 "to ant") '("a1" "text" 130.0 "ant one") '("a2" "text" 300.0 "ant two") '("a3" "text" 400.0 "ant three"))
    (should (equal (neomoon-timeline-test--card) '("Bee" "yes")))
    (neomoon-timeline-toggle "bee")
    (should (string-match-p "Bee is off here +Show Bee" (neomoon-test-visible (buffer-string))))
    (should-error (neomoon-embed--send) :type 'user-error)
    (neomoon-timeline-toggle "bee")
    (neomoon-state-load "ui/shim/bee" '((state . down))) (neomoon-state-flush)
    (should (string-search "Bee is not running" (neomoon-test-visible (buffer-string))))
    (should-error (neomoon-embed--send) :type 'user-error)
    (should-not said)
    (should (equal (neomoon-timeline-test--card) '("Bee" "yes")))
    (neomoon-state-load "ui/shim/bee" '((state . live))) (neomoon-state-flush)
    (neomoon-timeline-test--type "C-c C-c")
    (should (equal said '(("bee" . "yes"))))
    (should-not (neomoon-timeline-test--card))
    (should (equal (neomoon-view-key-at) "bee/b1"))
    ;; SPC SPC goes to the end, where r answers the last message
    (call-interactively (key-binding [neomoon-space]))
    (should (= (point) (point-max)))
    (neomoon-timeline-test--type "r")
    (should (equal (neomoon-timeline-test--card) '("Ant" "")))))

(ert-deftest neomoon-timeline-an-agent-is-told-which-older-message-is-meant ()
  (neomoon-timeline-test--saying
    (cl-flet ((send (key) (goto-char (neomoon-view-pos key)) (neomoon-timeline-test--type "r o k C-c C-c") (cdar said))
              (line (whose at words) (format "[about %s, %s: \"%s\"]\nok" whose (format-time-string "%F %H:%M" at) words)))
      (should (equal (send "ant/a2") "ok"))
      (should (equal (send "ant/a1") (line "Ant" 130.0 "ant one")))
      (should (equal (send "ant/u0") (line "my message" 100.0 "to ant")))
      ;; small in your own message, which is not cut or changed
      (neomoon-timeline-test--session "bee" `("u0" "user" 120.0 ,(cdar said)))
      (goto-char (neomoon-view-pos "bee/u0")) (search-forward "[about")
      (should (memq 'neomoon-time (ensure-list (get-text-property (1- (point)) 'face))))
      (search-forward "ok")
      (should-not (memq 'neomoon-time (ensure-list (get-text-property (1- (point)) 'face)))))))

(ert-deftest neomoon-timeline-what-you-sent-shows-until-its-session-has-it ()
  (neomoon-timeline-test--with
    (neomoon-ui-set "ops" '(((id . "q") (role . "bee") (op . "say") (text . "wait") (state . failed) (error . "refused"))))
    (should (equal (last (neomoon-timeline-test--keys)) '("op:q")))
    (should (string-match-p "wait\n.*not sent: refused" (neomoon-test-visible (buffer-string))))
    (should (string-search "You › Bee" (neomoon-test-visible (get-text-property (neomoon-view-pos "op:q") 'line-prefix))))
    ;; answered before it has arrived: the card goes with it
    (goto-char (point-max)) (neomoon-embed-card)
    (should (equal neomoon-embed--place "op:q"))
    (neomoon-timeline-test--session "bee" '("u0" "user" 120.0 "to bee") '("b1" "text" 200.0 "bee one") '("u1" "user" 500.0 "wait"))
    (neomoon-ui-set "ops" nil)
    (should (equal neomoon-embed--place "bee/u1"))))

(ert-deftest neomoon-timeline-the-card-moves-no-line-above-it-and-stays-itself ()
  (neomoon-timeline-test--saying
    (let ((ants (cl-loop for i from 1 to 30 collect (list (format "a%d" i) "text" (+ 1000.0 (* 10 i)) (format "Reply %d." i)))))
      (apply #'neomoon-timeline-test--session "ant" ants)
      (set-window-start nil (neomoon-view-pos "ant/a10") t)
      (goto-char (neomoon-view-pos "ant/a13"))
      ;; the frame of a batch Emacs shows nothing: counted
      (cl-letf (((symbol-function 'pos-visible-in-window-p)
                 (lambda (&optional pos window _)
                   (and (>= pos (window-start window)) (<= (count-screen-lines (window-start window) pos t window) (window-body-height window))))))
        (cl-flet ((row (key) (count-screen-lines (window-start) (neomoon-view-pos key) nil (selected-window))))
          (let ((start (window-start)) (above (row "ant/a13")) (below (row "ant/a14")))
            (neomoon-timeline-test--type "r x")
            (should (= start (window-start))) (should (= above (row "ant/a13"))) (should (= (+ below 2) (row "ant/a14")))
            (let ((card (row "compose")))
              ;; one that lands below it, one that began earlier and lands above it
              (neomoon-timeline-test--session "bee" '("b1" "text" 1115.0 "late, above") '("b2" "text" 2000.0 "below"))
              (should (neomoon-view-pos "bee/b1")) (should (neomoon-view-pos "bee/b2"))
              (should (= card (row "compose")))
              (should (equal (neomoon-timeline-test--card) '("Ant" "x"))))
            (neomoon-timeline-test--session "bee" '("b2" "text" 2000.0 "below"))
            (neomoon-timeline-test--type "<escape> r")
            (should (= above (row "ant/a13"))) (should (= below (row "ant/a14")))))))))

(provide 'neomoon-timeline-test)
;;; neomoon-timeline-test.el ends here
