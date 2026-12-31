;;; neomoon-preset-test.el --- the default workspace: leader menus, history, role tabs, plan and notes -*- lexical-binding: t -*-

;; Five apps of one file: the preset itself (evil, the SPC menus, winner mode, the
;; stage region's default), the history saved while Emacs runs, the role tabs,
;; the plan view and the note capture.

(require 'ert)
(require 'cl-lib)
(require 'org)
(require 'neomoon-frame)
(require 'neomoon-core)
(require 'evil)
(require 'neomoon-preset)


;;;; History

(defun neomoon-preset-test--commands (prefix)
  "The suffix commands in the layout of transient PREFIX, as symbols."
  (let (out)
    (cl-labels ((walk (x)
                  (cond ((and (consp x) (proper-list-p x)
                              (plist-get (cdr x) :command))
                         (push (plist-get (cdr x) :command) out))
                        ((and (consp x) (proper-list-p x)) (mapc #'walk x))
                        ((vectorp x) (mapc #'walk x)))))
      (walk (get prefix 'transient--layout)))
    out))

(ert-deftest neomoon-preset-menu-suffixes-are-commands ()
  "No suffix of a preset menu names a missing command."
  (dolist (menu '(neomoon-preset-buffer-menu neomoon-preset-window-menu neomoon-preset-toggle-menu
                  neomoon-preset-file-menu neomoon-preset-leader-menu))
    (let ((cmds (neomoon-preset-test--commands menu)))
      (should cmds)
      (dolist (c cmds)
        (should (commandp c))))))

(ert-deftest neomoon-preset-a-mouse-event-in-the-digraph-prompt-quits-quietly ()
  "A mouse event read by the digraph prompt is a quit, not a type error."
  (neomoon-preset--evil-start)
  (let ((event '(down-mouse-1 (nil nil nil))))
    (cl-letf (((symbol-function 'read-key) (lambda (&rest _) event)))
      (should (eq 'quit
                  (condition-case err
                      (evil-read-digraph-char-with-overlay (make-overlay 1 1))
                    (quit (car err))))))))

(ert-deftest neomoon-preset-history-save-saves-and-queues-the-next ()
  (let ((recentf-mode t) (savehist-mode t) saved queued)
    (cl-letf (((symbol-function 'recentf-save-list) (lambda () (push 'recentf saved)))
              ((symbol-function 'savehist-autosave) (lambda () (push 'savehist saved)))
              ((symbol-function 'neomoon-defer)
               (lambda (fn secs name) (push (list fn secs name) queued))))
      (neomoon-preset-history-save)
      (should (equal (sort saved #'string<) '(recentf savehist)))
      (should (= 1 (length queued))))))


;;;; Role tabs

(defmacro neomoon-preset-role-tabs-test--with (&rest body)
  "Run BODY on a fresh replica: manager waiting (asked), mechanic running with
one unread reply, scout idle; the manager in focus."
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
         (neomoon-state--subs nil) (neomoon-roles '("manager" "mechanic")) (neomoon-preset--role-tabs-sig nil)
         (neomoon-preset-tab-icons nil) (neomoon-preset-tab-padding 1))
     (neomoon-state-load "session/manager" '((session (state . "idle")) (permissions . (((state . "asked"))))))
     (neomoon-state-load "session/mechanic" '((session (state . "running"))
                                         (blocks . (((type . "text") (id . "r1") (text . "r1"))))))
     (neomoon-state-load "session/scout" '((session (state . "idle"))))
     (neomoon-state-load "ui/read" '(("mechanic" . "gone")))
     (neomoon-state-load "ui/focus" '((role . "manager")))
     (cl-letf (((symbol-function 'neomoon-ui-set) (lambda (n v) (neomoon-state-load (concat "ui/" n) v))))
       ,@body)))

(defun neomoon-preset-role-tabs-test--tab (role)
  (nth 2 (neomoon-preset--role-tabs-item role (neomoon-get "ui/focus" 'role))))

(ert-deftest neomoon-preset-role-tabs-one-tab-per-session-with-marks ()
  (neomoon-preset-role-tabs-test--with
   (should (equal (mapcar #'car (neomoon-preset-role-tabs-format)) '(neomoon-role-manager neomoon-role-mechanic neomoon-role-scout)))
   (should (string-match-p "Manager" (neomoon-preset-role-tabs-test--tab "manager")))
   (should (string-match-p "Mechanic" (neomoon-preset-role-tabs-test--tab "mechanic")))
   (should (string-match-p "Scout" (neomoon-preset-role-tabs-test--tab "scout")))))

(ert-deftest neomoon-preset-role-tabs-a-start-shows-the-first-role-as-current ()
  "Before any tab was picked the transcript is the first role's, and so is the tab."
  (neomoon-preset-role-tabs-test--with
   (neomoon-state-load "ui/focus" nil)
   (let ((here (lambda (n) (memq 'tab-bar-tab (get-text-property 0 'face (nth 2 (nth n (neomoon-preset-role-tabs-format))))))))
     (should (funcall here 0))
     (should-not (funcall here 1)))))

(ert-deftest neomoon-preset-machine-tells-the-most-pressing-thing-and-nothing-while-it-is-fine ()
  (neomoon-preset-role-tabs-test--with
   (cl-flet ((says (machine)
               (neomoon-state-load "machine" machine)
               (car (neomoon-preset--machine))))
     ;; looked at when the host writes, which needs no container
     (should (string-suffix-p ".services/host/status.json"
                              (funcall (car (alist-get "machine" neomoon-source--defs nil nil #'equal)))))
     (neomoon-state-load "tasks" nil)
     (should-not (says nil))
     (should-not (says '((load . t))))   ; nobody to name
     (neomoon-state-load "tasks" '((tasks (t1 (id . "t1") (kind . "cmd") (title . "cargo: build") (state . "running") (where . "mechanic") (started . 1))
                                          (t2 (id . "t2") (kind . "cmd") (title . "cargo: test") (state . "done") (where . "manager") (started . 2)))))
     (should-not (says nil))
     (should (equal "building · Mechanic" (says '((load . t)))))
     (should (equal "disk low" (says '((disk . 40) (load . t)))))
     (should (equal "memory low" (says '((memory . 3) (disk . 40) (load . t)))))
     (neomoon-preset--role-tabs-changed)
     (should (equal 'neomoon-machine (caar (neomoon-preset-slot-tab))))
     ;; told from 40 % of the processors, and until it is under 25 %
     (let ((neomoon-preset--machine-cpu nil) (all 0) (busy 0))
       (cl-letf (((symbol-function 'neomoon-source-text)
                  (lambda (file) (if (equal file "/proc/stat") (format "cpu %d 0 0 %d 0 0 0 0 0 0\ncpu0 1" busy (- all busy)) "MemAvailable: 99999999 kB"))))
         (should (equal '(nil nil t t nil)
                        (cl-loop for percent in '(90 30 50 30 20)
                                 do (cl-incf all 100) (cl-incf busy percent)
                                 (neomoon-state-load "machine" (neomoon-preset--machine-read nil))
                                 collect (neomoon-get "machine" 'load)))))))))

(ert-deftest neomoon-preset-usage-tells-the-limit-with-the-least-left-and-its-reset ()
  (neomoon-preset-role-tabs-test--with
   (cl-flet ((says (five week &optional mode)
               (neomoon-state-load "usage" `((mode . ,(or mode "normal")) (five_hour . ,five) (seven_day . ,week)))
               (take 4 (neomoon-preset--usage)))
             (limit (used hours &optional end)
               `((used . ,used) (resets_at . ,(+ (float-time) (* 3600 hours))) (exhausted_at . ,(and end (+ (float-time) (* 3600 end)))))))
     (should-not (says nil nil))
     (should-not (says nil (limit 74.0 -1)))   ; the figure of the week before
     (should (equal '("◔" "26" "12h" link) (says nil (limit 74.0 11.8))))
     (should (equal '("◑" "42" "40m" done) (says (limit 58.0 0.66) (limit 10.0 80) "burn")))
     (should (equal '("○" "5" "3d" bad) (says nil (limit 95.0 72 10) "hold")))
     (should (equal '("○" "5" "3d" warn) (says (limit 20.0 2) (limit 95.0 72 10))))
     (neomoon-preset--role-tabs-changed)
     (let ((item (assq 'neomoon-usage (neomoon-preset-slot-tab))))
       (should (equal "○ 5 · 3d " (substring-no-properties (nth 2 item))))
       (should (string-match-p "5 hours: 80% left.*Week: 5% left.*runs out before" (plist-get (nthcdr 4 item) :help))))
     ;; a click changes it to the estimate at the reset
     (says nil `((projected_at_reset . 81.6) ,@(limit 7.0 152)))
     (cl-letf (((symbol-function 'neomoon-settings-set) #'set) (neomoon-preset-usage-estimate nil))
       (should (equal '("●" "93") (take 2 (neomoon-preset--usage))))
       (call-interactively (nth 3 (assq 'neomoon-usage (neomoon-preset-slot-tab))))
       (should (equal "◔ ≈18 · 6d " (substring-no-properties (nth 2 (assq 'neomoon-usage (neomoon-preset-slot-tab))))))))))

(ert-deftest neomoon-preset-role-tabs-the-header-names-only-a-role-the-tabs-do-not-point-at ()
  (neomoon-preset-role-tabs-test--with
   (neomoon-state-load "ui/focus" '((role . "mechanic")))
   (let ((neomoon-region-shape 'wide) (neomoon-preset-tab-bar t))
     (should (neomoon-view-untitled-p 'transcript "mechanic"))
     (should-not (neomoon-view-untitled-p 'transcript "manager"))
     (should-not (neomoon-view-untitled-p 'board "mechanic"))
     (let ((neomoon-region-shape 'narrow)) (should-not (neomoon-view-untitled-p 'transcript "mechanic"))))
   (should (equal (substring-no-properties (neomoon-theme-header nil "#ffffff" "note")) "  note"))))

(ert-deftest neomoon-preset-role-tabs-gt-and-gT-step-the-roles-and-wrap ()
  (neomoon-preset-role-tabs-test--with
   (let ((neomoon-preset-step-function #'neomoon-preset-role-step))
     (neomoon-preset-tab-next) (should (equal (neomoon-get "ui/focus" 'role) "mechanic"))
     (neomoon-preset-tab-next) (neomoon-preset-tab-next) (should (equal (neomoon-get "ui/focus" 'role) "manager"))
     (neomoon-preset-tab-prev) (should (equal (neomoon-get "ui/focus" 'role) "scout")))))

(ert-deftest neomoon-preset-role-tabs-without-the-tab-bar-the-strip-steps-the-roles ()
  "The phone has no tab bar: the strip names the role in focus, a tap steps on (12-13)."
  (neomoon-preset-role-tabs-test--with
   (let ((tab-bar-mode nil))
     (should (string-match-p "Manager" (substring-no-properties (neomoon-preset--role-strip))))
     (funcall (lookup-key (get-text-property 2 'keymap (neomoon-preset--role-strip)) [mode-line mouse-1]))
     (should (equal (neomoon-get "ui/focus" 'role) "mechanic"))
     (neomoon-preset-role-pick "scout")
     (should (equal (neomoon-get "ui/focus" 'role) "scout")))
   (let ((tab-bar-mode t)) (should-not (neomoon-preset--role-strip)))))

(ert-deftest neomoon-preset-role-tabs-on-the-phone-a-dead-link-leaves-the-role-its-button ()
  "Its whole reason stood before the button and pushed it off the screen (12-29)."
  (neomoon-preset-role-tabs-test--with
   (let ((tab-bar-mode nil) (neomoon-region-shape 'narrow) (neomoon-region-strip-functions nil)
         (neomoon-preset-tab-bar nil) (neomoon-preset-step-function nil) (global-mode-string nil) (neomoon-state-flush-hook nil))
     (dolist (role '("manager" "mechanic"))
       (neomoon-state-load (concat "ui/shim/" role) '((state . down) (text . "the gateway did not answer in ten seconds"))))
     (neomoon-region-strip-add #'neomoon-link-strip)
     (neomoon-region-strip-add #'neomoon-preset--role-strip)      ; as an editor that runs the code before
     (neomoon-preset-role-tabs-start)
     (let ((strip (substring-no-properties (mapconcat #'funcall neomoon-region-strip-functions ""))))
       (should (string-match-p "\\` *Manager" strip))
       (should (string-match-p "down" strip))
       (should-not (string-match-p "gateway\\|mechanic" strip))
       (should (< (string-width strip) 32))))))


;;;; Notes

(ert-deftest neomoon-preset-role-tabs-a-change-redraws-once ()
  (neomoon-preset-role-tabs-test--with
   (let ((n 0))
     (cl-letf (((symbol-function 'force-mode-line-update) (lambda (&rest _) (cl-incf n))))
       (neomoon-preset--role-tabs-changed) (neomoon-preset--role-tabs-changed)
       (should (= n 1))
       (neomoon-state-load "ui/focus" '((role . "scout")))
       (neomoon-preset--role-tabs-changed)
       (should (= n 2))))))

(defmacro neomoon-preset-plan-test--with (&rest body)
  "Run BODY with the frame to itself, a plan buffer PLAN and a plain one."
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
         (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-region--defaults nil)
         (neomoon-sched--pending (make-hash-table :test #'equal))
         (neomoon-preset--plan-doc nil) (neomoon-preset--plan-declined nil)
         (plan (generate-new-buffer " plan")) (plain (generate-new-buffer " plain")))
     (with-current-buffer plan (org-mode) (insert "#+PLAN: x\n* Goal\n"))
     (with-current-buffer plain (org-mode) (insert "* Nothing\n"))
     (save-window-excursion
       (unwind-protect (progn (neomoon-region-apply 'wide) ,@body)
         (neomoon-preset-plan-mode -1)
         (let ((ignore-window-parameters t)) (delete-other-windows))
         (kill-buffer plan) (kill-buffer plain)))))

(ert-deftest neomoon-preset-plan-a-shown-plan-turns-it-on-once-and-off-stays-off ()
  (neomoon-preset-plan-test--with
   (set-window-buffer (neomoon-region-window 'foot) plan)
   (neomoon-preset--plan-sync)
   (should neomoon-preset-plan-mode)
   (neomoon-preset-plan-mode -1)
   (set-window-buffer (neomoon-region-window 'foot) plan)
   (neomoon-preset--plan-sync)
   (should-not neomoon-preset-plan-mode)))

(defmacro neomoon-preset-notes-test--with (&rest body)
  "Run BODY with `neomoon-root' an empty directory and `text' reading the notes file."
  `(let ((neomoon-root (make-temp-file "neomoon-preset-notes" t)))
     (cl-flet ((text () (neomoon-source-text (neomoon-preset-notes-file))))
       (unwind-protect (progn ,@body) (delete-directory neomoon-root t)))))

(ert-deftest neomoon-preset-notes-add-creates-the-file-and-files-newest-first ()
  (neomoon-preset-notes-test--with
   (let ((first (neomoon-preset-notes-add "one\nline" "body\n")))
     (should (string-match-p "\\`\\* [0-9-]+ [0-9:]+ one line\\'" first))
     (should (equal (text) (concat first "\nbody\n")))
     (let ((second (neomoon-preset-notes-add "two")))
       (should (equal (text) (concat second "\n" first "\nbody\n")))))))

(ert-deftest neomoon-preset-notes-add-keeps-the-header-lines-on-top-and-escapes-stars ()
  (neomoon-preset-notes-test--with
   (make-directory (file-name-directory (neomoon-preset-notes-file)) t)
   (write-region "#+TITLE: Notes\n#+STARTUP: overview" nil (neomoon-preset-notes-file) nil 'silent)
   (let ((h (neomoon-preset-notes-add "t" "* not a heading\nplain")))
     (should (equal (text) (concat "#+TITLE: Notes\n#+STARTUP: overview\n" h
                                   "\n,* not a heading\nplain\n"))))))

(ert-deftest neomoon-preset-notes-an-empty-note-is-refused-and-nothing-is-written ()
  (neomoon-preset-notes-test--with
   (should-error (neomoon-preset-notes-add "  \n") :type 'user-error)
   (should-not (file-exists-p (neomoon-preset-notes-file)))))

(ert-deftest neomoon-preset-notes-submit-files-the-buffer-and-closes-it ()
  (neomoon-preset-notes-test--with
   (save-window-excursion
     (neomoon-preset-notes-capture)
     (should (eq major-mode 'neomoon-preset-notes-mode))
     (insert "Buy milk\nand eggs")
     (neomoon-preset-notes-submit)
     (should-not (get-buffer "*nm:note*"))
     (should (string-match-p "Buy milk\nand eggs\n\\'" (text))))))

(ert-deftest neomoon-preset-notes-cancel-writes-nothing ()
  (neomoon-preset-notes-test--with
   (save-window-excursion
     (neomoon-preset-notes-capture)
     (insert "never mind")
     (neomoon-preset-notes-cancel)
     (should-not (get-buffer "*nm:note*"))
     (should-not (file-exists-p (neomoon-preset-notes-file))))))

(defmacro neomoon-preset-test--zoom-with (&rest body)
  "Run BODY with a window whose `default' face is HEIGHT high; `sets' counts its changes."
  `(let ((height 98) (sets 0) (window t) (neomoon-preset-zoom 0) (neomoon-preset--zoom-base nil) (neomoon-preset--zoom-height nil)
         (neomoon-preset--zoom-turned 0) (neomoon-sched--pending (make-hash-table :test #'equal))
         (neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
     (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) window))
               ((symbol-function 'face-attribute) (lambda (&rest _) height))
               ((symbol-function 'set-face-attribute) (lambda (_face _frame _attr h) (cl-incf sets) (setq height h)))
               ((symbol-function 'neomoon-ui-set) #'ignore) ((symbol-function 'message) #'ignore))
       (cl-flet ((settle () (when-let* ((timer (gethash 'neomoon-preset-zoom neomoon-sched--pending)))
                              (cancel-timer timer) (funcall (timer--function timer)))))
         (ignore #'settle)
         (unwind-protect (progn ,@body)
           (maphash (lambda (_ timer) (cancel-timer timer)) neomoon-sched--pending))))))

(ert-deftest neomoon-preset-zoom-does-not-add-up-when-the-display-rounds ()
  (neomoon-preset-test--zoom-with
   ;; the display has whole pixels, 7.5 tenths of a point each, and says so only later
   (cl-flet ((round-it () (setq height (round (* 7.5 (round height 7.5))))))
     (dolist (steps '(1 1 1 -1 -5 -1 2 6 4 -8))
       (neomoon-preset-zoom-in steps) (settle) (round-it)
       (let ((shown height) (before sets))
         (dotimes (_ 5) (neomoon-preset--zoom-apply) (round-it))   ; windows opened, code loaded
         (should (eql before sets)) (should (eql shown height)) (should (eql 98 neomoon-preset--zoom-base))))
     (neomoon-preset-zoom-reset) (settle) (round-it)
     (should (eql 98 height)))))

(ert-deftest neomoon-preset-zoom-a-kept-one-waits-for-the-first-window ()
  (neomoon-preset-test--zoom-with
   (setq window nil height 1)
   (cl-letf (((symbol-function 'frame-list) (lambda () (list (selected-frame)))))
     (funcall (get 'neomoon-preset-zoom 'custom-set) 'neomoon-preset-zoom 1) (settle)
     (should (eql 0 sets))
     (setq window t height 100)
     (neomoon-preset--zoom-apply)
     (should (eql height 110))
     (neomoon-preset--zoom-apply)       ; the next window has it already
     (should (eql 1 sets))
     (setq height 200)                  ; another font size: the zoom is on top of it
     (neomoon-preset--zoom-apply)
     (should (eql height 220)))))

(ert-deftest neomoon-preset-zoom-a-touchpad-needs-40-pixels-a-step ()
  (neomoon-preset-test--zoom-with
   (let ((turn (lambda (type pixels) (neomoon-preset-zoom-wheel (append (list type (list (selected-window) 1 '(0 . 0) 0) 1 1) (and pixels (list (cons 0 pixels))))))))
     (dotimes (_ 3) (funcall turn 'C-wheel-up 12.0))
     (should (eql 0 neomoon-preset-zoom))
     (funcall turn 'C-wheel-up 12.0)
     (should (eql 1 neomoon-preset-zoom))
     (funcall turn 'C-wheel-down -50.0)
     (should (eql 0 neomoon-preset-zoom))
     (funcall turn 'C-wheel-down nil)
     (should (eql -1 neomoon-preset-zoom)))))

;;; neomoon-preset-test.el ends here
