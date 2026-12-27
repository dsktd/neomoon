;;; neomoon-boot-test.el --- what each region resolves to once the apps have started -*- lexical-binding: t -*-

;; Boots the apps as `neomoon-start' does (`neomoon-apps-load', then `neomoon-start-hook') and
;; asks each shape what its regions show: an app that never sets its region default leaves the
;; empty placeholder *nm:main* or *nm:work* (the board's lost start point, 12-13).

(require 'ert)
(require 'cl-lib)
(require 'neomoon)
(require 'neomoon-test-util)

(defun neomoon-boot-test--name (region shape)
  "The name of the buffer REGION resolves to in SHAPE after the apps have started."
  (let ((neomoon-region-shape shape))
    (buffer-name (neomoon-region-buffer region))))

(defmacro neomoon-boot-test--booted (&rest body)
  "Run BODY after the apps loaded and their start points ran, on a fresh replica, with no links."
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--subs nil)
         (neomoon-region--defaults nil) (neomoon--started nil)
         (neomoon-roles nil) (neomoon-apps-index (default-value 'neomoon-apps-index)) (bufs (buffer-list)))
     (unwind-protect
         (cl-letf (((symbol-function 'neomoon-source-watch) #'ignore)
                   ((symbol-function 'neomoon-shim-connect) #'ignore)
                   ((symbol-function 'neomoon-api-serve) #'ignore))
           (neomoon-test-apps-put-back
             (neomoon-apps-load)
             (run-hooks 'neomoon-start-hook)
             ,@body))
       (dolist (b (buffer-list)) (unless (memq b bufs) (kill-buffer b))))))

(ert-deftest neomoon-boot-main-is-a-transcript-in-every-shape ()
  (neomoon-boot-test--booted
   (dolist (shape '(wide slim narrow))
     (let ((name (neomoon-boot-test--name 'main shape)))
       (should-not (equal name "*nm:main*"))
       (should (string-prefix-p "*nm:transcript" name))))))

(ert-deftest neomoon-boot-work-is-the-board-where-the-shape-has-it ()
  (neomoon-boot-test--booted
   (dolist (shape '(wide slim))
     (let ((name (neomoon-boot-test--name 'work shape)))
       (should-not (equal name "*nm:work*"))
       (should (string-prefix-p "*nm:board" name))))))

;;; neomoon-boot-test.el ends here
