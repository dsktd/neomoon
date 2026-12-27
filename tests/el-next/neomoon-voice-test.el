;;; neomoon-voice-test.el --- Tests of neomoon-voice.el: Talk, and the reply read aloud -*- lexical-binding: t -*-

(require 'ert)
(require 'neomoon-phone)

(defmacro neomoon-voice-test--with (&rest body)
  "BODY in a message box of the role r, with the APK's directory; `asked' lists what it was told."
  (declare (indent 0))
  `(let ((neomoon-voice-dir (file-name-as-directory (make-temp-file "voice" t))) (neomoon-voice--watch t)
         (neomoon-voice--talk nil) (neomoon-voice--reply nil) (neomoon-voice--sounding nil) (neomoon-voice--said nil)
         (neomoon-voice--sub nil) (neomoon-voice--sent 0) (neomoon-voice-down nil) (neomoon-voice--none nil) (neomoon-voice-up-hook nil) (neomoon-roles '("r"))
         (neomoon-talk-sent-functions (list #'neomoon-voice--sent-to)))
     (unwind-protect
         (with-temp-buffer
           (setq-local neomoon-talk--compose-role "r")
           (cl-letf (((symbol-function 'neomoon-talk-interruptible-p) #'ignore)
                     ((symbol-function 'neomoon-talk-say) #'ignore)
                     ((symbol-function 'neomoon-talk--compose-remember) #'ignore)
                     ((symbol-function 'neomoon-talk--compose-store) #'ignore)
                     ((symbol-function 'window-width) (lambda (&rest _) 60)))
             (cl-flet ((asked () (mapcar (lambda (f) (prog1 (neomoon-state-decode (neomoon-source-text f)) (delete-file f)))
                                         (directory-files neomoon-voice-dir t "\\`do-.*json\\'")))
                       (bar () (substring-no-properties (neomoon-phone-compose-bar))))
               (ignore #'asked #'bar)
               ,@body)))
       (when neomoon-voice--sub (neomoon-unsubscribe neomoon-voice--sub))
       (neomoon-sched-cancel 'neomoon-voice)
       (neomoon-sched-cancel 'neomoon-voice-none)
       (delete-directory neomoon-voice-dir t))))

(defun neomoon-voice-test--answer (is text)
  "The APK's message IS with TEXT, through its file."
  (neomoon-file-write (expand-file-name "is-00000001.json" neomoon-voice-dir) (json-serialize `((is . ,is) (text . ,text))))
  (neomoon-voice--take))

(defun neomoon-voice-test--session (state &rest texts)
  "The session of r in STATE with TEXTS, each (ID TEXT) or (ID TEXT open)."
  (neomoon-state-load "session/r"
                 `((session . ((state . ,state)))
                   (blocks . ,(mapcar (lambda (x) `((id . ,(car x)) (type . "text") (text . ,(cadr x))
                                                    (state . ,(if (cddr x) "open" "closed"))))
                                      texts))))
  (neomoon-state-flush))


;;;; Talk

(ert-deftest neomoon-voice-no-button-without-the-apk ()
  (neomoon-voice-test--with
    (should (string-match-p "Talk +Send" (bar)))
    (let ((neomoon-voice--watch nil)) (should-not (string-match-p "Talk" (bar))))))

(ert-deftest neomoon-voice-an-empty-narrow-box-has-talk-a-written-one-send ()
  (neomoon-voice-test--with
    (cl-letf (((symbol-function 'window-width) (lambda (&rest _) 24)))
      (should (string-match-p "Talk" (bar)))
      (should-not (string-match-p "Send" (bar)))
      (insert "hi")
      (should (string-match-p "Send" (bar)))
      (should-not (string-match-p "Talk" (bar))))))

(ert-deftest neomoon-voice-hold-speak-let-go ()
  "The words land in the box, after what is there, and nothing is sent."
  (neomoon-voice-test--with
    (insert "Hello")
    (let* ((bar (neomoon-phone-compose-bar)) (at (string-search "Talk" bar)))
      (call-interactively (lookup-key (get-text-property at 'keymap bar) [header-line down-mouse-1])))
    (let ((asked (asked)))
      (should (equal (mapcar (lambda (m) (alist-get 'do m)) asked) '("listen")))
      (should (member "Neomoon" (alist-get 'words (car asked)))))
    (neomoon-voice-test--answer "listening" "")
    (should (string-match-p "Listening" (bar)))
    (should-not (string-match-p "Send\\|Clear" (bar)))
    (neomoon-voice-test--answer "partial" "wörld and")
    (should (string-match-p "wörld and" (bar)))
    (neomoon-voice--touch '(touchscreen-update nil))
    (should-not (asked))
    (neomoon-voice--touch '(touchscreen-end (0 . nil)))
    (neomoon-voice--touch '(touchscreen-end (0 . nil)))
    (should (equal (asked) '(((do . "finish")))))
    (neomoon-voice-test--answer "heard" "wörld and all")
    (should (equal (buffer-string) "Hello wörld and all"))
    (should (string-match-p "Talk +Send" (bar)))))

(ert-deftest neomoon-voice-a-real-finger-holds-the-button ()
  "Emacs' own touch code presses Talk as the finger lands, and lets go anywhere."
  (require 'touch-screen)
  (neomoon-voice-test--with
    (switch-to-buffer (current-buffer))
    (advice-add 'touch-screen-handle-touch :before #'neomoon-voice--touch)
    (unwind-protect
        (cl-letf (((symbol-function 'remember-mouse-glyph) #'ignore))
          (let* ((bar (neomoon-phone-compose-bar))
                 (posn `(,(selected-window) header-line (30 . 5) 0 (,bar . ,(string-search "Talk" bar)) nil (3 . 0) nil (1 . 1) (10 . 10)))
                 (event (catch 'input-event (touch-screen-handle-touch `(touchscreen-begin (0 . ,posn)) 'header-line))))
            (should (eq (car event) 'down-mouse-1))
            (call-interactively (key-binding [header-line down-mouse-1] t nil (cadr event)))
            (should (equal (mapcar (lambda (m) (alist-get 'do m)) (asked)) '("listen")))
            ;; let go over the text, far from the button
            (catch 'input-event
              (touch-screen-handle-touch `(touchscreen-end (0 . (,(selected-window) 1 (90 . 90) 0 nil 1 (9 . 4) nil (0 . 0) (10 . 10)))) nil))
            (should (equal (asked) '(((do . "finish")))))))
      (advice-remove 'touch-screen-handle-touch #'neomoon-voice--touch)
      (setq touch-screen-current-tool nil))))

(ert-deftest neomoon-voice-a-failure-is-on-the-bar-until-the-finger-is-up ()
  "A message opened the minibuffer's row and moved the button away (the user, 12-26)."
  (neomoon-voice-test--with
    (neomoon-voice-press)
    (let* (told reported (neomoon-report-functions (list (lambda (_kind _source why &rest _) (setq reported why)))))
      (cl-letf (((symbol-function 'message) (lambda (f &rest a) (setq told (apply #'format f a)))))
        (neomoon-voice-test--answer "failed" "no offline speech recognition for English")
        (should-not told)
        (should (string-match-p "✕ no offline" (bar)))
        (asked)
        (neomoon-voice--touch '(touchscreen-end (0 . nil)))
        (should-not (asked)))
      (should (string-match-p "no offline speech" told))
      (should (string-match-p "no offline speech" reported)))
    (should (string-match-p "Talk +Send" (bar)))))

(ert-deftest neomoon-voice-nothing-heard-is-said-on-the-button ()
  (neomoon-voice-test--with
    (cl-letf (((symbol-function 'message) (lambda (&rest _) (ert-fail "a message"))))
      (neomoon-voice--talk-for-test ""))
    (should (string-match-p "Heard nothing +Send" (bar)))
    (neomoon-voice-press)
    (should-not neomoon-voice--none)))

(ert-deftest neomoon-voice-another-apps-popup-takes-the-finger ()
  (neomoon-voice-test--with
    (neomoon-voice-press)
    (neomoon-voice-test--answer "asking" "FUTO Voice Input")
    (should-not neomoon-voice-down)
    (asked)
    (neomoon-voice--touch '(touchscreen-end (0 . nil) t))
    (should-not (asked))
    (should (string-match-p "popup" (bar)))
    (neomoon-voice-test--answer "heard" "from there")
    (should (equal (buffer-string) "from there"))))

(ert-deftest neomoon-voice-the-minibuffers-row-stays-while-held ()
  (neomoon-voice-test--with
    (let ((resize-mini-windows nil) refolded)
      (neomoon-voice-press)
      (neomoon-phone-echo--unfold "a message")
      (should-not resize-mini-windows)
      (add-hook 'neomoon-voice-up-hook #'neomoon-phone-echo--up)
      (cl-letf (((symbol-function 'neomoon-phone-echo--refold) (lambda (&rest _) (setq refolded t)))
                ((symbol-function 'current-message) #'ignore))
        (neomoon-voice--touch '(touchscreen-end (0 . nil))))
      (should refolded)
      (neomoon-phone-echo--unfold "a message")
      (should resize-mini-windows))))

(ert-deftest neomoon-voice-no-answer-is-reported ()
  (neomoon-voice-test--with
    (let (reported (neomoon-report-functions nil))
      (add-hook 'neomoon-report-functions (lambda (_kind source &rest _) (setq reported source)))
      (cl-letf (((symbol-function 'neomoon-defer) (lambda (fn &rest _) (funcall fn))))
        (neomoon-voice-press)
        (neomoon-voice-release))
      (should (eq reported 'neomoon-voice))
      (should-not neomoon-voice--talk))))

(ert-deftest neomoon-voice-the-bar-keeps-the-end-of-long-words ()
  (neomoon-voice-test--with
    (neomoon-voice-press)
    (neomoon-voice-test--answer "listening" "")
    (neomoon-voice-test--answer "partial" (concat (make-string 100 ?a) " end"))
    (should (string-match-p "end *\\'" (bar)))
    (should (<= (string-width (bar)) (floor 60 (* neomoon-phone-button-height neomoon-phone-tap-height))))))


;;;; The app's own speech model

(ert-deftest neomoon-voice-settings-offer-the-model-once ()
  "An APK without a recognizer of its own shows nothing; a failure says why and can be tried again."
  (neomoon-voice-test--with
    (cl-flet ((head () (substring-no-properties (or (neomoon-voice-head) ""))))
      (neomoon-ui-set "voice" nil)
      (should (string-empty-p (head)))
      (neomoon-ui-set "voice" '((model . "missing")))
      (should (string-match-p "Get the model" (head)))
      (neomoon-voice-fetch)
      (should (equal (asked) '(((do . "fetch")))))
      (neomoon-voice-test--answer "fetching" "37")
      (should (string-match-p "37 %" (head)))
      (neomoon-voice-test--answer "unfetched" "no network")
      (should (string-match-p "Get the model\\(?:.\\|\n\\)*no network" (head)))
      (neomoon-voice-test--answer "fetched" "")
      (should (string-match-p "in Neomoon" (head)))
      (should-not (string-match-p "Get" (head))))))


;;;; The reply

(ert-deftest neomoon-voice-reads-the-reply-to-spoken-words-by-the-sentence ()
  (neomoon-voice-test--with
    (cl-flet ((said () (mapcar (lambda (m) (alist-get 'text m)) (asked))))
      (neomoon-voice-test--session "idle" '("a" "Old one."))
      (insert "typed")
      (neomoon-talk-compose-send)
      (should-not neomoon-voice--reply)
      (neomoon-voice--talk-for-test "spoken")
      (asked)
      (neomoon-talk-compose-send)
      (neomoon-voice-test--session "running" '("a" "Old one.") '("b" "It is **done**. The" open))
      (should (equal (said) '("It is done.")))
      (should (string-match-p "Quiet" (bar)))
      (neomoon-voice-test--session "running" '("a" "Old one.") '("b" "It is **done**. The rest" open))
      (should-not (said))
      (neomoon-voice-test--session "running" '("a" "Old one.") '("b" "It is **done**. The rest “föllows”"))
      (should (equal (said) '("The rest “föllows”")))
      (neomoon-voice-test--session "idle" '("a" "Old one.") '("b" "It is **done**. The rest “föllows”"))
      (should-not neomoon-voice--reply)
      ;; a later reply was not asked for by voice
      (neomoon-voice-test--session "running" '("a" "Old one.") '("b" "It is **done**. The rest “föllows”") '("c" "News."))
      (should-not (said)))))

(ert-deftest neomoon-voice-the-role-is-told-which-message-was-spoken ()
  (neomoon-voice-test--with
    (neomoon-voice-test--session "idle")
    (let (sent)
      (cl-letf (((symbol-function 'neomoon-talk-say) (lambda (&rest args) (push args sent))))
        (neomoon-voice--talk-for-test "right it down")
        (neomoon-talk-compose-send)
        (insert "typed")
        (neomoon-talk-compose-send))
      (should (equal sent '(("r" "typed") ("r" "right it down" (spoken . t))))))))

(ert-deftest neomoon-voice-cleared-words-are-not-spoken-ones ()
  (neomoon-voice-test--with
    (neomoon-voice-test--session "idle" '("a" "Old one."))
    (neomoon-voice--talk-for-test "spoken")
    (erase-buffer)
    (insert "typed")
    (neomoon-talk-compose-send)
    (should-not neomoon-voice--reply)))

(ert-deftest neomoon-voice-stop-ends-the-reading-and-writes-nothing ()
  (neomoon-voice-test--with
    (setq neomoon-voice--sounding t)
    (neomoon-voice-press)
    (should (equal (mapcar (lambda (m) (alist-get 'do m)) (asked)) '("hush" "listen")))
    (neomoon-voice-test--answer "heard" "Stop.")
    (should (string-empty-p (buffer-string)))
    ;; with nothing being read it is a word like any other
    (neomoon-voice--talk-for-test "Stop.")
    (should (equal (buffer-string) "Stop."))))

(ert-deftest neomoon-voice-says-once-why-it-does-not-read ()
  (neomoon-voice-test--with
    (let ((told 0))
      (cl-letf (((symbol-function 'message) (lambda (&rest _) (cl-incf told))))
        (dotimes (_ 2)
          (setq neomoon-voice--reply (list "r" "a" 0 nil))
          (neomoon-voice-test--answer "unread" "no headphones")
          (should-not neomoon-voice--reply)))
      (should (= told 1)))))

(ert-deftest neomoon-voice-whole-sentences-only ()
  (should (= (neomoon-voice--whole "One. Two" 0) 5))
  (should (= (neomoon-voice--whole "Version 3.5 is" 0) 0))
  (should (= (neomoon-voice--whole "See:\n```\na. b. \n" 0) 5))
  (should (= (neomoon-voice--whole "See:\n```\na. b. \n```\nSo" 0) 20)))

(ert-deftest neomoon-voice-reads-words-not-markup ()
  (should (equal (neomoon-voice--plain "## Title\n- **One** of `x` at [the page](http://a.b/c), http://q.r/s")
                 "Title\nOne of x at the page, a link"))
  (should (equal (neomoon-voice--plain "So:\n```sh\nls\n```\nand\n| a | b |\n|---|---|\ndone")
                 "So:\nSee the screen.\nand\nSee the screen.\ndone")))

(defun neomoon-voice--talk-for-test (words)
  "Hold Talk in the current box, say WORDS, let go."
  (neomoon-voice-press)
  (neomoon-voice-release)
  (neomoon-voice-test--answer "heard" words))

;;; neomoon-voice-test.el ends here
