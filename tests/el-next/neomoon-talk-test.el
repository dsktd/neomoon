;;; neomoon-talk-test.el --- the compose box, rewind and the living edit of a message -*- lexical-binding: t -*-

;; Three apps of one file: the compose box (draft in state, sending is an op),
;; the rewind op of a user block and the word changes of an edited message.

(require 'ert)
(require 'cl-lib)
(require 'evil)
(require 'neomoon)
(require 'neomoon-board)
(require 'neomoon-frame)
(require 'neomoon-test-stub)
(require 'neomoon-transcript)
(require 'neomoon-talk)


;;;; Compose

(defmacro neomoon-talk-compose-test--with (&rest body)
  "Run BODY on the stub owner with the files in a temporary root, and a clean box."
  (declare (indent 0))
  `(let ((neomoon-root (make-temp-file "nmcompose" t))
         (neomoon-op--inflight (make-hash-table :test #'equal))
         (neomoon-op--resumed (make-hash-table :test #'equal)))
     (unwind-protect
         (neomoon-stub-with
           (setq neomoon-stub-answer #'neomoon-stub-owner)
           (neomoon-op-restore)
           (neomoon-talk-compose-restore)
           (unwind-protect (progn ,@body)
             (when (get-buffer "*nm:compose r*")
               (let ((kill-buffer-hook nil)) (kill-buffer "*nm:compose r*")))
             (neomoon-sched-cancel '(neomoon-talk-compose "r"))))
       (delete-directory neomoon-root t))))

(defun neomoon-talk-compose-test--type (text)
  (with-current-buffer (neomoon-talk-compose-open "r") (goto-char (point-max)) (insert text)))

(ert-deftest neomoon-talk-compose-send-is-an-op-and-the-box-empties ()
  (neomoon-talk-compose-test--with
    (neomoon-stub-join sock "{\"session\":{\"v\":1},\"blocks\":[],\"permissions\":[]}")
    (neomoon-talk-compose-test--type "hello\nsecond line")
    (with-current-buffer "*nm:compose r*"
      (neomoon-talk-compose-send)
      (should (equal (neomoon-talk--compose-text) ""))
      (should (equal (alist-get 'r (neomoon-get "ui/draft")) "")))
    (neomoon-stub-wait (lambda () (null (neomoon-op-list))))
    (should (equal (alist-get 'text (neomoon-get "session/r" 'blocks 0)) "hello\nsecond line"))
    (should (= (length neomoon-stub-acts) 1))))

(ert-deftest neomoon-talk-compose-drop-removes-the-newest-unsent-message ()
  (neomoon-talk-compose-test--with
    (neomoon-ui-set "ops" '(((id . "a") (role . "r") (op . "say") (text . "old") (state . failed))
                       ((id . "b") (role . "r") (op . "say") (text . "new") (state . pending))
                       ((id . "c") (role . "x") (op . "say") (text . "other") (state . pending))))
    (with-current-buffer (neomoon-talk-compose-open "r")
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) nil)))
        (neomoon-talk-compose-drop))
      (should (= 3 (length (neomoon-op-list))))
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
        (neomoon-talk-compose-drop))
      (should (equal (mapcar (lambda (r) (alist-get 'id r)) (neomoon-op-list)) '("a" "c")))
      (neomoon-talk-compose-drop)
      (should (equal (mapcar (lambda (r) (alist-get 'id r)) (neomoon-op-list)) '("c")))
      (should-error (neomoon-talk-compose-drop) :type 'user-error))))

(ert-deftest neomoon-talk-compose-real-typing-works-after-the-bar ()
  (neomoon-talk-compose-test--with
    (with-current-buffer (neomoon-talk-compose-open "r")
      (goto-char (point-max))
      (let ((last-command-event ?a)) (self-insert-command 1))
      (default-indent-new-line)
      (let ((last-command-event ?b)) (self-insert-command 1))
      (should (equal (neomoon-talk--compose-text) "a\nb"))
      (kill-region (point-min) (point-max))
      (should (equal (neomoon-talk--compose-text) "")))))

(ert-deftest neomoon-talk-compose-whole-buffer-operators-work ()
  (neomoon-talk-compose-test--with
    (with-current-buffer (neomoon-talk-compose-open "r")
      (dolist (op (list (lambda () (goto-char (point-min)) (kill-whole-line 2))
                        (lambda () (kill-region (point-min) (point-max)))
                        #'erase-buffer))
        (erase-buffer) (insert "one\ntwo")
        (funcall op)
        (should (equal (neomoon-talk--compose-text) ""))
        (insert "again")
        (should (equal (neomoon-talk--compose-text) "again"))))))

(ert-deftest neomoon-talk-compose-an-empty-box-does-not-send ()
  (neomoon-talk-compose-test--with
    (neomoon-talk-compose-test--type "  \n ")
    (with-current-buffer "*nm:compose r*"
      (should-error (neomoon-talk-compose-send) :type 'user-error))
    (should-not (neomoon-op-list))))

(ert-deftest neomoon-talk-compose-the-draft-survives-a-restart-and-is-stored-when-idle ()
  (neomoon-talk-compose-test--with
    (neomoon-talk-compose-test--type "half a thou")
    ;; typing queued one named idle job, no timer of its own
    (should (gethash '(neomoon-talk-compose "r") neomoon-sched--pending))
    (with-current-buffer "*nm:compose r*" (neomoon-talk--compose-store))
    (let ((kill-buffer-hook nil)) (kill-buffer "*nm:compose r*"))
    ;; the editor restarts: memory is empty, the file is not
    (clrhash neomoon-state--docs)
    (setq neomoon-state--subs nil)
    (neomoon-talk-compose-restore)
    (with-current-buffer (neomoon-talk-compose-open "r")
      (should (equal (neomoon-talk--compose-text) "half a thou")))))

(ert-deftest neomoon-talk-compose-the-header-says-what-waits-and-what-failed ()
  (neomoon-talk-compose-test--with
    (with-current-buffer (neomoon-talk-compose-open "r")
      (should (string-match-p "To R · link unknown" (neomoon-talk-compose-status)))
      (neomoon-state-load "ui/shim/r" '((state . down) (text . "the socket closed")))
      (should (string-match-p "link down: the socket closed" (neomoon-talk-compose-status)))
      (neomoon-ui-set "ops" '(((id . "a") (role . "r") (op . "say") (state . pending))
                         ((id . "b") (role . "r") (op . "say") (state . failed) (error . "input disabled"))))
      (should (string-match-p "1 waiting · 1 not sent" (neomoon-talk-compose-status))))))

(ert-deftest neomoon-talk-compose-restores-a-draft-file-of-the-old-string-keyed-shape ()
  (neomoon-talk-compose-test--with
    (neomoon-state-load "ui/draft" '(("r" . "fix these issues") ("s" . "") "junk" ("t" . 5)))
    (neomoon-state-flush)
    (should (equal (neomoon-talk--compose-drafts (neomoon-get "ui/draft")) '((r . "fix these issues") (s . ""))))
    (should (equal (neomoon-talk--compose-draft "r") "fix these issues"))
    (with-current-buffer (neomoon-talk-compose-open "r") (should (equal (neomoon-talk--compose-text) "fix these issues")))))

(ert-deftest neomoon-talk-compose-shows-the-role-in-its-colour ()
  (neomoon-talk-compose-test--with
    (with-current-buffer (neomoon-talk-compose-open "r")
      (let ((c (neomoon-role-colour "r")) (h (neomoon-talk-compose-status)))
        (should (equal (plist-get (get-text-property 0 'face line-prefix) :foreground) c))
        (should (equal (plist-get (get-text-property (string-match "R" h) 'face h) :foreground) c))))))

(ert-deftest neomoon-talk-compose-history-browses-sent-messages-and-returns-the-typed-text ()
  (neomoon-talk-compose-test--with
    (neomoon-stub-join sock "{\"session\":{\"v\":1},\"blocks\":[],\"permissions\":[]}")
    (with-current-buffer (neomoon-talk-compose-open "r")
      (dolist (m '("one" "two")) (insert m) (neomoon-talk-compose-send))
      ;; let the ops finish before the stub server goes
      (neomoon-stub-wait (lambda () (null (neomoon-op-list))))
      (insert "draft")
      (neomoon-talk-compose-previous) (should (equal (neomoon-talk--compose-text) "two"))
      (neomoon-talk-compose-previous) (should (equal (neomoon-talk--compose-text) "one"))
      (should-error (neomoon-talk-compose-previous) :type 'user-error)
      (neomoon-talk-compose-next) (neomoon-talk-compose-next)
      (should (equal (neomoon-talk--compose-text) "draft")))))

(ert-deftest neomoon-talk-compose-the-header-shows-a-working-turn ()
  (neomoon-talk-compose-test--with
    (with-current-buffer (neomoon-talk-compose-open "r")
      (should-not (string-match-p "working" (neomoon-talk-compose-status)))
      (neomoon-state-load "session/r" `((session (state . "running"))
                                   (turns ((id . "t") (state . "running") (started . ,(- (float-time) 125))))))
      (should (string-match-p "working 2m" (neomoon-talk-compose-status))))))

(ert-deftest neomoon-talk-compose-box-keeps-its-role-when-the-mode-runs-again ()
  (neomoon-talk-compose-test--with
    (neomoon-talk-compose-test--type "hi")
    (with-current-buffer "*nm:compose r*"
      (neomoon-talk-compose-mode)
      (should (equal neomoon-talk--compose-role "r")))
    (with-current-buffer (neomoon-talk-compose-open "r")
      (should (equal neomoon-talk--compose-role "r"))
      (should neomoon-talk--compose-subs)
      (neomoon-talk--compose-store))))


(ert-deftest neomoon-talk-compose-background-is-a-background-op ()
  (neomoon-talk-compose-test--with
    (neomoon-stub-join sock "{\"session\":{\"v\":1},\"blocks\":[],\"permissions\":[]}")
    (with-current-buffer (neomoon-talk-compose-open "r")
      (should (eq (key-binding (kbd "C-c C-b")) #'neomoon-talk-compose-background))
      (neomoon-talk-compose-background))
    (neomoon-stub-wait (lambda () (null (neomoon-op-list))))
    (should (seq-find (lambda (m) (equal (alist-get 'op m) "background")) neomoon-stub-got))))

(ert-deftest neomoon-talk-start-puts-the-box-of-the-focus-in-the-foot ()
  ;; The phone could never leave the manager: a pick changed the transcript, not the recipient.
  (let ((neomoon-root (make-temp-file "nmtalk" t)) (neomoon-state--docs (make-hash-table :test #'equal))
        (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-region--defaults nil)
        (neomoon-roles '("manager" "mechanic")))
    (unwind-protect
        (save-window-excursion
          (neomoon-region-apply 'wide)
          (neomoon-talk--start)
          (neomoon-region-update)
          (let ((foot (lambda () (buffer-name (window-buffer (neomoon-region-window 'foot))))))
            (should (equal (funcall foot) "*nm:compose manager*"))
            (neomoon-focus-set "mechanic" "toolu_a")
            (neomoon-region-update)
            (should (equal (funcall foot) "*nm:compose mechanic*"))))
      (dolist (b '("*nm:compose manager*" "*nm:compose mechanic*"))
        (when (get-buffer b) (let ((kill-buffer-hook nil)) (kill-buffer b))))
      (delete-directory neomoon-root t))))

(ert-deftest neomoon-talk-tuck-folds-the-foot-while-elsewhere ()
  (let ((neomoon-region--defaults nil) (neomoon-talk-compose-tuck t))
    (save-window-excursion
      (neomoon-region-apply 'focus)
      (let ((foot (neomoon-region-window 'foot)) (main (neomoon-region-window 'main)))
        (select-window main)
        (neomoon-talk--tuck (selected-frame))
        (should (= (window-body-height foot) 1))
        (select-window foot)
        (neomoon-talk--tuck (selected-frame))
        (should (= (window-total-height foot) 5))))))

(ert-deftest neomoon-talk-compose-get-is-an-api-entry ()
  (should (assoc "compose get" neomoon-api-entries)))


;;;; Rewind

(defconst neomoon-talk-rewind-test--doc
  (concat "{\"session\":{\"v\":1},\"turns\":[{\"id\":\"t1\",\"started\":1}],\"blocks\":["
          "{\"id\":\"u0\",\"turn\":\"t1\",\"type\":\"user\",\"text\":\"do the thing\"},"
          "{\"id\":\"a1\",\"turn\":\"t1\",\"type\":\"text\",\"text\":\"Done.\"}]}")
  "A session of one turn: what the user said, and the reply.")

(defmacro neomoon-talk-rewind-test--with (&rest body)
  "Run BODY in the transcript of role r on the stub owner, its files in a temporary root."
  (declare (indent 0))
  `(let ((neomoon-root (make-temp-file "nmrewind" t))
         (neomoon-op--inflight (make-hash-table :test #'equal))
         (neomoon-op--resumed (make-hash-table :test #'equal))
         (neomoon-view--live nil) (kill-ring nil))
     (unwind-protect
         (neomoon-stub-with
           (setq neomoon-stub-answer #'neomoon-stub-owner)
           (neomoon-op-restore)
           (neomoon-stub-join sock neomoon-talk-rewind-test--doc)
           (unwind-protect
               (with-current-buffer (neomoon-transcript-open "r") ,@body)
             (dolist (name '("*nm:transcript r*" "*nm:compose r*"))
               (when (get-buffer name) (kill-buffer name)))))
       (delete-directory neomoon-root t))))

(defun neomoon-talk-rewind-test--sent ()
  "The rewind ops the stub owner received."
  (seq-filter (lambda (m) (equal (alist-get 'op m) "rewind")) neomoon-stub-got))

(ert-deftest neomoon-talk-rewind-sends-the-block-and-gives-the-words-back ()
  (neomoon-talk-rewind-test--with
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
      (goto-char (neomoon-view-pos "u0"))
      (neomoon-talk-rewind)
      (neomoon-stub-wait (lambda () (neomoon-talk-rewind-test--sent)))
      (should (equal (alist-get 'block (car (neomoon-talk-rewind-test--sent))) "u0"))
      (neomoon-stub-wait (lambda () (null (neomoon-get "ui/ops"))))
      (should (equal (with-current-buffer "*nm:compose r*" (buffer-string)) "do the thing"))
      ;; a box that holds a draft keeps it: the words go to the kill ring
      (goto-char (neomoon-view-pos "u0"))
      (neomoon-talk-rewind)
      (neomoon-stub-wait (lambda () kill-ring))
      (should (equal (with-current-buffer "*nm:compose r*" (buffer-string)) "do the thing"))
      (should (equal (car kill-ring) "do the thing")))))

(ert-deftest neomoon-talk-rewind-acts-only-on-a-message-of-the-user-and-after-a-yes ()
  (neomoon-talk-rewind-test--with
    (goto-char (neomoon-view-pos "a1"))
    (should-error (neomoon-talk-rewind) :type 'user-error)
    (with-temp-buffer (should-error (neomoon-talk-rewind) :type 'user-error))
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) nil)))
      (goto-char (neomoon-view-pos "u0"))
      (neomoon-talk-rewind))
    (should-not (neomoon-get "ui/ops"))
    (should (equal "" (with-current-buffer (neomoon-talk-compose-open "r") (buffer-string))))))

(ert-deftest neomoon-talk-rewind-a-refusal-is-a-failed-row-with-its-reason ()
  (neomoon-talk-rewind-test--with
    (setq neomoon-stub-mode 'off)
    (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
      (goto-char (neomoon-view-pos "u0"))
      (neomoon-talk-rewind))
    (neomoon-stub-wait (lambda () (eq (alist-get 'state (car (neomoon-get "ui/ops"))) 'failed)))
    (neomoon-view-render)
    (should (string-match-p "rewind\n✗ not sent: input disabled" (buffer-string)))
    ;; a refusal leaves the compose box alone
    (should (equal "" (with-current-buffer (neomoon-talk-compose-open "r") (buffer-string))))
    ;; Retry sends the block again under a new id
    (setq neomoon-stub-mode 'on)
    (neomoon-op-retry (alist-get 'id (car (neomoon-get "ui/ops"))))
    (neomoon-stub-wait (lambda () (null (neomoon-get "ui/ops"))))
    (should (equal (alist-get 'block (car (neomoon-talk-rewind-test--sent))) "u0"))))

(ert-deftest neomoon-talk-rewind-is-in-the-command-table-and-on-the-transcript ()
  (neomoon-talk--rewind-key)
  (should (eq (keymap-lookup (neomoon-view-keymap 'transcript) "R") #'neomoon-talk-rewind))
  (should (eq (keymap-lookup (neomoon-view-keymap (quote transcript)) "<neomoon-space>") (function neomoon-talk-reply)))
  (should (assq 'neomoon-talk-rewind (neomoon-keys-rows "talk"))))



;;;; Living

(ert-deftest neomoon-talk-living-diff-compact-marks-the-changed-words-with-context ()
  (should (equal (neomoon-talk-living-diff-compact "a b c d e f g h" "a b c X e f g h")
                 "… b c {-d-}{+X+} e f …"))
  (should (equal (neomoon-talk-living-diff-compact "one two" "one two") "")))

(ert-deftest neomoon-talk-living-the-message-names-the-entry-and-the-change ()
  (should (string-search "user m1: the {-old-}{+new+}" (neomoon-talk-living-message "m1" "the old" "the new"))))

(ert-deftest neomoon-talk-living-commit-sends-one-say-and-nothing-when-unchanged ()
  (let (said)
    (cl-letf (((symbol-function 'neomoon-op-say) (lambda (role text) (push (cons role text) said)))
              ((symbol-function 'quit-window) #'ignore))
      (with-temp-buffer
        (neomoon-talk-living-mode)
        (setq neomoon-talk--living-role "r" neomoon-talk--living-id "m1" neomoon-talk--living-old "hello world")
        (insert "hello  world")
        (neomoon-talk-living-commit)
        (should-not said)
        (erase-buffer) (insert "hello there")
        (neomoon-talk-living-commit)
        (should (equal (caar said) "r"))
        (should (string-search "{-world-}{+there+}" (cdar said)))))))


;;;; Digraph

(ert-deftest neomoon-talk-digraph-compose-ck-is-kill-line ()
  "In insert state of a compose box C-k kills the line, not digraphs."
  (with-temp-buffer
    (neomoon-talk-compose-mode)
    (evil-local-mode 1)
    (evil-insert-state)
    (should (eq 'kill-line (key-binding (kbd "C-k"))))))

;;; neomoon-talk-test.el ends here
