;;; neomoon-voice.el --- Push to talk, and replies read aloud, on the phone -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; The message box has a Talk button: hold it and speak, and the words are put
;; in the box, where they can be edited; nothing is sent by voice.  The reply to
;; a message that was spoken is read into the headphones sentence by sentence
;; while its text comes in.  Quiet ends the reading, and so does holding Talk;
;; the one word "stop" then puts nothing in the box.
;;
;; Nothing moves under the finger: while it is down the bar says what there is
;; to say, and a message waits until it is up (`neomoon-voice-down').
;;
;; The microphone and the voice are the APK's (container/android/java/
;; NeomoonVoice.java, which has the list of messages): numbered JSON files in
;; ~/neomoon-voice/, do-N.json from here and is-N.json from there.  An APK
;; without the class leaves no file "ready" there, and there is no button.
;;
;; The APK recognizes speech by itself once it has its model, a download that
;; the settings page offers (`neomoon-voice-head'); until then Android does.

;;; Code:

(require 'filenotify)
(require 'seq)
(require 'neomoon-core)
(require 'neomoon-frame)
(require 'neomoon-widget)
(require 'neomoon-transcript)
(require 'neomoon-talk)


;;;; The APK

(defvar neomoon-voice-dir "~/neomoon-voice/" "Where the APK and Emacs leave each other messages.")
(defvar neomoon-voice--watch nil "The `file-notify' descriptor of `neomoon-voice-dir'; nil: no voice here.")
(defvar neomoon-voice--talk nil
  "While the user talks: (BOX STATE WORDS READING), else nil.
STATE is `starting', `listening', `hearing' once the finger is up, `asking'
while another app's popup listens, or `failed' until the finger is up;
READING says that a reply was being read when Talk was pressed.")
(defvar neomoon-voice-down nil "Non-nil while the finger that pressed Talk is down.")
(defvar neomoon-voice-up-hook nil "Run when that finger is up: what may not move under it can now.")
(defvar neomoon-voice--none nil "Non-nil for a moment after nothing was heard: Talk says so.")
(defvar neomoon-voice--sounding nil "Non-nil while the phone reads aloud.")
(defvar neomoon-voice--said nil "The reasons not to read that were told already.")
(defvar neomoon-voice--reply nil
  "The reply being read: (ROLE AFTER AT ANY), or nil.
AFTER is the id of the last text that is done, AT how far the next one was
given to the voice, ANY non-nil once there was one.")
(defvar neomoon-voice--sent 0 "The number of the last message to the APK.")

(defun neomoon-voice--do (what &rest fields)
  "Tell the APK to do WHAT, with FIELDS, an alist's cells."
  (neomoon-file-write (expand-file-name (format "do-%08d.json" (cl-incf neomoon-voice--sent)) neomoon-voice-dir)
                      (json-serialize `((do . ,what) ,@fields))))

(defun neomoon-voice--take (&rest _)
  "Act on the messages of the APK, oldest first."
  (dolist (file (directory-files (expand-file-name neomoon-voice-dir) t "\\`is-[0-9]+\\.json\\'"))
    (let ((msg (neomoon-state-decode (neomoon-source-text file))))
      (delete-file file)
      (neomoon-voice--heard (alist-get 'is msg) (alist-get 'text msg)))))

(defun neomoon-voice--heard (is text)
  "Act on the message IS of the APK, with its TEXT."
  (pcase is
    ("listening" (neomoon-voice--state 'listening))
    ("asking" (neomoon-voice--up) (neomoon-voice--state 'asking))
    ("partial" (when neomoon-voice--talk (setf (nth 2 neomoon-voice--talk) text) (force-mode-line-update t)))
    ("heard" (neomoon-voice--put text))
    ("failed" (neomoon-voice--failed text))
    ("reading" (setq neomoon-voice--sounding t) (force-mode-line-update t))
    ("quiet" (setq neomoon-voice--sounding nil) (force-mode-line-update t))
    ("unread" (setq neomoon-voice--reply nil neomoon-voice--sounding nil)
     (unless (member text neomoon-voice--said)      ; once: without headphones it is so every time
       (push text neomoon-voice--said)
       (message "Not read aloud: %s" text)))
    ("fetching" (neomoon-ui-set "voice" `((model . "fetching") (percent . ,text))))
    ("fetched" (neomoon-ui-set "voice" '((model . "here"))))
    ("unfetched" (neomoon-ui-set "voice" `((model . "missing") (text . ,text))))))


;;;; The app's own speech model

(defun neomoon-voice-fetch ()
  "Have the APK get its speech model, which then stays on the phone."
  (interactive)
  (neomoon-ui-set "voice" '((model . "fetching") (percent . "0")))
  (neomoon-voice--do "fetch"))

(defun neomoon-voice-model-remove (why)
  "Delete the speech model, so that the APK leaves its engine alone; WHY is shown."
  (dolist (dir (file-expand-wildcards (expand-file-name "../neomoon-ear/sherpa-*" neomoon-voice-dir)))
    (delete-directory dir t))
  (neomoon-ui-set "voice" `((model . "missing") (text . ,why))))

(defun neomoon-voice-head ()
  "The settings page's line of the speech model; nil where the APK has none."
  (when-let* ((doc (neomoon-get "ui/voice")) (model (alist-get 'model doc)))
    (concat (propertize "Speech" 'face 'neomoon-title) "  "
            (pcase model
              ("here" "recognized in Neomoon")
              ("fetching" (format "getting the model, %s %%" (alist-get 'percent doc)))
              (_ (concat (neomoon-widget-button "Get the model (57 MB)" 'secondary #'neomoon-voice-fetch)
                         "\n  English; then Talk needs no other app"
                         (when-let* ((why (alist-get 'text doc))) (propertize (concat "\n  " why) 'face 'neomoon-pending)))))
            "\n")))


;;;; Talking

(defun neomoon-voice--state (state)
  "Go on to STATE of the talk; it listens no more once the finger is up."
  (when (and neomoon-voice--talk (or (eq state 'asking) (not (eq (nth 1 neomoon-voice--talk) 'hearing))))
    (setf (nth 1 neomoon-voice--talk) state)
    ;; the APK answers or this says that it did not; a held finger has no limit
    (if (memq state '(listening asking)) (neomoon-sched-cancel 'neomoon-voice)
      (neomoon-defer (lambda () (neomoon-voice--failed (format "error: no answer while %s" state))) 8 'neomoon-voice))
    (force-mode-line-update t)))

(defun neomoon-voice--end ()
  "End the talk; its box."
  (neomoon-sched-cancel 'neomoon-voice)
  (force-mode-line-update t)
  (car (prog1 neomoon-voice--talk (setq neomoon-voice--talk nil))))

(defun neomoon-voice--failed (why)
  "End the talk and say WHY no words come; the bar says it until the finger is up."
  (cond ((null neomoon-voice--talk))
        (neomoon-voice-down
         (neomoon-sched-cancel 'neomoon-voice)
         (setf (nth 1 neomoon-voice--talk) 'failed (nth 2 neomoon-voice--talk) why)
         (force-mode-line-update t))
        (t (neomoon-voice--end)
           (neomoon-report 'fallback 'neomoon-voice why)
           (message "Talk: %s" why))))

(defun neomoon-voice-press ()
  "The finger is on Talk: listen for this box, and end any reading."
  (interactive)
  (unless neomoon-voice--talk
    (let ((reading (neomoon-voice-reading-p)))
      (neomoon-voice-quiet)
      (setq neomoon-voice-down t neomoon-voice--none nil)
      (setq neomoon-voice--talk (list (current-buffer) 'starting "" reading))
      (neomoon-voice--state 'starting)
      (neomoon-voice--do "listen" `(words . ,(vconcat '("Neomoon") (mapcar #'neomoon-role-name neomoon-roles)))))))

(defun neomoon-voice-release ()
  "The finger is up: the words heard go in the box when they are complete."
  (neomoon-voice--up)
  (pcase (nth 1 neomoon-voice--talk)
    ((or 'starting 'listening)
     (neomoon-voice--state 'hearing)
     (neomoon-voice--do "finish"))
    ('failed (neomoon-voice--failed (nth 2 neomoon-voice--talk)))))

(defun neomoon-voice--up ()
  "The finger is up, or another app took it."
  (when neomoon-voice-down
    (setq neomoon-voice-down nil)
    (run-hooks 'neomoon-voice-up-hook)))

(defun neomoon-voice--nothing ()
  "Nothing was heard: Talk says so for a moment, where the thumb is."
  (setq neomoon-voice--none t)
  (neomoon-defer (lambda () (setq neomoon-voice--none nil) (force-mode-line-update t)) 3 'neomoon-voice-none))

(defun neomoon-voice--touch (event &rest _)
  "End the talk when a finger of the touch EVENT goes up, or a new one down.
Advice before `touch-screen-handle-touch', which sees a finger go up wherever
it has moved to; Talk itself is pressed after this ran."
  (when (memq (car-safe event) '(touchscreen-end touchscreen-begin))
    (with-demoted-errors "talk: %S" (neomoon-voice-release)))
  nil)

(defun neomoon-voice--emptied (&rest _)
  "An empty box holds no spoken words: what comes next may be typed."
  (when (zerop (buffer-size)) (setq neomoon-talk-compose-fields nil)))

(defun neomoon-voice--put (text)
  "Put the words TEXT at the end of the box that was talked to."
  (let* ((reading (nth 3 neomoon-voice--talk)) (box (neomoon-voice--end)) (text (string-trim (or text ""))))
    (cond ((not (buffer-live-p box)))
          ((string-empty-p text) (neomoon-voice--nothing))
          ((and reading (string-match-p "\\`stop[.!]?\\'" (downcase text))))   ; it has stopped
          (t (with-current-buffer box
               (goto-char (point-max))
               (unless (or (bobp) (memq (char-before) '(?\s ?\n))) (insert " "))
               (insert text)
               (setq neomoon-talk-compose-fields '((spoken . t)))   ; the role is told: a word may only sound right
               (add-hook 'after-change-functions #'neomoon-voice--emptied nil t)
               (dolist (w (get-buffer-window-list box nil t)) (set-window-point w (point-max))))))))


;;;; Reading a reply

(defvar neomoon-voice--sub nil "The subscription to the session of the reply.")

(defun neomoon-voice-reading-p ()
  "Non-nil while a reply is read aloud, or waited for to be read."
  (or neomoon-voice--reply neomoon-voice--sounding))

(defun neomoon-voice-quiet ()
  "Stop reading, this reply for good."
  (when (neomoon-voice-reading-p)
    (setq neomoon-voice--reply nil neomoon-voice--sounding nil)
    (neomoon-voice--do "hush")
    (force-mode-line-update t)))

(defun neomoon-voice--sent-to (role)
  "A message went to ROLE from this box: read the reply if it was spoken."
  (when neomoon-voice--sub (neomoon-unsubscribe neomoon-voice--sub))
  (setq neomoon-voice--sub nil neomoon-voice--reply nil)
  (when (and neomoon-voice--watch (assq 'spoken neomoon-talk-compose-fields))
    (setq neomoon-voice--reply (list role (alist-get 'id (car (last (neomoon-transcript--catchup-texts role)))) 0 nil)
          neomoon-voice--sub (neomoon-subscribe (list (concat "session/" role)) #'neomoon-voice--read))))

(defun neomoon-voice--read (&rest _)
  "Give the voice what is new of the reply, in whole sentences."
  (when neomoon-voice--reply
    (pcase-let* ((`(,role ,after ,at ,any) neomoon-voice--reply)
                 (texts (neomoon-transcript--catchup-texts role))
                 (here (or (null after) (seq-find (lambda (b) (equal (alist-get 'id b) after)) texts)))
                 (open nil))
      (dolist (block (and here (neomoon-transcript--after texts after)))
        (unless open
          (setq open (equal (alist-get 'state block) "open"))
          (let* ((text (or (alist-get 'text block) "")) (end (if open (neomoon-voice--whole text at) (length text)))
                 (words (neomoon-voice--plain (substring text (min at end) end))))
            (unless (string-empty-p words) (neomoon-voice--do "say" `(text . ,words)))
            (setq any t at end)
            (unless open (setq after (alist-get 'id block) at 0)))))
      (setq neomoon-voice--reply
            ;; over: the turn is, and no message of the user still waits for one
            (and here
                 (or open (not any) (neomoon-op-list role)
                     (member (neomoon-get (concat "session/" role) 'session 'state) '("running" "waiting")))
                 (list role after at any))))))

(defun neomoon-voice--whole (text from)
  "Where the last whole sentence of TEXT after FROM ends, FROM if none does.
Never inside a code block, which has no end yet."
  (let ((pos from) (end from) fence)
    (while (string-match "^```\\|[.!?:][])\"'*_`]*[ \n]\\|\n" text pos)
      (setq pos (match-end 0))
      (if (eq (aref text (match-beginning 0)) ?`) (setq fence (not fence))
        (unless fence (setq end pos))))
    end))

(defun neomoon-voice--plain (text)
  "The words of the Markdown TEXT as they are read.
Code and tables are for the eyes."
  (pcase-dolist (`(,re . ,to) '(("\\`[ \t\n]*<!--[^>]*-->" . "")
                                ("^```\\(?:.\\|\n\\)*?\n```.*$" . "See the screen.")
                                ("\\(?:^|.*\n?\\)+" . "See the screen.\n")
                                ("!?\\[\\([^]\n]*\\)\\]([^)\n]*)" . "\\1")
                                ("https?://[^ \t\n)>]+" . "a link")
                                ("^[ \t]*\\(?:#+\\|>\\|[-*+]\\)[ \t]+" . "")
                                ("[*`]+" . "")))
    (setq text (replace-regexp-in-string re to text)))
  (string-trim text))


;;;; The message box's bar

(defun neomoon-voice-button (label face)
  "LABEL in FACE as the button to hold, for the bar of the current box.
Nil where the APK has no voice.  When nothing was heard it says that."
  (when neomoon-voice--watch
    (let ((map (make-sparse-keymap)) (box (current-buffer)))
      (define-key map [header-line down-mouse-1] (lambda () (interactive) (with-current-buffer box (neomoon-voice-press))))
      (neomoon-voice--inert (if neomoon-voice--none " Heard nothing " label) face map))))

(defun neomoon-voice--inert (label face map)
  "LABEL in FACE with MAP, where a finger that goes up does nothing.
Without this the release selects the window and brings up the keyboard."
  (dolist (key '([header-line mouse-1] [header-line drag-mouse-1] [drag-mouse-1])) (define-key map key #'ignore))
  (propertize label 'face face 'keymap map))

(defun neomoon-voice-bar (face cols)
  "The whole bar of the current box while it is talked to, else nil.
It is in FACE, COLS wide, and shows the end of what was heard so far, or the
start of why nothing is."
  (when (eq (current-buffer) (car neomoon-voice--talk))
    (pcase-let* ((`(,_ ,state ,words) neomoon-voice--talk)
                 (what (pcase state ('starting " … ") ('listening " ● Listening ") ('asking " … In the popup ") ('failed " ✕ ") (_ " … One moment ")))
                 (room (- cols (string-width what) 1))
                 (words (cond ((<= (length words) room) words)
                              ((eq state 'failed) (truncate-string-to-width words (max 1 room) nil nil "…"))
                              (t (concat "…" (substring words (- (max 0 (1- room)))))))))
      (neomoon-voice--inert (concat what words (propertize " " 'display '(space :align-to right))) face (make-sparse-keymap)))))


;;;; Start

(defun neomoon-voice-start ()
  "Offer Talk when the APK has a voice; safe to repeat."
  (when (and (not neomoon-voice--watch) (file-exists-p (expand-file-name "ready" neomoon-voice-dir)))
    (setq neomoon-voice--watch (file-notify-add-watch (expand-file-name neomoon-voice-dir) '(change) #'neomoon-voice--take))
    (neomoon-ui-set "voice" (neomoon-state-decode (neomoon-source-text (expand-file-name "ready" neomoon-voice-dir))))
    (add-to-list 'neomoon-settings-heads (cons "voice" #'neomoon-voice-head) t)
    (add-hook 'neomoon-talk-sent-functions #'neomoon-voice--sent-to)
    (advice-add 'touch-screen-handle-touch :before #'neomoon-voice--touch)))

(neomoon-app voice :points ((neomoon-start-hook . neomoon-voice-start)))

(provide 'neomoon-voice)
;;; neomoon-voice.el ends here
