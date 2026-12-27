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
