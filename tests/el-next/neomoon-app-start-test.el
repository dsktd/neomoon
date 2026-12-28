;;; neomoon-app-start-test.el --- the start of the Android app: when and how it pairs -*- lexical-binding: t -*-

;; container/android/site-lisp/default.el, loaded here as the app does after init.el.

(require 'ert)
(require 'cl-lib)
(require 'nm-boot)
(require 'nm-boot-test-util)

(defvar initial-buffer-choice)
(defvar neomoon--pair-tried)
(declare-function neomoon--pair-later "default")
(declare-function neomoon--pair-now "default")
(declare-function neomoon-pair-from-apk "default")

(defconst neomoon-app-start-test--link "neomoon://pair?code=0123456789abcdef.s3cret&ticket=endpointabc")

(let ((initial-buffer-choice nil))
  (load (expand-file-name "container/android/site-lisp/default.el" nm-boot-test--root) nil t))

(defconst neomoon-app-start-test--real (symbol-function 'neomoon-pair-uri)
  "The app's own pairing, which the other tests replace.")

(defmacro neomoon-app-start-test--with (&rest body)
  "Run BODY with a device directory of its own; `paired' collects the links it pairs from."
  (declare (indent 0))
  `(let* ((nm-boot-dir (file-name-as-directory (make-temp-file "neomoon-app" t)))
          (nm-boot-started nil) (neomoon--pair-tried nil) (paired nil))
     (unwind-protect
         (save-window-excursion
           (cl-letf (((symbol-function 'neomoon-pair-uri)
                      (lambda (uri) (push uri paired) (setq nm-boot-started t))))
             ,@body))
       (when (get-buffer "*Pair this device*") (kill-buffer "*Pair this device*"))
       (delete-directory nm-boot-dir t))))

(ert-deftest neomoon-app-start-pairs-once-the-permissions-are-answered ()
  "The user, 12-27: the pairing held up the screen, so the questions took no answer."
  (neomoon-app-start-test--with
    (let ((asking (expand-file-name "asking" nm-boot-dir)))
      (write-region "" nil asking nil 'silent)
      (neomoon--pair-later neomoon-app-start-test--link)
      (sleep-for 0.8)
      (should-not paired)
      (delete-file asking)
      (sleep-for 0.8)
      (should (equal paired (list neomoon-app-start-test--link))))))

(ert-deftest neomoon-app-start-does-not-wait-for-an-answer-for-ever ()
  (neomoon-app-start-test--with
    (write-region "" nil (expand-file-name "asking" nm-boot-dir) nil 'silent)
    (neomoon--pair-later neomoon-app-start-test--link (float-time))
    (sleep-for 0.5)
    (should paired)))

(ert-deftest neomoon-app-start-pairs-again-from-a-new-stamp-only ()
  "An APK of a new code pairs a paired device; the one it already used does not."
  (neomoon-app-start-test--with
    (let ((stamp neomoon-app-start-test--link))
      (cl-letf (((symbol-function 'neomoon-apk-path) (lambda () "app"))
                ((symbol-function 'neomoon-apk-stamp) (lambda (_) stamp)))
        (should (neomoon-pair-from-apk))
        (should-not (neomoon-pair-from-apk))
        (setq stamp (concat stamp "2"))
        (should (neomoon-pair-from-apk))
        (sleep-for 0.5)
        (should (= 2 (length paired)))))))

(ert-deftest neomoon-app-start-a-failed-pairing-says-why-and-tries-again ()
  (neomoon-app-start-test--with
    (cl-letf (((symbol-function 'neomoon-pair-uri) (lambda (_) (user-error "No answer"))))
      (neomoon--pair-now neomoon-app-start-test--link))
    (with-current-buffer "*Pair this device*"
      (should (string-search "No answer" (buffer-string)))
      (goto-char (point-min))
      (search-forward "Try again")
      (push-button (1- (point))))
    (should (equal paired (list neomoon-app-start-test--link)))
    (should-not neomoon--pair-tried)))

(defmacro neomoon-app-start-test--pairing (&rest body)
  "Run BODY with home paired; `home' and `side' collect what each kind of pairing did."
  (declare (indent 0))
  `(neomoon-app-start-test--with
     (let ((nm-boot-conf (list :url "http://127.0.0.1:18443/" :key "k")) home side)
       (cl-letf (((symbol-function 'neomoon-pair-uri) neomoon-app-start-test--real)
                 ((symbol-function 'neomoon-boot-tunnel-program) (lambda () "iroh"))
                 ((symbol-function 'neomoon-boot-tunnel-pair) (lambda (&rest a) (push a home)))
                 ((symbol-function 'neomoon-boot-side-pair) (lambda (&rest a) (push a side)))
                 ((symbol-function 'neomoon-get) (lambda (&rest _) "desktop"))
                 ((symbol-function 'nm-boot) #'ignore))
         ,@body))))

(ert-deftest neomoon-app-start-a-link-of-another-host-pairs-it-beside-home ()
  (neomoon-app-start-test--pairing
    (neomoon-pair-uri (concat neomoon-app-start-test--link "&host=laptop"))
    (should (equal side '(("laptop" "endpointabc" "0123456789abcdef.s3cret"))))
    (should-not home)
    (setq side nil)
    (neomoon-pair-uri (concat neomoon-app-start-test--link "&host=desktop"))
    (neomoon-pair-uri neomoon-app-start-test--link)
    (should-not side)
    (should (= (length home) 2))))

(ert-deftest neomoon-app-start-a-second-host-needs-a-ticket-and-a-name ()
  (neomoon-app-start-test--pairing
    (should-error (neomoon-pair-uri "neomoon://pair?gw=https://other/&code=a.b&pin=p&host=laptop") :type 'user-error)
    (should-error (neomoon-pair-uri (concat neomoon-app-start-test--link "&host=../x")) :type 'user-error)
    (should-not (or home side))))

(provide 'neomoon-app-start-test)
;;; neomoon-app-start-test.el ends here
