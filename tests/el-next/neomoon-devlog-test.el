;;; neomoon-devlog-test.el --- the dev log stays off the stable slot -*- lexical-binding: t -*-

(require 'ert)
(require 'neomoon-test-util)
(require 'neomoon-health)

(ert-deftest neomoon-devlog-toggle-refuses-on-the-stable-slot ()
  (cl-letf (((symbol-function 'neomoon-slot-live-p) #'ignore))
    (let ((neomoon-health--devlog-on nil))
      (should-error (neomoon-health-devlog-toggle) :type 'user-error)
      (should-not neomoon-health--devlog-on))))

(ert-deftest neomoon-devlog-is-only-for-the-dev-slot ()
  (cl-letf (((symbol-function 'neomoon-slot-live-p) #'ignore)
            ((symbol-function 'neomoon-region-window) (lambda (_) (selected-window))))
    (neomoon-health-devlog-place)
    (should-not (neomoon-health--devlog-window))))

(provide 'neomoon-devlog-test)
