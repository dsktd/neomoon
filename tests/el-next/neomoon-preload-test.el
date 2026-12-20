;;; neomoon-preload-test.el --- the idle loader of autoloaded libraries -*- lexical-binding: t -*-

(require 'ert)
(require 'cl-lib)
(require 'neomoon)
(require 'neomoon-preload)

(ert-deftest neomoon-preload-loads-one-library-per-step ()
  (let ((neomoon-preload--started t) (neomoon-preload--queue '(("a" . fa) ("b" . fb))) loaded)
    (dolist (f '(fa fb)) (defalias f (list 'autoload "x" nil nil nil)))
    (cl-letf (((symbol-function 'load) (lambda (name &rest _) (push name loaded)))
              ((symbol-function 'input-pending-p) (lambda (&rest _) nil))
              ((symbol-function 'current-idle-time) (lambda () '(0 1 0 0))))
      (neomoon-preload--step)
      (should (equal loaded '("a")))
      (should (gethash 'neomoon-preload neomoon-sched--pending))
      (neomoon-preload--step)
      (should (equal loaded '("b" "a")))
      (neomoon-sched-cancel 'neomoon-preload)
      (neomoon-preload--step)
      (should (equal loaded '("b" "a")))
      (should-not (gethash 'neomoon-preload neomoon-sched--pending)))))

;;; neomoon-preload-test.el ends here
