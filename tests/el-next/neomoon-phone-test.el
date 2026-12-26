;;; neomoon-phone-test.el --- Tests of neomoon-phone.el: the swipe, the notification link and the push endpoint -*- lexical-binding: t -*-

(require 'ert)
(require 'neomoon-phone)


;;;; Compose: the bar's buttons

(ert-deftest neomoon-phone-compose-bar-shows-what-applies ()
  (with-temp-buffer
    (setq-local neomoon-talk--compose-role "r")
    (cl-flet ((bar () (substring-no-properties (neomoon-phone-compose-bar))))
      (cl-letf (((symbol-function 'neomoon-talk--compose-running-p) #'ignore)
                ((symbol-function 'neomoon-talk-compose-target) (lambda () " To R")))
        (should (string-match-p "\\` *\\+ +To R +Send *\\'" (bar)))
        (insert "hi")
        (should (string-match-p "\\+ +Clear .*Send" (bar)))
        (should-not (string-match-p "Stop" (bar)))
        (cl-letf (((symbol-function 'neomoon-talk--compose-running-p) #'always))
          (should (string-match-p "\\+ +Stop +Clear .*Send" (bar))))
        ;; the + offers what to attach, and a choice brings the buttons back
        (let (did)
          (cl-letf (((symbol-function 'neomoon-phone-screenshot) (lambda () (interactive) (setq did t))))
            (neomoon-phone-compose--attach t)
            (should (string-match-p "Screenshot +File +×.*Send" (bar)))
            (funcall (lookup-key (get-text-property 2 'keymap (neomoon-phone-compose-bar)) [header-line mouse-1]))
            (should did)
            (should-not neomoon-phone-compose--attaching)))))))

(ert-deftest neomoon-phone-the-box-is-as-tall-as-its-text ()
  (save-window-excursion
    (delete-other-windows)
    (let ((buf (generate-new-buffer " box")) (neomoon-phone-touch-sheet-height 0.4))
      (unwind-protect
          (let ((w (split-window nil -5)))
            (set-window-buffer w buf)
            (cl-letf (((symbol-function 'neomoon-region-window) (lambda (r) (and (eq r 'foot) w))))
              (neomoon-phone-touch--fit) (should (= (window-body-height w) 1))
              (with-current-buffer buf (insert "a\nb\nc"))
              (neomoon-phone-touch--fit) (should (= (window-body-height w) 3))
              (with-current-buffer buf (insert (make-string 200 ?\n)))
              (neomoon-phone-touch--fit)
              (should (= (window-body-height w) (round (* 0.4 (frame-height)))))))
        (kill-buffer buf)))))

;;;; Settings: what the user kept (12-26)

(ert-deftest neomoon-phone-settings-has-no-junk ()
  (let ((neomoon-settings-heads (copy-alist neomoon-settings-heads))
        (neomoon-settings-list t) (window-size-change-functions nil))
    (cl-letf (((symbol-function 'face-spec-set) #'ignore) ((symbol-function 'neomoon-theme-ground) #'ignore)
              (neomoon-phone-look '((neomoon-settings-list . nil))))
      (neomoon-phone-look-apply)
      (neomoon-phone-look-apply))
    (should-not neomoon-settings-list)
    (dolist (gone '("apps" "speed" "forwards")) (should-not (assoc gone neomoon-settings-heads)))
    (dolist (kept '("update" "tree" "path")) (should (assoc kept neomoon-settings-heads)))))

;;;; Echo: the minibuffer's row

(ert-deftest neomoon-phone-the-empty-row-stays-folded ()
  (let ((resize-mini-windows 'grow-only) (said nil))
    (cl-letf (((symbol-function 'current-message) (lambda () said)))
      (neomoon-phone-echo--fold)
      (should-not resize-mini-windows)
      ;; a message opens it, and is still shown by Emacs
      (should-not (neomoon-phone-echo--unfold "hi"))
      (setq said "hi")
      (neomoon-phone-echo--fold)
      (should (eq resize-mini-windows 'grow-only)))))

;;;; Touch: swipes across the catch-up reader

(defun neomoon-phone-touch-test--posn (x y)
  "A position in the selected window at pixel X, Y."
  (list (selected-window) 1 (cons x y) 0 nil 1 (cons 0 0) nil (cons 0 0) (cons 1 1)))

(defmacro neomoon-phone-touch-test--with (catchup &rest body)
  "Run BODY on a 400 px wide main window, the reader open when CATCHUP.
`swiped' holds the directions stepped, newest first."
  (declare (indent 1))
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (neomoon-phone-touch--finger nil) swiped)
     (when ,catchup (neomoon-state-load "ui/catchup" '((index . 0))))
     (cl-letf (((symbol-function 'neomoon-region-window) (lambda (r) (and (eq r 'main) (selected-window))))
               ((symbol-function 'window-pixel-width) (lambda (&rest _) 400))
               ((symbol-function 'neomoon-defer) (lambda (fn &rest _) (funcall fn)))
               ((symbol-function 'neomoon-transcript-catchup-swipe) (lambda (d) (push d swiped))))
       ,@body)))

(defun neomoon-phone-touch-test--swipe (x0 y0 x1 y1 &optional canceled)
  "A finger from X0, Y0 to X1, Y1, lifted (or CANCELED)."
  (neomoon-phone-touch--watch `(touchscreen-begin (7 . ,(neomoon-phone-touch-test--posn x0 y0))))
  (neomoon-phone-touch--watch `(touchscreen-end (7 . ,(neomoon-phone-touch-test--posn x1 y1)) ,canceled)))

(ert-deftest neomoon-phone-touch-direction ()
  (should (eq (neomoon-phone-touch--direction -150 10 400) 'left))
  (should (eq (neomoon-phone-touch--direction 150 -10 400) 'right))
  (should-not (neomoon-phone-touch--direction 50 0 400))
  (should-not (neomoon-phone-touch--direction 150 100 400)))

(ert-deftest neomoon-phone-touch-swipe-steps-the-reader ()
  (neomoon-phone-touch-test--with t
    (neomoon-phone-touch-test--swipe 300 100 100 110)
    (neomoon-phone-touch-test--swipe 50 100 300 90)
    (neomoon-phone-touch-test--swipe 50 100 60 300)
    (should (equal swiped '(right left)))
    (should-not neomoon-phone-touch--finger)))

(ert-deftest neomoon-phone-touch-no-swipe-without-the-reader ()
  (neomoon-phone-touch-test--with nil
    (neomoon-phone-touch-test--swipe 300 100 100 100)
    (should-not swiped)))

(ert-deftest neomoon-phone-touch-canceled-or-two-fingers ()
  (neomoon-phone-touch-test--with t
    (neomoon-phone-touch-test--swipe 300 100 100 100 t)
    (neomoon-phone-touch--watch `(touchscreen-begin (7 . ,(neomoon-phone-touch-test--posn 300 100))))
    (neomoon-phone-touch--watch '(touchscreen-update ((7) (8))))
    (neomoon-phone-touch--watch `(touchscreen-end (7 . ,(neomoon-phone-touch-test--posn 100 100))))
    (should-not swiped)))


;;;; Intent: notification taps open their target

(ert-deftest neomoon-phone-intent-parse-row-and-region ()
  (should (equal (neomoon-phone-intent-parse "neomoon://open?role=manager&id=a%201")
                 '((role . "manager") (id . "a 1"))))
  (should (equal (neomoon-phone-intent-parse "neomoon://open?region=main") '((region . "main"))))
  (should (equal (neomoon-phone-intent-parse "/data/neomoon:/open?region=main") '((region . "main"))))
  (should-not (neomoon-phone-intent-parse "neomoon://pair?gw=x"))
  (should-not (neomoon-phone-intent-parse "/tmp/file")))

(ert-deftest neomoon-phone-intent-parse-device-link ()
  (should (equal (neomoon-phone-intent-parse "neomoon://d/graphs") '((device . "graphs"))))
  (should (equal (neomoon-phone-intent-parse "/data/neomoon:/d/my_svc-2/") '((device . "my_svc-2"))))
  (dolist (bad '("neomoon://d/" "neomoon://d/Graphs" "neomoon://d/a/b" "neomoon://d/a?x=1"))
    (should-not (neomoon-phone-intent-parse bad))))

(ert-deftest neomoon-phone-intent-open-device-link-opens-the-forward ()
  (let (opened)
    (cl-letf (((symbol-function 'neomoon-remote-device-link-open) (lambda (url &rest _) (push url opened))))
      (should (neomoon-phone-intent-open '((device . "graphs"))))
      (should (equal opened '("neomoon://d/graphs"))))))

(ert-deftest neomoon-phone-intent-open-row-focuses-and-shows-main ()
  (let (calls (neomoon-roles '("manager")))
    (cl-letf (((symbol-function 'neomoon-focus-set) (lambda (&rest a) (push (cons 'focus a) calls)))
              ((symbol-function 'neomoon-region-show) (lambda (r) (push (list 'show r) calls) t)))
      (should (neomoon-phone-intent-open '((role . "manager") (id . "t1"))))
      (should (equal (nreverse calls) '((focus "manager" "t1") (show main)))))))

(ert-deftest neomoon-phone-intent-open-refuses-unknown ()
  (let ((neomoon-roles '("manager")))
    (cl-letf (((symbol-function 'neomoon-focus-set) (lambda (&rest _) (error "focused")))
              ((symbol-function 'neomoon-region-leaves) (lambda (&rest _) '(main))))
      (should-not (neomoon-phone-intent-open '((role . "evil"))))
      (should-not (neomoon-phone-intent-open '((region . "nope")))))))

(ert-deftest neomoon-phone-intent-visit-takes-links-only ()
  (let (opened passed)
    (cl-letf (((symbol-function 'neomoon-phone-intent-open) (lambda (tg) (push tg opened) t)))
      (neomoon-phone-intent--visit (lambda (files &rest _) (setq passed files))
                              '(("neomoon://open?region=board") ("/tmp/a")))
      (should (equal opened '(((region . "board")))))
      (should (equal passed '(("/tmp/a")))))))

(ert-deftest neomoon-phone-intent-start-opens-startup-link ()
  (let ((command-line-args '("emacs" "neomoon://open?region=main")) opened)
    (cl-letf (((symbol-function 'neomoon-phone-intent-open) (lambda (tg) (push tg opened))))
      (unwind-protect
          (progn (neomoon-phone-intent-start)
                 (should (equal opened '(((region . "main")))))
                 (should (advice-member-p #'neomoon-phone-intent--visit 'server-visit-files)))
        (advice-remove 'server-visit-files #'neomoon-phone-intent--visit)))))


;;;; Push: the phone sends its push endpoint

(defmacro neomoon-phone-push-test--with (endpoint &rest body)
  "Run BODY with a temporary `user-emacs-directory' whose endpoint is ENDPOINT.
`sent' holds the actions sent, newest first."
  (declare (indent 1))
  `(let* ((user-emacs-directory (file-name-as-directory (make-temp-file "nmpush" t)))
          (neomoon-remote-link-url "https://gw.example/") (neomoon-remote-link-key "k")
          (neomoon-phone-push--sent nil) sent)
     (unwind-protect
         (cl-letf (((symbol-function 'neomoon-remote-link-act) (lambda (a) (push a sent))))
           (when ,endpoint
             (make-directory (file-name-directory (neomoon-phone-push-file)) t)
             (with-temp-file (neomoon-phone-push-file) (insert ,endpoint "\n")))
           ,@body)
       (delete-directory user-emacs-directory t))))

(ert-deftest neomoon-phone-push-sends-endpoint-once ()
  (neomoon-phone-push-test--with "https://ntfy.example/up123"
    (neomoon-phone-push-send)
    (neomoon-phone-push-send)
    (should (= (length sent) 1))
    (should (equal (alist-get 'kind (car sent)) "push"))
    (should (equal (alist-get 'endpoint (alist-get 'args (car sent))) "https://ntfy.example/up123"))))

(ert-deftest neomoon-phone-push-no-file-unregisters ()
  (neomoon-phone-push-test--with nil
    (setq neomoon-phone-push--sent "https://old/")
    (neomoon-phone-push-send)
    (should (equal (alist-get 'endpoint (alist-get 'args (car sent))) ""))))

(ert-deftest neomoon-phone-push-reports-why-there-is-no-endpoint ()
  (neomoon-phone-push-test--with nil
    (let ((neomoon-phone-push--said nil)
          (text (lambda () (alist-get 'text (alist-get 'args (car sent))))))
      (neomoon-phone-push-report)
      (should (string-match-p "no distributor app was found" (funcall text)))
      (make-directory (expand-file-name "nm-remote" user-emacs-directory))
      (with-temp-file (expand-file-name "nm-remote/push-state" user-emacs-directory)
        (insert "the distributor refused: NETWORK"))
      (neomoon-phone-push-report)
      (neomoon-phone-push-report)
      (should (= (length sent) 2))
      (should (string-match-p "refused: NETWORK" (funcall text))))))

(ert-deftest neomoon-phone-push-reports-nothing-with-an-endpoint ()
  (neomoon-phone-push-test--with "https://ntfy.example/up"
    (let ((neomoon-phone-push--said nil))
      (neomoon-phone-push-report)
      (should-not sent))))

(ert-deftest neomoon-phone-push-reports-hidden-notifications ()
  (neomoon-phone-push-test--with "https://ntfy.example/up"
    (let ((neomoon-phone-push--said nil))
      (with-temp-file (expand-file-name "nm-remote/push-state" user-emacs-directory)
        (insert "registered"))
      (neomoon-phone-push-report)
      (should-not sent)
      (with-temp-file (expand-file-name "nm-remote/push-state" user-emacs-directory)
        (insert "registered; notifications are off"))
      (neomoon-phone-push-report)
      (should (equal (alist-get 'text (alist-get 'args (car sent)))
                     "neomoon-phone push: registered; notifications are off")))))

(ert-deftest neomoon-phone-push-waits-for-a-key ()
  (neomoon-phone-push-test--with "https://ntfy.example/up"
    (let ((neomoon-remote-link-key nil))
      (neomoon-phone-push-send)
      (should-not sent)
      (neomoon-phone-push--key-set 'neomoon-remote-link-key "new" 'set nil)
      (should (= (length sent) 1)))))

;;;; Attach

(defun neomoon-phone-attach-test--dir (&rest specs)
  "A temp directory holding the files of SPECS, (NAME . SECONDS-AGO)."
  (let ((dir (make-temp-file "shots-test" t)))
    (pcase-dolist (`(,name . ,ago) specs)
      (let ((f (expand-file-name name dir)))
        (write-region "x" nil f)
        (set-file-times f (time-subtract (current-time) ago))))
    dir))

(ert-deftest neomoon-phone-screenshot-newest-picks-the-newest-image ()
  (let ((a (neomoon-phone-attach-test--dir '("old.png" . 500) '("new.jpg" . 5) '("notes.txt" . 1)))
        (b (neomoon-phone-attach-test--dir '("mid.png" . 60))))
    (should (equal (file-name-nondirectory (neomoon-phone-screenshot-newest (list a b))) "new.jpg"))
    (should (equal (file-name-nondirectory (neomoon-phone-screenshot-newest (list b "/nonexistent"))) "mid.png"))))

(ert-deftest neomoon-phone-screenshot-newest-says-none-and-unreadable ()
  (should-not (neomoon-phone-screenshot-newest (list (neomoon-phone-attach-test--dir '("n.txt" . 1)))))
  (should (eq (neomoon-phone-screenshot-newest '("/nonexistent")) 'unreadable)))

(ert-deftest neomoon-phone-screenshot-errors-name-the-reason ()
  (let ((neomoon-phone-screenshot-dirs '("/nonexistent")))
    (should (string-match-p "storage access" (cadr (should-error (neomoon-phone-screenshot) :type 'user-error)))))
  (let ((neomoon-phone-screenshot-dirs (list (neomoon-phone-attach-test--dir))))
    (should (string-match-p "No screenshot found" (cadr (should-error (neomoon-phone-screenshot) :type 'user-error))))))

(ert-deftest neomoon-phone-attach-links-the-upload-in-the-compose-box ()
  (let ((file (make-temp-file "att-test" nil ".png" "x")) (buf (generate-new-buffer " compose")) uploaded)
    (cl-letf (((symbol-function 'neomoon-talk-compose-open) (lambda (_) buf))
              ((symbol-function 'neomoon-focus-role) (lambda () "manager"))
              ((symbol-function 'neomoon-remote-upload)
               (lambda (f cb) (setq uploaded f) (funcall cb '(t . "/up/1-a.png")))))
      (with-current-buffer buf (insert "see"))
      (neomoon-phone-attach file)
      (should (equal uploaded file))
      (should (equal (with-current-buffer buf (buffer-string))
                     (format "see [%s](/up/1-a.png) " (file-name-nondirectory file)))))
    (kill-buffer buf)))

(ert-deftest neomoon-phone-attach-failure-leaves-the-box-alone ()
  (let ((file (make-temp-file "att-test" nil ".png" "x")) (buf (generate-new-buffer " compose")))
    (cl-letf (((symbol-function 'neomoon-talk-compose-open) (lambda (_) buf))
              ((symbol-function 'neomoon-remote-upload) (lambda (_f cb) (funcall cb '(nil . "too big")))))
      (neomoon-phone-attach file "manager")
      (should (equal (with-current-buffer buf (buffer-string)) "")))
    (kill-buffer buf)))

(ert-deftest neomoon-phone-intent-visit-attaches-the-rest-in-a-remote-client ()
  (let ((neomoon-remote-link-url "https://gw") attached passed)
    (cl-letf (((symbol-function 'neomoon-phone-attach) (lambda (f &rest _) (push f attached))))
      (neomoon-phone-intent--visit (lambda (files &rest _) (setq passed files)) '(("/tmp/a.png") ("/tmp/b.png")))
      (should (equal attached '("/tmp/b.png" "/tmp/a.png")))
      (should-not passed))))

(ert-deftest neomoon-phone-intent-parse-share-takes-a-spool-number-only ()
  (should (equal (neomoon-phone-intent-parse "neomoon://share?dir=1797") '((share . "1797"))))
  (should (equal (neomoon-phone-intent-parse "/data/files/neomoon:/share?dir=12") '((share . "12"))))
  (should-not (neomoon-phone-intent-parse "neomoon://share?dir=../.ssh"))
  (should-not (neomoon-phone-intent-parse "neomoon://share")))

(defmacro neomoon-phone-share-test--with (&rest body)
  "Run BODY with a spool 5 of a text and two files, a stale one, and stubs.
`said' holds what was sent, `pinned' what the main region shows."
  (declare (indent 0))
  `(let* ((home (make-temp-file "share-home" t)) (process-environment (cons (concat "HOME=" home) process-environment))
          (neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
          (neomoon-roles '("manager" "mechanic")) (dir (neomoon-phone-share-dir "5")) (stale (neomoon-phone-share-dir "1")) said pinned)
     (make-directory dir t) (make-directory stale t)
     (set-file-times stale (time-subtract nil 100000))
     (write-region "a link https://x\nmore" nil (expand-file-name "text" dir))
     (write-region "x" nil (expand-file-name "shared-1-shot.png" dir))
     (write-region "y" nil (expand-file-name "shared-2-notes.pdf" dir))
     (cl-letf (((symbol-function 'neomoon-region-pin) (lambda (_ view &rest _) (setq pinned view)))
               ((symbol-function 'neomoon-region-show) #'always)
               ((symbol-function 'neomoon-focus-set) #'ignore)
               ((symbol-function 'neomoon-op-say) (lambda (role text &rest _) (push (cons role text) said)))
               ((symbol-function 'neomoon-remote-upload)
                (lambda (f cb) (funcall cb (cons t (concat "/up/" (file-name-nondirectory f)))))))
       (unwind-protect (progn ,@body) (delete-directory home t)))))

(ert-deftest neomoon-phone-share-asks-who-then-uploads-and-tells-them ()
  (neomoon-phone-share-test--with
    (should (neomoon-phone-intent-open '((share . "5"))))
    (should (eq pinned 'share))
    (should-not (or said (file-exists-p stale)))
    (let ((nodes (neomoon-phone-share--nodes nil)))
      (should (equal (mapcar #'car nodes) '("what" "to:manager" "to:mechanic" "mine" "cancel")))
      (let ((page (mapconcat (lambda (n) (neomoon-phone-share--draw (cdr n) nil)) nodes "")))
        (should (string-match-p "shot\\.png\n +notes\\.pdf\n +a link https://x more" page)))
      (with-temp-buffer
        (insert (neomoon-phone-share--draw (cdr (assoc "to:mechanic" nodes)) nil))
        (goto-char 2) (neomoon-widget-press)))
    ;; one message; the other app's text is quoted, not said as the user's own
    (should (equal said '(("mechanic" . "I'm sharing these files with you:
- [shot.png](/up/shared-1-shot.png)
- [notes.pdf](/up/shared-2-notes.pdf)

Shared with it, from another app:
> a link https://x
> more"))))
    (should-not (or pinned (neomoon-get "ui/share")))))

(ert-deftest neomoon-phone-share-that-fails-sends-nothing-and-asks-again ()
  (neomoon-phone-share-test--with
    (cl-letf (((symbol-function 'neomoon-remote-upload) (lambda (_f cb) (funcall cb '(nil . "too big")))))
      (neomoon-phone-share "5")
      (neomoon-phone-share-to "5" "manager"))
    (should-not said)
    (should (eq pinned 'share))
    (should (string-match-p "shot.png was not uploaded: too big" (alist-get 'say (neomoon-get "ui/share"))))))

(ert-deftest neomoon-phone-share-into-my-message-puts-text-in-and-attaches ()
  (neomoon-phone-share-test--with
    (let ((buf (generate-new-buffer " compose")) attached)
      (cl-letf (((symbol-function 'neomoon-talk-compose-open) (lambda (_) buf))
                ((symbol-function 'neomoon-focus-role) (lambda () "manager"))
                ((symbol-function 'neomoon-phone-attach) (lambda (f r) (push (list (file-name-nondirectory f) r) attached))))
        (neomoon-phone-share "5")
        (neomoon-phone-share-mine "5")
        (should (equal (with-current-buffer buf (buffer-string)) "a link https://x\nmore"))
        (should (equal attached '(("shared-2-notes.pdf" "manager") ("shared-1-shot.png" "manager"))))
        (should-not (or said pinned))
        (should (file-exists-p dir)))
      (kill-buffer buf))))

(ert-deftest neomoon-phone-fonts-binary-survives-the-reply-and-installs-once ()
  (let* ((font (unibyte-string 0 1 13 10 255 192 128 13 13 10 239 187 191 65))
         (framed (concat (format "%s a.ttf %d\n" (secure-hash 'sha256 font) (length font)) font "\n"))
         ;; what the reply carries: the body decoded as the transport does, encoded back
         (body (encode-coding-string (decode-coding-string framed 'utf-8-unix) 'utf-8-unix))
         (dir (make-temp-file "fonts-test" t))
         (frames (neomoon-phone-fonts-frames body)))
    (should (equal frames (list (cons "a.ttf" font))))
    (should (equal (neomoon-phone-fonts-install frames dir) '("a.ttf")))
    (should (equal (with-temp-buffer (set-buffer-multibyte nil)
                                     (insert-file-contents-literally (expand-file-name "a.ttf" dir))
                                     (buffer-string))
                   font))
    (should-not (neomoon-phone-fonts-install frames dir))
    (should-error (neomoon-phone-fonts-frames (concat (make-string 64 ?0) " b.ttf 1\nx\n")))))

(ert-deftest neomoon-phone-fonts-offer-a-restart-once-new-ones-are-written ()
  "New fonts put a button on the strip that restarts; fonts already there put none."
  (let* ((home (make-temp-file "fonts-home" t))
         (process-environment (cons (concat "HOME=" home) process-environment))
         (framed (format "%s a.ttf 2\nab\n" (secure-hash 'sha256 "ab")))
         (neomoon-remote-link-request-function (lambda (_method _path _body _secs then) (funcall then (list 200 framed))))
         (restarts 0)
         (neomoon-remote-update-restart-function (lambda () (cl-incf restarts)))
         (global-mode-string nil) (neomoon-state-flush-hook nil) (neomoon-region-strip-functions nil))
    (unwind-protect
        (cl-letf (((symbol-function 'neomoon-phone-fonts-apply) #'ignore)
                  ((symbol-function 'neomoon-defer) (lambda (fn &rest _) (funcall fn))))
          (neomoon-phone-fonts)
          (should (file-exists-p (expand-file-name "fonts/a.ttf" home)))
          (let ((strip (mapconcat #'funcall neomoon-region-strip-functions "")))
            (should (string-match-p "Restart for fonts" strip))
            (should (= restarts 0))
            (funcall (lookup-key (get-text-property 0 'keymap strip) [mode-line mouse-1]))
            (should (= restarts 1)))
          (setq neomoon-region-strip-functions nil)
          (neomoon-phone-fonts)
          (should-not neomoon-region-strip-functions))
      (delete-directory home t))))

(ert-deftest neomoon-phone-wrap-wraps-at-words-without-a-backslash ()
  (let ((standard-display-table nil) (dw (default-value 'word-wrap)))
    (unwind-protect
        (progn (neomoon-phone-wrap-apply)
               (should (default-value 'word-wrap))
               (should (eq (display-table-slot standard-display-table 'wrap) ?\s)))
      (setq-default word-wrap dw))))

(ert-deftest neomoon-phone-bottom-shows-only-away-from-the-middle ()
  "The strip is drawn in the compose box's mode line: another buffer is current."
  (let ((neomoon-region-shape 'narrow) (transcript (generate-new-buffer " transcript")) went)
    (unwind-protect
        (save-window-excursion
          (with-current-buffer transcript (setq-local neomoon-view--def (neomoon-view--def-make :name 'transcript)))
          (set-window-buffer (selected-window) transcript)
          (with-temp-buffer
            (cl-letf (((symbol-function 'neomoon-transcript--middle) (lambda () 1))
                      ((symbol-function 'neomoon-transcript-middle) (lambda () (setq went (current-buffer)))))
              (cl-letf (((symbol-function 'pos-visible-in-window-p) (lambda (pos &rest _) (cl-check-type pos integer-or-marker) t)))
                (should-not (neomoon-phone-bottom-strip)))
              (cl-letf (((symbol-function 'pos-visible-in-window-p) (lambda (pos &rest _) (cl-check-type pos integer-or-marker) nil)))
                (let ((strip (neomoon-phone-bottom-strip)))
                  (funcall (lookup-key (get-text-property (text-property-not-all 0 (length strip) 'keymap nil strip) 'keymap strip) [mode-line mouse-1]))
                  (should (eq went transcript)))
                (let ((neomoon-region-shape 'wide)) (should-not (neomoon-phone-bottom-strip)))))))
      (kill-buffer transcript))))

(ert-deftest neomoon-phone-bottom-goes-to-the-first-unread-reply ()
  "With unread replies the strip's button counts them and scrolls to the first; ✓ marks all read."
  (let ((neomoon-region-shape 'narrow) (transcript (generate-new-buffer " transcript")) went marked)
    (unwind-protect
        (save-window-excursion
          (with-current-buffer transcript
            (setq-local neomoon-view--def (neomoon-view--def-make :name 'transcript) neomoon-view-arg "manager"))
          (set-window-buffer (selected-window) transcript)
          (with-temp-buffer
            (cl-letf (((symbol-function 'neomoon-view-cell) (lambda (_) '(unread (x 1 ("r1" "r2")))))
                      ((symbol-function 'neomoon-phone--unread-go) (lambda (_w id) (setq went id)))
                      ((symbol-function 'neomoon-transcript--catchup-mark) (lambda (&rest a) (setq marked a)))
                      ((symbol-function 'pos-visible-in-window-p) (lambda (&rest _) t)))
              (let ((strip (neomoon-phone-bottom-strip)))
                (cl-flet ((tap (glyph) (funcall (lookup-key (get-text-property (string-search glyph strip) 'keymap strip)
                                                            [mode-line mouse-1]))))
                  (should (string-match-p "✓ .*2 unread" strip))
                  (tap "▲")
                  (should (equal went "r1"))
                  (tap "✓")
                  (should (equal marked '("manager"))))))))
      (kill-buffer transcript))))

;;;; Loading changes nothing

(ert-deftest neomoon-phone-load-is-inert-until-the-look-is-applied ()
  "On a laptop the file is loaded and the shared state stays the desktop's (640)."
  (should-not (eq system-type 'android))
  (should neomoon-preset-tab-bar)
  (should (eq neomoon-talk-compose-bar-function #'ignore))
  (should (< neomoon-region-narrow-cols 1000))
  (should-not (memq #'neomoon-phone-touch--unscroll pre-redisplay-functions))
  (should-not (memq #'neomoon-phone-look-apply neomoon-setup-hook))
  (let ((neomoon-preset-tab-bar t) (neomoon-talk-compose-bar-function #'ignore) (neomoon-region-narrow-cols 70)
        (neomoon-region-tab-height 1.0) (neomoon-talk-compose-tuck t)
        (neomoon-theme-oled nil) (truncate-partial-width-windows t) (pre-redisplay-functions nil)
        (after-focus-change-function after-focus-change-function))
    (unwind-protect
        (cl-letf (((symbol-function 'neomoon-theme-ground) #'ignore))
          (neomoon-phone-look-apply)
          (should-not neomoon-preset-tab-bar)
          (should neomoon-theme-oled)
          (should (eq neomoon-talk-compose-bar-function 'neomoon-phone-compose-bar))
          (should (= neomoon-region-narrow-cols most-positive-fixnum))
          ;; the bottom tabs are as large as the message box's buttons
          (let ((tabs (neomoon-region--tabs '(main settings))))
            (should (member `(:height ,neomoon-phone-tap-height) (get-text-property 1 'face tabs)))))
      (face-spec-set 'neomoon-button nil 'face-override-spec))))

;;; neomoon-phone-test.el ends here
