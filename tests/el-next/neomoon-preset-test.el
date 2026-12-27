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


;;;; Leader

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

(ert-deftest neomoon-preset-space-runs-the-buffers-own-action ()
  "SPC SPC runs a buffer's <neomoon-space>, else finds a file."
  (let ((ran nil) (map (make-sparse-keymap)))
    (with-temp-buffer
      (cl-letf (((symbol-function 'project-current) #'ignore)
                ((symbol-function 'find-file) (lambda (&rest _) (interactive) (setq ran 'file))))
        (neomoon-preset-space)
        (should (eq ran 'file))
        (keymap-set map "<neomoon-space>" (lambda () (interactive) (setq ran 'own)))
        (use-local-map map)
        (neomoon-preset-space)
        (should (eq ran 'own))))))

(ert-deftest neomoon-preset-start-enables-winner-and-the-inspector-in-the-stage ()
  (let ((neomoon-region--defaults nil))
    (neomoon-preset--start)
    (should (fboundp 'winner-undo))
    (should winner-mode)
    (should (assq 'stage neomoon-region--defaults))))

(ert-deftest neomoon-preset-a-mouse-event-in-the-digraph-prompt-quits-quietly ()
  "A mouse event read by the digraph prompt is a quit, not a type error."
  (neomoon-preset--evil-start)
  (let ((event '(down-mouse-1 (nil nil nil))))
    (cl-letf (((symbol-function 'read-key) (lambda (&rest _) event)))
      (should (eq 'quit
                  (condition-case err
                      (evil-read-digraph-char-with-overlay (make-overlay 1 1))
                    (quit (car err))))))))


(defvar evil-mode)
(ert-deftest neomoon-preset-evil-setting-off-turns-evil-off ()
  "With `neomoon-preset-evil' nil a running evil is turned off (a remote's look says so, task 639)."
  (let ((neomoon-preset-evil nil) (evil-mode t) ran)
    (cl-letf (((symbol-function 'evil-mode) (lambda (n) (push n ran)))
              ((symbol-function 'neomoon-preset-evil-install) #'ignore))
      (neomoon-preset--evil-start)
      (should (equal ran '(-1))))))


;;;; History

(ert-deftest neomoon-preset-history-start-turns-recentf-on-and-queues-a-save ()
  (let ((recentf-mode nil) (savehist-mode nil) queued)
    (cl-letf (((symbol-function 'recentf-mode) (lambda (_) (setq recentf-mode t)))
              ((symbol-function 'savehist-mode) (lambda (_) (setq savehist-mode t)))
              ((symbol-function 'neomoon-defer)
               (lambda (fn secs name) (push (list fn secs name) queued))))
      (neomoon-preset-history-start)
      (should recentf-mode)
      (should (equal queued `((neomoon-preset-history-save ,neomoon-preset-history-interval history-save)))))))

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

(ert-deftest neomoon-preset-role-tabs-nerd-icons-when-installed-and-graphic ()
  (neomoon-preset-role-tabs-test--with
   (let ((neomoon-preset-tab-icons 'auto) seen made)
     (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
               ((symbol-function 'require) (lambda (f &rest _) (eq f 'nerd-icons)))
               ((symbol-function 'nerd-icons-mdicon) (lambda (n &rest _) (push n seen) "N")))
       (should (equal (neomoon-preset-tab-icon "mechanic") "N"))
       (should (equal seen '("nf-md-wrench"))))
     ;; without nerd-icons a graphic frame draws the SVG, once per colour and height
     (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
               ((symbol-function 'image-type-available-p) (lambda (&rest _) t))
               ((symbol-function 'create-image) (lambda (&rest a) (push a made) (list 'image (length made))))
               ((symbol-function 'default-font-height) (lambda () 16)))
       (clrhash neomoon-preset--tab-images)
       (let ((a (neomoon-preset-tab-icon "mechanic" "#fff")) (b (neomoon-preset-tab-icon "mechanic" "#fff")))
         (should (equal (get-text-property 0 'display a) (get-text-property 0 'display b)))
         (should (= (length made) 1))
         (should (string-match-p "stroke='#fff'" (caar made)))
         (neomoon-preset-tab-icon "mechanic" "#000")
         (should (= (length made) 2))
         (let ((neomoon-preset-tab-icons 'glyph)) (should (equal (neomoon-preset-tab-icon "mechanic") "✱")))))
     ;; a terminal falls back to the glyph, `nerd' alone to nothing
     (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) nil)))
       (should (equal (neomoon-preset-tab-icon "mechanic") "✱"))
       (let ((neomoon-preset-tab-icons 'nerd)) (should-not (neomoon-preset-tab-icon "mechanic")))))))

(ert-deftest neomoon-preset-role-tabs-a-frame-with-the-role-wears-its-mark ()
  (neomoon-preset-role-tabs-test--with
   (cl-letf (((symbol-function 'neomoon-preset-role-frame) (lambda (r) (equal r "scout"))))
     (should (string-match-p "⧉" (neomoon-preset-role-tabs-test--tab "scout")))
     (should-not (string-match-p "⧉" (neomoon-preset-role-tabs-test--tab "mechanic"))))))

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

(ert-deftest neomoon-preset-role-tabs-a-busy-role-wears-the-activity-mark-on-tab-and-strip ()
  (neomoon-preset-role-tabs-test--with
   (let ((tab-bar-mode nil))
     (should-not (string-match-p "…" (neomoon-preset--role-strip)))
     (neomoon-state-load "ui/focus" '((role . "mechanic")))
     (dolist (s (list (neomoon-preset--role-strip) (neomoon-preset-role-tabs-test--tab "mechanic")))
       (let ((i (string-search "…" s)))
         (should i)
         (should (member (car (ensure-list (get-text-property i 'face s)))
                         (ensure-list (get-text-property 0 'face (neomoon-transcript-busy-mark)))))))
     (should (keymapp (get-text-property 2 'keymap (neomoon-preset--role-strip)))))))

(ert-deftest neomoon-preset-role-tabs-a-change-redraws-once ()
  (neomoon-preset-role-tabs-test--with
   (let ((n 0))
     (cl-letf (((symbol-function 'force-mode-line-update) (lambda (&rest _) (cl-incf n))))
       (neomoon-preset--role-tabs-changed) (neomoon-preset--role-tabs-changed)
       (should (= n 1))
       (neomoon-state-load "ui/focus" '((role . "scout")))
       (neomoon-preset--role-tabs-changed)
       (should (= n 2))))))


;;;; Plan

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

(ert-deftest neomoon-preset-plan-doc-p-wants-the-plan-line-in-org ()
  (neomoon-preset-plan-test--with
   (should (neomoon-preset-plan-doc-p plan))
   (should-not (neomoon-preset-plan-doc-p plain))))

(ert-deftest neomoon-preset-plan-mode-swaps-main-and-stage-and-back ()
  (neomoon-preset-plan-test--with
   (let ((talk (window-buffer (neomoon-region-window 'main))))
     (neomoon-preset-plan-mode 1)
     (should (eq (window-buffer (neomoon-region-window 'main)) plan))
     (should (eq (window-buffer (neomoon-region-window 'stage)) talk))
     (neomoon-preset-plan-mode -1)
     (should (eq (window-buffer (neomoon-region-window 'main)) talk))
     (should-not (eq (window-buffer (neomoon-region-window 'stage)) talk)))))

(ert-deftest neomoon-preset-plan-mode-without-a-document-refuses-and-stays-off ()
  (neomoon-preset-plan-test--with
   (kill-buffer plan)
   (should-error (neomoon-preset-plan-mode 1) :type 'user-error)
   (should-not neomoon-preset-plan-mode)
   (setq plan (generate-new-buffer " plan"))))

(ert-deftest neomoon-preset-plan-a-shown-plan-turns-it-on-once-and-off-stays-off ()
  (neomoon-preset-plan-test--with
   (set-window-buffer (neomoon-region-window 'foot) plan)
   (neomoon-preset--plan-sync)
   (should neomoon-preset-plan-mode)
   (neomoon-preset-plan-mode -1)
   (set-window-buffer (neomoon-region-window 'foot) plan)
   (neomoon-preset--plan-sync)
   (should-not neomoon-preset-plan-mode)))


;;;; Notes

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

;;; neomoon-preset-test.el ends here

(ert-deftest neomoon-slot-tab-names-the-slot ()
  "The tab bar ends with STABLE or DEV, so the user can tell the slots apart (12-12)."
  (cl-letf (((symbol-function 'neomoon-slot-name) (lambda () "dev"))
            ((symbol-function 'neomoon-slot-live-p) #'always))
    (should (string-match-p "DEV" (nth 2 (car (neomoon-preset-slot-tab))))))
  (cl-letf (((symbol-function 'neomoon-slot-name) (lambda () "stable"))
            ((symbol-function 'neomoon-slot-live-p) #'ignore))
    (should (string-match-p "STABLE" (nth 2 (car (neomoon-preset-slot-tab))))))
  (cl-letf (((symbol-function 'neomoon-slot-name) (lambda () nil)))
    (should-not (neomoon-preset-slot-tab))))

(ert-deftest neomoon-tab-bar-has-only-the-roles-and-the-slot-after-the-start ()
  "The start fills the tab bar, not only a later reload (12-12); no tab names the buffer (12-26)."
  (let ((tab-bar-format (copy-sequence tab-bar-format)))
    (unwind-protect
        (progn (neomoon-preset-role-tabs-start)
               (should (equal tab-bar-format '(neomoon-preset-role-tabs-format tab-bar-format-align-right neomoon-preset-slot-tab))))
      (tab-bar-mode -1))))

;;;; Zoom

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

(ert-deftest neomoon-preset-zoom-steps-the-default-face-and-comes-back-exactly ()
  (neomoon-preset-test--zoom-with
   (neomoon-preset-zoom-in 2) (settle)
   (should (eql height 119))
   (should (eql 98 (neomoon-preset-unzoomed height)))
   (neomoon-preset-zoom-out 5) (settle)
   (should (eql height 74))
   (neomoon-preset-zoom-reset) (settle)
   (should (eql height 98))
   (neomoon-preset-zoom-in 99)
   (should (eql 12 neomoon-preset-zoom))))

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

(ert-deftest neomoon-preset-zoom-draws-every-node-again-in-place ()
  (neomoon-preset-test--zoom-with
   (let ((drawn 0) (neomoon-view--live nil))
     (neomoon-defview zoom-test :nodes (lambda (_) '((a . 1) (b . 2))) :draw (lambda (d &rest _) (cl-incf drawn) (format "row %s\n" d)))
     (let ((buf (neomoon-view-open 'zoom-test)))
       (unwind-protect
           (save-window-excursion
             (switch-to-buffer buf)
             (goto-char (neomoon-view-pos 'b)) (forward-char 2)
             (setq drawn 0)
             (neomoon-view-render)
             (should (eql 0 drawn))
             (neomoon-view-redraw-all)
             (should (eql 2 drawn))
             (should (equal "row 1\nrow 2\n" (buffer-substring-no-properties (point-min) (point-max))))
             (should (eql (point) (+ 2 (neomoon-view-pos 'b)))))
         (kill-buffer buf))))))
