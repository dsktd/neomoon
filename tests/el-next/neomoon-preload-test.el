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

;; A `locate-library' per autoload stalled the editor for seconds at every start
(ert-deftest neomoon-preload-collects-from-one-listing ()
  (let* ((root (file-name-as-directory (make-temp-file "preload" t)))
         (one (expand-file-name "one/" root)) (two (expand-file-name "two/" root))
         (process-environment (cons (concat "NEOMOON_SITE_LISP=" two) process-environment))
         (load-path (append (list one two) load-path)) located)
    (unwind-protect
        (progn
          (make-directory one) (make-directory two)
          (dolist (f (list (concat one "nmp-shadowed.el") (concat two "nmp-shadowed.el") (concat two "nmp-found.el")))
            (write-region "" nil f nil 'quiet))
          (defalias 'nmp-shadowed-f '(autoload "nmp-shadowed" nil nil nil))
          (defalias 'nmp-found-f '(autoload "nmp-found" nil nil nil))
          (cl-letf* ((locate (symbol-function 'locate-library))
                     ((symbol-function 'locate-library)
                      (lambda (name &rest args) (push name located) (apply locate name args))))
            (let ((queue (neomoon-preload--collect)))
              (should (equal (assoc "nmp-found" queue) '("nmp-found" . nmp-found-f)))
              ;; the first directory wins, and it is outside the roots
              (should-not (assoc "nmp-shadowed" queue))
              (should-not (member "nmp-found" located)))))
      (fmakunbound 'nmp-shadowed-f) (fmakunbound 'nmp-found-f)
      (delete-directory root t))))

;;; neomoon-preload-test.el ends here
