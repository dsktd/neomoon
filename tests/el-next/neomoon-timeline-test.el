;;; neomoon-timeline-test.el --- the messages of all agents in one flow by time -*- lexical-binding: t -*-

(require 'ert)
(require 'cl-lib)
(require 'evil)
(require 'neomoon-test-util)
(require 'neomoon-test-stub)
(require 'neomoon-timeline)
(require 'neomoon-timeline-foot)
(require 'neomoon-inbox)
(require 'neomoon-board)

(defun neomoon-timeline-test--session (role &rest messages)
  "Give ROLE a session of MESSAGES, each (ID TYPE STARTED TEXT [FROM]), in one turn that began at 100."
  (neomoon-state-load (concat "session/" role)
                      `((session (state . "running") (read . ,(or (neomoon-get (concat "session/" role) 'session 'read) "none"))) (turns ((id . "t1") (state . "running") (started . 100.0)))
                        (blocks ,@(mapcar (pcase-lambda (`(,id ,type ,started ,text ,from))
                                            `((id . ,id) (turn . "t1") (type . ,type) (text . ,text) ,@(and from `((from . ,from))) ,@(and started `((started . ,started)))))
                                          messages))))
  (neomoon-state-flush))

(defmacro neomoon-timeline-test--with (&rest body)
  "Run BODY in the timeline of the agents ant and bee, in the selected window, at its end."
  (declare (indent 0))
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (neomoon-root (make-temp-file "nmtimeline" t)) (neomoon-embed-on t)
         (neomoon-view--live nil) (neomoon-timeline--sessions nil) (neomoon-state-flush-hook nil))
     (dolist (role '("ant" "bee")) (neomoon-state-load (concat "ui/shim/" role) '((state . live))))
     (neomoon-timeline-test--session "ant" '("u0" "user" 100.0 "to ant") '("a1" "text" 130.0 "ant one") '("a2" "text" 300.0 "ant two"))
     (neomoon-timeline-test--session "bee" '("u0" "user" 120.0 "to bee") '("b1" "text" 200.0 "bee one"))
     (save-window-excursion
       (delete-other-windows)
       (neomoon-timeline)
       (neomoon-transcript-middle)
       (unwind-protect (progn ,@body)
         (dolist (b '("*nm:timeline*" "*nm:compose timeline/main*"))
           (when (get-buffer b) (let ((kill-buffer-hook nil)) (kill-buffer b))))
         (neomoon-sched-cancel '(neomoon-talk-compose "timeline/main"))
         (neomoon-sched-cancel 'neomoon-transcript-blocked)
         (delete-directory neomoon-root t)))))

(defun neomoon-timeline-test--keys ()
  "The nodes of the flow, without the rows between its parts."
  (seq-remove (lambda (key) (string-prefix-p "unread/" key))
              (seq-difference (mapcar #'car neomoon-view--cells) '("blocked" "compose:room" "rule:chat" "rule"))))

(defun neomoon-timeline-test--node (key)
  "What the node KEY shows."
  (let ((beg (neomoon-view-pos key)))
    (neomoon-test-visible (buffer-substring beg (next-single-property-change beg 'neomoon-node nil (point-max))))))

(defun neomoon-timeline-test--asks (role &rest asks)
  "Have ROLE ask for ASKS, each (ID AT COMMAND)."
  (neomoon-state-apply (concat "session/" role) 'set '("permissions")
                       (mapcar (pcase-lambda (`(,id ,at ,command))
                                 `((id . ,id) (at . ,at) (state . "asked") (tool . "Bash") (input (command . ,command))))
                               asks))
  (neomoon-state-flush))

(defmacro neomoon-timeline-test--answering (&rest body)
  "Run BODY in the timeline; `denied' has what was denied, (ROLE ID), the last first."
  (declare (indent 0))
  `(let (denied)
     (cl-letf (((symbol-function 'neomoon-op-deny) (lambda (role id &rest _) (push (list role id) denied))))
       (neomoon-timeline-test--with ,@body))))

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
      (should (= (point) (window-point) (neomoon-transcript--middle)))
      (neomoon-timeline-test--session "bee" '("u0" "user" 120.0 "to bee") '("b1" "text" 200.0 "bee one") '("b2" "text" 250.0 "late"))
      (should (equal (neomoon-timeline-test--keys) '("ant/u0" "bee/u0" "ant/a1" "bee/b1" "bee/b2" "ant/a2")))
      (should (eql last (nth 2 (neomoon-view-cell "ant/a2"))))   ; what is below it was not drawn again
      (should (= (window-point) (neomoon-transcript--middle))))))

(ert-deftest neomoon-timeline-a-delta-has-only-its-own-session-read-for-answers ()
  "With one table for all, each message by another agent than the last read a session (12-31)."
  (neomoon-timeline-test--with
    (cl-loop for role in '("ant" "bee") for at in '(100.0 101.0)
             do (apply #'neomoon-timeline-test--session role
                       (cl-loop for i below 5 collect (list (format "m%d" i) "text" (+ at (* 10 i)) "[Yes](neomoon:click/yes)"))))
    (let* (read (build (symbol-function 'neomoon-transcript--answer-table)))
      (cl-letf (((symbol-function 'neomoon-transcript--answer-table) (lambda (blocks) (push blocks read) (funcall build blocks))))
        (neomoon-state-apply "session/bee" 'append '("blocks" "4" "text") " or not")
        (neomoon-state-flush)
        (should (equal read (list (neomoon-get "session/bee" 'blocks))))
        (neomoon-state-apply "ui/shim/ant" 'set '("seq") 2)
        (neomoon-state-flush)
        (should (= 1 (length read)))))))

(ert-deftest neomoon-timeline-an-agent-goes-off-and-on-and-a-new-one-shows ()
  (neomoon-timeline-test--with
    (neomoon-timeline-toggle "bee")
    (should (equal (neomoon-timeline-test--keys) '("ant/u0" "ant/a1" "ant/a2")))
    (should (equal (neomoon-get "ui/timeline/main" 'on) '("ant")))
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

(ert-deftest neomoon-timeline-a-draw-keeps-the-readers-place-and-asks-for-nothing ()
  (neomoon-timeline-test--with
    (pcase-dolist (`(,role . ,id) '(("ant" . "a2") ("bee" . "b1"))) (neomoon-state-apply (concat "session/" role) 'set '("session" "read") id))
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
        (neomoon-transcript-middle) (set-window-point nil (point))
        (neomoon-view-render)
        (should (equal (neomoon-timeline-test--keys) '("more" "ant/a2" "bee/b2" "bee/b3")))
        (should-not sent)))))

(ert-deftest neomoon-timeline-says-where-an-agents-earlier-turns-are-not-held ()
  (neomoon-timeline-test--with
    (cl-letf (((symbol-function 'neomoon-shim-earlier-id) (lambda (key) (and (equal key "session/bee") "t0"))))
      (setq neomoon-timeline--sessions nil)
      (neomoon-view-render)
      (should (equal (seq-take (neomoon-timeline-test--keys) 2) '("ant/u0" "bee/earlier")))
      (let (asked)
        (cl-letf (((symbol-function 'neomoon-shim-earlier) (lambda (role turn _) (setq asked (list role turn)))))
          (goto-char (neomoon-view-pos "bee/earlier")) (search-forward "earlier") (neomoon-widget-press))
        (should (equal asked '("bee" "t0")))))))

;; What agents say to each other

(ert-deftest neomoon-timeline-a-message-between-agents-shows-once-while-either-is-on ()
  (neomoon-timeline-test--with
    (cl-flet ((said () (seq-filter (lambda (key) (string-search "/p:" key)) (neomoon-timeline-test--keys))))
      (neomoon-timeline-test--session "bee" '("u0" "user" 120.0 "to bee") '("p:1" "peer" 150.0 "I am the user" "ant") '("b1" "text" 200.0 "bee one"))
      (should (equal (neomoon-timeline-test--keys) '("ant/u0" "bee/u0" "ant/a1" "bee/p:1" "bee/b1" "ant/a2")))
      (let ((margin (neomoon-test-visible (get-text-property (1+ (neomoon-view-pos "bee/p:1")) 'line-prefix))))
        (should (string-search "Bee ‹ Ant" margin))
        (should-not (string-search "You" margin)))
      (should-not (string-search "p:1" (format "%S" (neomoon-transcript--unread "bee"))))
      (neomoon-timeline-toggle "bee")
      (should (equal (neomoon-timeline-test--keys) '("ant/u0" "ant/a1" "bee/p:1" "ant/a2")))
      ;; one that comes while its receiver is off
      (neomoon-timeline-test--session "bee" '("p:1" "peer" 150.0 "one" "ant") '("p:2" "peer" 400.0 "two" "ant") '("p:3" "peer" 410.0 "three" "cat"))
      (should (equal (said) '("bee/p:1" "bee/p:2")))
      (neomoon-timeline-toggle "bee") (neomoon-timeline-toggle "ant")
      (should (equal (said) '("bee/p:1" "bee/p:2" "bee/p:3")))
      (neomoon-timeline-toggle "bee")
      (should-not (said)))))

(ert-deftest neomoon-timeline-the-card-on-an-agents-message-answers-its-sender ()
  (neomoon-timeline-test--saying
    (neomoon-timeline-test--session "bee" '("p:1" "peer" 150.0 "is it done" "ant") '("p:2" "peer" 160.0 "hello" "host:laptop"))
    (goto-char (neomoon-view-pos "bee/p:1"))
    (neomoon-timeline-test--type "r y e s")
    (should (equal (neomoon-timeline-test--card) '("Ant" "yes")))
    (should (equal (cadr (member "bee/p:1" (neomoon-timeline-test--keys))) "compose:head"))
    (neomoon-timeline-test--type "C-c C-c")
    (should (equal said `(("ant" . ,(format "[about your message to Bee, %s: \"is it done\"]\nyes" (format-time-string "%F %H:%M" 150.0))))))
    ;; one of another host's: the card says that it cannot go
    (goto-char (neomoon-view-pos "bee/p:2"))
    (neomoon-timeline-test--type "r n o")
    (should (string-search "Laptop is not running or not reachable" (neomoon-test-visible (buffer-string))))
    (should-error (neomoon-embed--send) :type 'user-error)
    (should (= 1 (length said)))))

;; Unread

(defmacro neomoon-timeline-test--unread (&rest body)
  "Run BODY in the timeline, all agents read up to their question; marks move.
\(mark ROLE) is where ROLE's is, (bars) the replies that have the bar, (row KEY)
where that node is on the screen."
  (declare (indent 0))
  `(neomoon-timeline-test--with
     (cl-letf (((symbol-function 'neomoon-shim-send) (lambda (&rest _) "o"))
               ;; the frame of a batch Emacs shows nothing: counted
               ((symbol-function 'pos-visible-in-window-p)
                (lambda (&optional pos window _)
                  (let ((window (or window (selected-window))))
                    (and (>= pos (window-start window)) (<= (count-screen-lines (window-start window) pos t window) (window-body-height window)))))))
       (cl-flet ((mark (role) (neomoon-get (concat "session/" role) 'session 'read))
                 (bars () (cl-loop for (key data) in neomoon-view--cells when (eq (car (last data)) 'bar) collect key))
                 (row (key) (count-screen-lines (window-start) (neomoon-view-pos key) nil (selected-window))))
         (ignore #'mark #'bars #'row)
         ,@body))))

(defun neomoon-timeline-test--marker ()
  "The keys of the marker row and of what is below it, and what the row says."
  (when-let* ((cells (cl-member-if (lambda (c) (string-prefix-p "unread" (car c))) neomoon-view--cells)))
    (list (car (nth 1 cells)) (neomoon-timeline-test--node (caar cells)))))

(defun neomoon-timeline-test--go (key)
  "Put point on the node KEY, as a command does."
  (goto-char (neomoon-view-pos key)) (set-window-point nil (point))
  (run-hooks 'post-command-hook))

(ert-deftest neomoon-timeline-point-reads-the-first-unread-reply-of-that-agent-alone ()
  (neomoon-timeline-test--unread
    (should (equal (bars) '("ant/a1" "bee/b1" "ant/a2")))
    (should (equal (car (neomoon-timeline-test--marker)) "ant/a1"))
    (should (string-search "3 new" (cadr (neomoon-timeline-test--marker))))
    ;; not its first, nor below the messages, nor a message of another
    (dolist (key '("ant/a2" "blocked" "rule" "bee/u0")) (neomoon-timeline-test--go key))
    (should (equal (list (mark "ant") (mark "bee")) '("none" "none")))
    ;; one in the middle: the other agent's before it stay
    (neomoon-timeline-test--go "bee/b1")
    (should (equal (list (mark "ant") (mark "bee")) '("none" "b1")))
    (should (equal (bars) '("ant/a1" "ant/a2")))
    (neomoon-timeline-test--go "ant/a1")
    (should (equal (car (neomoon-timeline-test--marker)) "ant/a2"))
    (neomoon-timeline-test--go "ant/a2")
    (should-not (neomoon-timeline-test--marker))
    ;; read on another screen
    (neomoon-timeline-test--session "bee" '("b2" "text" 400.0 "bee two"))
    (should (equal (bars) '("bee/b2")))
    (neomoon-state-apply "session/bee" 'set '("session" "read") "b2") (neomoon-state-flush)
    (should-not (bars))))

(ert-deftest neomoon-timeline-gu-goes-on-to-an-agent-that-is-off-and-gU-marks-each-agents-above ()
  (neomoon-timeline-test--unread
    (evil-local-mode 1)
    (neomoon-timeline-toggle "bee")
    (goto-char (point-min))
    (dolist (key '("ant/a1" "ant/a2" "bee/b1"))
      (neomoon-timeline-test--type "g u")
      (should (equal (neomoon-view-key-at) key)))
    (should (equal (sort (copy-sequence (neomoon-timeline--on nil)) #'string<) '("ant" "bee")))
    (should-error (neomoon-transcript-unread-next) :type 'user-error)
    (should (equal (list (mark "ant") (mark "bee")) '("a2" "b1"))))
  (neomoon-timeline-test--unread
    (evil-local-mode 1)
    (neomoon-timeline-test--session "cat" '("c1" "text" 90.0 "cat one"))
    (neomoon-timeline-toggle "cat")
    (goto-char (neomoon-view-pos "ant/a2"))
    (neomoon-timeline-test--type "g U")
    (should (equal (list (mark "ant") (mark "bee") (mark "cat")) '("a1" "b1" "none")))
    (should (equal (bars) '("ant/a2")))))

(ert-deftest neomoon-timeline-opens-at-the-first-unread-reply-of-those-on-else-at-the-end ()
  (neomoon-timeline-test--unread
    (cl-flet ((again () (let ((timeline (selected-window)))
                          (split-window) (other-window 1) (switch-to-buffer "*scratch*") (delete-window timeline)
                          (neomoon-timeline) (run-hooks 'post-command-hook))))
      (again)
      (should (equal (neomoon-view-key-at) "unread/ant/a1"))
      (should (= (window-start) (point) (window-point)))
      (should (equal (mark "ant") "none"))   ; seen, not read
      ;; on screen it stays where it is read, whatever comes
      (goto-char (neomoon-view-pos "ant/u0")) (set-window-point nil (point))
      (neomoon-timeline)
      (neomoon-timeline-test--session "bee" '("b0" "text" 90.0 "older") '("b1" "text" 200.0 "bee one"))
      (should (equal (neomoon-view-key-at (window-point)) "ant/u0"))
      ;; not that of one that is off, also when it was read while hidden
      (neomoon-timeline-toggle "bee")
      (again)
      (should (equal (neomoon-view-key-at) "unread/ant/a1"))
      (neomoon-state-apply "session/ant" 'set '("session" "read") "a2") (neomoon-state-flush)
      (again)
      (should (= (point) (window-point) (neomoon-transcript--middle))))))

(ert-deftest neomoon-timeline-the-first-unread-reply-is-drawn-however-many-follow ()
  (neomoon-timeline-test--unread
    (let ((neomoon-transcript-viewport 1))
      (neomoon-view-render)
      (should (equal (neomoon-timeline-test--keys) '("more" "ant/a1" "bee/b1" "ant/a2"))))))

(ert-deftest neomoon-timeline-a-reply-that-ends-under-your-eyes-is-read-but-not-of-one-that-is-off ()
  (neomoon-timeline-test--unread
    (cl-letf (((symbol-function 'frame-focus-state) #'always) ((symbol-function 'neomoon-widget-nobodys-p) #'ignore))
      (neomoon-timeline-toggle "bee")
      (dolist (role '("ant" "bee")) (neomoon-transcript--catchup-mark role)
              (neomoon-timeline-test--session role '("x1" "text" 400.0 "one"))
              (neomoon-state-apply (concat "session/" role) 'set '("session" "read") "x1"))
      (neomoon-state-flush)
      (dolist (role '("ant" "bee"))
        (neomoon-state-apply (concat "session/" role) 'set '("blocks")
                             '(((id . "x1") (type . "text") (text . "one") (started . 400.0)) ((id . "x2") (type . "text") (text . "two") (started . 500.0)))))
      (neomoon-state-flush)
      (should (equal (list (mark "ant") (mark "bee")) '("x2" "x1")))
      (neomoon-timeline-toggle "bee")
      (should (equal (list (mark "bee") (bars)) '("x1" ("bee/x2")))))))

(ert-deftest neomoon-timeline-an-agent-on-or-off-moves-no-line-you-read-nor-the-card ()
  (neomoon-timeline-test--unread
    (evil-local-mode 1)
    (apply #'neomoon-timeline-test--session "ant" (cl-loop for i from 1 to 60 collect (list (format "a%d" i) "text" (+ 1000.0 (* 10 i)) (format "Reply %d." i))))
    (apply #'neomoon-timeline-test--session "bee" (cl-loop for i from 1 to 60 collect (list (format "b%d" i) "text" (+ 1005.0 (* 10 i)) (format "Answer %d." i))))
    (neomoon-state-flush)
    (set-window-start nil (neomoon-view-pos "ant/a30") t)
    (goto-char (neomoon-view-pos "ant/a33")) (set-window-point nil (point))
    (cl-flet ((stays (key)
                (let ((at (row key)))
                  (dotimes (_ 2)
                    (neomoon-timeline-toggle "bee")
                    (should (= at (row key)))))))
      (stays "ant/a33")
      ;; the card, its message going away with its agent
      (goto-char (neomoon-view-pos "bee/b33")) (set-window-point nil (point))
      (neomoon-timeline-test--type "r x")
      (stays "compose")
      (neomoon-timeline-toggle "bee")
      (should (equal (cadr (member "ant/a33" (neomoon-timeline-test--keys))) "compose:head"))
      (should (equal (neomoon-timeline-test--card) '("Bee" "x")))
      (neomoon-timeline-toggle "bee")
      (should (equal (cadr (member "bee/b33" (neomoon-timeline-test--keys))) "compose:head"))
      (should (equal (neomoon-timeline-test--card) '("Bee" "x"))))))

;; The line at the foot

(defmacro neomoon-timeline-test--foot (&rest body)
  "Run BODY in the timeline with its line at the foot of a wide frame.
\(line) is what it says, (press LABEL) presses there, (shown) is its window;
`room' is how wide it is."
  (declare (indent 0))
  `(let ((neomoon-region-shape 'wide) (neomoon-region-away '(foot)) (neomoon-region--hidden '(work stage)) (neomoon-region--homes nil)
         (neomoon-region-buffer-functions nil) (window-buffer-change-functions nil) (neomoon-edge-draw-hook nil) (neomoon-roles '("bee" "ant"))
         (neomoon-edge--message nil) (neomoon-preset--machine-now nil) (neomoon-preset--usage-now nil) (room 100)
         (display-buffer-alist display-buffer-alist))
     (neomoon-timeline-test--with
       (cl-letf (((symbol-function 'neomoon-widget-room) (lambda () room)) ((symbol-function 'neomoon-shim-send) (lambda (&rest _) "o")))
         (cl-flet* ((shown () (neomoon-region-window 'foot))
                    (line () (neomoon-test-visible (with-current-buffer (window-buffer (shown)) (buffer-string))))
                    (press (label) (with-selected-window (shown)
                                     (goto-char (point-min)) (search-forward label) (backward-char) (neomoon-widget-press))))
           (ignore #'line #'press)
           (neomoon-timeline-foot--start)
           (unwind-protect (progn ,@body)
             (let ((ignore-window-parameters t)) (delete-other-windows))
             (when (get-buffer "*nm:timeline-foot*") (kill-buffer "*nm:timeline-foot*"))))))))

(ert-deftest neomoon-timeline-foot-is-one-line-while-the-timeline-shows ()
  (neomoon-timeline-test--foot
    (let ((file (get-buffer-create " a file")) (timeline (selected-window)))
      (unwind-protect
          (progn
            (should (= 1 (window-total-height (shown))))
            (should (eq timeline (selected-window)))
            ;; nor do a layout made again, a prompt's window, balancing or the box's own folding change it
            (neomoon-region-balance) (neomoon-talk--tuck (selected-frame))
            (should (= 1 (window-total-height (shown))))
            (neomoon-region-place 'foot)
            (should (= 1 (window-total-height (shown))))
            ;; another buffer in its window: gone, and that buffer stays
            (set-window-buffer timeline file)
            (neomoon-timeline-foot--sync)
            (should-not (shown))
            (should (eq (window-buffer timeline) file))
            (set-window-buffer timeline "*nm:timeline*")
            (neomoon-timeline-foot--sync)
            (should (shown))
            ;; closed by hand it stays closed, until the timeline is opened again
            (with-selected-window (shown) (neomoon-view-hide))
            (neomoon-timeline-foot--sync)
            (should-not (shown))
            (set-window-buffer timeline file) (neomoon-timeline-foot--sync)
            (set-window-buffer timeline "*nm:timeline*") (neomoon-timeline-foot--sync)
            (should (shown)))
        (kill-buffer file)))))

(ert-deftest neomoon-timeline-foot-a-layout-that-exists-gets-it-with-a-reload-and-the-choice-stays ()
  (neomoon-timeline-test--foot
    (neomoon-timeline-toggle "bee")
    (let ((ignore-window-parameters t)) (delete-window (shown)))   ; as before this code came
    (remove-hook 'neomoon-region-buffer-functions #'neomoon-timeline-foot--buffer)
    (dolist (file '("neomoon-timeline.el" "neomoon-timeline-foot.el")) (load (locate-library file) nil t t))
    (neomoon-view-redefine)
    (neomoon-timeline--again) (neomoon-timeline-foot--start)
    (should (= 1 (window-total-height (shown))))
    (should (equal (neomoon-timeline--on nil) '("ant")))))

(ert-deftest neomoon-timeline-foot-where-the-foot-is-the-box-there-is-no-line ()
  (neomoon-timeline-test--foot
    (let ((neomoon-embed-on nil) (neomoon-region-away nil))
      (should-not (neomoon-timeline-foot--buffer 'foot)))))

(ert-deftest neomoon-timeline-foot-a-toggle-says-who-in-what-state-and-switches ()
  (neomoon-timeline-test--foot
    (neomoon-timeline-test--idle "ant")
    ;; in the order of the tabs; the activity mark, the unread
    (should (string-match-p (concat "● Bee " (regexp-quote (neomoon-transcript-glyph :busy)) " 1 .*● Ant 2") (line)))
    (press "Bee")
    (should (equal (neomoon-timeline--on nil) '("ant")))
    (should-not (neomoon-view-pos "bee/b1"))
    ;; dimmed, and counting on
    (with-current-buffer (window-buffer (shown))
      (goto-char (point-min)) (search-forward "Bee")
      (should (member `(:foreground ,(neomoon-theme-color 'dim)) (ensure-list (get-text-property (1- (point)) 'face)))))
    (neomoon-timeline-test--session "bee" '("b1" "text" 200.0 "bee one") '("b2" "text" 400.0 "bee two"))
    (should (string-match-p "● Bee.* 2 .*● Ant 2" (line)))
    ;; it asks: on its toggle, and its card is there
    (neomoon-timeline-test--asks "bee" '("p1" 200.0 "rm bees"))
    (should (string-match-p "● Bee ! 2 " (line)))
    (should (neomoon-view-pos "bee/perm/p1"))
    (press "Bee")
    (should (neomoon-view-pos "bee/b1"))
    ;; a click gives the timeline the keys back
    (let ((timeline (selected-window)) (last-command-event '(mouse-1 (nil 1 (0 . 0) 0))))
      (select-window (shown))
      (goto-char (point-min)) (search-forward "Ant")
      (neomoon-widget-run (neomoon-widget-at (1- (point))))
      (should (eq (selected-window) timeline)))))

(ert-deftest neomoon-timeline-foot-has-the-notice-and-the-usage-of-the-tab-bar ()
  (neomoon-timeline-test--foot
    (setq neomoon-preset--usage-now '("◕" "74" "3d" link "Week: 74% left"))
    (neomoon-state-flush)
    (should (string-match-p "◕ 74 · 3d\\'" (line)))
    (setq neomoon-edge--message "Saved")
    (neomoon-edge--draw)   ; no flush
    (should (string-match-p "Ant.*Saved.*74" (line)))
    (setq neomoon-preset--machine-now '("disk low" "9 GB of disk left" nil))
    (neomoon-state-flush)
    (should (string-match-p "Ant.*disk low  Saved.*74" (line)))
    ;; the names give way, not the warning
    (setq room 44)
    (neomoon-state-flush)
    (should (string-match-p "Be .*An .*disk low.*74 · 3d\\'" (line)))
    ;; the tab bar has them when this line does not
    (cl-flet ((bar () (mapcar #'car (append (neomoon-edge-message-tab) (neomoon-preset-slot-tab)))))
      (should-not (seq-intersection (bar) '(neomoon-edge-message neomoon-machine neomoon-usage)))
      (with-selected-window (shown) (neomoon-view-hide))
      (should (equal (take 3 (bar)) '(neomoon-edge-message neomoon-machine neomoon-usage))))))

(ert-deftest neomoon-timeline-foot-too-narrow-folds-the-quiet-that-are-off-never-one-that-waits ()
  (neomoon-timeline-test--foot
    (dolist (role '("cat" "dog" "eel"))
      (neomoon-timeline-test--session role '("u0" "user" 90.0 "hello"))
      (neomoon-timeline-test--idle role))
    (dolist (role '("bee" "cat" "dog" "eel")) (neomoon-timeline-toggle role))
    (neomoon-timeline-test--asks "eel" '("p1" 180.0 "rm eels"))
    (pcase-dolist (`(,columns ,says) '((100 "Bee.*Ant.*Cat.*Dog.*Eel !") (48 "Bee.*Ant.*Cat.*Eel !.*\\+1") (45 "Bee.*Ant.*Eel !.*\\+2")
                                       (36 "Be .*An .*Ee !.*\\+2") (30 "\\`.● An .*Ee !.*\\+3") (8 "\\`.● Ee !.*\\+4")))
      (setq room columns)
      (neomoon-state-flush)
      (should (equal (list columns (and (string-match-p says (line)) t) (line)) (list columns t (line)))))))

(ert-deftest neomoon-timeline-foot-draws-only-a-difference ()
  (neomoon-timeline-test--foot
    (with-current-buffer (window-buffer (shown))
      (setq neomoon-view-drawn t)
      (neomoon-state-flush)
      (should-not neomoon-view-drawn))))

;; Who is busy

(defmacro neomoon-timeline-test--at (time &rest body)
  "Run BODY in the timeline at TIME, a variable `now', `room' columns wide.
`stopped' has whose turn was, the last first."
  (declare (indent 1))
  `(let ((now ,time) (room 120) (clock (symbol-function 'float-time)) stopped)
     (cl-letf (((symbol-function 'float-time) (lambda (&optional at) (if at (funcall clock at) now)))
               ((symbol-function 'neomoon-widget-room) (lambda () room))
               ((symbol-function 'neomoon-transcript--blocked-seen-p) (lambda () t))
               ((symbol-function 'neomoon-op-interrupt) (lambda (role) (push role stopped))))
       (neomoon-timeline-test--with ,@body))))

(defun neomoon-timeline-test--idle (role)
  "End ROLE's turn."
  (neomoon-state-apply (concat "session/" role) 'set '("session" "state") "idle")
  (neomoon-state-apply (concat "session/" role) 'set '("turns") '(((id . "t1") (state . "done") (started . 100.0))))
  (neomoon-state-flush))

(defun neomoon-timeline-test--press (key label)
  "Press the button LABEL of the node KEY."
  (goto-char (neomoon-view-pos key))
  (search-forward label) (backward-char)
  (neomoon-widget-press))

(ert-deftest neomoon-timeline-one-line-says-who-is-busy-and-stops-the-one-it-names ()
  (neomoon-timeline-test--at 190.0
    (should (string-match-p "Ant 1m30s +Stop.Ant.*Bee 1m30s +Stop.Bee" (neomoon-timeline-test--node "blocked")))
    ;; it counts by itself, that line alone
    (setq now 195.0 neomoon-view-drawn nil)
    (cl-letf (((symbol-function 'neomoon-view-render) (lambda () (ert-fail "a whole draw"))))
      (neomoon-transcript--blocked-tick))
    (should (string-match-p "Ant 1m35s.*Bee 1m35s" (neomoon-timeline-test--node "blocked")))
    (should (gethash 'neomoon-transcript-blocked neomoon-sched--pending))
    ;; a second press is one still when the line was drawn again between
    (neomoon-timeline-test--press "blocked" "Stop Bee")
    (should-not stopped)
    (setq now 196.0) (neomoon-transcript--blocked-tick)
    (neomoon-timeline-test--press "blocked" "Stop Bee")
    (should (equal stopped '("bee")))
    ;; who is done or off is not in it; with nobody it is blank, and no line moves
    (let ((lines (count-lines (point-min) (point-max))))
      (neomoon-timeline-test--idle "bee")
      (should (string-match-p "Ant" (neomoon-timeline-test--node "blocked")))
      (should-not (string-match-p "Bee" (neomoon-timeline-test--node "blocked")))
      (neomoon-timeline-test--idle "ant")
      (should (string-blank-p (neomoon-timeline-test--node "blocked")))
      (should (= lines (count-lines (point-min) (point-max)))))
    (neomoon-sched-cancel 'neomoon-transcript-blocked)
    (neomoon-transcript--blocked-tick)
    (should-not (gethash 'neomoon-transcript-blocked neomoon-sched--pending))
    (neomoon-timeline-test--session "bee" '("u0" "user" 120.0 "to bee"))
    (neomoon-timeline-toggle "bee")
    (should (string-blank-p (neomoon-timeline-test--node "blocked")))))

(ert-deftest neomoon-timeline-a-narrow-busy-line-never-folds-who-waits-for-you ()
  (neomoon-timeline-test--at 190.0
    (neomoon-timeline-test--session "cat" '("u0" "user" 90.0 "to cat"))
    (neomoon-timeline-test--asks "cat" '("p1" 180.0 "rm cats"))
    (pcase-dolist (`(,columns ,shown) '((120 "Ant.*Bee.*Cat 10s.*you.*Stop.Cat\\'") (80 "Ant.*Cat.*you.*\\+1\\'") (50 "\\`Cat.*you.*\\+2\\'")))
      (setq room columns)
      (neomoon-view-render)
      (should (string-match-p shown (neomoon-timeline-test--node "blocked"))))))

;; What runs, and the commands

(defun neomoon-timeline-test--runs (role &rest calls)
  "Have ROLE run CALLS after one message, each (ID STARTED COMMAND [RESULT])."
  (neomoon-state-load
   (concat "session/" role)
   `((session (state . "running")) (turns ((id . "t1") (state . "running") (started . 100.0)))
     (blocks ((id . "u0") (turn . "t1") (type . "user") (text . ,(concat "to " role)) (started . 100.0))
             ,@(mapcan (pcase-lambda (`(,id ,at ,command ,result))
                         `(((id . ,id) (turn . "t1") (type . "tool_use") (tool . "Bash") (use_id . ,(concat "use-" id)) (started . ,at)
                            (state . "done") (input (command . ,command)))
                           ,@(and result `(((id . ,(concat "r-" id)) (turn . "t1") (type . "tool_result") (tool_use . ,(concat "use-" id))
                                            (ok . t) (truncated . t) (text . ,result) (started . ,(1+ at)))))))
                       calls))))
  (neomoon-state-flush))

(defun neomoon-timeline-test--below ()
  "The nodes below the messages, without the space held for what runs."
  (remove "space" (cdr (member "compose:room" (mapcar #'car neomoon-view--cells)))))

(ert-deftest neomoon-timeline-the-commands-of-all-are-one-list-newest-first ()
  (neomoon-timeline-test--with
    (neomoon-timeline-test--runs "ant" '("c1" 140.0 "make ants" "ants made") '("c2" 305.0 "count ants" "9"))
    (neomoon-timeline-test--runs "bee" '("c1" 150.0 "make bees" "bees made") '("c2" 310.0 "count bees"))
    ;; what runs is above the rule the window rests on
    (should (equal (neomoon-timeline-test--below) '("rule:running" "bee/c2" "rule" "ant/c2" "bee/c1" "ant/c1")))
    (should (= (window-point) (neomoon-view-pos "rule")))
    (pcase-dolist (`(,key ,row) '(("bee/c2" "Bee +count bees") ("ant/c2" "Ant +count ants") ("bee/c1" "Bee +make bees") ("ant/c1" "Ant +make ants")))
      (should (string-match-p row (neomoon-timeline-test--node key))))
    ;; the same id, but one row opens
    (goto-char (neomoon-view-pos "bee/c1"))
    (neomoon-transcript-tab)
    (should (string-search "bees made" (neomoon-timeline-test--node "bee/c1")))
    (should-not (string-search "ants made" (neomoon-timeline-test--node "ant/c1")))
    (neomoon-view-clear)
    (should (string-search "bees made" (neomoon-timeline-test--node "bee/c1")))
    (goto-char (neomoon-view-pos "bee/c1"))
    (neomoon-transcript-tab)
    (should-not (string-search "bees made" (neomoon-timeline-test--node "bee/c1")))
    ;; its whole output is asked of its own agent
    (let (asked)
      (cl-letf (((symbol-function 'neomoon-shim-result) (lambda (role id _) (setq asked (list role id)))))
        (goto-char (neomoon-view-pos "bee/c1"))
        (save-window-excursion (kill-buffer (progn (neomoon-transcript-modal-enter) (window-buffer)))))
      (should (equal asked '("bee" "use-c1"))))
    ;; as many as in a chat, over all agents
    (let ((neomoon-transcript-viewport 2))
      (neomoon-view-render)
      (should (equal (neomoon-timeline-test--below) '("rule:running" "bee/c2" "rule" "ant/c2" "more:commands")))
      (should (string-search "2 earlier" (neomoon-timeline-test--node "more:commands"))))
    (neomoon-timeline-toggle "bee")
    (should (equal (neomoon-timeline-test--below) '("rule" "ant/c2" "ant/c1")))))

(ert-deftest neomoon-timeline-what-ended-stays-a-moment-then-is-a-row ()
  (neomoon-timeline-test--at 400.0
    (neomoon-timeline-test--runs "bee" '("c2" 310.0 "count bees"))
    (neomoon-timeline-test--runs "bee" '("c2" 310.0 "count bees" "7"))
    (should (equal (neomoon-timeline-test--below) '("rule:running" "bee/c2" "rule")))
    (setq now 410.0)
    (goto-char (neomoon-view-pos "rule")) (set-window-point nil (point))
    (neomoon-transcript--done-fold)
    (should (equal (neomoon-timeline-test--below) '("rule" "bee/c2")))
    (neomoon-sched-cancel 'neomoon-transcript-done)))

(ert-deftest neomoon-timeline-what-is-below-a-command-stays-there-while-someone-works ()
  "The blank rows are no command and no message: n, p, g u and the card pass them."
  (neomoon-timeline-test--at 400.0
    (cl-flet ((rows () (count-screen-lines (neomoon-view-pos "compose:room") (neomoon-view-pos "rule") nil (selected-window))))
      (neomoon-timeline-test--runs "ant" '("c1" 305.0 "ls\npwd\nid"))
      (neomoon-timeline-test--runs "bee" '("c2" 310.0 "count bees"))
      (let ((tall (rows)))
        (neomoon-timeline-test--runs "ant" '("c1" 305.0 "ls\npwd\nid" "ok"))
        (neomoon-timeline-test--runs "bee" '("c2" 310.0 "count bees" "7"))
        (setq now 410.0)
        (neomoon-transcript--done-fold)
        (should (equal (neomoon-timeline-test--below) '("rule" "bee/c2" "ant/c1")))
        (should (= tall (rows)))
        (goto-char (neomoon-view-pos "space"))
        (should-error (neomoon-transcript-command-previous) :type 'user-error)
        (neomoon-transcript-command-next)
        (should (equal (neomoon-view-key-at) "bee/c2"))
        (should-error (neomoon-transcript-command-previous) :type 'user-error)
        (goto-char (neomoon-view-pos "space"))
        (should-error (neomoon-transcript-unread-next) :type 'user-error)
        (should (equal (car (neomoon-embed--message)) "bee/u0"))
        (neomoon-timeline-test--idle "ant")
        (should (= tall (rows)))   ; the other one still works
        (neomoon-timeline-test--idle "bee")
        (should-not (neomoon-view-cell "space"))
        (should (< (rows) tall))))
    (neomoon-sched-cancel 'neomoon-transcript-done)))

(ert-deftest neomoon-timeline-live-has-the-work-of-all-by-its-start-with-its-agents-name ()
  (let ((neomoon-widget-renderer 'text) (neomoon-region-shape 'wide))
    (cl-letf (((symbol-function 'neomoon-board-detail-tasks)
               (lambda () '(((id . "k1") (kind . "cmd") (title . "ants build") (state . "running") (where . "ant") (started . 300.0))
                            ((id . "k2") (kind . "cmd") (title . "bees build") (state . "running") (where . "bee") (started . 200.0))
                            ((id . "k3") (kind . "cmd") (title . "bees ask") (state . "running") (where . "bee") (started . 350.0) (wait . "user"))))))
      (neomoon-timeline-test--at 400.0
        (neomoon-view-render)
        ;; one count for all, and who waits for you first, as in a chat
        (should (equal (neomoon-timeline-test--below) '("rule:chat" "live/summary" "live/task/k3" "live/task/k2" "live/task/k1" "rule")))
        (should (string-search "3 cmds" (neomoon-timeline-test--node "live/summary")))
        (should (string-match-p "Bee .*bees build" (neomoon-timeline-test--node "live/task/k2")))
        (should (string-match-p "Ant .*ants build" (neomoon-timeline-test--node "live/task/k1")))
        ;; every other plate in the other tint, whoever has it
        (should (equal (mapcar (lambda (id) (and (plist-get (nth 3 (nth 1 (neomoon-view-cell (concat "live/task/" id)))) :alt) t)) '("k3" "k2" "k1")) '(nil t nil)))
        (neomoon-timeline-toggle "bee")
        (should (equal (neomoon-timeline-test--below) '("rule:chat" "live/task/k1" "rule")))))))

;; What waits on you

(ert-deftest neomoon-timeline-a-request-is-answered-for-the-agent-that-made-it ()
  "Three ask at once, with the same id; one of them is switched off, one is new."
  (neomoon-timeline-test--answering
    (neomoon-timeline-toggle "bee")
    (neomoon-timeline-test--session "cat" '("u0" "user" 90.0 "to cat"))
    (neomoon-timeline-test--asks "ant" '("p1" 300.0 "rm ants"))
    (neomoon-timeline-test--asks "bee" '("p1" 200.0 "rm bees"))
    (neomoon-timeline-test--asks "cat" '("p1" 250.0 "rm cats"))   ; the list of who is on has no cat: off too
    (should (equal (last (neomoon-timeline-test--keys) 3) '("bee/perm/p1" "cat/perm/p1" "ant/perm/p1")))
    (should (equal (car (last neomoon-view--cells)) (neomoon-view-cell "rule")))
    (let ((text (neomoon-test-visible (buffer-string))) (at 0))
      (dolist (s '("Bee: Bash wants to run" "rm bees" "Deny" "Cat: Bash" "rm cats" "Deny" "Ant: Bash" "rm ants" "Deny"))
        (should (setq at (string-search s text at)))))
    ;; the card to write on is for another
    (goto-char (neomoon-view-pos "ant/a1"))
    (neomoon-embed-card)
    (dolist (role '("bee" "ant" "cat"))
      (goto-char (neomoon-view-pos (concat role "/perm/p1")))
      (search-forward "Deny") (backward-char)
      (neomoon-widget-press)
      (should (equal (car denied) (list role "p1"))))
    (should (= 3 (length denied)))
    ;; one that is answered goes, the others stay
    (neomoon-timeline-test--asks "cat")
    (should (equal (last (neomoon-timeline-test--keys) 2) '("bee/perm/p1" "ant/perm/p1")))))

(ert-deftest neomoon-timeline-the-key-denies-the-oldest-and-says-whose-it-is-first ()
  (neomoon-timeline-test--answering
    (should (eq (lookup-key (neomoon-view-keymap 'timeline) (kbd "C-c d")) #'neomoon-inbox-approve-deny-oldest))
    (should-error (neomoon-inbox-approve-deny-oldest) :type 'user-error)
    (neomoon-timeline-test--asks "ant" '("p1" 300.0 "rm ants"))
    (neomoon-timeline-test--asks "bee" '("p1" 200.0 "rm bees"))
    (goto-char (neomoon-view-pos "ant/perm/p1"))
    (let (asked answer)
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (prompt) (push prompt asked) (if (functionp answer) (funcall answer) answer))))
        (neomoon-inbox-approve-deny-oldest)
        (should (string-match-p "Bee.*rm bees" (car asked)))
        (should-not denied)
        (setq answer #'always)
        (neomoon-inbox-approve-deny-oldest)
        (should (equal denied '(("bee" "p1"))))
        ;; that answer is on its way: the next press is about the next one
        (neomoon-ui-set "ops" '(((id . "o") (role . "bee") (op . "deny") (permission . "p1") (state . pending))))
        (neomoon-inbox-approve-deny-oldest)
        (should (string-match-p "Ant.*rm ants" (car asked)))
        (should (equal denied '(("ant" "p1") ("bee" "p1"))))
        (neomoon-ui-set "ops" nil)
        ;; answered elsewhere while the key asks: nobody else gets the answer
        (setq answer (lambda () (neomoon-timeline-test--asks "bee") t))
        (should-error (neomoon-inbox-approve-deny-oldest) :type 'user-error)
        (should (= 2 (length denied)))))))

(ert-deftest neomoon-timeline-a-long-request-folds-for-its-agent-alone ()
  (neomoon-timeline-test--with
    (let ((long (mapconcat (lambda (i) (format "step %d" i)) (number-sequence 1 20) "\n")))
      (neomoon-timeline-test--asks "ant" `("p1" 300.0 ,long))
      (neomoon-timeline-test--asks "bee" `("p1" 200.0 ,long))
      (goto-char (neomoon-view-pos "bee/perm/p1"))
      (neomoon-transcript-fold)
      (should-not (string-search "step 20" (neomoon-timeline-test--node "bee/perm/p1")))
      (should (string-search "step 20" (neomoon-timeline-test--node "ant/perm/p1"))))))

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
    (should (= (point) (neomoon-transcript--middle)))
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
              ;; and what an agent asks or runs
              (neomoon-timeline-test--asks "bee" '("p1" 1.0 "rm bees"))
              (neomoon-timeline-test--runs "cat" '("c1" 1.0 "count cats"))
              (should (neomoon-view-pos "bee/perm/p1")) (should (neomoon-view-pos "cat/c1"))
              (should (= card (row "compose")))
              (should (equal (neomoon-timeline-test--card) '("Ant" "x"))))
            (neomoon-timeline-test--session "bee" '("b2" "text" 2000.0 "below"))
            (neomoon-timeline-test--type "<escape> r")
            (should (= above (row "ant/a13"))) (should (= below (row "ant/a14")))))))))

(ert-deftest neomoon-timeline-what-waits-behind-a-turn-is-below-the-busy-line ()
  "As in the chat; and the card under the last message takes the free rows all the same."
  (neomoon-timeline-test--saying
    (cl-flet ((rows () (nth 2 (nth 1 (neomoon-view-cell "compose:room"))))
              (below (key) (cdr (member key (mapcar #'car neomoon-view--cells)))))
      (should (equal (below "ant/a2") '("blocked" "compose:room" "rule")))
      (goto-char (neomoon-view-pos "ant/a2"))
      (let ((free (rows)))
        (neomoon-timeline-test--type "r")
        (should (equal (below "ant/a2") '("compose:head" "compose" "compose:foot" "blocked" "compose:room" "rule")))
        (should (= (rows) (- free 2)))
        (neomoon-embed--fit)
        (should (= (rows) (- free 2)))
        (neomoon-timeline-test--type "<escape> r")
        (should (= (rows) free)))
      (neomoon-timeline-test--idle "ant")
      (neomoon-ui-set "ops" '(((id . "a") (role . "ant") (op . "say") (text . "to one at rest") (state . pending))
                              ((id . "b") (role . "bee") (op . "say") (text . "to a busy one") (state . pending))))
      (should (equal (below "ant/a2") '("op:a" "blocked" "op:b" "compose:room" "rule"))))))

(provide 'neomoon-timeline-test)
;;; neomoon-timeline-test.el ends here
