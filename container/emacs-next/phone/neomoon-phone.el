;;; neomoon-phone.el --- The phone's own: touch, notification links and the push endpoint -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; What a remote client adds on Android (neomoon-remote.el names this feature
;; in `neomoon-apps' there).  Every remote device loads the file (the bundle has
;; it), so loading changes nothing: the ten apps, one `neomoon-app' form each,
;; are wired only where `neomoon-remote--apps' lists this feature (Android).  Terms: see neomoon.el.


;;;; Structure:

;; look     what the phone sets in the shared code, at the setup hook (start and
;;          every reload): OLED ground, catch-up reader, no live update, the
;;          narrow shape always, no tab bar, the compose bar's Send, Stop and
;;          Clear, the focus link, evil's insert state in the box, the pinch's
;;          unscroll, a finger's button height, wrapped narrow windows
;; touch    the foot region, the compose box, is a bottom sheet: its shape's few
;;          lines while another window is selected, tall while it is, with the
;;          on-screen keyboard up only then; a swipe across the catch-up reader
;;          steps it.  The one signal is `window-selection-change-functions',
;;          so there is no timer (P9)
;; echo     the minibuffer's row is folded away while it is empty; Settings opens
;;          the messages and runs a command by name
;; intent   the APK's push receiver posts a notification while Emacs is closed;
;;          a tap opens the app with the link neomoon://open?QUERY, which names
;;          a region (region=main) or a board row (role=manager&id=ID).  A tap
;;          that starts Emacs is acted on at `neomoon-start-hook'
;; attach   a file goes to the gateway (`neomoon-remote-upload') and the
;;          compose box of the focused role gets a link to it: the command
;;          attach (A), the newest screenshot (I), "Open with" from another
;;          app, or its Share sheet: the APK spools the shared text and images
;;          and opens neomoon://share?dir=ID, whose text goes in the box as
;;          written and whose images are attached.  Android Emacs cannot capture its own frame (x-export-frames
;;          is cairo only), so a screenshot is the system's, from its folder
;; push     the UnifiedPush endpoint the APK writes to nm-remote/push-endpoint
;;          under `user-emacs-directory' goes to the gateway as the /act kind
;;          push: at start, when the device gets its key, and when the file
;;          changes (watched by `file-notify', no timer)
;; crash    Android's log of this app's crashes goes to the gateway at the next start
;; fonts    the desktop's mono face and the symbol fallbacks in ~/fonts; new ones put
;;          a button on the strip that restarts the app, which is what draws them
;; bottom   a transcript window away from its middle shows a tappable "▼" in the
;;          strip that goes back to it
;; wrap     with no fringe a continued line's mark is a `\' in the text: every
;;          buffer wraps at words and the mark is a blank


;;;; Configuration:

;; `neomoon-phone-touch-sheet-height' (0.45): the fraction of the frame the
;; compose sheet takes while it is selected.  `neomoon-phone-screenshot-dirs':
;; where the system keeps its screenshots, newest image wins.


;;;; Usage:

;; Nothing to call: the apps start with `neomoon-start'.  `neomoon-phone-intent-parse'
;; and `-open' take a notification link; `neomoon-phone-push-send' sends the
;; endpoint now.

;;; Code:

(require 'face-remap)
(require 'filenotify)
(require 'seq)
(require 'url-util)
(require 'neomoon)
(require 'neomoon-core)
(require 'neomoon-frame)
(require 'neomoon-board)
(require 'neomoon-transcript)
(require 'neomoon-talk)
(require 'neomoon-preset)
(require 'neomoon-remote)
(require 'neomoon-voice)


;;;; Customization

(defgroup neomoon-phone nil
  "The phone's touch, notification links and push endpoint."
  :group 'neomoon
  :prefix "neomoon-phone-")

(defconst neomoon-phone-touch-sheet-height 0.45
  "The most of the frame the message box takes; it is as tall as its text.")

(defconst neomoon-phone-screenshot-dirs
  '("/sdcard/Pictures/Screenshots" "/sdcard/DCIM/Screenshots")
  "Where Android keeps screenshots; the newest image of these is attached.")


;;;; What the phone sets in the shared code

;; Loading this file changes nothing: the apps below are wired on Android only, and what the phone
;; sets in the shared code is done by `neomoon-phone-look-apply', the setup hook (the start and every
;; reload), so an Update that adds a line here takes effect at once.
(defconst neomoon-phone-button-height 1.2 "Every button on the phone, to the text.")
(defconst neomoon-phone-tap-height 1.3 "The message box's buttons and the bottom tabs, to the other buttons.")

(defconst neomoon-phone-look
  `((neomoon-theme-oled . t) (neomoon-transcript-catchup . t) (neomoon-remote-update-live . nil)
    (neomoon-region-narrow-cols . ,most-positive-fixnum) (neomoon-region-wide-cols . ,most-positive-fixnum)
    (neomoon-preset-tab-bar . nil) (neomoon-settings-list . nil) (neomoon-talk-compose-tuck . nil) (neomoon-region-tab-height . ,neomoon-phone-tap-height) (neomoon-talk-compose-bar-function . neomoon-phone-compose-bar))
  "The shared variables the phone sets.
A value the user's settings keep is left alone.")

(declare-function neomoon-remote-forward-open "neomoon-remote" (name))

(defun neomoon-phone-forwards-head ()
  "The settings page's button for each service this phone may open; nil when none."
  (when-let* ((all (neomoon-get "ui/forwards")))
    (concat (mapconcat (lambda (f)
                         (neomoon-widget-button (capitalize (car f)) 'secondary (lambda () (neomoon-remote-forward-open (car f)))))
                       all "  ")
            "  " (neomoon-widget-button "Test page" 'secondary #'neomoon-phone-door-test))))

(defvar nm-apk-version-code)
(defvar nm-apk-iroh)
(declare-function neomoon-remote-update--apk-head "neomoon-remote" ())

(defun neomoon-phone-apk-head ()
  "The app that runs, its iroh client's source, and the update's line."
  (when (bound-and-true-p nm-apk-version-code)
    (concat (format "App %s" nm-apk-version-code)
            (and (bound-and-true-p nm-apk-iroh) (format ", iroh %s" nm-apk-iroh)) ; not in an older APK
            (neomoon-remote-update--apk-head))))

;; A test, out again once #357 is solved: pages without a key and without anything of ours, which say
;; what this phone's browser does with a cookie and with a long name below localhost.
(defvar neomoon-phone-door-test--server nil "The listening process of the test page.")

(defun neomoon-phone-door-test--reply (head port)
  "The answer of the test page on PORT to the request HEAD."
  (let ((page (lambda (text)
                (format "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: %d\r\n\r\n%s"
                        (string-bytes text) text)))
        (top "<!doctype html><meta name=viewport content='width=device-width'><body style='font:20px sans-serif'>"))
    (cond ((string-prefix-p "GET /name " head)
           (funcall page (concat top "<p>3. Long address: <b>works</b>.")))
          ((string-prefix-p "GET /two " head)
           (funcall page
                    (format "%s<p>1. Page without a key: <b>works</b>.<p>2. Cookie: <b>%s</b>.<p><a href='http://%s.board.localhost:%d/name'>Tap here for 3</a>"
                            top (if (string-match-p "^cookie:.*door_test=1" head) "came back" "did NOT come back")
                            (make-string 32 ?a) port)))
          ((string-prefix-p "GET / " head)
           "HTTP/1.1 302 Found\r\nLocation: /two\r\nSet-Cookie: door_test=1; HttpOnly; SameSite=Lax; Path=/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
          (t "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"))))

(defun neomoon-phone-door-test ()
  "Open the test page in the browser."
  (interactive)
  (unless (process-live-p neomoon-phone-door-test--server)
    (setq neomoon-phone-door-test--server
          (make-network-process
           :name "neomoon-door-test" :server t :host "127.0.0.1" :service t :family 'ipv4 :noquery t :coding 'binary
           :filter (lambda (proc text)
                     (let ((head (concat (process-get proc 'head) text)) (case-fold-search t))
                       (process-put proc 'head head)
                       (when (string-search "\r\n\r\n" head)
                         (process-send-string
                          proc (neomoon-phone-door-test--reply
                                head (process-contact neomoon-phone-door-test--server :service)))
                         (delete-process proc)))))))
  (browse-url (format "http://board.localhost:%d/" (process-contact neomoon-phone-door-test--server :service))))

(defun neomoon-phone-look-apply ()
  "What the phone sets in the shared code, each safe to repeat."
  (pcase-dolist (`(,var . ,value) neomoon-phone-look)
    (unless (assq var (neomoon-get "ui/settings")) (set-default var value)))
  (dolist (head '("apps" "speed"))      ; junk on the phone's settings page (the user, 12-26)
    (setf (alist-get head neomoon-settings-heads nil 'remove #'equal) nil))
  (setf (alist-get "forwards" neomoon-settings-heads nil nil #'equal) #'neomoon-phone-forwards-head)
  (setf (alist-get "apk" neomoon-settings-heads nil nil #'equal) #'neomoon-phone-apk-head)
  (neomoon-theme-ground)                 ; the black ground, over the theme already enabled
  (add-function :after after-focus-change-function #'neomoon-remote-link--focus) ; no D-Bus here
  (with-eval-after-load 'evil (with-no-warnings (evil-set-initial-state 'neomoon-talk-compose-mode 'insert))) ; the keyboard types past normal (12-13)
  (advice-remove 'touch-screen-pinch #'neomoon-phone-touch--unscroll)   ; 12-14's first try
  (add-hook 'pre-redisplay-functions #'neomoon-phone-touch--unscroll)
  (add-hook 'neomoon-talk-compose-mode-hook #'neomoon-phone-compose-setup)
  (dolist (b (buffer-list)) (with-current-buffer b (when (derived-mode-p 'neomoon-talk-compose-mode) (neomoon-phone-compose-setup))))
  (face-spec-set 'neomoon-button `((t :height ,neomoon-phone-button-height)) 'face-override-spec) ; a finger's height, over any theme
  (setq truncate-partial-width-windows nil))   ; a pinch's zoom took a window under 50 columns: cut lines

(neomoon-app phone-look :points ((neomoon-setup-hook . neomoon-phone-look-apply)))

;; The message box (the user, 12-25): as tall as its text, on the tint of the desktop's, Send alone
;; at the right under the thumb, what loses something at the left.

(defvar-local neomoon-phone-compose--tint nil "The tint's face remapping, taken off before the next.")
(defvar-local neomoon-phone-compose--attaching nil "Non-nil while the bar offers what to attach.")

(defun neomoon-phone-compose-setup ()
  "Tint this message box and have it follow its text; safe to repeat."
  (when neomoon-phone-compose--tint (face-remap-remove-relative neomoon-phone-compose--tint))
  (setq neomoon-phone-compose--tint
        (face-remap-add-relative 'default :background (plist-get (neomoon-transcript-tint-of 'compose) :background)))
  (add-hook 'after-change-functions #'neomoon-phone-touch--refit nil t))

(defun neomoon-phone-compose--attach (on)
  "Offer what to attach in the bar when ON, else the box's own buttons."
  (setq neomoon-phone-compose--attaching on)
  (force-mode-line-update))

(defun neomoon-phone-compose-bar ()
  "The box's header: attach, Stop and Clear at the left, who it is to, Talk, Send.
Stop is there while the role works, Clear while there is text.  The + offers
a file or the newest screenshot instead, and is Quiet while a reply is read.
Where Talk and Send do not both fit, an empty box has Talk.  While the user
talks the bar is `neomoon-voice-bar'."
  (let ((buf (current-buffer)) (role neomoon-talk--compose-role) (scale (* neomoon-phone-button-height neomoon-phone-tap-height)))
    (cl-flet* ((look (kind) `(,(alist-get kind neomoon-widget--faces) (:height ,neomoon-phone-tap-height)))
               (tap (label kind fn)
                 (concat " " (neomoon-region-tap (concat " " label " ") (lambda () (with-current-buffer buf (funcall fn))) (look kind))))
               (pick (fn) (lambda () (neomoon-phone-compose--attach nil) (call-interactively fn)))
               (wide (s) (ceiling (* scale (string-width s)))))
      (or (neomoon-voice-bar (look 'primary) (floor (window-width) scale))
          (let* ((left (if neomoon-phone-compose--attaching
                           (concat (tap "Screenshot" 'primary (pick #'neomoon-phone-screenshot)) (tap "File" 'primary (pick #'neomoon-phone-attach))
                                   (tap "×" 'secondary (lambda () (neomoon-phone-compose--attach nil))))
                         (concat (if (neomoon-voice-reading-p) (tap "Quiet" 'danger #'neomoon-voice-quiet)
                                   (tap "+" 'secondary (lambda () (neomoon-phone-compose--attach t))))
                                 (and role (neomoon-talk-interruptible-p role) (tap "Stop" 'danger #'neomoon-talk-compose-interrupt))
                                 (and (> (buffer-size) 0) (tap "Clear" 'secondary #'neomoon-talk-compose-clear)))))
                 (send (tap " Send " 'primary #'neomoon-talk-compose-send))
                 (talk (and-let* ((button (neomoon-voice-button " Talk " (look 'secondary)))) (concat " " button)))
                 (right (cond ((null talk) send)
                              ((<= (+ (wide left) (wide talk) (wide send)) (window-width)) (concat talk send))
                              ((zerop (buffer-size)) talk)
                              (t send)))
                 (room (- (window-width) (wide left) (wide right) 1)))
            (concat left (and role (> room 3) (truncate-string-to-width (neomoon-talk-compose-target) room nil nil "…"))
                    (propertize " " 'display `(space :align-to (- right ,(wide right)))) right))))))


;;;; Touch

;; `neomoon-talk-compose-tuck' is off here: this sizes the box, selected or not.
(defun neomoon-phone-touch--fit (&optional frame)
  "Make FRAME's message box as tall as its text, at least a line.
At most it is `neomoon-phone-touch-sheet-height' of the frame."
  (with-selected-frame (or frame (selected-frame))
    (when-let* ((sheet (neomoon-region-window 'foot)) ((not (window-minibuffer-p (selected-window)))))
      (let* ((most (max 1 (round (* neomoon-phone-touch-sheet-height (frame-height)))))
             (rows (with-current-buffer (window-buffer sheet) (count-screen-lines (point-min) (point-max) nil sheet)))
             (want (+ (- (window-total-height sheet) (window-body-height sheet)) (max 1 (min most rows)))))
        (unless (= want (window-total-height sheet))
          (ignore-errors (window-resize sheet (- want (window-total-height sheet)) nil t)))))))

(defun neomoon-phone-touch--refit (&rest _)
  "Fit the message box soon, once for many changes."
  (neomoon-defer #'neomoon-phone-touch--fit 0 'neomoon-phone-fit))

(defun neomoon-phone-touch--selected (frame)
  "Fit FRAME's message box; the keyboard is up while it is selected."
  (with-selected-frame frame
    (let ((sel (frame-selected-window frame)) (sheet (neomoon-region-window 'foot)))
      (when (and sheet (not (window-minibuffer-p sel)))
        (neomoon-phone-touch--fit frame)
        (when (fboundp 'frame-toggle-on-screen-keyboard)
          (frame-toggle-on-screen-keyboard frame (not (eq sel sheet))))))))

;;; A swipe across the catch-up reader steps it

(defconst neomoon-phone-touch-swipe-fraction 0.25
  "How far across the window a finger goes to swipe.")

(defvar touch-screen-enable-hscroll)

(defvar neomoon-phone-touch--finger nil
  "The finger being followed: (ID WINDOW X Y), or nil.")

(defun neomoon-phone-touch--direction (dx dy width)
  "`left', `right' or nil for a finger that moved DX, DY in WIDTH pixels."
  (and (>= (abs dx) (* neomoon-phone-touch-swipe-fraction width))
       (>= (abs dx) (* 2 (abs dy)))
       (if (< dx 0) 'left 'right)))

(defun neomoon-phone-touch--watch (event &rest _)
  "Follow the touch EVENT; a swipe on the catch-up reader steps it.
Advice before `touch-screen-handle-touch': it only watches the event."
  (with-demoted-errors "swipe: %S"
    (pcase event
      (`(touchscreen-begin (,id . ,pos))
       (let ((xy (posn-x-y pos)) (win (posn-window pos)))
         (setq neomoon-phone-touch--finger
               (and (null neomoon-phone-touch--finger) (neomoon-get "ui/catchup")
                    (eq win (neomoon-region-window 'main))
                    (list id win (car xy) (cdr xy))))))
      (`(touchscreen-update ,points)
       (when (length> points 1) (setq neomoon-phone-touch--finger nil)))
      (`(touchscreen-end (,id . ,pos) . ,rest)
       (when-let* ((start neomoon-phone-touch--finger) ((eql id (car start))))
         (setq neomoon-phone-touch--finger nil)
         (when-let* (((not (car rest))) (xy (posn-x-y pos))
                     (dir (neomoon-phone-touch--direction
                           (- (car xy) (nth 2 start)) (- (cdr xy) (nth 3 start))
                           (window-pixel-width (nth 1 start)))))
           (neomoon-defer (lambda () (neomoon-transcript-catchup-swipe dir)) nil 'neomoon-phone-swipe))))))
  nil)

(defun neomoon-phone-touch--unscroll (window)
  "Put WINDOW back at column 0 when its lines wrap: nothing is beyond the edge,
yet a pinch hscrolls past `touch-screen-enable-hscroll' (a column of $, 12-14)."
  (dolist (w (if (windowp window) (list window) (window-list nil 'no-mini)))   ; t: every window
    (unless (or (zerop (window-hscroll w)) (buffer-local-value 'truncate-lines (window-buffer w))) (set-window-hscroll w 0))))

(defun neomoon-phone-touch-install ()
  "Keep the compose sheet and the keyboard following the selection.
Watch the touches for swipes.  A sideways swipe is a swipe, never an
hscroll: a scrolled window truncates its lines (a column of $, 12-13)."
  (setq touch-screen-enable-hscroll nil)
  (add-hook 'window-selection-change-functions #'neomoon-phone-touch--selected)
  (add-hook 'window-size-change-functions #'neomoon-phone-touch--refit)   ; the keyboard comes or goes
  (advice-add 'touch-screen-handle-touch :before #'neomoon-phone-touch--watch))

(neomoon-app phone-touch :points ((neomoon-start-hook . neomoon-phone-touch-install)))


;;; The minibuffer's row
;; A thumb at the bottom of the screen kept hitting the empty row, which opens *Messages* (the user,
;; 12-26).  It is gone while it has nothing to say, back for a message or a question, and a tap on it
;; does nothing; Settings has the buttons for what it was good for.

(declare-function resize-mini-window-internal "window.c")

(defun neomoon-phone-echo--fold ()
  "Fold the minibuffer's row to a pixel unless it shows or asks something.
Never while a finger holds Talk, which would move under it.
Emacs would open it to a line at the next redisplay, so it may not resize
the row until `neomoon-phone-echo--unfold'."
  (unless (or neomoon-voice-down (current-message) (active-minibuffer-window))
    (setq resize-mini-windows nil)
    (let* ((mini (minibuffer-window)) (frame (window-frame mini)) (extra (1- (window-pixel-height mini))))
      (when (and (display-graphic-p frame) (> extra 0))
        (window--resize-reset frame)
        (window--resize-this-window (frame-root-window frame) extra nil nil t)
        (set-window-new-pixel mini 1)
        (when (resize-mini-window-internal mini) (window--pixel-to-total frame))))))

(defun neomoon-phone-echo--unfold (&rest _)
  "Let Emacs open the row for what it is about to show; nil, so it shows it.
While a finger holds Talk the row stays as it is: `neomoon-phone-echo--up'."
  (setq resize-mini-windows (and (not neomoon-voice-down) 'grow-only))
  nil)

(defun neomoon-phone-echo--up ()
  "The finger is off Talk: show what came meanwhile, or fold the row."
  (if-let* ((text (current-message))) (let ((message-log-max nil)) (message "%s" text))
    (neomoon-phone-echo--refold)))

(defun neomoon-phone-echo--refold (&rest _)
  "Fold the row soon, once for many messages."
  (neomoon-defer #'neomoon-phone-echo--fold 0 'neomoon-phone-echo))

(defun neomoon-phone-echo-head ()
  "The settings page's buttons for the messages and for a command by name."
  (concat (neomoon-widget-button "Messages" 'secondary (lambda () (pop-to-buffer (messages-buffer)))) "  "
          (neomoon-widget-button "Run a command" 'secondary (lambda () (call-interactively #'execute-extended-command)))))

(defun neomoon-phone-echo-install ()
  "Fold the minibuffer's row while it is empty; safe to repeat."
  (dolist (key '("<mouse-1>" "<down-mouse-1>")) (keymap-set minibuffer-inactive-mode-map key #'ignore))
  (add-hook 'set-message-functions #'neomoon-phone-echo--unfold)
  (add-hook 'minibuffer-setup-hook #'neomoon-phone-echo--unfold)
  (add-hook 'echo-area-clear-hook #'neomoon-phone-echo--refold)
  (add-hook 'minibuffer-exit-hook #'neomoon-phone-echo--refold)
  (add-hook 'neomoon-voice-up-hook #'neomoon-phone-echo--up)
  (add-hook 'window-size-change-functions #'neomoon-phone-echo--refold)   ; a turn of the phone, a pinch
  (add-to-list 'neomoon-settings-heads (cons "echo" #'neomoon-phone-echo-head) t)
  (neomoon-phone-echo--refold))

(neomoon-app phone-echo :points ((neomoon-setup-hook . neomoon-phone-echo-install)))


;;;; Attach

(declare-function neomoon-talk-compose-open "neomoon-talk")
(defvar neomoon-remote-link-url)

(defconst neomoon-phone-image-regexp "\\.\\(?:png\\|jpe?g\\|webp\\|gif\\|heic\\)\\'"
  "File names of the images a screenshot folder holds.")

(defun neomoon-phone-attach--append (role text)
  "Put TEXT at the end of ROLE's compose box, after a space."
  (with-current-buffer (neomoon-talk-compose-open role)
    (goto-char (point-max))
    (unless (or (bobp) (memq (char-before) '(?\n ?\s))) (insert " "))
    (insert text)))

(defun neomoon-phone-attach--insert (role name path)
  "Put the link [NAME](PATH) at the end of ROLE's compose box."
  (neomoon-phone-attach--append role (format "[%s](%s) " (string-replace "]" "\\]" name) path)))

(defun neomoon-phone-attach (file &optional role)
  "Upload FILE and link it in ROLE's compose box (default: the focused role).
A content name (a file shared from another app) is copied out first."
  (interactive (list (read-file-name "Attach: " "/sdcard/" nil t)))
  (unless (fboundp 'neomoon-talk-compose-open) (user-error "No compose box: neomoon-talk is off"))
  (let* ((role (or role (neomoon-focus-role))) (name (file-name-nondirectory file))
         (tmp (and (string-prefix-p "/content/" file) (make-temp-file "attach" t)))
         (local (if tmp (expand-file-name name tmp) file)))
    (unless (file-readable-p file) (user-error "Cannot read %s (storage access allowed?)" file))
    (when tmp (copy-file file local))
    (message "Uploading %s..." name)
    (neomoon-remote-upload
     local
     (lambda (reply)
       (when tmp (delete-directory tmp t))
       (if (car reply)
           (progn (neomoon-phone-attach--insert role name (cdr reply))
                  (message "Attached %s to the message for %s" name role))
         (message "Not attached: %s" (cdr reply))))
     role)))

(defun neomoon-phone-screenshot-newest (&optional dirs)
  "The newest image file of DIRS, default `neomoon-phone-screenshot-dirs'.
Nil when there is none; the symbol `unreadable' when no directory can be read."
  (let ((dirs (seq-filter #'file-directory-p (or dirs neomoon-phone-screenshot-dirs))) files)
    (if (not (seq-some #'file-readable-p dirs)) 'unreadable
      (dolist (d dirs)
        (dolist (f (ignore-errors (directory-files d t neomoon-phone-image-regexp t)))
          (push (cons f (float-time (file-attribute-modification-time (file-attributes f)))) files)))
      (car (seq-reduce (lambda (a b) (if (and a (>= (cdr a) (cdr b))) a b)) files nil)))))

(defun neomoon-phone-screenshot ()
  "Attach the newest screenshot of the system's folder to the compose box.
Emacs on Android cannot capture its own frame, so take the screenshot with the
phone's buttons first; the file and its age are named."
  (interactive)
  (let ((file (neomoon-phone-screenshot-newest)))
    (cond ((eq file 'unreadable)
           (user-error "No screenshot folder readable (%s): allow Emacs storage access"
                       (string-join neomoon-phone-screenshot-dirs ", ")))
          ((null file) (user-error "No screenshot found in %s"
                                   (string-join neomoon-phone-screenshot-dirs ", ")))
          (t (message "Attaching %s, taken %s ago" (file-name-nondirectory file)
                      (format-seconds "%x%h h %m min %s s"
                                      (- (float-time) (float-time (file-attribute-modification-time
                                                                   (file-attributes file))))))
             (neomoon-phone-attach file)))))

(defun neomoon-phone-share-dir (&optional id)
  "The directory the APK's Share target spools to, or the spool ID in it."
  (expand-file-name (or id "") (expand-file-name "neomoon-share" "~")))

;; What another app shares goes to the session you pick (the user, 12-25): the main region asks who,
;; the files go up, then one message tells that session where they are.  Or it goes into the message
;; you are writing.  The document ui/share holds the spool's id and what went wrong.

(defun neomoon-phone-share--files (id) "The files of the spool ID." (ignore-errors (directory-files (neomoon-phone-share-dir id) t "\\`shared-")))

(defun neomoon-phone-share--name (file)
  "FILE's own name, without the spool's number."
  (replace-regexp-in-string "\\`shared-\\(?:[0-9]+-\\)?" "" (file-name-nondirectory file)))

(defun neomoon-phone-share--text (id)
  "The text of the spool ID, or nil."
  (let ((file (expand-file-name "text" (neomoon-phone-share-dir id))))
    (and (file-readable-p file) (neomoon-board--text (string-trim (neomoon-source-text file))))))

(defun neomoon-phone-share--message (paths text)
  "The message for PATHS, each (NAME . PATH), and the TEXT that came along.
The text is another app's, so it is quoted: not the user's own words."
  (string-join
   (delq nil (list (and paths (concat "I'm sharing " (if (cdr paths) "these files" "this file") " with you:\n"
                                      (mapconcat (lambda (p) (format "- [%s](%s)" (string-replace "]" "\\]" (car p)) (cdr p))) paths "\n")))
                   (and text (concat (if paths "Shared with it" "I'm sharing this with you") ", from another app:\n"
                                     (replace-regexp-in-string "^" "> " text)))))
   "\n\n"))

(defun neomoon-phone-share--done ()
  "Take the question away."
  (neomoon-ui-set "share" nil)
  (neomoon-region-pin 'main nil))

(defun neomoon-phone-share-to (id role)
  "Upload the files of the spool ID, one after the other, and tell ROLE."
  (let ((text (neomoon-phone-share--text id)) paths)
    (cl-labels ((say (state) (neomoon-ui-set "share" `((id . ,id) (say . ,state))))
                (next (files)
                  (if (null files)
                      (progn (neomoon-op-say role (neomoon-phone-share--message (nreverse paths) text))
                             (neomoon-phone-share--done)
                             (neomoon-focus-set role)
                             (message "Shared with %s" (neomoon-role-name role)))
                    (let ((name (neomoon-phone-share--name (car files))))
                      (say (format "Uploading %s…" name))
                      (neomoon-remote-upload
                       (car files)
                       (lambda (reply)
                         (if (not (car reply)) (say (format "%s was not uploaded: %s. Nothing was sent." name (cdr reply)))
                           (push (cons name (cdr reply)) paths)
                           (next (cdr files))))
                       role)))))
      (next (neomoon-phone-share--files id)))))

(defun neomoon-phone-share-mine (id &optional role)
  "Put the spool ID in the message being written to ROLE (the focused one)."
  (let ((role (or role (neomoon-focus-role))) (text (neomoon-phone-share--text id)))
    (neomoon-phone-share--done)
    (when text (neomoon-phone-attach--append role text))
    (dolist (f (neomoon-phone-share--files id))
      (condition-case err (neomoon-phone-attach f role)
        (user-error (message "%s" (cadr err)))))))

(defun neomoon-phone-share--nodes (_arg)
  "What is shared, a button for each session, and the other ways out."
  (let* ((doc (neomoon-get "ui/share")) (id (alist-get 'id doc)))
    (if (not id) '(("none" none))
      `(("what" what ,(mapcar #'neomoon-phone-share--name (neomoon-phone-share--files id)) ,(neomoon-phone-share--text id) ,(alist-get 'say doc))
        ,@(mapcar (lambda (r) (list (concat "to:" r) 'to id r)) neomoon-roles)
        ("mine" mine ,id) ("cancel" cancel)))))

(defun neomoon-phone-share--draw (data _arg)
  "The row DATA of the share page."
  (pcase data
    ('(none) (propertize "Nothing is being shared.\n" 'face 'neomoon-time))
    (`(what ,files ,text ,say)
     (concat (propertize "Share with\n" 'face 'neomoon-title)
             (mapconcat (lambda (f) (concat "  " f "\n")) files "")
             (and text (concat "  " (truncate-string-to-width (replace-regexp-in-string "[\n\t ]+" " " text) 120 nil nil "…") "\n"))
             (and say (propertize (concat "  " say "\n") 'face 'neomoon-pending)) "\n"))
    (`(to ,id ,role) (concat (neomoon-widget-button (neomoon-role-name role) 'primary (lambda () (neomoon-phone-share-to id role))) "\n\n"))
    (`(mine ,id) (concat (neomoon-widget-button "Put it in my message" 'secondary (lambda () (neomoon-phone-share-mine id))) "\n\n"))
    ('(cancel) (concat (neomoon-widget-button "Cancel" 'secondary #'neomoon-phone-share--done) "\n"))))

(neomoon-defview share
  :reads '(("ui/share") ("roles")) :anchor "what"
  :nodes #'neomoon-phone-share--nodes :draw #'neomoon-phone-share--draw)

(defun neomoon-phone-share (id)
  "Ask who gets what another app shared, spooled as ID.
Spools older than a day are deleted."
  (let ((old (time-subtract nil 86400)))
    (dolist (d (ignore-errors (directory-files (neomoon-phone-share-dir) t "\\`[0-9]+\\'")))
      (when (time-less-p (file-attribute-modification-time (file-attributes d)) old)
        (delete-directory d t))))
  (neomoon-ui-set "share" `((id . ,id)))
  (neomoon-region-pin 'main 'share)
  (neomoon-region-show 'main)
  t)

(neomoon-app phone-attach :commands ((neomoon-phone-attach "A" "talk") (neomoon-phone-screenshot "I" "talk")))


;;;; Intent

(defconst neomoon-phone-intent-regexp
  "\\`\\(?:.*/\\)?neomoon:/+\\(?:\\(open\\|share\\)\\?\\([^ \t\n]*\\)\\|d/\\([a-z0-9][a-z0-9_-]\\{0,31\\}\\)/?\\'\\)"
  "Matches a notification's, a share's or a device link; group 1 is open or share,
group 2 its query, group 3 the service of a device link, neomoon://d/<service>.
The server makes a visited argument absolute, so a leading directory is allowed.")

(defun neomoon-phone-intent-parse (uri)
  "The target URI names, an alist of region, role and id, or of share or of
device (a service), or nil.
A share's dir must be a spool's number, so it names nothing else."
  (when (and (stringp uri) (let ((case-fold-search nil)) (string-match neomoon-phone-intent-regexp uri)))
    (let ((share (equal (match-string 1 uri) "share"))
          (device (match-string 3 uri))
          (q (url-parse-query-string (or (match-string 2 uri) ""))) out)
      (cond (device `((device . ,device)))
            (share (let ((dir (cadr (assoc "dir" q))))
                     (and dir (string-match-p "\\`[0-9]+\\'" dir) `((share . ,dir)))))
            (t (dolist (k '(id role region) out)
                 (let ((v (cadr (assoc (symbol-name k) q))))
                   (when (and v (not (string-empty-p v))) (push (cons k v) out)))))))))

;; The fallback page of a device link hands neomoon://d/<service> over: the remote client opens it.
(declare-function neomoon-remote-device-link-open "neomoon-remote")

(defun neomoon-phone-intent-open (target)
  "Open TARGET, an alist from `neomoon-phone-intent-parse'.
A row is focused and the main region brought forward; a region is
brought forward.  Nil when TARGET names nothing to open."
  (let ((role (alist-get 'role target)) (region (alist-get 'region target)))
    (cond ((alist-get 'device target)
           (neomoon-remote-device-link-open (concat "neomoon://d/" (alist-get 'device target)))
           t)
          ((alist-get 'share target) (neomoon-phone-share (alist-get 'share target)))
          (role (when (member role neomoon-roles)
                  (neomoon-focus-set role (alist-get 'id target))
                  (neomoon-region-show 'main)
                  t))
          (region (let ((known (seq-find (lambda (r) (and (symbolp r) (equal (symbol-name r) region)))
                                         (flatten-tree (neomoon-region-leaves)))))
                    (and known (neomoon-region-show known)))))))

(defun neomoon-phone-intent--visit (fn files &rest args)
  "Open the notification links among FILES; attach the rest in a remote client.
Anything else goes to FN with ARGS: \"Open with\" from another app is a share."
  (let ((rest (seq-remove (lambda (f)
                            (let ((target (neomoon-phone-intent-parse (car f))))
                              (when target (neomoon-phone-intent-open target) t)))
                          files)))
    (cond ((and rest (bound-and-true-p neomoon-remote-link-url))
           (dolist (f rest) (condition-case err (neomoon-phone-attach (car f))
                              (user-error (message "%s" (cadr err))))))
          (rest (apply fn rest args)))))

(defun neomoon-phone-intent-start ()
  "Open the link Emacs was started with, then take the links of later taps."
  (let ((target (seq-some #'neomoon-phone-intent-parse command-line-args)))
    (when target (neomoon-phone-intent-open target)))
  (advice-add 'server-visit-files :around #'neomoon-phone-intent--visit))

(neomoon-app phone-intent :points ((neomoon-start-hook . neomoon-phone-intent-start)))


;;;; Push

(defun neomoon-phone-push-file ()
  "The file the APK writes the endpoint to."
  (expand-file-name "nm-remote/push-endpoint" user-emacs-directory))

(defvar neomoon-phone-push--sent nil "The endpoint last sent, so a repeat is not sent again.")
(defvar neomoon-phone-push--watch nil "The `file-notify' descriptor of the endpoint's directory.")

(defun neomoon-phone-push-endpoint ()
  "The endpoint in the file, or \"\" when there is none."
  (let ((file (neomoon-phone-push-file)))
    (if (file-readable-p file) (string-trim (neomoon-source-text file)) "")))

(defvar neomoon-phone-push--said nil "The state last reported, so a repeat is not sent again.")

(defun neomoon-phone-push-state ()
  "How far the APK got with registering for push, in words.
It writes nm-remote/push-state; an APK older than that file leaves only the
token it makes once it found a distributor app."
  (let ((file (expand-file-name "nm-remote/push-state" user-emacs-directory)))
    (cond ((file-readable-p file) (string-trim (neomoon-source-text file)))
          ((file-exists-p (expand-file-name "../shared_prefs/neomoon-push.xml"
                                            (file-name-directory (directory-file-name user-emacs-directory))))
           "a distributor app was asked, no answer")
          (t "no distributor app was found"))))

(defun neomoon-phone-push-report ()
  "Log at the gateway why no push can show, once per state.
That is while there is no endpoint, or while Android hides the notifications."
  (let* ((state (neomoon-phone-push-state))
         (none (string-empty-p (neomoon-phone-push-endpoint))))
    (when (and neomoon-remote-link-url neomoon-remote-link-key
               (not (string-empty-p state)) (not (equal state neomoon-phone-push--said))
               (or none (string-search "notifications are off" state)))
      (setq neomoon-phone-push--said state)
      (neomoon-remote-telemetry-send "warning" (concat "neomoon-phone " (if none "no push endpoint: " "push: ") state)))))

(defun neomoon-phone-push-send (&optional key)
  "Send the endpoint to the gateway, if it changed since the last send.
KEY is the device key, `neomoon-remote-link-key' when nil."
  (let ((endpoint (neomoon-phone-push-endpoint)))
    (when (and neomoon-remote-link-url (or key neomoon-remote-link-key)
               (not (equal endpoint neomoon-phone-push--sent)))
      (setq neomoon-phone-push--sent endpoint)
      (neomoon-remote-link-act
       `((id . ,(format "push-%x" (floor (float-time)))) (ts . ,(floor (float-time)))
         (kind . "push") (args . ((endpoint . ,endpoint))))))))

(defun neomoon-phone-push--key-set (_sym key op _where)
  "Send the endpoint when the device gets KEY (OP set): a new pairing."
  (when (and (eq op 'set) key)
    (setq neomoon-phone-push--sent nil)
    (neomoon-phone-push-send key)))

(defun neomoon-phone-push-start ()
  "Send the endpoint now, and again whenever it or the device key changes."
  (let ((dir (file-name-directory (neomoon-phone-push-file))))
    (make-directory dir t)
    (unless neomoon-phone-push--watch
      (setq neomoon-phone-push--watch
            (file-notify-add-watch dir '(change)
                                   (lambda (ev)
                                     (pcase (file-name-nondirectory (nth 2 ev))
                                       ("push-endpoint" (neomoon-phone-push-send))
                                       ("push-state" (neomoon-phone-push-report))))))))
  (add-variable-watcher 'neomoon-remote-link-key #'neomoon-phone-push--key-set)
  (neomoon-phone-push-send)
  (neomoon-phone-push-report))

(neomoon-app phone-push :points ((neomoon-start-hook . neomoon-phone-push-start)))

;;; Crash
;; A crash of the app ends Emacs before Lisp can say anything, and an engine that calls exit leaves
;; no crash at all.  Android keeps the app's own log, so each start sends the end of the run before.

(defun neomoon-phone-crash--last (log seen)
  "What runs before this one wrote to LOG later than SEEN, as (TIME CRASH TEXT).
LOG is of `logcat -v epoch'; TIME is its last line's, in seconds.  CRASH is
non-nil when a crash is in it: TEXT then starts a little before the newest one,
and is the end of LOG otherwise.  Nil when there is nothing."
  (with-temp-buffer
    (insert log)
    (goto-char (point-min))
    (let ((time nil))
      (while (not (eobp))
        (if (and (looking-at " *\\([0-9]+\\.[0-9]+\\) +\\([0-9]+\\) ")
                 (> (string-to-number (match-string 1)) seen)
                 (/= (string-to-number (match-string 2)) (emacs-pid)))
            (progn (setq time (string-to-number (match-string 1))) (forward-line 1))
          (delete-region (point) (line-beginning-position 2))))
      (when time
        (let ((crash (re-search-backward "Fatal signal\\|FATAL EXCEPTION" nil t)))
          (if crash (forward-line -20) (goto-char (max (point-min) (- (point-max) 12000))))
          (list time crash (buffer-substring (point) (min (point-max) (+ (point) 12000)))))))))

(defun neomoon-phone-crash-start ()
  "Send the end of the app's last run to the gateway, once.
A crash in the app's own speech engine also takes its model away: the app loads
that at every start, and would crash again."
  (let* ((file (expand-file-name "nm-remote/crash-seen" user-emacs-directory))
         (seen (if (file-readable-p file) (string-to-number (neomoon-source-text file)) 0)))
    (neomoon-proc-run
     '("/system/bin/logcat" "-b" "main,system,crash" "-d" "-v" "epoch" "-t" "3000")
     (lambda (code log)
       (pcase (and (eql code 0) (neomoon-phone-crash--last log seen))
         (`(,time ,crash ,text)
          (when (and crash (string-match-p "#[0-9]+ pc .*libsherpa-onnx" text))
            (neomoon-voice-model-remove "it crashed the app and was removed"))
          (neomoon-remote-telemetry-send (if crash "error" "messages")
                                (concat (if crash "neomoon-phone crash: " "neomoon-phone last run: ") text))
          (neomoon-file-write file (format "%.3f" time)))
         (_ (neomoon-remote-telemetry-send
             "warning" (format "neomoon-phone last run: nothing in its log (logcat %s, %d characters)" code (length log)))))))))

(neomoon-app phone-crash :points ((neomoon-start-hook . neomoon-phone-crash-start)))

;;; Fonts
;; The desktop's mono face and the symbol fonts in ~/fonts, where Emacs on Android looks, fetched
;; from the gateway's GET /fonts when they are missing or changed: without them the glyphs of
;; the transcript and the board are boxes (12-13).  The APK brings them and puts them there before
;; Emacs starts (NeomoonFonts.java, 12-27); this is for one built before that.

(defconst neomoon-phone-font-family "JetBrains Mono" "The desktop's default face.")

(defconst neomoon-phone-font-symbols
  '("Neomoon Symbols" "Symbols Nerd Font Mono" "Noto Sans Symbols" "Noto Sans Symbols 2" "Noto Emoji")
  "Fallback families for symbols and emoji, most wanted first.")

(defun neomoon-phone-fonts-apply ()
  "Use the desktop's family and the symbol fallbacks that this Emacs can see."
  (let ((families (font-family-list)))
    (dolist (fam (reverse neomoon-phone-font-symbols))
      (when (member fam families)
        (dolist (target '(symbol emoji (#x2190 . #x2BFF) (#x1F300 . #x1FAFF)))
          (set-fontset-font t target (font-spec :family fam) nil 'prepend))))
    (when (member neomoon-phone-font-family families)
      (set-face-attribute 'default nil :family neomoon-phone-font-family))))

(defun neomoon-phone-fonts-frames (bytes)
  "The fonts framed in BYTES, the body of GET /fonts, as (NAME . BODY).
Each is checked against its hash; a mismatch is an error."
  (let ((pos 0) out)
    (while (eq pos (string-match "\\([0-9a-f]\\{64\\}\\) \\([A-Za-z0-9][A-Za-z0-9._-]*\\) \\([0-9]+\\)\n"
                                 bytes pos))
      (let* ((sum (match-string 1 bytes)) (name (match-string 2 bytes)) (start (match-end 0))
             (end (+ start (string-to-number (match-string 3 bytes))))
             (body (and (<= end (length bytes)) (substring bytes start end))))
        (unless (equal sum (and body (secure-hash 'sha256 body))) (error "%s does not match its hash" name))
        (push (cons name body) out)
        (setq pos (1+ end))))
    (nreverse out)))

(defun neomoon-phone-fonts-install (frames dir)
  "Write the FRAMES whose file in DIR is missing or differs; the names written."
  (let (written)
    (pcase-dolist (`(,name . ,body) frames (nreverse written))
      (let ((file (expand-file-name name dir)))
        (unless (and (file-readable-p file)
                     (equal body (let ((coding-system-for-read 'no-conversion))
                                   (string-to-unibyte (neomoon-source-text file)))))
          (neomoon-file-write file body nil 'binary)
          (push name written))))))

(defun neomoon-phone-fonts-restart ()
  "Restart the app so that it draws the new fonts; a second later, when an
unsent draft has been stored (`neomoon-sched-idle-delay')."
  (message "Restarting Neomoon...")
  (neomoon-defer (lambda () (funcall neomoon-remote-update-restart-function)) 1 'neomoon-phone-fonts-restart))

(defun neomoon-phone-fonts-strip ()
  "The strip's button while fonts wait for a restart."
  (neomoon-region-tap " Restart for fonts " #'neomoon-phone-fonts-restart 'neomoon-button-on))

(defun neomoon-phone-fonts ()
  "Fetch the desktop's fonts into ~/fonts when they are missing or changed.
Emacs on Android scans that directory only at its start, so new fonts
take effect at the next start: a button on the strip offers it."
  (interactive)
  (neomoon-phone-fonts-apply)
  (funcall neomoon-remote-link-request-function "GET" "fonts" nil 120
           (lambda (reply)
             (condition-case err
                 (when-let* (((eql (car reply) 200))
                             (body (encode-coding-string (cadr reply) 'utf-8-unix))
                             (written (neomoon-phone-fonts-install (neomoon-phone-fonts-frames body)
                                                                   (expand-file-name "~/fonts/"))))
                   (neomoon-region-strip-add #'neomoon-phone-fonts-strip)
                   (force-mode-line-update t)
                   (message "Fonts installed (%s): restart Neomoon to draw them" (string-join written ", ")))
               (error (message "Fonts not installed: %s" (error-message-string err)))))))

(defconst neomoon-phone-font-served '("JetBrains Mono" "Neomoon Symbols" "Noto Emoji")
  "Families of GET /fonts whose absence means the fonts were never fetched.")

(defun neomoon-phone-fonts-start ()
  "Apply the fonts; fetch them first when a family of
`neomoon-phone-font-served' is missing."
  (if (seq-every-p (lambda (f) (member f (font-family-list))) neomoon-phone-font-served)
      (neomoon-phone-fonts-apply)
    (neomoon-phone-fonts)))

(neomoon-app phone-fonts :points ((neomoon-start-hook . neomoon-phone-fonts-start)))

;;; Wrap
;; The phone's windows have no fringe, so Emacs draws a continued line's mark as a `\' in the
;; last column, and a text buffer (the compose box) broke words there (12-13, the user).

(defun neomoon-phone-wrap-apply ()
  "Wrap every buffer at words; draw a continued line's mark as a blank."
  (setq-default word-wrap t truncate-lines nil)
  (unless standard-display-table (setq standard-display-table (make-display-table)))
  (set-display-table-slot standard-display-table 'wrap ?\s))

(neomoon-app phone-wrap :points ((neomoon-start-hook . neomoon-phone-wrap-apply)))

;;; Bottom
;; A transcript window that has left its middle gets a button in the strip, in reach of the thumb.
;; The strip is drawn in the compose box's mode line, so the current buffer is not the
;; transcript: find its window.

(defun neomoon-phone--transcript-window ()
  "The window showing a transcript, or nil."
  (seq-find (lambda (w) (eq (neomoon-view-name (window-buffer w)) 'transcript)) (window-list nil 'no-minibuf)))

(defun neomoon-phone--transcript-role (window)
  "The role whose transcript WINDOW shows."
  (car (split-string (buffer-local-value 'neomoon-view-arg (window-buffer window)))))

(defun neomoon-phone--unread-ids (window)
  "The ids of the unread replies WINDOW's transcript shows, oldest first."
  (with-current-buffer (window-buffer window) (nth 2 (nth 1 (neomoon-view-cell "unread")))))

(defun neomoon-phone--unread-go (window id)
  "Scroll WINDOW so the reply ID starts its top; reading on screen marks it."
  (with-selected-window window
    (when-let* ((at (neomoon-view-pos id)))
      (goto-char at)
      (set-window-start window (line-beginning-position)))))

(defun neomoon-phone-bottom-strip ()
  "Buttons at the right edge, a thumb's width apart from the tabs:
\"✓\" marks every reply read and \"▲ N unread\" goes to the first unread one
while there is one (the user, 12-18: the scroll there reads it), else
\"▼ Latest\" while the transcript's window is off its middle, else nil."
  (when-let* (((eq neomoon-region-shape 'narrow)) (window (neomoon-phone--transcript-window))
              (buttons (if-let* ((ids (neomoon-phone--unread-ids window)))
                           (list (cons "  ✓  " (lambda () (neomoon-transcript--catchup-mark (neomoon-phone--transcript-role window))))
                                 (cons (format "  ▲ %d unread  " (length ids)) (lambda () (neomoon-phone--unread-go window (car ids)))))
                         (unless (with-current-buffer (window-buffer window)
                                   (pos-visible-in-window-p (neomoon-transcript--middle) window))
                           (list (cons "  ▼ Latest  " (lambda () (with-selected-window window (neomoon-transcript-middle))))))))
              (text (mapconcat (lambda (b) (neomoon-region-tap (car b) (cdr b) 'neomoon-button-on)) buttons " ")))
    (concat (propertize " " 'display `(space :align-to (- right ,(1+ (string-width text))))) text)))

(defun neomoon-phone--bottom-scrolled (window _start)
  "Redraw the strip when the transcript's WINDOW scrolls; read what it shows."
  (when (eq (neomoon-view-name (window-buffer window)) 'transcript)
    (force-mode-line-update t)
    (neomoon-defer (lambda () (neomoon-phone--read-on-screen window)) 0.3 'neomoon-phone-read)))

;; A reply is read once its start has been on screen (the user, 12-18): the phone's transcript
;; takes no keys, so gU is out of reach and tapping into each reply in turn was the only way.
(defun neomoon-phone--read-on-screen (window)
  "Mark read the unread replies whose start WINDOW shows, from the first on."
  (when (window-live-p window)
    (with-current-buffer (window-buffer window)
      (when-let* (((eq (neomoon-view-name (current-buffer)) 'transcript))
                  (ids (neomoon-phone--unread-ids window))
                  (seen (car (last (seq-take-while (lambda (id) (when-let* ((p (neomoon-view-pos id))) (pos-visible-in-window-p p window)))
                                                   ids)))))
        (neomoon-transcript--catchup-mark (neomoon-phone--transcript-role window) seen)))))

(defun neomoon-phone-bottom-start ()
  "Put the button last on the strip, and draw it again at a scroll.
Last: it aligns to the right edge, so a piece after it would be pushed off."
  (neomoon-region-strip-add #'neomoon-phone-bottom-strip 100)
  (add-hook 'neomoon-scroll-functions #'neomoon-phone--bottom-scrolled))

(neomoon-app phone-bottom :points ((neomoon-setup-hook . neomoon-phone-bottom-start)))

(provide 'neomoon-phone)
;;; neomoon-phone.el ends here
