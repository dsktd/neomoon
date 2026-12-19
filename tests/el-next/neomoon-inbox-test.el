;;; neomoon-inbox-test.el --- permission cards, the one list of what waits, the questions -*- lexical-binding: t -*-

;; Two apps of one file: the inbox (with the cards of a role's permissions) and
;; the keyboard's way through the pending questions.

(require 'ert)
(require 'cl-lib)
(require 'neomoon-frame)
(require 'neomoon-core)
(require 'neomoon-test-stub)
(require 'neomoon-test-util)
(require 'neomoon-inbox)


;;;; Approve

(defconst neomoon-inbox-approve-test--doc
  (concat "{\"session\":{\"v\":1},\"blocks\":[],\"permissions\":["
          "{\"id\":\"p1\",\"block\":\"t\",\"tool\":\"Bash\",\"input\":{\"command\":\"rm -rf x\"},\"state\":\"asked\"},"
          "{\"id\":\"p0\",\"tool\":\"Read\",\"input\":{},\"state\":\"allowed\"}]}"))

(defmacro neomoon-inbox-approve-test--with (&rest body)
  "Run BODY with the stub owner, a clean replica and the cards of role r on screen."
  (declare (indent 0))
  `(let ((neomoon-root (make-temp-file "nmapprove" t)) (neomoon-view--live nil)
         (neomoon-op--inflight (make-hash-table :test #'equal)) (neomoon-op--resumed (make-hash-table :test #'equal)))
     (unwind-protect
         (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) t))
                   ((symbol-function 'get-buffer-window-list) (lambda (&rest _) nil)))
           (neomoon-stub-with
             (setq neomoon-stub-answer #'neomoon-stub-owner)
             (neomoon-op-restore)
             (neomoon-stub-join sock neomoon-inbox-approve-test--doc)
             (let ((buf (neomoon-inbox-approve-open "r")))
               (unwind-protect (with-current-buffer buf ,@body) (kill-buffer buf)))))
       (delete-directory neomoon-root t))))

(defun neomoon-inbox-approve-test--text () (neomoon-test-visible (buffer-string)))

(defun neomoon-inbox-approve-test--press (label)
  "Press the button LABEL of the buffer."
  (goto-char (point-min))
  (search-forward label)
  (backward-char 1)
  (neomoon-widget-press))

(ert-deftest neomoon-inbox-approve-a-card-for-each-asked-permission-and-no-allow ()
  (neomoon-inbox-approve-test--with
    (should (string-prefix-p "? Bash wants to run 1 line\n rm -rf x\n Deny" (neomoon-inbox-approve-test--text)))
    (should-not (let ((case-fold-search nil)) (string-match-p "Allow" (neomoon-inbox-approve-test--text))))
    (should (= (length (neomoon-inbox--asked "r")) 1))
    (should-not (fboundp 'neomoon-inbox-approve-allow))))

(ert-deftest neomoon-inbox-approve-deny-is-one-press ()
  (neomoon-inbox-approve-test--with
    (neomoon-inbox-approve-test--press "Deny")
    (neomoon-stub-wait (lambda () (equal (neomoon-get "session/r" 'permissions 0 'state) "denied")))
    (should (equal (alist-get 'op (car neomoon-stub-acts)) "deny"))
    (should (= (length neomoon-stub-acts) 1))))

(ert-deftest neomoon-inbox-approve-a-refusal-stays-on-the-card-and-a-second-answer-acts-once ()
  (neomoon-inbox-approve-test--with
    (setq neomoon-stub-mode 'off)
    (neomoon-inbox-approve-deny "r" "p1")
    (neomoon-stub-wait (lambda () (string-match-p "✗ not answered: input disabled" (neomoon-inbox-approve-test--text))))
    (should (string-match-p "Deny" (neomoon-inbox-approve-test--text)))
    (setq neomoon-stub-mode 'on)
    (neomoon-inbox-approve-deny "r" "p1")
    (neomoon-stub-wait (lambda () (equal (neomoon-get "session/r" 'permissions 0 'state) "denied")))
    (should (= (length neomoon-stub-acts) 1))
    (should-not (neomoon-op-list))))

(ert-deftest neomoon-inbox-approve-the-card-says-what-is-true-for-the-role ()
  (let ((neomoon-root (make-temp-file "nmmode" t)))
    (unwind-protect
        (progn
          (should (equal (neomoon-inbox-approve-allow-text "r" nil) "allow in the terminal"))
          (make-directory (neomoon-service-file "r") t)
          (with-temp-file (neomoon-service-file "r/session-mode") (insert "headless\n"))
          (let ((text (neomoon-inbox-approve-allow-text "r" nil)))
            (should-not (string-match-p "allow in the terminal" text))
            (should (string-match-p "neom role mode r terminal" text)))
          (should (string-match-p "host popup (neom sign)" (neomoon-inbox-approve-allow-text "r" "a9")))
          (with-temp-file (neomoon-service-file "r/session-mode") (insert "terminal\n"))
          (should (equal (neomoon-inbox-approve-allow-text "r" nil) "allow in the terminal"))
          (should (string-match-p "host popup" (neomoon-inbox-approve-draw '(perm "p" "Bash" "ls" nil "a9") "r"))))
      (delete-directory neomoon-root t))))


;;;; Middle
;; A waiting permission is a card in the middle of the role's transcript (#504).

(defmacro neomoon-inbox-middle-test--with (&rest body)
  "Run BODY in the transcript buffer of role r, whose permission p1 is asked."
  (declare (indent 0))
  `(let ((neomoon-root (make-temp-file "nmmid" t)) (neomoon-view--live nil)
         (neomoon-op--inflight (make-hash-table :test #'equal)) (neomoon-op--resumed (make-hash-table :test #'equal)))
     (unwind-protect
         (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) t))
                   ((symbol-function 'get-buffer-window-list) (lambda (&rest _) nil)))
           (neomoon-stub-with
             (setq neomoon-stub-answer #'neomoon-stub-owner)
             (neomoon-op-restore)
             (neomoon-stub-join sock neomoon-inbox-approve-test--doc)
             (let ((buf (neomoon-transcript-open "r")))
               (unwind-protect (with-current-buffer buf ,@body) (kill-buffer buf)))))
       (delete-directory neomoon-root t))))

(defun neomoon-inbox-middle-test--middle ()
  "The visible text of Live, the transcript's section above the commands' rule."
  (neomoon-test-visible (buffer-substring (point-min) (neomoon-transcript--middle))))

(ert-deftest neomoon-inbox-middle-an-asked-permission-is-a-card-in-live-above-the-commands ()
  (neomoon-inbox-middle-test--with
    (should (memq #'neomoon-inbox-middle neomoon-transcript-middle-functions))
    (should (string-match-p "Bash wants to run.*\n.*rm -rf x\n.*Deny" (neomoon-inbox-middle-test--middle)))
    (should-not mode-line-format)          ; the temporary foot line is gone
    (should (= (point) (neomoon-transcript--middle)))))

(ert-deftest neomoon-inbox-middle-deny-answers-and-the-card-goes-when-it-is-answered ()
  (neomoon-inbox-middle-test--with
    (goto-char (neomoon-view-pos "perm/p1"))
    (search-forward "Deny") (backward-char 1)
    (neomoon-widget-press)
    (neomoon-stub-wait (lambda () (equal (neomoon-get "session/r" 'permissions 0 'state) "denied")))
    (should (equal (alist-get 'op (car neomoon-stub-acts)) "deny"))
    (should (equal (alist-get 'permission (car neomoon-stub-acts)) "p1"))
    (neomoon-state-flush)
    (should-not (string-match-p "wants to run" (neomoon-inbox-middle-test--middle)))))

(ert-deftest neomoon-inbox-middle-the-key-denies-the-oldest-one ()
  (neomoon-inbox-middle-test--with
    (should (eq (lookup-key (neomoon-view-keymap 'transcript) (kbd "C-c d")) #'neomoon-inbox-approve-deny-first))
    (call-interactively #'neomoon-inbox-approve-deny-first)
    (neomoon-stub-wait (lambda () (equal (neomoon-get "session/r" 'permissions 0 'state) "denied")))
    (should (equal (alist-get 'permission (car neomoon-stub-acts)) "p1"))))


;;;; Inbox

(defconst neomoon-inbox-test--root
  (expand-file-name "fixtures/board/root" (file-name-directory (or load-file-name buffer-file-name))))

(defun neomoon-inbox-test--load-questions ()
  "Load the fixture questions as the document \"questions\" the daemon serves."
  (neomoon-state-load
   "questions"
   `((questions . ,(cl-loop for f in (directory-files (expand-file-name ".services/ask/pending" neomoon-inbox-test--root) t "\\.json\\'")
                            for q = (neomoon-state-decode (with-temp-buffer (insert-file-contents f) (buffer-string)))
                            collect (cons (intern (alist-get 'id q)) q))))))

(defun neomoon-inbox-test--served ()
  "The fixture reviews as `session docs' serves them: by id, without the done."
  `((items . ,(cl-loop for line in (split-string (with-temp-buffer
                                                   (insert-file-contents (expand-file-name ".services/reviews/reviews.jsonl" neomoon-inbox-test--root))
                                                   (buffer-string))
                                                 "\n" t)
                       for e = (neomoon-state-decode line)
                       unless (equal (alist-get 'status e) "done")
                       collect (cons (intern (alist-get 'id e)) (cons '(source . "review") e))))))

(defmacro neomoon-inbox-test--with (&rest body)
  "Run BODY with the fixture reviews and questions, one permission, and the inbox open.
`ran' lists the command lines run, `said' the (ROLE TEXT) of the say ops."
  (declare (indent 0))
  `(let ((neomoon-root neomoon-inbox-test--root) (neomoon-state--docs (make-hash-table :test #'equal))
         (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-board-roles '("m"))
         (neomoon-op--resumed (make-hash-table :test #'equal))
         (neomoon-inbox--busy (make-hash-table :test #'equal)) ran said (code 0))
     (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) t))
               ((symbol-function 'get-buffer-window-list) (lambda (&rest _) nil))
               ((symbol-function 'neomoon-op--transmit)
                (lambda (rec) (push (list (alist-get 'role rec) (alist-get 'text rec)) said)))
               (neomoon-inbox-runner (lambda (argv cb) (push argv ran) (funcall cb code ""))))
       (neomoon-state-load "inbox" (neomoon-inbox-test--served))
       (neomoon-inbox-test--load-questions)
       (neomoon-state-load "session/m" (neomoon-state-decode
                                   "{\"permissions\":[{\"id\":\"p1\",\"tool\":\"Bash\",\"input\":{\"command\":\"ls\"},\"state\":\"asked\"}]}"))
       (neomoon-state-flush)
       (let ((buf (neomoon-view-open 'inbox)))
         (unwind-protect (with-current-buffer buf ,@body) (kill-buffer buf))))))

(defun neomoon-inbox-test--ack (ok &optional err)
  "The owner answers the newest op: accepted when OK, else refused for ERR."
  (neomoon-op--done (alist-get 'id (car (last (neomoon-op-list)))) ok err)
  (neomoon-state-flush))

(defun neomoon-inbox-test--press (label)
  "Press the button LABEL of the buffer."
  (goto-char (point-min))
  (search-forward label)
  (backward-char 1)
  (neomoon-widget-press))

(ert-deftest neomoon-inbox-lists-permissions-then-questions-then-unfinished-reviews ()
  (neomoon-inbox-test--with
    (should (equal (mapcar #'car (neomoon-inbox-items))
                   '("perm/m/p1" "question/792132dc" "question/f309f1f8" "review/r1")))
    (should (= (neomoon-inbox-count) 4))
    (should (string-match-p "4 for you" (neomoon-inbox-pill)))
    (let ((text (neomoon-test-visible (buffer-string))))
      (should (string-match-p "? Bash wants to run" text))
      (should (string-match-p "Question · coach" text))
      (should (string-match-p "Dev VM scaffold" text))
      (should-not (string-match-p "Retry loop" text)))))

(ert-deftest neomoon-inbox-a-link-not-live-is-said-above-the-cards ()
  "With the docs daemon down the inbox says why, not only what it holds (P4)."
  (neomoon-inbox-test--with
    (neomoon-state-load "ui/shim/inbox" '((state . down) (text . "the socket closed")))
    (neomoon-state-flush)
    (neomoon-view-render)
    (should (string-match-p "\\`Not up to date: inbox: link down: the socket closed"
                            (neomoon-test-visible (buffer-string))))
    (should (= (neomoon-inbox-count) 4))))

(ert-deftest neomoon-inbox-an-empty-inbox-has-no-pill ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-board-roles nil))
    (should (equal (neomoon-inbox-pill) ""))))

(ert-deftest neomoon-inbox-no-pill-on-the-phone ()
  (neomoon-inbox-test--with
    (should (string-match-p "4 for you" (neomoon-inbox-pill)))
    (let ((neomoon-region-shape 'narrow)) (should (equal (neomoon-inbox-pill) "")))))

(ert-deftest neomoon-inbox-a-review-decision-is-recorded-then-told-to-the-manager ()
  (neomoon-inbox-test--with
    (neomoon-inbox-test--press "yes")
    (should (equal (car (last (car ran) 4)) "decide"))
    (should (equal (last (car ran) 3) '("r1" "open-vm" "yes")))
    (should (equal said '(("manager" "[decided r1/open-vm=yes]"))))))

(ert-deftest neomoon-inbox-a-failed-decision-tells-nobody-and-says-so ()
  (neomoon-inbox-test--with
    (let (warned)
      (setq code 1)
      (cl-letf (((symbol-function 'display-warning) (lambda (_ text &rest _) (push text warned))))
        (neomoon-inbox-test--press "no"))
      (should-not said)
      (should (string-match-p "failed" (car warned))))))

(ert-deftest neomoon-inbox-a-second-press-while-the-cli-runs-does-nothing ()
  (neomoon-inbox-test--with
    (let ((neomoon-inbox-runner (lambda (argv _cb) (push argv ran))))
      (neomoon-inbox-decide "r1" "open-vm" "yes")
      (neomoon-inbox-decide "r1" "open-vm" "yes")
      (should (= (length ran) 1)))))

(ert-deftest neomoon-inbox-answering-a-question-and-marking-a-review-run-the-owners-cli ()
  (neomoon-inbox-test--with
    (neomoon-inbox-test--press "Discuss")
    (should (equal (last (car ran) 4) '("answer" "f309f1f8" "--choice" "Discuss")))
    (neomoon-inbox-test--press "Mark read")
    (should (equal (last (car ran) 3) '("set" "r1" "read")))))

(ert-deftest neomoon-inbox-on-a-device-the-served-items-are-the-list-and-a-decision-is-only-said ()
  (let ((neomoon-transport 'remote))
    (neomoon-inbox-test--with
      (neomoon-state-load "inbox" (neomoon-state-decode
                              (concat "{\"items\":{\"r9\":{\"id\":\"r9\",\"source\":\"review\",\"status\":\"unread\","
                                      "\"kind\":\"fix\",\"title\":\"Served entry\",\"summary\":\"s\",\"decisions\":"
                                      "[{\"id\":\"go\",\"question\":\"Ship?\",\"options\":[\"ship\",\"hold\"]}]},"
                                      "\"q1\":{\"id\":\"q1\",\"source\":\"permission\",\"tool\":\"Bash\",\"summary\":\"make\"}}}")))
      (neomoon-state-flush)
      (neomoon-view-render)
      (should (equal (mapcar #'car (neomoon-inbox-items))
                     '("perm/m/p1" "asked/q1" "question/792132dc" "question/f309f1f8" "review/r9")))
      (let ((text (neomoon-test-visible (buffer-string))))
        (should (string-match-p "Served entry" text))
        (should (string-match-p "waits in the session's terminal" text))
        (should-not (string-match-p "Mark read\\|Dev VM scaffold" text)))
      (neomoon-inbox-test--press " ship ")
      (should-not ran)
      (should (equal said '(("manager" "[decided r9/go=ship]"))))
      ;; sent is not decided: the card is pending and ui/decided stays empty
      (should-not (neomoon-get "ui/decided"))
      (should (string-match-p "… ship" (neomoon-test-visible (buffer-string))))
      (neomoon-inbox-test--ack t)
      ;; the choice shows once the op settled, and cannot be made twice
      (neomoon-view-render)
      (should (equal (neomoon-get "ui/decided") '(("r9/go" . "ship"))))
      (goto-char (point-min))
      (search-forward "hold")
      (should-not (neomoon-widget-at (1- (point)))))))

(ert-deftest neomoon-inbox-a-refused-decision-is-not-decided-and-can-be-made-again ()
  (let ((neomoon-transport 'remote))
    (neomoon-inbox-test--with
      (neomoon-state-load "inbox" (neomoon-state-decode
                              (concat "{\"items\":{\"r9\":{\"id\":\"r9\",\"source\":\"review\",\"status\":\"unread\","
                                      "\"kind\":\"fix\",\"title\":\"Served entry\",\"summary\":\"s\",\"decisions\":"
                                      "[{\"id\":\"go\",\"question\":\"Ship?\",\"options\":[\"ship\",\"hold\"]}]}}}")))
      (neomoon-state-flush)
      (neomoon-view-render)
      (neomoon-inbox-test--press " ship ")
      (neomoon-inbox-test--ack nil "owner said no")
      (neomoon-view-render)
      (should-not (neomoon-get "ui/decided"))
      (should (string-match-p " ship .*✗ owner said no" (neomoon-test-visible (buffer-string))))
      (neomoon-inbox-test--press " ship ")
      (should (= (length said) 2)))))

(ert-deftest neomoon-inbox-start-puts-the-region-and-the-pill ()
  (let ((neomoon-region--defaults nil) (neomoon-region-strip-functions nil) (neomoon-state-flush-hook nil)
        (global-mode-string nil))
    (neomoon-inbox--start)
    (should (assq 'inbox neomoon-region--defaults))
    (should (memq #'neomoon-inbox-pill neomoon-region-strip-functions))))


;;;; Sources
;; The document the inbox reads from files, from fixtures of the data files.

(defconst neomoon-inbox-test--root
  (expand-file-name "fixtures/board/root" (file-name-directory (or load-file-name buffer-file-name)))
  "A workspace root with the data files, trimmed copies of the live ones.")

(defmacro neomoon-inbox-test--files (&rest body)
  "Run BODY on a fresh replica with `neomoon-root' on the fixtures."
  `(let ((neomoon-root neomoon-inbox-test--root) (neomoon-state--docs (make-hash-table :test #'equal))
         (neomoon-source--seen (make-hash-table :test #'equal))
         (neomoon-state--dirty nil) (neomoon-state--subs nil))
     ,@body))

(ert-deftest neomoon-inbox-reads-the-pending-questions-oldest-first ()
  (neomoon-inbox-test--files
   (neomoon-inbox-test--load-questions)
   (should (equal (mapcar (lambda (e) (alist-get 'id e)) (neomoon-inbox--question-list)) '("792132dc" "f309f1f8")))
   (should (equal (alist-get 'options (cadr (neomoon-inbox--question-list))) '("Noted" "Discuss")))))

;;;; Questions

(defmacro neomoon-inbox-questions-test--with (questions &rest body)
  "Run BODY with QUESTIONS as the document \"questions\".
`ran' collects the argument lists after the script's name, `code' is what
the CLI exits with, `typed' the answers the minibuffer gives, in order,
and `prompts' what it asked."
  (declare (indent 1))
  `(let* ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
          (neomoon-inbox--questions-sent nil) (ran nil) (code 0) (typed nil) (prompts nil)
          (neomoon-inbox-runner (lambda (argv done) (push (cddr argv) ran) (funcall done code "boom\n"))))
     (neomoon-state-load "questions" `((questions . ,(mapcar (lambda (q) (cons (intern (alist-get 'id q)) q)) ,questions))))
     (cl-letf (((symbol-function 'completing-read)
                (lambda (prompt &rest _) (push prompt prompts) (pop typed)))
               ((symbol-function 'completing-read-multiple)
                (lambda (prompt &rest _) (push prompt prompts) (pop typed)))
               ((symbol-function 'read-string) (lambda (prompt &rest _) (push prompt prompts) (pop typed))))
       ,@body)))

(defconst neomoon-inbox-questions-test--merge
  '((id . "aa") (asker . "manager") (text . "Merge it?") (options "Merge" "Not yet") (free_text . t)
    (blocks . "roles merge")))

(ert-deftest neomoon-inbox-questions-a-choice-and-a-reply-go-to-the-cli ()
  (neomoon-inbox-questions-test--with (list neomoon-inbox-questions-test--merge)
    (setq typed '("Merge"))
    (neomoon-inbox-questions)
    (should (equal ran '(("answer" "aa" "--choice" "Merge"))))
    (should (string-match-p "manager asks (blocks: roles merge)\nMerge it\\?\nChoice or reply: " (car prompts)))
    ;; answered: it no longer waits, though its file has not gone yet
    (should-not (neomoon-inbox-questions-pending))
    (should-error (neomoon-inbox-questions) :type 'user-error))
  (neomoon-inbox-questions-test--with (list neomoon-inbox-questions-test--merge)
    (setq typed '("after lunch"))
    (neomoon-inbox-questions)
    (should (equal ran '(("answer" "aa" "--text" "after lunch"))))))

(ert-deftest neomoon-inbox-questions-several-choices-and-text-only ()
  (neomoon-inbox-questions-test--with '(((id . "bb") (text . "Which?") (options "a" "b" "c") (multiple . t)))
    (setq typed '(("a" "c")))
    (neomoon-inbox-questions)
    (should (equal ran '(("answer" "bb" "--choice" "a" "--choice" "c")))))
  (neomoon-inbox-questions-test--with '(((id . "cc") (text . "Why?")))
    (setq typed '(""))
    (should-error (neomoon-inbox-questions) :type 'user-error)
    (should-not ran)
    (setq typed '("because"))
    (neomoon-inbox-questions)
    (should (equal ran '(("answer" "cc" "--text" "because"))))))

(ert-deftest neomoon-inbox-questions-the-next-one-follows-and-one-can-be-chosen ()
  (neomoon-inbox-questions-test--with (list neomoon-inbox-questions-test--merge '((id . "dd") (text . "Colour?") (options "red")))
    ;; two wait: the first prompt chooses which, by its line
    (setq typed (list "dd  ?: Colour?" "red" "Not yet"))
    (neomoon-inbox-questions)
    (should (equal (reverse ran) '(("answer" "dd" "--choice" "red") ("answer" "aa" "--choice" "Not yet"))))
    (should (string-prefix-p "2 questions wait" (car (last prompts))))))

(ert-deftest neomoon-inbox-questions-a-failing-cli-is-reported-and-the-question-still-waits ()
  (neomoon-inbox-questions-test--with (list neomoon-inbox-questions-test--merge)
    (setq typed '("Merge") code 1)
    (let (warned)
      (cl-letf (((symbol-function 'display-warning) (lambda (_ text &rest _) (push text warned))))
        (neomoon-inbox-questions "aa"))
      (should (equal warned '("answer aa failed (1): boom")))
      (should (neomoon-inbox-questions-pending))
      (should-error (neomoon-inbox-questions "zz") :type 'user-error))))

;;; neomoon-inbox-test.el ends here


;;;; The card of option 7

(ert-deftest neomoon-inbox-card-shows-the-whole-command-and-folds-a-long-one ()
  "The card keeps the command's lines and its description; a long command is
folded to a few lines by TAB (the fold in ui/folds under perm/ID) and opened again.
Deny is the one button: the broker refuses an Allow from the editor."
  (let* ((long (string-join (cl-loop for i below 14 collect (format "step %d" i)) "\n"))
         (card `(perm "p1" "Bash" ,long nil nil "Back up the data" nil))
         (text (neomoon-test-visible (neomoon-inbox-approve-draw card "r"))))
    (should (string-match-p "Back up the data\n.*step 0\n" text))
    (should (string-match-p "step 13\n.*Deny" text))
    (should-not (string-match-p "more lines" text))
    (let ((folded (neomoon-test-visible (neomoon-inbox-approve-draw (append (butlast card) '(t)) "r"))))
      (should (string-match-p "TAB open" folded))
      (should (string-match-p " step 4\n … 9 more lines\n Deny" folded))
      (should-not (string-match-p "step 5" folded)))
    (should-not (let ((case-fold-search nil)) (string-match-p "Allow" text)))))

(ert-deftest neomoon-inbox-card-fold-is-the-nodes-key-in-the-middle ()
  (neomoon-inbox-middle-test--with
    (goto-char (neomoon-view-pos "perm/p1"))
    (neomoon-transcript-fold)
    (should (alist-get 'perm/p1 (neomoon-get "ui/folds")))
    (should (nth 7 (nth 3 (car (neomoon-inbox-middle "r")))))))
