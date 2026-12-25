;;; neomoon-embed-test.el --- the compose box as part of the transcript -*- lexical-binding: t -*-

;; Both layouts of `neomoon-embed-layout' on a session of one turn, typed in with real commands.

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
                      `((session (state . "idle")) (turns ,@neomoon-embed-test--turns)
                        (blocks ((id . "u0") (turn . "t1") (type . "user") (text . "do the thing"))
                                ,@(cl-loop for text in texts for i from 1
                                           collect `((id . ,(format "a%d" i)) (turn . "t1") (type . "text") (text . ,text)))
                                ((id . "c1") (turn . "t1") (type . "tool_use") (use_id . "x1") (tool . "Bash") (input (command . "ls")))
                                ((id . "c2") (turn . "t1") (type . "tool_result") (tool_use . "x1") (text . "a")))))
  (when (get-buffer "*nm:transcript r*") (with-current-buffer "*nm:transcript r*" (neomoon-view-render))))

(defmacro neomoon-embed-test--with (layout &rest body)
  "Run BODY in the main window's transcript of role r, written to in LAYOUT."
  (declare (indent 1))
  `(let ((neomoon-root (make-temp-file "nmembed" t)) (neomoon-state--docs (make-hash-table :test #'equal))
         (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-region--defaults nil)
         (neomoon-region-away nil) (neomoon-region--hidden nil) (neomoon-embed-layout nil) (neomoon-roles '("r")) (kill-ring nil)
         (neomoon-op--inflight (make-hash-table :test #'equal)) (neomoon-op--resumed (make-hash-table :test #'equal)))
     (unwind-protect
         (save-window-excursion
           (neomoon-embed-test--load "Done.")
           (neomoon-region-apply 'focus)
           (neomoon-talk--start)
           (neomoon-region-default 'main (lambda () (neomoon-transcript-open "r")))
           (neomoon-region-update)
           (neomoon-embed-apply ,layout)
           (select-window (neomoon-region-window 'main))
           (set-buffer (window-buffer))
           ,@body)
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

;; as loaded, before a test binds it
(defconst neomoon-embed-test--default neomoon-embed-layout)

(ert-deftest neomoon-embed-the-message-ends-the-chat ()
  (should (eq neomoon-embed-test--default 'node))
  (neomoon-embed-test--with 'node
    (should-not (neomoon-region-window 'foot))
    (should (< (neomoon-view-pos "a1") (neomoon-view-pos "compose:head") (neomoon-view-pos "compose")
               (neomoon-view-pos "rule") (neomoon-view-pos "c1")))))

(ert-deftest neomoon-embed-nil-is-the-box-in-the-foot ()
  (neomoon-embed-test--with nil
    (should (equal (buffer-name (window-buffer (neomoon-region-window 'foot))) "*nm:compose r*"))
    (should-not (neomoon-view-cell "compose:head"))
    (should (eq neomoon-view-draw-function #'funcall))))

(ert-deftest neomoon-embed-typing-sending-and-history ()
  (neomoon-embed-test--with 'node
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
  (neomoon-embed-test--with 'node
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
  (neomoon-embed-test--with 'node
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
  (neomoon-embed-test--with 'node
    (evil-local-mode 1)
    (neomoon-talk-reply)
    (should (eq evil-state 'insert))
    (insert "one\ntwo")
    (neomoon-embed-test--keys "<escape>")
    (should (eq evil-state 'normal))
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
    ;; G leaves it for the chat's end, and u is the transcript's again
    (neomoon-embed-test--keys "G")
    (should (= (point) (neomoon-view-pos "rule")))
    (should-not neomoon-embed--active)
    (should (eq (key-binding "u") #'neomoon-transcript-uncancel))))

(ert-deftest neomoon-embed-a-switch-keeps-a-draft-point-and-what-waits ()
  (neomoon-embed-test--with nil
    (let ((ops '(((id . "q") (role . "r") (op . "say") (text . "waits") (state . pending)))))
      (neomoon-ui-set "ops" ops)
      (neomoon-talk "r")
      (insert "half a thought") (backward-char 5)
      (dolist (layout '(node nil node))
        (neomoon-embed-apply layout)
        (set-buffer (window-buffer))
        (should (equal (substring-no-properties (neomoon-embed-test--box)) "half a thought"))
        (should (looking-at-p "ought"))
        (should (equal (buffer-name) (if layout "*nm:transcript r*" "*nm:compose r*")))
        (should (eq (not layout) (and (neomoon-region-window 'foot) t)))
        (should (equal (neomoon-get "ui/ops") ops))
        (should (equal (neomoon-api-call '("compose" "get" "what" "who")) "ok\nr"))))))

(ert-deftest neomoon-embed-words-given-back-land-in-the-node ()
  (neomoon-embed-test--with 'node
    (should (neomoon-talk-rewind-give-back "r" "again"))
    (neomoon-embed-test--same "again")
    (should-not (neomoon-talk-rewind-give-back "r" "more"))
    (neomoon-embed-test--same "again")))

(ert-deftest neomoon-embed-a-new-shape-keeps-the-foot-away ()
  (neomoon-embed-test--with 'node
    (neomoon-region-apply 'wide)
    (should-not (neomoon-region-window 'foot))
    (neomoon-embed-apply nil)
    (should (neomoon-region-window 'foot))))

;;; neomoon-embed-test.el ends here
