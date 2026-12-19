;;; neomoon-stage-test.el --- scenes: validator, store, patches, binds, drawing, API -*- lexical-binding: t -*-

(require 'ert)
(require 'neomoon-stage)
(require 'neomoon-test-util)

(defconst neomoon-stage-test--root
  "{\"type\":\"col\",\"children\":[{\"type\":\"text\",\"id\":\"head\",\"text\":\"Build\"},{\"type\":\"bar\",\"id\":\"p\",\"label\":\"build\",\"value\":{\"bind\":\"stage.job.pct\"},\"max\":100},{\"type\":\"stepper\",\"id\":\"s\",\"steps\":[\"read\",\"patch\"],\"states\":[\"done\",\"now\"]},{\"type\":\"widget\",\"id\":\"go\",\"kind\":\"button\",\"label\":\"Go\"},{\"type\":\"widget\",\"id\":\"t\",\"kind\":\"toggle\",\"label\":\"Loud\"}]}")

(defmacro neomoon-stage-test--with (&rest body)
  "Run BODY on a fresh replica and a temporary root; `said' collects the events."
  (declare (indent 0))
  `(let ((neomoon-root (make-temp-file "nmstage" t)) (neomoon-state--docs (make-hash-table :test #'equal))
         (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-stage--rates (make-hash-table :test #'equal))
         (neomoon-stage--events (make-hash-table :test #'equal)) said)
     (unwind-protect
         (cl-letf (((symbol-function 'neomoon-op--transmit)
                    (lambda (rec) (push (list (alist-get 'role rec) (alist-get 'text rec)) said)))
                   ((symbol-function 'neomoon-region-pin) #'ignore)
                   ((symbol-function 'neomoon-region-window) #'ignore)
                   ((symbol-function 'get-buffer-window) (lambda (&rest _) t))
                   ((symbol-function 'get-buffer-window-list) (lambda (&rest _) nil)))
           ,@body)
       (delete-directory neomoon-root t))))

(defun neomoon-stage-test--refusal (thunk)
  "The (ERROR FIELD) THUNK is refused with."
  (condition-case e (progn (funcall thunk) nil) (neomoon-stage-refused (take 2 (cdr e)))))

(defun neomoon-stage-test--ack (ok &optional err)
  "The owner answers the newest op: accepted when OK, else refused for ERR."
  (neomoon-op--done (alist-get 'id (car (last (neomoon-op-list)))) ok err)
  (neomoon-state-flush))

(defun neomoon-stage-test--press (label)
  "Press the button LABEL of the current buffer."
  (goto-char (point-min)) (search-forward label) (backward-char 1) (neomoon-widget-press))

(ert-deftest neomoon-stage-show-stores-a-scene-and-replacing-bumps-its-version ()
  (neomoon-stage-test--with
    (should (= 1 (neomoon-stage-show "manager" "build" "Build" neomoon-stage-test--root)))
    (should (= 2 (neomoon-stage-show "manager" "build" "Build" neomoon-stage-test--root "pinned")))
    (should (equal (alist-get 'lifetime (neomoon-stage-scene "build")) "pinned"))
    (should (= 1 (length (neomoon-stage-scenes))))
    (should (equal (neomoon-stage-test--refusal (lambda () (neomoon-stage-show "other" "build" "x" neomoon-stage-test--root)))
                   '("not owner" "id")))))

(ert-deftest neomoon-stage-refuses-a-bad-tree-whole-and-names-the-field ()
  (neomoon-stage-test--with
    (let ((show (lambda (root) (lambda () (neomoon-stage-show "m" "x" "X" root)))))
      (should (equal (neomoon-stage-test--refusal (funcall show "{\"type\":\"blob\"}")) '("unknown type blob" "/root/type")))
      (should (equal (neomoon-stage-test--refusal (funcall show "{\"type\":\"text\"}")) '("text needs text" "/root/text")))
      (should (equal (neomoon-stage-test--refusal (funcall show "{\"type\":\"col\",\"children\":[{\"type\":\"text\",\"id\":\"a\",\"text\":\"1\"},{\"type\":\"text\",\"id\":\"a\",\"text\":\"2\"}]}"))
                     '("duplicate id a" "/root/children/1/id")))
      (should (equal (neomoon-stage-test--refusal (funcall show "{\"type\":\"text\",\"text\":{\"bind\":3}}")) '("bind is not a string" "/root/text")))
      (should (equal (neomoon-stage-test--refusal (funcall show "{\"type\":\"widget\",\"kind\":\"slider\"}"))
                     '("widget kind: one of button, toggle, check, selector, chips, meter" "/root/kind")))
      (should (equal (neomoon-stage-test--refusal (funcall show "nope")) '("not JSON" "root")))
      (should (equal (neomoon-stage-test--refusal (lambda () (neomoon-stage-show "m" "x" "X" neomoon-stage-test--root "forever")))
                     '("lifetime: one of turn, ephemeral, pinned, system" "lifetime")))
      (should-not (neomoon-stage-scenes)))))

(ert-deftest neomoon-stage-patch-is-all-or-none-by-id ()
  (neomoon-stage-test--with
    (neomoon-stage-show "m" "b" "B" neomoon-stage-test--root)
    (should (= 2 (neomoon-stage-patch "m" "b" "[{\"path\":\"/head/text\",\"set\":\"Done\"}]")))
    (should (equal (alist-get 'text (car (neomoon-stage--find (alist-get 'root (neomoon-stage-scene "b")) "head"))) "Done"))
    ;; the second op fails: the first is not applied either
    (should (neomoon-stage-test--refusal
             (lambda () (neomoon-stage-patch "m" "b" "[{\"path\":\"/head/text\",\"set\":\"X\"},{\"path\":\"/nope/text\",\"set\":\"Y\"}]"))))
    (should (equal (alist-get 'text (car (neomoon-stage--find (alist-get 'root (neomoon-stage-scene "b")) "head"))) "Done"))
    (should (= 2 (alist-get 'version (neomoon-stage-scene "b"))))
    ;; a list item appended by `-', then removed by id
    (neomoon-stage-patch "m" "b" "[{\"path\":\"/s/steps/-\",\"insert\":\"ship\"}]")
    (should (equal (alist-get 'steps (car (neomoon-stage--find (alist-get 'root (neomoon-stage-scene "b")) "s"))) '("read" "patch" "ship")))))

(ert-deftest neomoon-stage-patch-keeps-version-owner-and-rate-rules ()
  (neomoon-stage-test--with
    (neomoon-stage-show "m" "b" "B" neomoon-stage-test--root)
    (should (equal (neomoon-stage-test--refusal (lambda () (neomoon-stage-patch "m" "b" "[{\"path\":\"/head/text\",\"set\":\"x\"}]" 9)))
                   '("stale version" "if_version")))
    (should (equal (neomoon-stage-test--refusal (lambda () (neomoon-stage-patch "other" "b" "[{\"path\":\"/head/text\",\"set\":\"x\"}]")))
                   '("not owner" "id")))
    (let* ((now 100.0) (neomoon-stage-time-function (lambda () now)))
      (dotimes (_ neomoon-stage-max-rate) (neomoon-stage-patch "m" "b" "[{\"path\":\"/head/text\",\"set\":\"x\"}]"))
      (should (equal (neomoon-stage-test--refusal (lambda () (neomoon-stage-patch "m" "b" "[{\"path\":\"/head/text\",\"set\":\"y\"}]")))
                     '("too many patches a second" "ops")))
      (setq now 101.5)
      (should (neomoon-stage-patch "m" "b" "[{\"path\":\"/head/text\",\"set\":\"y\"}]")))))

(ert-deftest neomoon-stage-keeps-six-tabs-the-least-recently-used-goes ()
  (neomoon-stage-test--with
    (dotimes (i 7) (neomoon-stage-show "m" (format "s%d" i) "S" "{\"type\":\"text\",\"text\":\"x\"}"))
    (should (equal (mapcar (lambda (s) (alist-get 'id s)) (neomoon-stage-scenes)) '("s6" "s5" "s4" "s3" "s2" "s1")))
    (should (file-exists-p (neomoon-ui-file "stage-closed/s0")))
    (neomoon-stage-show "m" "p" "P" "{\"type\":\"text\",\"text\":\"x\"}" "pinned")
    (should (= 7 (length (neomoon-stage-scenes))))))

(ert-deftest neomoon-stage-close-is-for-the-owner-or-a-user-and-keeps-the-last-state ()
  (neomoon-stage-test--with
    (neomoon-stage-show "m" "b" "B" neomoon-stage-test--root)
    (should (neomoon-stage-test--refusal (lambda () (neomoon-stage-close "other" "b"))))
    (neomoon-stage-close "user" "b")
    (should-not (neomoon-stage-scene "b"))
    (should (file-exists-p (neomoon-ui-file "stage-closed/b")))))

(ert-deftest neomoon-stage-a-publish-redraws-only-the-node-bound-to-it ()
  (neomoon-stage-test--with
    (neomoon-stage-show "m" "b" "B" neomoon-stage-test--root)
    (neomoon-stage-publish "stage.job.pct" "40")
    (let ((buf (neomoon-view-open 'stage "b")))
      (unwind-protect
          (with-current-buffer buf
            (should (string-match-p "build.* 40" (neomoon-test-visible (buffer-string))))
            (should (string-match-p "✓ read" (neomoon-test-visible (buffer-string))))
            (neomoon-stage-publish "stage.job.pct" "80")
            (neomoon-state-flush)
            (should (equal neomoon-view-drawn '("p")))
            (should (string-match-p "build.* 80" (neomoon-test-visible (buffer-string)))))
        (kill-buffer buf)))))

(ert-deftest neomoon-stage-describe-says-the-value-of-the-node-at-point ()
  (neomoon-stage-test--with
    (neomoon-stage-show "m" "b" "B" neomoon-stage-test--root)
    (neomoon-stage-publish "stage.job.pct" "40")
    (let ((buf (neomoon-view-open 'stage "b")) said)
      (unwind-protect
          (with-current-buffer buf
            (goto-char (point-min)) (let ((case-fold-search nil)) (search-forward "build"))
            (cl-letf (((symbol-function 'message) (lambda (f &rest a) (setq said (apply #'format f a)))))
              (neomoon-stage-describe))
            (should (string-match-p "build.* 40" said))
            (goto-char (point-min))
            (should-error (neomoon-stage-describe) :type 'user-error))
        (kill-buffer buf)))))

(ert-deftest neomoon-stage-a-bind-may-go-into-a-published-object ()
  (neomoon-stage-test--with
    (neomoon-stage-publish "stage.job.p" "{\"phase\":\"link\"}")
    (should (equal (neomoon-stage--topic "stage.job.p.phase") "link"))
    (should-not (neomoon-stage--topic "stage.nothing.here"))
    (should (equal (neomoon-stage-test--refusal (lambda () (neomoon-stage-publish "other.x" "1"))) '("a stage. or state. topic" "topic")))))

(ert-deftest neomoon-stage-widget-presses-are-events-to-the-manager ()
  (neomoon-stage-test--with
    (neomoon-stage-show "m" "b" "B" neomoon-stage-test--root)
    (let ((buf (neomoon-view-open 'stage "b")))
      (unwind-protect
          (with-current-buffer buf
            (neomoon-stage-test--press "Go")
            (should (equal (car said) '("manager" "[stage b/go click t]")))
            (neomoon-stage-test--ack t)
            (should (string-match-p "\\[ \\] Loud" (neomoon-test-visible (buffer-string))))
            (neomoon-stage-test--press "Loud")
            (should (equal (car said) '("manager" "[stage b/t set true]")))
            (neomoon-stage-test--ack t)
            (should (string-match-p "\\[x\\] Loud" (neomoon-test-visible (buffer-string))))
            (neomoon-stage-test--press "Loud")
            (should (equal (car said) '("manager" "[stage b/t set false]"))))
        (kill-buffer buf)))
    (should (= 3 (length (alist-get 'events (neomoon-stage-get "b")))))))

(ert-deftest neomoon-stage-a-press-is-pending-at-the-node-and-a-refusal-leaves-it-as-it-was ()
  (neomoon-stage-test--with
    (neomoon-stage-show "m" "b" "B" neomoon-stage-test--root)
    (let ((buf (neomoon-view-open 'stage "b")))
      (unwind-protect
          (with-current-buffer buf
            (let ((before (buffer-string)))
              ;; a click: dim and inert while pending, a second press does nothing
              (neomoon-stage-test--press "Go")
              (should (string-match-p "… Go" (neomoon-test-visible (buffer-string))))
              (goto-char (point-min)) (search-forward "… Go")
              (should-not (get-text-property (1- (point)) 'neomoon-widget))
              ;; the owner refuses: the node is as before, with the reason on it
              (neomoon-stage-test--ack nil "owner said no")
              (should (string-match-p " Go .*✗ owner said no" (neomoon-test-visible (buffer-string))))
              (should-not (string-match-p "…" (neomoon-test-visible (buffer-string))))
              (neomoon-stage-test--press "Go")        ; pressed again: a new op replaces the refusal
              (should (= 1 (length (neomoon-op-list))))
              (neomoon-stage-test--ack t)
              (should (equal (buffer-string) before)))
            ;; a set: the value shows only once accepted; a refusal keeps the prior one
            (neomoon-stage-test--press "Loud")
            (should (string-match-p "… \\[ \\] Loud" (neomoon-test-visible (buffer-string))))
            (neomoon-stage-test--ack nil "no")
            (should (string-match-p "\\[ \\] Loud.*✗ no" (neomoon-test-visible (buffer-string))))
            (should-not (neomoon-widget-value "b" "t"))
            (neomoon-stage-test--press "Loud")
            (neomoon-stage-test--ack t)
            (should (eq (neomoon-widget-value "b" "t") t)))
        (kill-buffer buf)))))

(ert-deftest neomoon-stage-focus-puts-a-callout-on-a-node ()
  (neomoon-stage-test--with
    (neomoon-stage-show "m" "b" "B" neomoon-stage-test--root)
    (neomoon-stage-focus "b" "s" "look here")
    (should (string-match-p "patch.*◀ look here" (neomoon-stage-text (neomoon-stage-scene "b"))))
    (should (equal (neomoon-stage-test--refusal (lambda () (neomoon-stage-focus nil nil nil "x"))) '("target: file:PATH:FROM[-TO]" "target")))))

(ert-deftest neomoon-stage-focus-lights-lines-of-a-visited-file ()
  (neomoon-stage-test--with
    (let* ((file (expand-file-name "f.txt" neomoon-root)) (buf (progn (write-region "a\nb\nc\n" nil file) (find-file-noselect file))))
      (unwind-protect
          (progn (should (neomoon-stage-focus nil nil nil (format "file:%s:2-3" file)))
                 (should-not (neomoon-stage-focus nil nil nil "file:/nonexistent/x:1")))
        (kill-buffer buf)))))

(ert-deftest neomoon-stage-the-api-answers-json-and-refusals-are-data ()
  (neomoon-stage-test--with
    (let ((ok (neomoon-state-decode (neomoon-stage-call "stage show" `((id . "b") (title . "B") (root . ,neomoon-stage-test--root))))))
      (should (equal ok '((ok . t) (version . 1)))))
    (let ((one (aref (json-parse-string (neomoon-stage-call "stage list" nil)) 0)))
      (should (equal (gethash "id" one) "b"))
      (should (equal (gethash "owner_role" one) "manager")))
    (let ((got (neomoon-state-decode (neomoon-stage-call "stage get" '((id . "b"))))))
      (should (equal (alist-get 'patches got) 0))
      (should (string-match-p "Build" (alist-get 'text got))))
    (should (equal (neomoon-stage-refusal (cdr (condition-case e (neomoon-stage-call "stage patch" '((id . "b") (ops . "[]"))) (neomoon-stage-refused e))))
                   '((error . "ops: a non-empty list") (field . "ops"))))
    (should (equal (neomoon-state-decode (neomoon-stage-call "stage reset" nil)) '((drawn) (failed))))
    (should (member "stage close" (mapcar #'car neomoon-stage-api)))
    (should (= 9 (length neomoon-stage-api)))
    (should (cl-every (lambda (e) (assoc (car e) neomoon-api-entries)) neomoon-stage-api))
    ;; through the registry: a refusal is `err invalid' with the field as data
    (should (equal (neomoon-api-call '("stage" "close" "id" "nope"))
                   "err invalid\n{\"error\":\"no such scene\",\"field\":\"id\"}"))
    (should (string-prefix-p "ok\n" (neomoon-api-call '("stage" "list"))))))

(ert-deftest neomoon-stage-reset-draws-the-open-views-again ()
  (neomoon-stage-test--with
    (neomoon-stage-show "m" "b" "B" neomoon-stage-test--root)
    (let ((buf (neomoon-view-open 'stage "b")))
      (unwind-protect
          (should (equal (neomoon-stage-reset) (list (list (buffer-name buf)) nil)))
        (kill-buffer buf)))))

(ert-deftest neomoon-stage-scenes-survive-a-restart ()
  (neomoon-stage-test--with
    (neomoon-stage-restore)
    (neomoon-stage-show "m" "b" "B" neomoon-stage-test--root)
    (neomoon-state-flush)
    (neomoon-state--save "ui/stage" (neomoon-ui-file "stage")) ; the idle job's work
    (should (file-exists-p (neomoon-ui-file "stage")))
    (clrhash neomoon-state--docs)
    (setq neomoon-state--subs nil)
    (neomoon-stage-restore)
    (should (neomoon-stage-scene "b"))))

(ert-deftest neomoon-stage-relays-scenes-and-topics-read-only ()
  (neomoon-stage-test--with
    (neomoon-stage-show "m" "a" "A" neomoon-stage-test--root)
    (neomoon-stage-show "m" "b" "B" neomoon-stage-test--root)
    (neomoon-stage-publish "stage.job.pct" "42")
    (neomoon-stage--mirror-write)
    (let* ((json (with-temp-buffer (insert-file-contents (neomoon-service-file "emacs/next/stage.json"))
                                   (buffer-string)))
           (doc (neomoon-state-decode json)))
      (should (= 0 (alist-get 'rank (alist-get 'b (alist-get 'scenes doc)))))
      (should (= 42 (alist-get 'stage\.job\.pct (alist-get 'topics doc))))
      ;; the remote: same scenes in the same order, the topic where a bind finds it
      (clrhash neomoon-state--docs)
      (neomoon-state-load "stage" doc)
      (neomoon-stage--from-relay)
      (should (equal (mapcar (lambda (s) (alist-get 'id s)) (neomoon-stage-scenes)) '("b" "a")))
      (should (equal (alist-get 'title (neomoon-stage-scene "a")) "A"))
      (should-not (alist-get 'rank (neomoon-stage-scene "a")))
      (should (= 42 (neomoon-stage--topic "stage.job.pct"))))))

(ert-deftest neomoon-stage-registers-itself-and-restores-at-start ()
  (let ((props (alist-get 'neomoon-stage neomoon-apps--table)))
    (should props)
    (should (member '(neomoon-start-hook . neomoon-stage-restore) (plist-get props :points)))
    (should (memq 'neomoon-stage-closed-functions (plist-get props :offers)))))

;;; neomoon-stage-test.el ends here
