;;; neomoon-devlog-test.el --- the dev log: its document, its view, its window -*- lexical-binding: t -*-

(require 'ert)
(require 'neomoon-test-util)
(require 'neomoon-health)

(defmacro neomoon-devlog-test--with (&rest body)
  "Run BODY with a fresh ui/devlog."
  `(let ((neomoon-health-devlog-keep 3))
     (neomoon-ui-set "devlog" nil)
     (cl-letf (((symbol-function 'neomoon-health--devlog-commit) (lambda () "abc1234 a subject"))
               ((symbol-function 'neomoon-health-devlog-place) #'ignore))
       ,@body)))

(ert-deftest neomoon-health-devlog-keeps-the-newest-first-and-a-few ()
  (neomoon-devlog-test--with
   (dotimes (i 5) (neomoon-health-devlog-note `((files . (,(format "f%d.el" i))) (errors) (ms . 3))))
   (let ((es (neomoon-get "ui/devlog" 'entries)))
     (should (= 3 (length es)))
     (should (equal '("f4.el") (alist-get 'files (car es))))
     (should (equal "abc1234 a subject" (alist-get 'commit (car es)))))))

(ert-deftest neomoon-devlog-skips-a-reload-of-nothing ()
  (neomoon-devlog-test--with
   (neomoon-health-devlog-note '((files) (errors) (ms . 1)))
   (should-not (neomoon-get "ui/devlog" 'entries))))

(ert-deftest neomoon-devlog-draws-files-commit-and-errors ()
  (let ((text (neomoon-health--devlog-draw '((time . "00:21") (files "a.el" "b.el") (ms . 34)
                                      (commit . "abc subj") (errors "a.el: boom")) nil)))
    (should (string-prefix-p "00:21 reload 2 files 34 ms: a.el, b.el\n" text))
    (should (string-match-p "abc subj" text))
    (should (eq 'warning (get-text-property (string-search "a.el: boom" text) 'face text)))))

(ert-deftest neomoon-devlog-toggle-refuses-on-the-stable-slot ()
  (cl-letf (((symbol-function 'neomoon-slot-name) (lambda () "stable")))
    (let ((neomoon-health--devlog-on nil))
      (should-error (neomoon-health-devlog-toggle) :type 'user-error)
      (should-not neomoon-health--devlog-on))))

(ert-deftest neomoon-devlog-toggle-flips-the-state ()
  (cl-letf (((symbol-function 'neomoon-slot-name) (lambda () "dev"))
            ((symbol-function 'neomoon-health-devlog-place) #'ignore))
    (let ((neomoon-health--devlog-on nil))
      (neomoon-health-devlog-toggle) (should neomoon-health--devlog-on)
      (neomoon-health-devlog-toggle) (should-not neomoon-health--devlog-on))))

(ert-deftest neomoon-devlog-is-only-for-the-dev-slot ()
  (cl-letf (((symbol-function 'neomoon-slot-name) (lambda () "stable"))
            ((symbol-function 'neomoon-region-window) (lambda (_) (selected-window))))
    (neomoon-health-devlog-place)
    (should-not (neomoon-health--devlog-window))))

(provide 'neomoon-devlog-test)
