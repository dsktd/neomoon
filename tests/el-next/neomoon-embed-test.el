;;; neomoon-embed-test.el --- the compose box as part of the transcript -*- lexical-binding: t -*-

;; Typed in with real commands, on a session of one turn; and with the box in the foot, as a phone has it.

(require 'ert)
(require 'cl-lib)
(require 'evil)
(require 'neomoon)
(require 'neomoon-frame)
(require 'neomoon-test-stub)
(require 'neomoon-transcript)
(require 'neomoon-talk)
(require 'neomoon-embed)

(defconst neomoon-embed-test--turns '(((id . "t1") (started . 1) (state . "done"))))

(defun neomoon-embed-test--load (&rest texts)
  "Make the session of r one question and the replies TEXTS, and draw it."
  (neomoon-state-load "session/r"
                      `((session (state . "idle")
                                 ,@(and-let* ((mark (neomoon-get "session/r" 'session 'read))) `((read . ,mark))))
                        (turns ,@neomoon-embed-test--turns)
                        (blocks ((id . "u0") (turn . "t1") (type . "user") (text . "do the thing"))
                                ,@(cl-loop for text in texts for i from 1
                                           collect `((id . ,(format "a%d" i)) (turn . "t1") (type . "text") (text . ,text)))
                                ((id . "c1") (turn . "t1") (type . "tool_use") (use_id . "x1") (tool . "Bash") (input (command . "ls")))
                                ((id . "c2") (turn . "t1") (type . "tool_result") (tool_use . "x1") (text . "a")))))
  (when (get-buffer "*nm:transcript r*") (with-current-buffer "*nm:transcript r*" (neomoon-view-render))))

(defmacro neomoon-embed-test--with (on &rest body)
  "Run BODY in the main window's transcript of role r, written to there when ON."
  (declare (indent 1))
  `(let ((neomoon-root (make-temp-file "nmembed" t)) (neomoon-state--docs (make-hash-table :test #'equal))
         (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-region--defaults nil)
         (neomoon-region-away nil) (neomoon-region--hidden nil) (neomoon-embed-on ,on) (neomoon-roles '("r")) (kill-ring nil)
         (neomoon-op--inflight (make-hash-table :test #'equal)) (neomoon-op--resumed (make-hash-table :test #'equal)))
     (unwind-protect
         (cl-letf (((symbol-function 'neomoon-shim-send) (lambda (&rest _) "o")))
          (save-window-excursion
           (neomoon-embed-test--load "Done.")
           (neomoon-region-apply 'focus)
           (neomoon-talk--start)
           (neomoon-region-default 'main (lambda () (neomoon-transcript-open "r")))
           (neomoon-region-update)
           (neomoon-embed--start)
           (select-window (neomoon-region-window 'main))
           (set-buffer (window-buffer))
           ,@body))
       (dolist (b '("*nm:compose r*" "*nm:transcript r*"))
         (when (get-buffer b) (let ((kill-buffer-hook nil)) (kill-buffer b))))
       (neomoon-sched-cancel '(neomoon-talk-compose "r"))
       (delete-directory neomoon-root t))))

(defun neomoon-embed-test--keys (keys)
  "Type KEYS as the user, with what the command loop runs round each command."
  (execute-kbd-macro (kbd keys))
  (set-buffer (window-buffer)))

(defun neomoon-embed-test--box () (with-current-buffer "*nm:compose r*" (buffer-string)))

(defun neomoon-embed-test--same (text)
  "Both places say TEXT."
  (should (equal (neomoon-embed--text) text))
  (should (equal (substring-no-properties (neomoon-embed-test--box)) text)))

(ert-deftest neomoon-embed-the-message-ends-the-chat ()
  (should (default-toplevel-value 'neomoon-embed-on))
  (neomoon-embed-test--with t
    (should-not (neomoon-region-window 'foot))
    (should (< (neomoon-view-pos "a1") (neomoon-view-pos "compose:head") (neomoon-view-pos "compose")
               (neomoon-view-pos "rule") (neomoon-view-pos "c1")))))

(ert-deftest neomoon-embed-off-is-the-box-in-the-foot ()
  (neomoon-embed-test--with nil
    (should (equal (buffer-name (window-buffer (neomoon-region-window 'foot))) "*nm:compose r*"))
    (should-not (neomoon-view-cell "compose:head"))
    (should (eq neomoon-view-draw-function #'funcall))))

(ert-deftest neomoon-embed-the-message-is-tinted-to-the-edge-what-you-type-too ()
  (neomoon-embed-test--with t
    (neomoon-talk "r")
    (insert "typed\nhere")
    (let ((bg (plist-get (neomoon-transcript-tint-of 'compose) :background))
          (at (lambda (pos) (let ((f (get-text-property pos 'face))) (list (format "%S" f) (format "%S" (get-text-property pos 'line-prefix)))))))
      (should-not (string-search bg (car (funcall at (neomoon-view-pos "a1")))))
      (cl-loop for pos from (neomoon-view-pos "compose:head") to (cdr (neomoon-embed--bounds))
               do (dolist (s (funcall at pos)) (should (string-search bg s)))))))

(ert-deftest neomoon-embed-typing-sending-and-history ()
  (neomoon-embed-test--with t
    (let (said)
      (cl-letf (((symbol-function 'neomoon-op-say) (lambda (role text &rest _) (push (cons role text) said))))
        (neomoon-talk "r")
        (should neomoon-embed--active)
        (insert "one") (neomoon-embed-test--same "one")
        (execute-kbd-macro (kbd "C-c C-c"))
        (should (equal said '(("r" . "one"))))
        (neomoon-embed-test--same "")
        (should neomoon-embed--active)
        (execute-kbd-macro (kbd "M-p")) (neomoon-embed-test--same "one")
        (should (= (point) (cdr (neomoon-embed--bounds))))
        (execute-kbd-macro (kbd "C-c C-k")) (neomoon-embed-test--same "")))))

(ert-deftest neomoon-embed-a-draw-while-typing-keeps-point-text-and-undo ()
  (neomoon-embed-test--with t
    (neomoon-talk "r")
    (insert "half a") (undo-boundary) (insert " thought") (undo-boundary)
    (backward-char 3)
    (let ((at (- (point) (car (neomoon-embed--bounds)))) (from (car (neomoon-embed--bounds))))
      ;; a reply streams in, a message is queued, the busy row ticks
      (neomoon-embed-test--load "Done, and a good deal more.\n\nAnother paragraph." "And one more reply.")
      (neomoon-ui-set "ops" '(((id . "q") (role . "r") (op . "say") (text . "waits") (state . pending))))
      (neomoon-view-render)
      (neomoon-view-node-update "blocked" '(blocked (:kind busy :what "the turn" :secs 3)))
      (should (> (car (neomoon-embed--bounds)) from))
      (neomoon-embed-test--same "half a thought")
      (should (= at (- (point) (car (neomoon-embed--bounds)))))
      (should neomoon-embed--active)
      (insert "X") (undo-boundary)
      (neomoon-embed-test--same "half a thouXght")
      (setq last-command nil)
      (undo) (neomoon-embed-test--same "half a thought")
      (neomoon-embed-test--load "Shorter.")   ; and between two undos
      (setq last-command 'undo)
      (undo) (neomoon-embed-test--same "half a")
      (should (string-search "Shorter." (buffer-string))))))

(ert-deftest neomoon-embed-an-edit-stays-in-the-text ()
  (neomoon-embed-test--with t
    (neomoon-talk "r")
    (insert "ab")
    (let ((before (buffer-substring-no-properties (point-min) (car (neomoon-embed--bounds)))))
      (should-error (delete-char 1) :type 'text-read-only)
      (goto-char (car (neomoon-embed--bounds)))
      (should-error (delete-char -1) :type 'text-read-only)
      (should-error (delete-region (point-min) (1+ (point))) :type 'text-read-only)
      (insert "0") (neomoon-embed-test--same "0ab")
      ;; what is copied from the transcript is plain text there, one node with the rest
      (insert (buffer-substring (neomoon-view-pos "compose:head") (1+ (car (neomoon-embed--bounds)))))
      (neomoon-embed--track)
      (should (string-suffix-p "0ab" (neomoon-embed--text)))
      (neomoon-view-render)
      (should (equal before (buffer-substring-no-properties (point-min) (car (neomoon-embed--bounds)))))
      (neomoon-embed-test--same (neomoon-embed--text)))
    (goto-char (point-min)) (neomoon-embed--track)
    (should-error (insert "x") :type 'buffer-read-only)))

(ert-deftest neomoon-embed-evil-edits-lines-as-in-a-buffer-of-its-own ()
  (neomoon-embed-test--with t
    (evil-local-mode 1)
    (neomoon-talk-reply)
    (should neomoon-embed--active)
    (should (eq evil-state 'normal))   ; it goes there, no more
    (evil-insert-state)
    (insert "one\ntwo")
    (neomoon-embed-test--keys "<escape>")
    (should (eq evil-state 'normal))
    ;; SPC SPC in the text writes on, right there
    (let ((at (point)))
      (call-interactively (key-binding [neomoon-space]))
      (should (eq evil-state 'insert)) (should (= (point) at)))
    (neomoon-embed-test--keys "<escape>")
    (neomoon-embed-test--keys "d d") (neomoon-embed-test--same "one")
    (neomoon-embed-test--keys "p") (neomoon-embed-test--same "one\ntwo")
    (neomoon-embed-test--keys "u") (neomoon-embed-test--same "one")
    ;; and as evil does in the box itself, its newline after c c too
    (let ((own (save-window-excursion
                 (with-temp-buffer
                   (evil-local-mode 1) (switch-to-buffer (current-buffer)) (insert "one")
                   (execute-kbd-macro (kbd "c c x <escape>")) (buffer-string)))))
      (neomoon-embed-test--keys "c c x <escape>") (neomoon-embed-test--same own))
    (goto-char (car (neomoon-embed--bounds)))
    (neomoon-embed-test--keys "V G d") (neomoon-embed-test--same "")
    (insert "a\nb\nc") (goto-char (car (neomoon-embed--bounds)))
    (neomoon-embed-test--keys "j d G") (neomoon-embed-test--same "a")
    ;; G leaves it for the last command, and u is the transcript's again
    (neomoon-embed-test--keys "G")
    (should (= (point) (point-max)))
    (should-not neomoon-embed--active)
    (should (eq (key-binding "u") #'neomoon-transcript-uncancel))))

(ert-deftest neomoon-embed-spc-spc-centres-the-message ()
  (neomoon-embed-test--with t
    (neomoon-embed-test--load (mapconcat (lambda (n) (format "Line %d.\n" n)) (number-sequence 1 60) "\n"))
    (goto-char (point-min))
    (neomoon-talk-reply)
    (should neomoon-embed--active)
    (should (<= (abs (- (count-screen-lines (window-start) (point)) (/ (window-body-height) 2))) 1))))

(ert-deftest neomoon-embed-gg-and-g-stop-at-the-closest-line-of-the-message ()
  (neomoon-embed-test--with t
    (evil-local-mode 1)
    (neomoon-talk-reply)
    (insert "one\ntwo")
    (neomoon-embed-test--keys "<escape> g g")
    (should (bobp))
    (neomoon-embed-test--keys "G")   ; from above its first line, ready to edit
    (should (= (point) (car (neomoon-embed--bounds))))
    (should neomoon-embed--active)
    (neomoon-embed-test--keys "G")
    (should (= (point) (point-max)))
    (neomoon-embed-test--keys "g g")   ; from below its last
    (should (= (pos-bol) (+ (car (neomoon-embed--bounds)) 4)))
    (should neomoon-embed--active)
    ;; from the bar under it too, where the window rests
    (goto-char (neomoon-view-pos "rule")) (neomoon-embed--track)
    (neomoon-embed-test--keys "g g")
    (should (neomoon-embed--in-p (neomoon-embed--bounds)))
    (neomoon-embed-test--same "one\ntwo")))

(ert-deftest neomoon-embed-the-unread-replies-are-reached-from-the-message ()
  (neomoon-embed-test--with t
    (evil-local-mode 1)
    (neomoon-state-apply "session/r" 'set '("session" "read") "a1")
    (neomoon-embed-test--load "Done." "Two." "Three.")
    (neomoon-talk-reply)
    (insert "Half")
    (neomoon-embed-test--keys "<escape>")
    ;; from the message to the first one, which that reads, and on
    (neomoon-embed-test--keys "g u")
    (should (= (point) (neomoon-view-pos "a2")))
    (should-not neomoon-embed--active)
    (should (equal (neomoon-transcript--catchup-marker "r") "a2"))
    (neomoon-view-render)
    (neomoon-embed-test--keys "g u")
    (should (= (point) (neomoon-view-pos "a3")))
    ;; g U there reads all, and the message is as it was
    (neomoon-embed-test--load "Done." "Two." "Three." "Four." "Five." "Six.")
    (goto-char (neomoon-view-pos "a4"))
    (neomoon-transcript-unread-clear)
    (should (equal (neomoon-transcript--catchup-marker "r") "a4"))
    (neomoon-view-render)
    (neomoon-talk-reply)
    (neomoon-embed-test--keys "<escape>")
    (should (equal (neomoon-transcript--catchup-marker "r") "a4"))   ; two are left: the box reads neither
    (neomoon-embed-test--keys "g U")
    (should (equal (neomoon-transcript--catchup-marker "r") "a6"))
    (neomoon-embed-test--same "Half")
    ;; the box's other keys are still there, and a selection changes case
    (should (eq (key-binding "ZQ") #'neomoon-embed-run))
    (neomoon-embed-test--keys "V g U") (neomoon-embed-test--same "HALF")))

(ert-deftest neomoon-embed-the-chat-ends-with-what-runs-what-waits-and-the-message ()
  (neomoon-embed-test--with t
    (neomoon-state-load "session/r" '((session (state . "running")) (turns ((id . "t1") (state . "running") (started . 900.0)))
                                      (blocks ((id . "a1") (turn . "t1") (type . "text") (text . "Working.")))))
    (neomoon-ui-set "ops" '(((id . "q1") (role . "r") (op . "say") (text . "first") (state . queued))
                            ((id . "q2") (role . "r") (op . "say") (text . "second") (state . queued))))
    (neomoon-view-render)
    (should (apply #'< (mapcar #'neomoon-view-pos '("a1" "blocked" "op:q1" "op:q2" "compose:head" "compose" "rule"))))
    ;; the turn and what waits are said once, above the box
    (should-not (string-match-p "working\\|waiting" (buffer-substring (neomoon-view-pos "compose:head") (neomoon-view-pos "compose"))))))

;; #127: while a turn runs, and while a message waits though the session looks idle here
(ert-deftest neomoon-embed-interrupt-is-there-for-the-whole-turn ()
  (neomoon-embed-test--with t
    (let* ((head (lambda () (neomoon-view-render) (buffer-substring (neomoon-view-pos "compose:head") (neomoon-view-pos "compose"))))
           (there (lambda () (string-match "Hold to interrupt" (funcall head))))
           (session (lambda (state) (neomoon-state-load "session/r" `((session (state . ,state)) (turns) (blocks)))))
           sent)
      (funcall session "idle") (should-not (funcall there))
      (funcall session "running") (should (funcall there))
      (funcall session "waiting") (should (funcall there))
      (funcall session "idle")
      (neomoon-ui-set "ops" '(((id . "q1") (role . "r") (op . "say") (text . "first") (state . queued))))
      (should (funcall there))
      (let* ((text (funcall head)) (at (string-match "Hold" text)))
        (should (eq (get-text-property at 'neomoon-widget-confirm text) 'hold))
        (cl-letf (((symbol-function 'neomoon-op-interrupt) (lambda (role) (push role sent))))
          (funcall (get-text-property at 'neomoon-widget-act text)))
        (should (equal sent '("r"))))
      (neomoon-ui-set "ops" nil) (should-not (funcall there)))))

(ert-deftest neomoon-embed-no-interrupt-of-a-role-of-another-host ()
  (neomoon-embed-test--with t
    (dolist (role '("r" "there:r"))
      (neomoon-state-load (concat "session/" role) '((session (state . "running")) (turns) (blocks))))
    (should (neomoon-talk-interruptible-p "r"))
    (should-not (neomoon-talk-interruptible-p "there:r"))
    (let ((neomoon-talk--compose-role "there:r")) (should-error (neomoon-talk-compose-interrupt) :type 'user-error))))

(ert-deftest neomoon-embed-no-interrupt-while-only-the-api-is-waited-for ()
  (neomoon-embed-test--with t
    (let ((there (lambda () (neomoon-talk-interruptible-p "r")))
          (session (lambda (trouble &rest blocks)
                     (neomoon-state-load "session/r" `((session (state . "running") (trouble . ,trouble))
                                                       (turns ((id . "t1") (state . "running") (started . 900.0))) (blocks ,@blocks))))))
      (funcall session nil) (should (funcall there))
      (funcall session '((kind . "dns") (attempt . 4) (max . 10) (since . 935.0)))
      (should-not (funcall there))
      ;; a command that runs here can be stopped
      (funcall session nil '((id . "c1") (turn . "t1") (type . "tool_use") (use_id . "u1") (tool . "Bash") (started . 950.0) (input (command . "make"))))
      (should (funcall there)))))

(ert-deftest neomoon-embed-edit-takes-a-waiting-message-back-into-the-one-you-write ()
  (neomoon-embed-test--with t
    (neomoon-state-load "session/r" '((session (state . "running")) (turns ((id . "t1") (state . "running") (started . 900.0))) (blocks)))
    (neomoon-ui-set "ops" '(((id . "q1") (role . "r") (op . "say") (text . "it waits") (state . queued))))
    (neomoon-talk "r") (insert "a draft")
    (neomoon-view-render)
    (goto-char (neomoon-view-pos "op:q1")) (search-forward "Edit") (backward-char 2)
    (cl-letf (((symbol-function 'neomoon-shim--bus-recall) (lambda (&rest _) 'recalled))) (neomoon-widget-press))
    (should-not (neomoon-op-list))
    (neomoon-embed-test--same "it waits\n\na draft")
    (should neomoon-embed--active)
    (should (looking-back "it waits" (pos-bol)))
    ;; too late: it stays the session's, the box as it was
    (neomoon-ui-set "ops" '(((id . "q2") (role . "r") (op . "say") (text . "gone") (state . queued))))
    (cl-letf (((symbol-function 'neomoon-shim--bus-recall) (lambda (&rest _) 'late))) (neomoon-talk-edit "q2"))
    (neomoon-embed-test--same "it waits\n\na draft")))

(ert-deftest neomoon-embed-words-given-back-land-in-the-node ()
  (neomoon-embed-test--with t
    (should (neomoon-talk-rewind-give-back "r" "again"))
    (neomoon-embed-test--same "again")
    (should-not (neomoon-talk-rewind-give-back "r" "more"))
    (neomoon-embed-test--same "again")))

(ert-deftest neomoon-embed-a-new-shape-keeps-the-foot-away ()
  (neomoon-embed-test--with t
    (neomoon-region-apply 'wide)
    (should-not (neomoon-region-window 'foot))))

;;; neomoon-embed-test.el ends here
