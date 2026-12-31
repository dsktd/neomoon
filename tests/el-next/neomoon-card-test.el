;;; neomoon-card-test.el --- the profile of an agent: its data, its status line, its place -*- lexical-binding: t -*-

(require 'ert)
(require 'cl-lib)
(require 'neomoon-frame)
(require 'neomoon-live)
(require 'neomoon-card)
(require 'neomoon-test-util)

(defmacro neomoon-card-test--with (&rest body)
  "Run BODY on a fresh replica with an empty `neomoon-root' and a registry.
FILE writes a file of the host's identities."
  `(let* ((neomoon-root (file-name-as-directory (make-temp-file "neomoon-card" t)))
          (process-environment (append (list (concat "ROLES_FILE=" neomoon-root "roles.json") (concat "NEOMOON_LAUNCHER=" neomoon-root)) process-environment))
          (neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
          (neomoon-view--live nil) (neomoon-widget-renderer 'text) (neomoon-roles '("manager" "tester")))
     (cl-flet ((file (name text) (neomoon-file-write (neomoon-service-file (concat "identities/" name)) text))
               (profiles ()
                 (neomoon-state-load "roles" (neomoon-source--roles (neomoon-source--roles-file)))
                 (neomoon-state-load "profiles" (neomoon-card--profiles nil)))
               (text (role) (with-current-buffer (neomoon-view-open 'profile role)
                              (neomoon-view-render) (substring-no-properties (buffer-string)))))
       (ignore #'file #'profiles #'text)
       (neomoon-file-write (concat neomoon-root "roles.json")
                           "{\"manager\": {\"name\": \"Assistant\", \"emoji\": \"M\", \"profile\": {\"title\": \"Manager\", \"looks_after\": \"Projects\", \"go_to\": [\"Work\", \"News\", \"Third\"]}},
                             \"tester\": {\"name\": \"Tester\", \"job\": \"Runs the bench, every night. Then more.\", \"pronouns\": \"he/him\"}}")
       (unwind-protect (progn ,@body)
         (dolist (role '("manager" "tester")) (when-let* ((b (get-buffer (format "*nm:profile %s*" role)))) (kill-buffer b)))
         (delete-directory neomoon-root t)))))

(ert-deftest neomoon-card-the-hosts-fields-go-over-the-registrys-and-a-role-without-any-has-a-card ()
  (neomoon-card-test--with
   (file "agent.json" "{\"host\": \"desk\", \"pronouns\": {\"subj\": \"they\", \"obj\": \"them\"}}")
   (file "manager.profile.json" "{\"looks_after\": \"The garden\", \"personality\": [\"Dry\"]}")
   (file "manager.svg" "<?xml version=\"1.0\"?>\n<svg viewBox=\"0 0 1 1\"><path/></svg>\n")
   (profiles)
   (let ((manager (text "manager")))
     (should (string-match-p "M Assistant\nthey/them · Manager of desk\n● Not running\n\nLOOKS AFTER\nThe garden\n\nPERSONALITY\n Dry \n\nGO TO THEM FOR\nWork\nNews\n\\'" manager)))
   (should (string-match-p "T Tester\nhe/him · Tester of desk\n● Not running\n\nLOOKS AFTER\nRuns the bench, every night\n\\'" (text "tester")))
   (should (equal "<svg viewBox=\"0 0 1 1\"><path/></svg>" (alist-get 'emblem (neomoon-card-profile "manager"))))
   ;; a remote has it from the look, as JSON made and read again
   (let ((doc (neomoon-state-decode (json-encode (neomoon-get "profiles")))))
     (should (equal doc (neomoon-get "profiles")))
     (neomoon-state-drop "profiles")
     (neomoon-state-load "look" `((profiles . ,doc)))
     (should (equal "The garden" (alist-get 'looks_after (neomoon-card-profile "manager")))))
   ;; a bad file is reported and costs only its own role its fields
   (file "tester.profile.json" "{")
   (let (said)
     (cl-letf (((symbol-function 'display-warning) (lambda (_ text &rest _) (push text said))))
       (profiles))
     (should (string-match-p "tester.profile.json" (car said)))
     (should (equal "The garden" (alist-get 'looks_after (neomoon-card-profile "manager")))))))

(ert-deftest neomoon-card-the-status-line-needs-no-task-record ()
  (neomoon-card-test--with
   (cl-flet ((says (session &rest more) (neomoon-state-load "session/tester" `((session . ,session) ,@more)) (cdr (neomoon-card--status "tester"))))
     (should (equal "Idle" (says '((state . "idle")))))
     (should (equal "Working" (says '((state . "running")))))
     (should (equal "Second job" (says '((state . "running")) '(todos . (((id . "a") (text . "First job") (state . "running"))
                                                                         ((id . "b") (text . "Second job") (state . "running"))
                                                                         ((id . "c") (text . "Over") (state . "completed")))))))
     (neomoon-state-load "tasks" '((tasks (a (id . "a") (kind . "agent") (title . "Fix it") (state . "running") (where . "tester") (started . 1) (item . 248))
                                          (b (id . "b") (kind . "cmd") (title . "cargo test") (state . "running") (where . "tester") (started . 2))
                                          (c (id . "c") (kind . "cmd") (title . "elsewhere") (state . "running") (where . "manager") (started . 3) (item . 1)))))
     (should (equal "Fix it" (says '((state . "running")))))
     (neomoon-state-load "tracker" '((tracker (\248 (title . "Fixing the restart")))))
     (should (equal "Fixing the restart (#248)" (says '((state . "idle")))))
     (should (equal "Waiting for you" (says '((state . "running")) '(permissions . (((state . "asked"))))))))))

(ert-deftest neomoon-card-the-stage-follows-the-focus-and-the-inspector-comes-and-goes ()
  (neomoon-card-test--with
   (let ((neomoon-region--defaults nil) (neomoon-region--homes nil) (neomoon-region--hidden nil) (neomoon-region-start-hidden nil)
         (display-buffer-alist display-buffer-alist))
     (cl-letf (((symbol-function 'neomoon-card--relay) #'ignore)) (neomoon-card-start))
     (save-window-excursion
       (unwind-protect
           (cl-flet ((stage () (buffer-name (window-buffer (neomoon-region-window 'stage)))))
             (neomoon-ui-set "focus" '((role . "tester")))
             (neomoon-region-apply 'wide)
             (should (equal "*nm:profile tester*" (stage)))
             (neomoon-ui-set "focus" '((role . "manager")))
             (neomoon-region-update)
             (should (equal "*nm:profile manager*" (stage)))
             (neomoon-state-inspect)
             (should (equal "*nm:inspect*" (buffer-name)))
             (neomoon-region-update)
             (should (equal "*nm:inspect*" (stage)))
             (neomoon-state-inspect)
             (should (equal "*nm:profile manager*" (stage))))
         (let ((ignore-window-parameters t)) (delete-other-windows))
         (when (get-buffer "*nm:inspect*") (kill-buffer "*nm:inspect*")))))))

;;; neomoon-card-test.el ends here
