;;; neomoon-transcript-test.el --- reading a session: rows, blocks, widgets, the view, catch-up, keys and search -*- lexical-binding: t -*-

;; Four apps of one file: the transcript with the rows, components and widgets
;; it draws, the modal keys, the search and the catch-up reader.

(require 'ert)
(require 'cl-lib)
(require 'neomoon-frame)
(require 'neomoon-link)
(require 'neomoon-core)
(require 'neomoon-test-stub)
(require 'neomoon-test-util)
(require 'neomoon-transcript)
(require 'neomoon-phone)

(defvar neomoon-roles)


;;;; Blocks

(ert-deftest neomoon-transcript-blocks-steps-copy-and-choice-answers ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil) said
        (neomoon-widget-context '("r" . "m1:0")))
    (let ((s (neomoon-transcript-blocks-render "steps" "(steps (\"nu -c 'ls'\" \"lists\") (\"neom up\"))")))
      (with-temp-buffer (insert s) (goto-char (1+ (string-match "Copy" s))) (neomoon-widget-press))
      (should (equal (car kill-ring) "nu -c 'ls'")))
    (let ((s (neomoon-transcript-blocks-render "choice" "(choice \"Which?\" (a \"Option A\") (b \"Option B\") :pick a :why \"cheaper\")")))
      (cl-letf (((symbol-function 'neomoon-op-say) (lambda (role text &optional _) (push (list role text) said))))
        (with-temp-buffer (insert s) (goto-char (1+ (string-match "Option B" s))) (neomoon-widget-press)))
      (should (equal said '(("r" "[clicked b on m1:0] neomoon:click/b?state=done")))))
    ;; once the user's own block names an answer, the group is inert and the choice marked
    (neomoon-state-load "session/r" '((blocks ((type . "user") (text . "[clicked b on m1:0] neomoon:click/b?state=done")))))
    (let ((s (neomoon-test-visible (neomoon-transcript-blocks-render "choice" "(choice \"Which?\" (a \"Option A\") (b \"Option B\"))"))))
      (should (string-match-p "Option A +✓ Option B" s)))))

(ert-deftest neomoon-transcript-blocks-a-block-that-does-not-read-signals-and-never-evaluates ()
  (should-not (neomoon-transcript-blocks-render "nu" "ls"))
  (should-error (neomoon-transcript-blocks-render "status" "(done \"x\"") :type 'neomoon-transcript-blocks-bad)
  (should-error (neomoon-transcript-blocks-render "status" "(bogus \"x\")") :type 'neomoon-transcript-blocks-bad)
  (should-error (neomoon-transcript-blocks-render "status" "#.(setq neomoon-transcript-blocks-test-ran t)") :type 'neomoon-transcript-blocks-bad)
  (should-error (neomoon-transcript-blocks-render "progress" "no numbers here") :type 'neomoon-transcript-blocks-bad)
  (should-error (neomoon-transcript-blocks-render "choice" "(choice \"Q\")") :type 'neomoon-transcript-blocks-bad)
  (should-not (boundp 'neomoon-transcript-blocks-test-ran)))


;;;; Inline

(defun neomoon-transcript-inline-test--doc (text)
  "A session document with one reply block m1 holding TEXT."
  (json-serialize `((session . ((v . 1))) (turns . [((id . "t1") (n . 1) (state . "done") (started . 1.0))])
                    (blocks . [((id . "m1") (turn . "t1") (type . "text") (text . ,text) (state . "closed"))])
                    (permissions . []))))

(defmacro neomoon-transcript-inline-test--with (text &rest body)
  "Run BODY in the transcript of role r, whose one reply says TEXT, on the stub owner."
  (declare (indent 1))
  `(let ((neomoon-root (make-temp-file "nminline" t)) (neomoon-view--live nil) (neomoon-transcript--inline-seen (make-hash-table :test #'equal))
         (neomoon-op--inflight (make-hash-table :test #'equal)) (neomoon-op--resumed (make-hash-table :test #'equal))
         (neomoon-widget--answered (make-hash-table :test #'equal)))
     (unwind-protect
         (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) t))
                   ((symbol-function 'get-buffer-window-list) (lambda (&rest _) nil)))
           (neomoon-stub-with
             (setq neomoon-stub-answer #'neomoon-stub-owner)
             (neomoon-op-restore)
             (neomoon-stub-join sock (neomoon-transcript-inline-test--doc ,text))
             (let ((buf (neomoon-transcript-open "r")))
               (unwind-protect (with-current-buffer buf ,@body) (kill-buffer buf)))))
       (delete-directory neomoon-root t))))

(defun neomoon-transcript-inline-test--text () (neomoon-transcript-test--section 'chat))

(defun neomoon-transcript-inline-test--press (label &optional n)
  "Press the Nth (default first) widget whose text is LABEL."
  (goto-char (point-min))
  (dotimes (_ (or n 1)) (search-forward label))
  (backward-char 1)
  (neomoon-widget-press))

(defun neomoon-transcript-inline-test--settle ()
  "Wait until no op waits."
  (neomoon-stub-wait (lambda () (null (neomoon-op-list)))))

(ert-deftest neomoon-transcript-inline-a-click-answers-once-and-the-users-block-marks-it ()
  (neomoon-transcript-inline-test--with "Rebuild? [Yes](neomoon:click/yes) [No](neomoon:click/no)"
    (neomoon-transcript-inline-test--press "Yes")
    ;; pending, drawn as pending; pressing again sends nothing more
    (neomoon-transcript-inline-test--press "Yes")
    (neomoon-transcript-inline-test--settle)
    (should (= (length neomoon-stub-acts) 1))
    (should (equal (alist-get 'text (car neomoon-stub-acts)) "[clicked yes on m1] neomoon:click/yes?state=done"))
    (let ((text (neomoon-transcript-inline-test--text)))
      (should-not (string-match-p "clicked yes" text)))   ; the click is no chat row (#523)
    ;; the group is answered: No does nothing now
    (neomoon-transcript-inline-test--press "No")
    (should (= (length neomoon-stub-acts) 1))
    (should-not (neomoon-op-list))))

(ert-deftest neomoon-transcript-inline-a-click-taken-by-a-busy-session-is-drawn-so-and-not-sent-again ()
  (neomoon-transcript-inline-test--with "Rebuild? [Yes](neomoon:click/yes) [No](neomoon:click/no)"
    ;; busy: the answer's block comes with the next turn
    (cl-letf (((symbol-function 'neomoon-transcript--answers) #'ignore))
      (let ((old (progn (goto-char (point-min)) (search-forward "Yes") (get-text-property (1- (point)) 'neomoon-widget-act))))
        (neomoon-transcript-inline-test--press "Yes")
        (neomoon-transcript-inline-test--settle)
        (neomoon-state-flush)
        (neomoon-view-render)
        (should (string-match-p "… Yes" (neomoon-transcript-inline-test--text)))
        (puthash "click m1/yes" (- (float-time) 5) neomoon-widget--answered)   ; past the 2 s guard
        ;; the button as it was drawn before the press sends nothing either
        (neomoon-widget-run old)
        (neomoon-transcript-inline-test--press "Yes")
        (neomoon-transcript-inline-test--press "No")
        (neomoon-transcript-inline-test--settle)
        (should (= (length neomoon-stub-acts) 1))))))

(ert-deftest neomoon-transcript-inline-a-toggle-keeps-its-value-in-state-and-send-is-a-set ()
  (neomoon-transcript-inline-test--with "[Mute](neomoon:toggle?id=mute&on=0)"
    (neomoon-transcript-inline-test--press "off")
    (should (equal (neomoon-widget-value "m1" "mute") "on"))
    (should-not neomoon-stub-acts)               ; changing a value changes nothing outside the editor
    (neomoon-transcript-inline-test--press "Send")
    (neomoon-transcript-inline-test--settle)
    (should (string-match-p "\\`\\[set mute=on on m1\\]" (alist-get 'text (car neomoon-stub-acts))))
    (should (string-match-p "✓ sent" (neomoon-transcript-inline-test--text)))))

(ert-deftest neomoon-transcript-inline-slider-selector-and-checks ()
  (neomoon-transcript-inline-test--with (concat "[V](neomoon:slider?id=vol&value=4&min=0&max=10) "
                                "[S](neomoon:selector?id=sel&choice=a&choices=a,b) "
                                "[C](neomoon:checks?id=chk&choices=x,y&value=x)")
    (neomoon-transcript-inline-test--press "+")
    (should (= (neomoon-widget-value "m1" "vol") 5))
    (neomoon-transcript-inline-test--press "b")
    (should (equal (neomoon-widget-value "m1" "sel") "b"))
    (neomoon-transcript-inline-test--press "y")
    (should (equal (neomoon-widget-value "m1" "chk") "x,y"))
    (neomoon-transcript-inline-test--press "x")
    (should (equal (neomoon-widget-value "m1" "chk") "y"))))

(ert-deftest neomoon-transcript-inline-a-checklist-sends-any-number-of-its-rows-as-one-answer ()
  (neomoon-transcript-inline-test--with "Pick:\n```widgetry\n(checklist tune \"What?\" (power \"Power mode\" \"by the charger\" :on t) (charge \"Charge limit\") (kernel \"Kernel\" \"needs a reboot\"))\n```"
    (let ((text (neomoon-transcript-inline-test--text)))
      (dolist (want '("What\\?" "☑ Power mode +by the charger" "☐ Charge limit" "☐ Kernel +needs a reboot" "Send 1 of 3"))
        (should (string-match-p want text))))
    (neomoon-transcript-inline-test--press "Tick all")
    (should (equal (neomoon-widget-value "m1" "tune") "power,charge,kernel"))
    (neomoon-transcript-inline-test--press "Untick all")
    (should (string-match-p "Send none" (neomoon-transcript-inline-test--text)))
    (neomoon-transcript-inline-test--press "Kernel")
    (neomoon-transcript-inline-test--press "Power mode")   ; the answer has the order of the rows
    (should-not neomoon-stub-acts)
    (neomoon-transcript-inline-test--press "Send 2 of 3")
    (neomoon-transcript-inline-test--settle)
    (should (string-match-p "\\`\\[set tune=power,kernel on m1\\] neomoon:checks" (alist-get 'text (car neomoon-stub-acts))))
    (let ((text (neomoon-transcript-inline-test--text)))
      (should (string-match-p "☑ Power mode" text))
      (should (string-match-p "✓ sent" text)))))

(defun neomoon-transcript-inline-test--said ()
  "The text of the one answer sent."
  (neomoon-transcript-inline-test--settle)
  (should (= (length neomoon-stub-acts) 1))
  (alist-get 'text (car neomoon-stub-acts)))

(ert-deftest neomoon-transcript-inline-a-table-lines-up-its-columns-and-can-ask-for-one ()
  (dolist (form '((table d "Which?" :pick one ("Name") (a "A") (b "B")) (table d "Which?" ("Name") (a "A") (b "B") :pick one)
                  (table d "Which?" ("Name") (row a "A") (row b "B") :pick one)))
    (should (equal (neomoon-transcript--inline-form-spec '(table d "Which?" ("Name") :pick one (a "A") (b "B")))
                   (neomoon-transcript--inline-form-spec form))))
  (neomoon-transcript-inline-test--with "Pick:\n```widgetry\n(table niri \"Get it?\" :pick one (pin \"Pin it\" \"now\") (wait \"Wait\" \"a few days\"))\n```"
    (should (string-match-p "○ Pin it.*now\\(?:.\\|\n\\)*○ Wait.*a few days" (neomoon-transcript-inline-test--text))))
  (neomoon-transcript-inline-test--with "Pick:\n```widgetry\n(table disk \"Which?\" (\"Name\" \"Size\") :pick one (a \"cargo\" 12) (b \"node modules\" \"3 GB\" :on t))\n```"
    (let ((lines (split-string (substring-no-properties (neomoon-transcript-inline-test--text)) "\n")))
      (should (= (string-search "Size" (seq-find (lambda (l) (string-search "Size" l)) lines))
                 (string-search "12" (seq-find (lambda (l) (string-search "cargo" l)) lines))
                 (string-search "3 GB" (seq-find (lambda (l) (string-search "node" l)) lines)))))
    (neomoon-transcript-inline-test--press "cargo")
    (should (equal (neomoon-widget-value "m1" "disk") "a"))
    (neomoon-transcript-inline-test--press "Send")
    (should (string-prefix-p "[set disk=a on m1] neomoon:checks" (neomoon-transcript-inline-test--said)))))

(ert-deftest neomoon-transcript-inline-a-ranking-sends-its-order ()
  (neomoon-transcript-inline-test--with "Order:\n```widgetry\n(ranking ord \"First?\" (a \"One\" \"the first\") (b \"Two\") (c \"Three\"))\n```"
    (neomoon-transcript-inline-test--press "▲" 1)   ; the first cannot go up
    (should-not (neomoon-widget-value "m1" "ord"))
    (neomoon-transcript-inline-test--press "▲" 3)
    (should (equal (neomoon-widget-value "m1" "ord") "a,c,b"))
    (neomoon-transcript-inline-test--press "▼" 1)
    (should (string-match-p "1\\. Three\\(?:.\\|\n\\)*2\\. One  the first\\(?:.\\|\n\\)*3\\. Two" (neomoon-transcript-inline-test--text)))
    (neomoon-transcript-inline-test--press "Send")
    (should (string-prefix-p "[set ord=c,a,b on m1] neomoon:ranking" (neomoon-transcript-inline-test--said)))))

(ert-deftest neomoon-transcript-inline-a-text-field-sends-what-was-typed-in-full ()
  (neomoon-transcript-inline-test--with "Name:\n```widgetry\n(text name \"Name\" \"for the box\")\n```"
    (neomoon-transcript-inline-test--press "Send")   ; empty: nothing to send
    (should-not (neomoon-op-list))
    (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "My [old] laptop ")))
      (neomoon-transcript-inline-test--press "for the box"))
    (neomoon-transcript-inline-test--press "Send")
    (let ((said (neomoon-transcript-inline-test--said)) (text (neomoon-transcript-inline-test--text)))
      (should (string-match-p "\\`\\[set name=My_old_laptop on m1\\] neomoon:text[^ \n]*\nname: My \\[old\\] laptop\\'" said))
      (should (neomoon-transcript--click-p `((text . ,said))))
      (should (string-match-p "My \\[old\\] laptop" text))
      (should (string-match-p "✓ sent" text)))
    ;; words of the user's own after a click stay a message
    (should-not (neomoon-transcript--click-p '((text . "[clicked a on m1]\nnote: wait"))))))

(ert-deftest neomoon-transcript-inline-a-form-sends-all-its-widgets-at-once ()
  (neomoon-transcript-inline-test--with "Set up:\n```widgetry\n(form box \"New box\" (text name \"Name\" :value \"demo\") (toggle ssh \"SSH\") (checklist parts \"Parts\" (a \"One\" :on t) (b \"Two\")) (ranking ord \"Order\" (x \"X\") (y \"Y\")))\n```"
    (should (= 1 (cl-count-if (lambda (l) (string-search "Send" l)) (split-string (neomoon-transcript-inline-test--text) "\n"))))
    (neomoon-transcript-inline-test--press "off")
    (neomoon-transcript-inline-test--press "Send")
    (should (equal (neomoon-transcript-inline-test--said)
                   "[set name=demo ssh=on parts=a ord=x,y on m1] neomoon:form?id=box&state=done\nname: demo"))
    ;; what was answered, in plain text
    (should (string-match-p "Name +demo\n.*SSH +on\n.*Parts +One\n.*Order +X, Y +✓ sent" (neomoon-transcript-inline-test--text)))))

(ert-deftest neomoon-transcript-inline-a-wrong-form-says-why ()
  (let ((neomoon-transcript--inline-seen (make-hash-table :test #'equal)) (neomoon-report-functions nil))
    (pcase-dolist (`(,form . ,why) '(("(form f \"F\")" . "needs widgets") ("(form f \"F\" (secret s \"S\"))" . "cannot hold a secret")
                                     ("(form f \"F\" (toggle a \"A\") (toggle a \"B\"))" . "there twice")
                                     ("(table t \"T\" (\"Name\"))" . "needs rows") ("(ranking r \"R\" (a \"x\") (a \"y\"))" . "there twice")))
      (should (string-match-p why (neomoon-transcript-inline-fence "widgetry" form))))))

(defconst neomoon-transcript-repair-test--broken
  "(form game \"Game\" (choice src \"Source\" (own \"Own\" \"no service\") (arrpc \"arRPC\" \"one more\")) (toggle deck \"Deck\" :on t))")
(defconst neomoon-transcript-repair-test--good
  "(form game \"Game\" (table src \"Source\" (\"\" \"\") :pick one (own \"Own\" \"no service\") (arrpc \"arRPC\" \"one more\")) (toggle deck \"Deck\" :on t))")

(ert-deftest neomoon-transcript-repair-is-refused-unless-it-says-the-same ()
  (let ((old neomoon-transcript-repair-test--broken) (good neomoon-transcript-repair-test--good))
    (should-not (neomoon-transcript--repair-refused old good))
    (should (neomoon-transcript--repair-refused old (substring good 0 -9)))   ; an answer that was cut
    (pcase-dolist (`(,from ,to ,why) '(("\"Own\"" "\"Mine\"" "text that was not there") ("(arrpc \"arRPC\" \"one more\")" "" "text is missing")
                                       ("(own" "(self" "word that was not there") (" :on t" "" "not as it was")))
      (should (string-match-p why (neomoon-transcript--repair-refused old (string-replace from to good)))))
    ;; a keyword no widget has goes
    (should-not (neomoon-transcript--repair-refused "(table t \"T\" :single t (a \"A\" :on t) (b \"B\"))" "(table t \"T\" :pick one (a \"A\" :on t) (b \"B\"))"))
    (let ((old "(button wipe \"Wipe\" :confirm hold) (button keep \"Keep\")"))
      (should-not (neomoon-transcript--repair-refused old "(buttons (wipe \"Wipe\" :confirm hold) (keep \"Keep\"))"))
      (dolist (bad '("(buttons (wipe \"Wipe\") (keep \"Keep\"))" "(buttons (wipe \"Wipe\") (keep \"Keep\" :confirm hold))"))
        (should (string-match-p "not as it was" (neomoon-transcript--repair-refused old bad)))))))

(defmacro neomoon-transcript-repair-test--with (answers &rest body)
  "Run BODY in a transcript with the broken form; the service says ANSWERS in turn.
`asked' counts the asks and `reports' holds the kinds reported."
  (declare (indent 1))
  `(let* ((neomoon-transcript--repairs nil) (neomoon-source--watches nil) (answers ,answers) (asked 0) reports
          (neomoon-report-functions (list (lambda (kind &rest _) (push kind reports)))))
     (cl-letf (((symbol-function 'neomoon-heal--active-p) (lambda () t))
               ((symbol-function 'neomoon-source-watch) #'neomoon-source-read)
               ((symbol-function 'neomoon-transcript--haiku)
                (lambda (_system _prompt callback)
                  (cl-incf asked)
                  (let ((answer (pop answers))) (neomoon-defer (lambda () (funcall callback answer)))))))
       (neomoon-transcript-inline-test--with (format "Pick:\n```widgetry\n%s\n```" neomoon-transcript-repair-test--broken)
         ,@body))))

(defun neomoon-transcript-repair-test--until (text)
  "Draw the transcript until it says TEXT."
  (neomoon-stub-wait (lambda () (neomoon-view-mark-dirty (current-buffer)) (neomoon-view-render)
                       (string-match-p text (neomoon-transcript-inline-test--text)))))

(ert-deftest neomoon-transcript-repair-draws-the-block-again-and-asks-once ()
  (neomoon-transcript-repair-test--with (list nil neomoon-transcript-repair-test--good)
    (neomoon-transcript-repair-test--until "arRPC")
    (should (= asked 2))                        ; the first try had no answer
    (should (equal reports '(warning)))
    ;; a restart: the stored repair is read, nothing is asked
    (setq neomoon-transcript--repairs nil)
    (neomoon-state-drop "widget-repairs")
    (neomoon-view-mark-dirty (current-buffer))
    (neomoon-view-render)
    (should (string-match-p "repairing…" (neomoon-transcript-inline-test--text)))
    (neomoon-transcript-repair-test--until "arRPC")
    (should (= asked 2))
    (neomoon-transcript-inline-test--press "arRPC")
    (neomoon-transcript-inline-test--press "Send")
    (should (string-prefix-p "[set src=arrpc deck=on on m1]" (neomoon-transcript-inline-test--said)))))

(ert-deftest neomoon-transcript-repair-on-a-remote-client-draws-what-the-desktop-stored ()
  (let ((able (symbol-function 'neomoon-can)))
    (cl-letf (((symbol-function 'neomoon-can) (lambda (what) (and (not (eq what 'files)) (funcall able what)))))
      (neomoon-transcript-repair-test--with nil
        (should (string-match-p "⚠ widgetry not drawn" (neomoon-transcript-inline-test--text)))
        (neomoon-state-load "widget-repairs"
                            `((,(intern (concat "m1/" (substring (md5 neomoon-transcript-repair-test--broken) 0 10)))
                               (text . ,neomoon-transcript-repair-test--good))))
        (neomoon-state-flush)
        (neomoon-view-flush)
        (should (string-match-p "arRPC" (neomoon-transcript-inline-test--text)))
        (should-not (string-match-p "not drawn" (neomoon-transcript-inline-test--text)))
        (should (= asked 0))))))

(ert-deftest neomoon-transcript-repair-that-cannot-be-made-leaves-the-warning ()
  (pcase-dolist (`(,said . ,n) '((("IMPOSSIBLE") . 1) (("(toggle a \"B\")" "(toggle a \"B\")") . 2)))
    (neomoon-transcript-repair-test--with said
      (neomoon-transcript-repair-test--until "⚠ widgetry not drawn")
      (neomoon-view-mark-dirty (current-buffer))
      (neomoon-view-render)
      (should (= asked n))
      (should (equal reports '(unhandled))))))

(ert-deftest neomoon-transcript-repair-waits-for-the-end-of-the-reply ()
  (neomoon-transcript-repair-test--with (list neomoon-transcript-repair-test--good)
    (neomoon-transcript-repair-test--until "arRPC")
    (neomoon-state-load "session/r" '((blocks ((id . "m2") (state . "open")))))
    (cl-letf (((symbol-function 'neomoon-defer) (lambda (&rest _) (error "It asked"))) (neomoon-widget-context '("r" . "m2")))
      (should (equal "repairing…" (substring-no-properties
                                   (neomoon-transcript-inline-fence "widgetry" neomoon-transcript-repair-test--broken)))))))

(ert-deftest neomoon-transcript-inline-a-widgetry-block-and-a-component-in-a-reply ()
  (neomoon-transcript-inline-test--with "Pick:\n```widgetry\n(buttons (go \"Go\") (stop \"Stop\"))\n```\n```status\n(done \"Build\" \"3 s\")\n```\nafter"
    (neomoon-transcript-inline-test--press "Stop")
    (neomoon-transcript-inline-test--settle)
    (should (equal (alist-get 'text (car neomoon-stub-acts)) "[clicked stop on m1] neomoon:click/stop?state=done"))))

(ert-deftest neomoon-transcript-inline-a-block-that-does-not-draw-shows-its-source-and-says-so-once ()
  (neomoon-transcript-inline-test--with "```status\n(oops\n```\n[B](neomoon:click/bad id)"
    (let (signals)
      (add-hook 'neomoon-report-functions (lambda (_kind source message &rest _) (push (cons source message) signals)))
      (neomoon-view-render)
      (neomoon-view-render)
      (remove-hook 'neomoon-report-functions (car neomoon-report-functions))
      (let ((text (neomoon-transcript-inline-test--text)))
        (should (string-match-p "(oops" text))
        (should (string-match-p "⚠ status not drawn" text))
        (should (string-match-p "bad id" text)))
      (should (= (length signals) 0)))))        ; the first draw happened before the hook was added

(ert-deftest neomoon-transcript-inline-the-failure-is-signalled-once-however-often-it-is-drawn ()
  (let* (signals (neomoon-transcript--inline-seen (make-hash-table :test #'equal))
         (neomoon-report-functions (list (lambda (_kind source message &rest _) (push (cons source message) signals)))))
    (dotimes (_ 3) (neomoon-transcript-inline-fence "status" "(oops"))
    (dotimes (_ 2) (neomoon-transcript-inline-link "x" "neomoon:link?id=l"))
    (should (= (length signals) 2))
    (should (eq (car (nth 0 signals)) 'link))))

(ert-deftest neomoon-transcript-inline-a-web-link-opens-only-a-web-url ()
  (let ((neomoon-widget-context '("r" . "m1")) opened)
    (cl-letf (((symbol-function 'browse-url) (lambda (u) (push u opened))))
      (with-temp-buffer
        (insert (neomoon-transcript-inline-link "Docs" "neomoon:link?url=https%3A%2F%2Fexample.org%2Fa"))
        (goto-char 2) (neomoon-widget-press)
        (should (equal opened '("https://example.org/a")))))
    (let ((neomoon-transcript--inline-seen (make-hash-table :test #'equal)))
      (should (eq (get-text-property 0 'face (neomoon-transcript-inline-link "Bad" "neomoon:link?url=javascript%3Aalert(1)")) 'neomoon-error)))
    (should-not (neomoon-transcript-inline-link "x" "https://example.org"))))

;; Secrets

(ert-deftest neomoon-transcript-a-secret-goes-into-the-inbox-and-only-its-name-to-the-role ()
  (let* ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (dir (file-name-as-directory (make-temp-file "secrets" t))) (neomoon-transcript-secrets-dir dir)
         (file (concat dir "cachix-token")) (neomoon-widget--answered (make-hash-table :test #'equal))
         (neomoon-widget-context '("r" . "m1:0")) typed said kept cleared (kill-ring nil)
         (press (lambda (s)
                  (with-temp-buffer (insert s) (goto-char (1+ (string-match "Enter secret" s))) (neomoon-widget-press) (push (buffer-string) kept)))))
    (unwind-protect
        (cl-letf (((symbol-function 'read-passwd) (lambda (&rest _) (should-not history-add-new-input) (setq cleared nil) (copy-sequence typed)))
                  ((symbol-function 'clear-this-command-keys) (lambda (&rest _) (setq cleared t)))
                  ((symbol-function 'neomoon-op-say) (lambda (role text &rest _) (push (list role text) said))))
          (dolist (s (list (neomoon-transcript-inline-link "Cachix write token" "neomoon:secret/cachix-token")
                           (neomoon-transcript--inline-form "(secret cachix-token \"Cachix write token\")")))
            (should (string-match-p "Cachix write token" s))
            ;; left empty: nothing is kept or said
            (setq typed "" said nil) (funcall press s)
            (should-not (or said (file-exists-p file)))
            (setq typed "hünter2") (clrhash neomoon-widget--answered) (funcall press s)
            (should (equal (with-temp-buffer (insert-file-contents file) (buffer-string)) "hünter2"))
            (should (= (file-modes file) #o600))
            (should cleared)   ; the recent keys held it in Neomacs, and the history
            (should (equal said '(("r" "[set cachix-token=saved on m1:0] neomoon:secret?id=cachix-token&value=saved&state=done"))))
            (should-not (string-match-p "hünter2" (format "%S %S %S" kept kill-ring said)))
            (delete-file file))
          ;; answered: the button is spent
          (neomoon-state-load "session/r" '((blocks ((type . "user") (text . "[set cachix-token=saved on m1:0] x")))))
          (should (string-match-p "✓ saved" (neomoon-transcript-inline-link "T" "neomoon:secret/cachix-token")))
          ;; a name that is a path is no name; without the inbox there is nothing to press
          (should (eq (get-text-property 0 'face (neomoon-transcript-inline-link "T" "neomoon:secret/..")) 'neomoon-error))
          (let ((neomoon-transcript-secrets-dir (concat dir "none/")))
            (should (string-match-p "only in the desktop" (neomoon-transcript-inline-link "T" "neomoon:secret/other")))))
      (delete-directory dir t))))

(ert-deftest neomoon-transcript-inline-only-a-reply-with-widgets-carries-state ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (should-not (neomoon-transcript-inline-state "r" '((id . "m1") (text . "plain [a](https://x.y) text"))))
    (should (neomoon-transcript-inline-state "r" '((id . "m1") (text . "[Y](neomoon:click/y)"))))
    (should (neomoon-transcript-inline-state "r" '((id . "m1") (text . "```status\n(done \"x\")\n```"))))
    ;; the same string asked twice (the second answer is the remembered one), and a changed one
    (let ((text (concat "[Y](neomoon:" "click/y)")))
      (dotimes (_ 2) (should (neomoon-transcript-inline-state "r" `((id . "m1") (text . ,text)))))
      (should (neomoon-transcript-inline-state "r" `((id . "m1") (text . ,(copy-sequence text)))))
      (should-not (neomoon-transcript-inline-state "r" `((id . "m1") (text . ,(copy-sequence "plain"))))))))

(ert-deftest neomoon-transcript-inline-an-image-under-the-root-is-drawn-in-a-reply-only ()
  (let* ((neomoon-root (make-temp-file "nmimage" t)) (neomoon-transport 'local)
         (file (expand-file-name "shots/a.png" neomoon-root)) (out (make-temp-file "nmout" nil ".png")))
    (unwind-protect
        (progn
          (make-directory (file-name-directory file) t)
          (write-region "x" nil file nil 'silent)
          (write-region "x" nil (expand-file-name "shots/a.txt" neomoon-root) nil 'silent)
          (let* ((neomoon-widget-context '("r" . "m1"))
                 (s (neomoon-md-render (format "look\n![the login](%s)" file)))
                 (at (string-match "\u00a0\nthe login" s)) (spec (get-text-property at 'display s)))
            (should (equal (substring-no-properties s) "look\n\u00a0\nthe login"))
            (should (eq (car spec) 'image))
            (should (equal (plist-get (cdr spec) :file) (file-truename file)))
            (should (eq (plist-get (cdr spec) :type) 'png))
            (should (>= (plist-get (cdr spec) :max-width) 50))
            (should (equal (get-text-property at 'neomoon-image s) (file-truename file)))
            ;; the open link names the same file
            (should (get-text-property 0 'display
                                       (neomoon-md-render (format "![](neomoon:open?path=%s)" (url-hexify-string file)))))
            ;; so does the path it has in a role's sandbox
            (should (equal (get-text-property 0 'neomoon-image (neomoon-md-render (format "![](/home/role/%s/shots/a.png)" (file-name-nondirectory neomoon-root))))
                           (file-truename file)))
            ;; not a picture, missing, outside the root, a URL: the dim line
            (dolist (target (list (expand-file-name "shots/a.txt" neomoon-root) (expand-file-name "no.png" neomoon-root)
                                  out "https://example.org/a.png" "shots/a.png"))
              (should (equal (substring-no-properties (neomoon-md-render (format "![c](%s)" target)))
                             (format "c (image not reachable: %s)" target))))
            ;; a device has none of the host's files
            (let ((neomoon-transport 'remote))
              (should (string-match-p "image not reachable" (neomoon-md-render (format "![c](%s)" file))))))
          ;; text that is not a reply draws no picture
          (should (string-match-p "image not reachable" (neomoon-md-render (format "![c](%s)" file)))))
      (delete-directory neomoon-root t) (delete-file out))))


;; Batch Emacs measures no image: SIZE stands for `image-size', nil for one that fails.
(defmacro neomoon-transcript-test--picture (size caption &rest body)
  "Run BODY with `s' the drawing of a picture of SIZE over CAPTION, in lines 20 pixels high."
  (declare (indent 2))
  `(let* ((neomoon-root (make-temp-file "nmimage" t)) (neomoon-transport 'local) (neomoon-widget-context '("r" . "m1"))
          (file (expand-file-name "a.png" neomoon-root)))
     (unwind-protect
         (cl-letf (((symbol-function 'image-size) (lambda (&rest _) (or ,size (error "No window system"))))
                   ((symbol-function 'frame-char-height) (lambda (&rest _) 20)))
           (write-region "x" nil file nil 'silent)
           (let ((s (neomoon-transcript-inline-image ,caption file))) ,@body))
       (delete-directory neomoon-root t))))

(defun neomoon-transcript-test--rows (s)
  "The display of each row of the picture in S."
  (cl-loop for line in (split-string s "\n") for d = (and (not (string-empty-p line)) (get-text-property 0 'display line)) when d collect d))

(ert-deftest neomoon-transcript-inline-a-tall-picture-is-rows-of-a-line-each ()
  "One line of 60 % of the window locked the scrolling to it (the user, 12-31)."
  (neomoon-transcript-test--picture '(300 . 407) "cap"
    (let* ((rows (neomoon-transcript-test--rows s)) (slices (mapcar #'car rows)) (y 0))
      (should (= (length rows) 19))
      (dolist (slice slices)              ; whole pixels, each row from where the last ended
        (pcase-let ((`(slice 0 ,top 300 ,height) slice))
          (should (eql top y)) (should (<= 21 height 22)) (setq y (+ top height))))
      (should (= y 407))
      (should (cl-every (lambda (r) (eq (cadr r) (cadr (car rows)))) rows))   ; one image, loaded once
      (dotimes (i (string-search "\ncap" s))
        (should (equal (get-text-property i 'neomoon-image s) (file-truename file)))))))

(ert-deftest neomoon-transcript-inline-a-picture-of-unknown-size-is-no-taller-than-a-line ()
  (neomoon-transcript-test--picture nil "cap"
    (let ((rows (neomoon-transcript-test--rows s)))
      (should (= (length rows) 1))
      (should (eq (caar rows) 'image))
      (should (= (plist-get (cdar rows) :max-height) 20)))))

(ert-deftest neomoon-transcript-inline-a-reply-keeps-the-picture-at-its-ends ()
  "The blank ends of a message are dropped; a picture's rows are not blank."
  (neomoon-transcript-test--picture '(300 . 407) ""
    (should (= (length (neomoon-transcript-test--rows (neomoon-transcript-logged (concat s "\n") nil "12:00" "o" "x"))) 19))))

(ert-deftest neomoon-transcript-inline-a-picture-fits-beside-the-margin-of-a-reply ()
  "Neomacs draws nothing of a slice that is too wide for its line (12-31)."
  (cl-letf (((symbol-function 'frame-pixel-width) (lambda (&rest _) 1000)) ((symbol-function 'frame-char-width) (lambda (&rest _) 10)))
    (neomoon-transcript-test--picture '(300 . 407) "cap"
      (let ((image (cadr (car (neomoon-transcript-test--rows s)))))
        (should (<= (+ (* 10 (neomoon-transcript-token :cols :speaker)) (plist-get (cdr image) :max-width)) 1000))))))


;;;; Transcript

;; The fixtures (edits, toolrows) are session documents the owner would
;; publish (fixtures/NAME.state.json).

(defconst neomoon-transcript-test--dir
  (file-name-directory (or load-file-name buffer-file-name)))

(defun neomoon-transcript-test--section (which)
  "The visible text of the section WHICH of this transcript: `chat', `middle'
(Live, without the rule) or `commands' (without its rule)."
  (let ((mid (neomoon-transcript--middle))
        (live (or (seq-some (lambda (c) (and (eq (neomoon-transcript--section (nth 1 c)) 'live) (neomoon-view-pos (car c))))
                            neomoon-view--cells)
                  (neomoon-transcript--middle))))
    (neomoon-test-visible (pcase which
                       ('chat (buffer-substring (point-min) live))
                       ('middle (buffer-substring live mid))
                       ('commands (buffer-substring (save-excursion (goto-char mid) (forward-line 1) (point))
                                                    (point-max)))))))

(defun neomoon-transcript-test--session (marker)
  "The `session' part of a document read up to MARKER, or to the mark held by now."
  (let ((mark (or (neomoon-transcript--catchup-marker "manager") marker)))
    `(session ,@(and mark `((read . ,mark))))))

(defun neomoon-transcript-test--mark (id)
  "Make ID the mark of manager, as a delta of the owner does."
  (neomoon-state-apply "session/manager" 'set '("session" "read") id)
  (neomoon-state-flush))

(defmacro neomoon-transcript-test--with (name &rest body)
  "Run BODY with fixture NAME loaded as the session of role manager, in UTC-5."
  (declare (indent 1))
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
         (neomoon-state--subs nil) (neomoon-view--live nil))
     (set-time-zone-rule "EST5")
     (neomoon-state-load "roles" '((manager . "Manager")))
     (unwind-protect
         (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) t))
                   ((symbol-function 'get-buffer-window-list) (lambda (&rest _) nil))
                   ((symbol-function 'neomoon-shim-send) (lambda (&rest _) "o")))
           (neomoon-state-load "session/manager"
                          (neomoon-test-json (expand-file-name ,(format "fixtures/%s.state.json" name)
                                                          neomoon-transcript-test--dir)))
           (let ((buf (neomoon-transcript-open "manager")))
             (unwind-protect (with-current-buffer buf ,@body) (kill-buffer buf))))
       (neomoon-sched-cancel 'neomoon-transcript-prefetch)
       (set-time-zone-rule nil))))

(defun neomoon-transcript-test--text () (neomoon-test-visible (buffer-string)))

(ert-deftest neomoon-transcript-a-calls-dot-says-how-it-stands ()
  (let ((call '((tool . "Bash") (input (command . "ls")))) (dot #'neomoon-transcript--tools-dot))
    (should (equal (funcall dot call nil) '(:agent nil)))
    (should (equal (funcall dot call nil "running" t) '(:pending t)))
    (should (equal (funcall dot call nil "interrupted") '(:muted nil)))
    (should (equal (funcall dot '((state . "open") . ,call) nil) '(:muted nil)))
    (should (equal (funcall dot call '((ok . t) (text . "x")) "interrupted") '(:ok t)))
    (should (equal (funcall dot call '((ok . :false) (text . "Exit code 1"))) '(:error t)))
    (should (equal (funcall dot '((tool . "Agent")) '((ok . t) (text . "Async agent launched successfully."))) '(:agent nil)))
    (should (equal (funcall dot '((tool . "Agent")) '((ok . t) (text . "Done."))) '(:ok t)))
    ;; the permission is found by its call's input
    (let ((asked (lambda (input) (plist-get (nth 3 (cadr (neomoon-transcript--running-nodes (list (list "c1" 'tool call nil)) `(((state . "asked") (input . ,input)))))) :asked))))
      (should (funcall asked '((command . "ls"))))
      (should-not (funcall asked '((command . "pwd")))))))

(ert-deftest neomoon-transcript-folds-keep-the-body-in-the-buffer-and-make-a-diff-only-when-open ()
  (neomoon-transcript-test--with "edits"
    (let ((body "file_path: /w/run.nu"))
      (should-not (string-match-p body (neomoon-transcript-test--text)))
      (should (string-match-p body (buffer-string)))           ; folded, not absent
      (goto-char (neomoon-view-pos "m1:0"))
      ;; 40 folded diffs took 2 s of one flush (task 22)
      (let* (made (neomoon-transcript-tools-input-functions (list (lambda (b) (push (alist-get 'id b) made) "THE DIFF\n"))))
        (neomoon-view-clear)
        (should-not made)
        (goto-char (neomoon-view-pos "m1:0"))
        (neomoon-transcript-fold)
        (should (equal made '("m1:0")))
        (should (string-match-p "THE DIFF" (neomoon-transcript-test--text)))
        (neomoon-transcript-fold)
        (should-not (string-match-p "THE DIFF" (buffer-string))))
      (neomoon-transcript-fold)
      (should (string-match-p body (neomoon-transcript-test--text)))
      ;; a redraw draws the body as the remembered state says
      (neomoon-view-clear)
      (should (string-match-p body (neomoon-transcript-test--text)))
      (neomoon-transcript-fold-all)
      (should-not (string-match-p body (neomoon-transcript-test--text)))
      (should-not (neomoon-get "ui/folds"))
      (neomoon-transcript-fold-all)
      (should (string-match-p body (neomoon-transcript-test--text)))
      (should (alist-get 'm1:0 (neomoon-get "ui/folds"))))))

(ert-deftest neomoon-transcript-fold-keys-step-by-command-row-and-go-to-the-parent ()
  (neomoon-transcript-test--with "toolrows"
    (goto-char (neomoon-view-pos "rule"))
    (neomoon-transcript-command-next)
    (let ((first (neomoon-view-key-at)))
      (should (neomoon-transcript--command-p))
      (should (= (point) (neomoon-view-pos first)))
      (neomoon-transcript-command-next)
      (should-not (equal (neomoon-view-key-at) first))
      (neomoon-transcript-command-previous)
      (should (equal (neomoon-view-key-at) first))
      (neomoon-transcript-fold-parent)
      (should (= (point) (neomoon-view-pos "rule")))
      (neomoon-transcript-fold-parent)
      (should (= (point) (neomoon-view-pos "rule"))))
    (dolist (k '(("TAB" . neomoon-transcript-tab) ("<backtab>" . neomoon-transcript-button-previous) ("z a" . neomoon-transcript-fold) ("C-<tab>" . neomoon-transcript-fold-all) ("^" . neomoon-transcript-fold-parent)
                 ("M-n" . neomoon-view-node-next) ("M-p" . neomoon-view-node-prev)))
      (should (eq (keymap-lookup (neomoon-view-keymap 'transcript) (car k)) (cdr k))))))

(ert-deftest neomoon-transcript-tab-on-an-arrow-opens-its-own-row ()
  "The hidden text of the row above ends where the arrow is drawn (12-26)."
  (neomoon-transcript-test--with "edits"
    (let* ((rows (cl-loop for c in neomoon-view--cells when (eq (car-safe (nth 1 c)) 'tool) collect (car c)))
           (above (nth 0 rows)) (row (nth 1 rows)))
      (goto-char (1- (neomoon-view-pos row)))
      (should (invisible-p (point)))
      (should (equal (neomoon-view-key-at) above))
      (neomoon-transcript-tab)
      (should (alist-get (intern row) (neomoon-get "ui/folds")))
      (should-not (alist-get (intern above) (neomoon-get "ui/folds"))))))

(ert-deftest neomoon-transcript-tab-goes-round-the-buttons-on-screen-and-ret-presses ()
  (save-window-excursion
    (with-temp-buffer
      (set-window-buffer nil (current-buffer))
      (let (pressed a b c)
        (cl-flet ((button (label) (prog1 (point) (insert (neomoon-widget-button label 'chip (lambda () (push label pressed)))))))
          (insert "text ") (setq a (button "A")) (setq b (button "B"))   ; side by side
          (insert "\n" (propertize (concat (neomoon-widget-button "Folded" 'chip #'ignore) "\n") 'invisible t))
          (setq c (button "C")) (insert "\n"))
        (cl-letf (((symbol-function 'window-end) (lambda (&rest _) (point-max))))
          (goto-char (point-min))
          (should (equal (mapcar (lambda (_) (neomoon-transcript-button-next) (point)) '(1 2 3 4)) (list a b c a)))
          (should (equal (mapcar (lambda (_) (neomoon-transcript-button-previous) (point)) '(1 2 3)) (list c b a)))
          (neomoon-transcript-button-next)
          (cl-letf (((symbol-function 'neomoon-view-key-at) #'ignore) ((symbol-function 'neomoon-view-cell) #'ignore))
            (neomoon-transcript-modal-enter))
          (should (equal pressed '("B")))
          (erase-buffer)
          (should-error (neomoon-transcript-button-next) :type 'user-error))
        ;; the scroll margin does not move the window under it
        (should (neomoon-scroll--command-p 'neomoon-transcript-button-next))))))

(ert-deftest neomoon-transcript-viewport-shows-the-nodes-next-to-the-middle-and-more-on-request ()
  "Each section draws the blocks nearest the middle: the newest chat at its foot,
the newest commands at their head; a row stands for the older ones at either end."
  (neomoon-transcript-test--with "edits"
    (let ((neomoon-transcript-viewport 1))
      (neomoon-view-render)
      (should (string-match-p "1 earlier nodes" (neomoon-transcript-test--section 'chat)))
      (should (string-match-p "3 earlier nodes" (neomoon-transcript-test--section 'commands)))
      (should-not (string-match-p "Fix run.nu" (neomoon-transcript-test--text)))
      (goto-char (point-max)) (forward-line -1)
      (neomoon-transcript-fold)                ; RET on the commands' row shows more as well
      (should (string-match-p "2 earlier nodes" (neomoon-transcript-test--section 'commands)))
      (let ((neomoon-transcript-viewport 4)) (neomoon-transcript-more))
      (should-not (string-match-p "earlier nodes" (neomoon-transcript-test--text))))))

(ert-deftest neomoon-transcript-what-is-said-before-a-command-is-in-the-chat ()
  "Claude gives a longer remark there as thinking, in short; an empty one is no row."
  (neomoon-transcript-test--with "edits"
    (neomoon-state-load "session/manager"
                        '((turns ((id . "t1") (state . "running")))
                          (blocks ((id . "u") (turn . "t1") (type . "user") (text . "Why?"))
                                  ((id . "k") (turn . "t1") (type . "thinking") (text . "I look at the log first."))
                                  ((id . "e") (turn . "t1") (type . "thinking") (text . ""))
                                  ((id . "r") (turn . "t1") (type . "text") (text . "A full disk.")))))
    (neomoon-view-render)
    (should (string-match-p "Why\\?\\(?:.\\|\n\\)*I look at the log first\\.\\(?:.\\|\n\\)*A full disk" (neomoon-transcript-test--section 'chat)))
    (should-not (neomoon-view-pos "e"))
    ;; the messages it belongs to are not drawn: nor is it
    (let ((neomoon-transcript-viewport 1))
      (neomoon-state-load "session/manager"
                          '((turns ((id . "t1") (state . "running")))
                            (blocks ((id . "k") (turn . "t1") (type . "thinking") (text . "I look at the log first."))
                                    ((id . "r") (turn . "t1") (type . "text") (text . "A full disk."))
                                    ((id . "s") (turn . "t1") (type . "text") (text . "It is empty now.")))))
      (neomoon-view-render)
      (should-not (string-match-p "I look at" (neomoon-transcript-test--section 'chat))))))

(ert-deftest neomoon-transcript-prefetch-widens-when-a-window-starts-near-the-top ()
  (neomoon-transcript-test--with "edits"
    (let ((neomoon-transcript-viewport 1))
      (neomoon-view-render)
      (set-window-buffer (selected-window) (current-buffer))
      (set-window-start (selected-window) (point-min))
      (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (list (selected-window)))))
        (neomoon-transcript--prefetch (current-buffer)))
      (should (eql neomoon-transcript-limit 2)))))

(ert-deftest neomoon-transcript-shrinks-again-when-the-reader-is-back-at-the-middle ()
  "What was drawn for a reader far back stayed drawn, 1777 nodes of it (12-24)."
  (neomoon-transcript-test--with "edits"
    (let* ((neomoon-transcript-viewport 2) (window (selected-window))
           (doc (copy-alist (neomoon-get "session/manager"))))
      (setf (alist-get 'blocks doc)
            (append (cl-loop for i below 60 collect `((id . ,(format "o%d" i)) (turn . "t1") (type . "text") (text . "old\nwords")))
                    (alist-get 'blocks doc)))
      (neomoon-state-load "session/manager" doc)
      (setq neomoon-transcript-limit 60)
      (neomoon-view-render)
      (set-window-buffer window (current-buffer))
      (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (list window)))
                ((symbol-function 'window-body-height) (lambda (&rest _) 1)))
        (set-window-start window (neomoon-view-pos "o30"))   ; she reads there: it all stays
        (set-window-point window (neomoon-view-pos "o30"))
        (neomoon-transcript--prefetch (current-buffer))
        (should (eql neomoon-transcript-limit 60))
        (set-window-start window (neomoon-view-pos "rule"))
        (set-window-point window (neomoon-view-pos "rule"))
        (neomoon-transcript--prefetch (current-buffer))
        (should (eql neomoon-transcript-limit 4))
        (should-not (neomoon-view-pos "o30"))
        (should (= (window-point window) (neomoon-view-pos "rule")))
        (neomoon-transcript--prefetch (current-buffer))        ; and it stays so
        (should (eql neomoon-transcript-limit 4))))))

(ert-deftest neomoon-transcript-shrinks-when-only-the-daemons-own-frame-shows-it ()
  "That window sat far back for ever, and a hidden buffer got no scroll (12-24)."
  (neomoon-transcript-test--with "edits"
    (let* ((neomoon-transcript-viewport 2) (window (selected-window)) (now 1000.0) (mine t)
           (doc (copy-alist (neomoon-get "session/manager"))))
      (setf (alist-get 'blocks doc)
            (append (cl-loop for i below 60 collect `((id . ,(format "o%d" i)) (turn . "t1") (type . "text") (text . "old\nwords")))
                    (alist-get 'blocks doc)))
      (neomoon-state-load "session/manager" doc)
      (setq neomoon-transcript-limit 60)
      (neomoon-view-render)
      (set-window-buffer window (current-buffer))
      (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (list window)))
                ((symbol-function 'float-time) (lambda (&optional _) now))
                ((symbol-function 'neomoon-widget-nobodys-p) (lambda (_) (not mine))))
        (set-window-start window (neomoon-view-pos "o30"))
        (set-window-point window (neomoon-view-pos "o30"))
        (neomoon-transcript--shrink)                ; the user reads there
        (should (eql neomoon-transcript-limit 60))
        (setq mine nil)
        (neomoon-transcript--shrink)                ; just gone: her place is kept a while
        (should (eql neomoon-transcript-limit 60))
        (setq mine t now 1500.0)
        (neomoon-transcript--shrink)                ; back: the wait begins anew
        (setq mine nil now 1700.0)
        (neomoon-transcript--shrink)
        (should (eql neomoon-transcript-limit 60))
        (setq now 2301.0)
        (neomoon-transcript--shrink)
        (should (eql neomoon-transcript-limit 4))))))

(defun neomoon-transcript-test--older (base)
  "Give the session a turn t0 before its t1, and the replica BASE blocks held below."
  (let ((doc (copy-alist (neomoon-get "session/manager"))))
    (setf (alist-get 'turns doc) (cons '((id . "t0")) (alist-get 'turns doc)))
    (neomoon-state-load "session/manager" doc (list :epoch "e" :seq 1 :base base))
    (neomoon-view-render)))

(ert-deftest neomoon-transcript-earlier-asks-for-the-newest-turn-not-held-and-keeps-the-reader-where-she-was ()
  (neomoon-transcript-test--with "edits"
    (neomoon-transcript-test--older 2)
    (let ((window (selected-window)) asked (asks 0))
      (set-window-buffer window (current-buffer))
      (set-window-start window (neomoon-view-pos "m2:0"))
      (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (list window)))
                ((symbol-function 'neomoon-shim-earlier) (lambda (_role id cb) (cl-incf asks) (setq asked (cons id cb)))))
        (goto-char (neomoon-view-pos "earlier"))
        (neomoon-transcript-modal-enter)                       ; RET on the row
        (should (equal (car asked) "t0"))
        (should (string-match-p "earlier turns +loading" (neomoon-transcript-test--text)))
        (neomoon-transcript-earlier)                           ; one ask at a time
        (should (= asks 1))
        ;; the owner's reply held two blocks: the row goes, the window's start stays
        (should (neomoon-state-hold-below
                 "session/manager" "e"
                 (mapcar (lambda (i) `((i . ,i) (block . ((id . ,(format "o%d" i)) (turn . "t0") (type . "text") (text . "old")))))
                         '(0 1))))
        (funcall (cdr asked) 2)
        (should-not (neomoon-view-cell "earlier"))
        (should (string-match-p "old" (neomoon-transcript-test--text)))
        (should (= (window-start window) (neomoon-view-pos "m2:0")))))))

(ert-deftest neomoon-transcript-a-send-button-is-pending-and-refused-like-a-click ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
        (neomoon-op--resumed (make-hash-table :test #'equal)) (neomoon-widget-context '("r" . "m1")))
    (cl-letf (((symbol-function 'neomoon-op--transmit) #'ignore))
      (let* ((spec '(:type toggle :id "t" :label "L" :on nil))
             (draw (lambda () (neomoon-test-visible (neomoon-transcript--inline-draw spec)))))
        (should (string-match-p "Send" (funcall draw)))
        (with-temp-buffer (insert (neomoon-transcript--inline-draw spec))
                          (goto-char (1+ (string-search "Send" (buffer-string)))) (neomoon-widget-press))
        (should (string-match-p "… Send" (funcall draw)))
        (neomoon-op--done (alist-get 'id (car (neomoon-op-list))) nil "no")
        (should (string-match-p "Send.*✗ no" (funcall draw)))))))

(ert-deftest neomoon-transcript-draws-pending-and-failed-ops ()
  (neomoon-transcript-test--with "edits"
    (neomoon-ui-set "ops" '(((id . "o1") (role . "manager") (op . "say") (text . "typed, not arrived")
                        (state . pending))
                       ((id . "o2") (role . "other") (op . "say") (text . "elsewhere") (state . pending))))
    (let ((text (neomoon-transcript-test--section 'chat)))
      (should (string-match-p "typed, not arrived +Edit\\'" text))
      (should-not (string-match-p "elsewhere" text)))
    (neomoon-ui-set "ops" '(((id . "o1") (role . "manager") (op . "say") (text . "typed, not arrived")
                        (state . queued))))
    (should (string-match-p "typed, not arrived +Edit\\'" (neomoon-transcript-test--section 'chat)))
    (neomoon-ui-set "ops" '(((id . "o1") (role . "manager") (op . "say") (text . "typed, not arrived")
                        (state . failed) (error . "input disabled"))))
    (let ((text (neomoon-transcript-test--text)))
      (should (string-match-p "typed, not arrived\n.*not sent: input disabled.*Retry.*Edit" text)))
    ;; Retry is a widget: pressing it sends the text again as a new op
    (goto-char (point-min))
    (search-forward "Retry")
    (backward-char 2)
    (let (retried)
      (cl-letf (((symbol-function 'neomoon-op-retry) (lambda (id) (setq retried id))))
        (neomoon-widget-press))
      (should (equal retried "o1")))
    (neomoon-ui-set "ops" nil)
    (should-not (string-match-p "typed" (neomoon-transcript-test--text)))))

(defun neomoon-transcript-test--say (text)
  "Add a reply block saying TEXT to the session of role manager, and flush."
  (let ((doc (copy-alist (neomoon-get "session/manager"))))
    (setf (alist-get 'blocks doc)
          (append (alist-get 'blocks doc)
                  `(((id . ,(format "x%d" (length (alist-get 'blocks doc)))) (turn . "t1") (type . "text")
                     (text . ,text) (state . "closed")))))
    (neomoon-state-load "session/manager" doc)
    (neomoon-state-flush)))

(ert-deftest neomoon-transcript-a-window-rests-at-the-chats-end-and-keeps-its-place-while-away ()
  (neomoon-transcript-test--with "edits"
    (let ((window (selected-window)))
      (set-window-buffer window (current-buffer))
      (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (list window))))
        ;; at the chat's end: new chat comes above it, the window stays on it
        (should (= (point) (neomoon-view-pos "rule")))
        (set-window-point window (point))
        (neomoon-transcript-test--say "first")
        (should (= (window-point window) (neomoon-view-pos "rule")))
        (should (string-suffix-p "first" (neomoon-transcript-test--section 'chat)))
        ;; the user reads earlier text: what arrives does not move the window
        (set-window-point window (point-min))
        (neomoon-transcript-test--say "second")
        (should (= (window-point window) (point-min)))
        (neomoon-transcript-bottom)
        (should (= (point) (neomoon-view-pos "rule")))
        (set-window-point window (point))
        (neomoon-transcript-test--say "fourth")
        (should (= (window-point window) (neomoon-view-pos "rule")))))))

(ert-deftest neomoon-transcript-what-arrives-does-not-push-out-the-message-being-read ()
  "With more messages than the limit, each new one hid the oldest drawn: its reader went to the top."
  (neomoon-transcript-test--with "edits"
    (let ((window (selected-window)) (neomoon-transcript-viewport 3))
      (set-window-buffer window (current-buffer))
      (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (list window))))
        (dolist (s '("one" "two" "three" "four")) (neomoon-transcript-test--say s))
        (let* ((first (lambda () (car (seq-find (lambda (c) (memq (car-safe (nth 1 c)) '(user text))) neomoon-view--cells))))
               (key (funcall first)) (at (1+ (neomoon-view-pos key))))
          (set-window-start window at) (set-window-point window at)
          (neomoon-transcript-test--say "five") (neomoon-transcript-test--say "six")
          (should (equal (funcall first) key))
          (should (= (window-point window) (1+ (neomoon-view-pos key))))
          ;; back at the chat's end and all read, the limit counts again
          (neomoon-transcript--catchup-mark "manager")
          (set-window-point window (neomoon-view-pos "rule"))
          (neomoon-transcript-test--say "seven")
          (should-not (neomoon-view-cell key)))))))

(ert-deftest neomoon-transcript-gg-and-g-go-by-the-middle ()
  "Above the commands gg is the start of the chat and G its end; below it gg is
the chat's end and G the buffer's end (#504)."
  (neomoon-transcript-test--with "edits"
    (let ((mid (neomoon-view-pos "rule")))
      (should (eq (lookup-key (neomoon-view-keymap 'transcript) "G") #'neomoon-transcript-bottom))
      (should (eq (lookup-key (neomoon-view-keymap 'transcript) "gg") #'neomoon-transcript-top))
      (should (eq (lookup-key (current-local-map) "gr") #'revert-buffer))   ; g is a prefix, gr still draws again
      (goto-char (1+ (point-min)))
      (neomoon-transcript-top) (should (bobp))
      (neomoon-transcript-bottom) (should (= (point) (neomoon-view-pos "rule")))   ; the end of the chat
      (neomoon-transcript-bottom)
      (should (= (point) (point-max)))                   ; G G: the very end
      (neomoon-transcript-top) (should (= (point) mid))   ; Live empty: the one gap
      (neomoon-transcript-top) (should (bobp)))))

(ert-deftest neomoon-transcript-nodes-do-not-scan-per-block ()
  "The nodes of a long session cost one pass: no scan of turns or agents per block.
Every delta of a live session redraws them, so a scan per block made a flush
of a long transcript take seconds and kept the editor busy."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
        (neomoon-state--subs nil) (scans 0) blocks turns)
    (dotimes (i 300)
      (let ((turn (format "t%d" i)))
        (push `((id . ,turn) (started . ,(+ 1000 i)) (state . "done")) turns)
        (push `((id . ,(format "u%d" i)) (type . "user") (turn . ,turn) (text . "hi")) blocks)
        (push `((id . ,(format "a%d" i)) (type . "text") (turn . ,turn) (text . "ok")) blocks)))
    (neomoon-state-load "session/manager"
                   `((blocks . ,(nreverse blocks)) (turns . ,(nreverse turns)) (agents)))
    (cl-letf* ((orig (symbol-function 'seq-find))
               ((symbol-function 'seq-find) (lambda (&rest args) (cl-incf scans) (apply orig args))))
      (let ((nodes (neomoon-transcript--nodes "manager")))
        ;; head, "more" row and the viewport of nodes
        (should (> (length nodes) neomoon-transcript-viewport))
        (should (< scans 10))))))


(defun neomoon-transcript-test--long (n)
  "The session document of a long session: N turns, each a prompt, an Agent call, a message to its agent and a reply."
  (let (blocks turns)
    (dotimes (i n)
      (let ((turn (format "t%d" i)))
        (push `((id . ,turn) (state . "done") (started . ,(+ 1.79e9 i))) turns)
        (dolist (b `((,(format "u%d" i) "user" "go")
                     (,(format "ag%d" i) "tool_use" nil (use_id . ,(format "au%d" i)) (tool . "Agent")
                      (input . ((description . ,(format "job %d" i)))))
                     (,(format "agr%d" i) "tool_result" ,(format "done\nagentId: a%d (x)" i) (tool_use . ,(format "au%d" i)))
                     (,(format "sm%d" i) "tool_use" nil (use_id . ,(format "su%d" i)) (tool . "SendMessage")
                      (input . ((to . ,(format "a%d" i)))))
                     (,(format "smr%d" i) "tool_result" "sent" (tool_use . ,(format "su%d" i)))
                     (,(format "m%d" i) "text" "ok")))
          (push `((id . ,(car b)) (turn . ,turn) (type . ,(cadr b)) (text . ,(caddr b)) ,@(cdddr b)) blocks))))
    `((session . ((id . "s"))) (turns . ,(nreverse turns)) (blocks . ,(nreverse blocks)))))

(ert-deftest neomoon-transcript-nodes-build-data-for-the-viewport-only ()
  "A long session costs its window: the data of a node outside it is never made,
and a message to an agent still names the Agent call that started it."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
        (neomoon-view--live nil) (neomoon-transcript-viewport 40) (calls 0))
    (neomoon-state-load "roles" '((manager . "Manager")))
    (neomoon-state-load "session/manager" (neomoon-transcript-test--long 500))
    (cl-letf (((symbol-function 'neomoon-transcript-inline-state)
               (let ((orig (symbol-function 'neomoon-transcript-inline-state)))
                 (lambda (&rest args) (cl-incf calls) (apply orig args)))))
      (let* ((nodes (neomoon-transcript--nodes "manager"))
             (sends (seq-filter (lambda (n) (and (eq (cadr n) 'tool) (equal (alist-get 'tool (nth 2 n)) "SendMessage")))
                                nodes)))
        (should (= 84 (length nodes)))         ; each section's 40 and its row, the one bar of an empty Live
        (should (equal (cadr (car nodes)) 'more))
        (should (equal (cadr (car (last nodes))) 'more))
        (should (<= calls 40))
        (should sends)
        (dolist (n sends)
          (should (equal (nth 5 n) (format "job %s" (substring (alist-get 'to (alist-get 'input (nth 2 n))) 1)))))))))


(ert-deftest neomoon-transcript-nothing-stays-in-the-hooks-that-end-native-scrolling ()
  "Neomacs scrolls natively only with these two empty; a blinking cursor adds to the first."
  (neomoon-transcript-test--with "edits"
    (let ((window (selected-window)) (ends 0))
      (set-window-buffer window (current-buffer))
      (should-not (or pre-command-hook window-scroll-functions))
      (cl-letf (((symbol-function 'blink-cursor-end) (lambda () (cl-incf ends))))
        (add-hook 'pre-command-hook #'blink-cursor-end)   ; as `blink-cursor-start' does, from a timer in this buffer
        (should pre-command-hook)
        (run-hook-with-args 'pre-redisplay-functions window)
        (should-not (or pre-command-hook window-scroll-functions))
        (should-not (memq #'blink-cursor-end (default-value 'pre-command-hook)))
        ;; it still runs, once, after the next command
        (run-hooks 'post-command-hook) (run-hooks 'post-command-hook)
        (should (= ends 1))))))

(defvar transient--prefix)
(ert-deftest neomoon-transcript-an-open-menu-keeps-its-hook ()
  "A redisplay under an open menu leaves transient's function, which closes its
window; once the menu is gone the function goes too, and is not run late."
  (neomoon-transcript-test--with "edits"
    (let ((window (selected-window)))
      (set-window-buffer window (current-buffer))
      (add-hook 'pre-command-hook #'transient--pre-command)
      (let ((transient--prefix t))
        (run-hook-with-args 'pre-redisplay-functions window)
        (should (memq #'transient--pre-command pre-command-hook)))
      (run-hook-with-args 'pre-redisplay-functions window)
      (should-not pre-command-hook)
      (should-not neomoon-scroll--late))))

(ert-deftest neomoon-transcript-a-drag-ends-with-its-button ()
  "A redisplay during a drag leaves the function that ends it: the selection
followed the pointer after the button was up (12-25)."
  (neomoon-transcript-test--with "edits"
    (let ((window (selected-window)) (move (lambda () (interactive))) (overriding-terminal-local-map nil) (ended 0))
      (set-window-buffer window (current-buffer))
      (set-transient-map (define-keymap "<mouse-movement>" move) t (lambda () (cl-incf ended)))
      (cl-flet ((command (key cmd)
                  (run-hook-with-args 'pre-redisplay-functions window)
                  (cl-letf (((symbol-function 'this-command-keys-vector) (lambda () (vector key))))
                    (let ((this-command cmd)) (run-hooks 'pre-command-hook) (run-hooks 'post-command-hook)))))
        (command 'mouse-movement move)
        (command 'mouse-movement move)
        (should (= ended 0))
        (command 'drag-mouse-1 #'mouse-set-region)
        (should (= ended 1))
        (should-not overriding-terminal-local-map)
        (run-hook-with-args 'pre-redisplay-functions window)
        (should-not pre-command-hook)))))


;;;; Stream

;; A stub of the shim socket (as in neomoon-shim-test) is fed the session document
;; of the `edits' fixture as its snapshot, then a new turn as deltas, the
;; reply streamed in pieces.  The transcript must follow with no Lisp timer
;; made or armed, and draw only the node that changed.


(defconst neomoon-transcript-stream-test--dir (file-name-directory (or load-file-name buffer-file-name)))
(defvar neomoon-transcript-stream-test--client nil "The stub's side of the connection.")
(defvar neomoon-transcript-stream-test--got nil "Lines the stub received.")

(defun neomoon-transcript-stream-test--wait (pred)
  "Let the sockets run until PRED holds; fail after three seconds."
  (let ((end (+ (float-time) 3)))
    (while (and (not (funcall pred)) (< (float-time) end)) (accept-process-output nil 0.02))
    (should (funcall pred))))

(defun neomoon-transcript-stream-test--send (alist)
  "Send ALIST to the client as one JSON line."
  (process-send-string neomoon-transcript-stream-test--client (concat (json-serialize alist) "\n")))

(defun neomoon-transcript-stream-test--delta (seq op path value)
  (neomoon-transcript-stream-test--send `((type . "delta") (seq . ,seq) (op . ,op) (path . ,path) (value . ,value))))

(defun neomoon-transcript-stream-test--text ()
  (with-current-buffer "*nm:transcript manager*" (neomoon-transcript-test--section 'chat)))

(ert-deftest neomoon-transcript-follows-a-streaming-reply-with-no-timer ()
  (let* ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (neomoon-view--live nil) (neomoon-shim--conns (make-hash-table :test #'equal))
         (dir (make-temp-file "nmstream" t)) (sock (expand-file-name "s" dir))
         (state (with-temp-buffer
                  (insert-file-contents (expand-file-name "fixtures/edits.state.json"
                                                          neomoon-transcript-stream-test--dir))
                  (json-parse-string (buffer-string) :object-type 'hash-table :array-type 'array)))
         (server (make-network-process
                  :name "neomoon-stream-stub" :server t :family 'local :service sock :noquery t :coding 'utf-8
                  :filter (lambda (_p s) (push s neomoon-transcript-stream-test--got))
                  :log (lambda (_s c _m) (setq neomoon-transcript-stream-test--client c)))))
    (set-time-zone-rule "EST5")
    (neomoon-state-load "roles" '((manager . "Placeholder")))
    (unwind-protect
        (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) t))
                  ((symbol-function 'get-buffer-window-list) (lambda (&rest _) nil)))
          (setq neomoon-transcript-stream-test--got nil neomoon-transcript-stream-test--client nil)
          (neomoon-shim-connect "manager" sock)
          (neomoon-transcript-stream-test--wait (lambda () (and neomoon-transcript-stream-test--client
                                                           neomoon-transcript-stream-test--got)))
          (neomoon-transcript-stream-test--send `((type . "snapshot") (v . 1) (epoch . "e1") (seq . 0)
                                             (blocks_base . 0) (state . ,state)))
          (neomoon-transcript-stream-test--wait (lambda () (neomoon-get "session/manager")))
          (let ((buf (neomoon-transcript-open "manager")) (n (length (neomoon-get "session/manager" 'blocks)))
                (timers (length timer-list)) (idle (length timer-idle-list)))
            (should (string-match-p "Done\\.\\'" (neomoon-transcript-stream-test--text)))
            (neomoon-transcript-stream-test--delta
             1 "add" "/turns" '((id . "t2") (n . 2) (state . "running") (started . 1794975000.0)
                                (ended . :null) (usage . :null)))
            (neomoon-transcript-stream-test--delta
             2 "add" "/blocks" '((id . "u9") (turn . "t2") (type . "user") (text . "again") (device . "host")
                                 (state . "closed") (text_fallback . "again")))
            (neomoon-transcript-stream-test--delta
             3 "add" "/blocks" '((id . "m9:0") (turn . "t2") (type . "text") (text . "") (state . "open")
                                 (text_fallback . "")))
            (neomoon-transcript-stream-test--wait (lambda () (string-match-p "again" (neomoon-transcript-stream-test--text))))
            (let ((seq 3))
              (dolist (piece '("Hel" "lo " "**world**"))
                (neomoon-transcript-stream-test--delta (cl-incf seq) "append" (format "/blocks/%d/text" (1+ n)) piece)
                (neomoon-transcript-stream-test--wait
                 (lambda () (equal (with-current-buffer buf neomoon-view-drawn) '("m9:0"))))
                (with-current-buffer buf (setq neomoon-view-drawn nil))))
            (neomoon-transcript-stream-test--wait
             (lambda () (string-match-p "Hello world\\'" (neomoon-transcript-stream-test--text))))
            (should (string-match-p "again\n\\(?:.*gU clears\n\\)?\nHello world\\'" (neomoon-transcript-stream-test--text)))
            (should (= timers (length timer-list)))
            (should (= idle (length timer-idle-list)))
            (should (zerop (hash-table-count neomoon-sched--pending)))
            (kill-buffer buf)))
      (set-time-zone-rule nil)
      (neomoon-shim-disconnect "manager")
      (delete-process server)
      (delete-directory dir t))))


;;;; New since you looked

(ert-deftest neomoon-transcript-unread-span-is-the-replies-after-the-marker-and-moves-only-with-the-readers-point ()
  "The marker row stands before the first reply after the session's mark, the span is bar then end,
the last read one is hollow; the end on screen moves nothing, point on a reply, or after
it in the chat, moves the mark to it."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
        (neomoon-state--subs nil) (neomoon-view--live nil) (seen nil))
    (neomoon-state-load "session/manager"
                        `((session (read . "r1"))
                          (turns ((id . "t") (started . 1000) (state . "done")))
                          (blocks ,@(mapcar (lambda (i) `((id . ,i) (type . "text") (turn . ,i) (text . ,i))) '("r1" "r2" "r3" "r4")))
                          (agents)))
    (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) '(w)))
              ((symbol-function 'neomoon-shim-send) (lambda (&rest _) "o"))
              ((symbol-function 'pos-visible-in-window-p) (lambda (&rest _) t)))
      (let ((nodes (neomoon-transcript--nodes "manager")))
        (should (equal (mapcar #'car (seq-take nodes 5)) '("r1" "unread" "r2" "r3" "r4")))
        (should (equal (cdr (assoc "unread" nodes)) '(unread 3 ("r2" "r3" "r4"))))
        (should (equal (mapcar (lambda (id) (car (last (cdr (assoc id nodes))))) '("r1" "r2" "r3" "r4")) '(read bar bar bar))))
      (should (equal (neomoon-transcript--catchup-marker "manager") "r1")))   ; on screen is not read
    ;; point in a transcript buffer: one reply at a time, only the first unread one is read by
    ;; point on it (the user, 12-18); point further on marks nothing; the marker never goes back
    (let ((buf (neomoon-view-open 'transcript "manager")))
      (unwind-protect
          (cl-letf (((symbol-function 'neomoon-shim-send) (lambda (&rest _) "o")))
            (with-current-buffer buf
              (set-window-buffer (selected-window) buf)
              (goto-char (neomoon-view-pos "r3")) (neomoon-transcript--read)
              (should (equal (neomoon-transcript--catchup-marker "manager") "r1"))
              (goto-char (neomoon-view-pos "r2")) (neomoon-transcript--read)
              (should (equal (neomoon-transcript--catchup-marker "manager") "r2"))
              (neomoon-state-flush) (neomoon-view-render)
              (goto-char (neomoon-view-pos "r3")) (neomoon-transcript--read)
              (should (equal (neomoon-transcript--catchup-marker "manager") "r3"))))
        (kill-buffer buf)))))

(ert-deftest neomoon-transcript-switching-to-an-unread-chat-puts-point-on-its-marker-row ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
        (neomoon-state--subs nil) (neomoon-view--live nil))
    (neomoon-state-load "session/manager"
                        `((session (read . "r1"))
                          (turns ((id . "t") (started . 1000) (state . "done")))
                          (blocks ,@(mapcar (lambda (i) `((id . ,i) (type . "text") (turn . "t") (text . ,i))) '("r1" "r2")))
                          (agents)))
    (let ((buf (neomoon-transcript-open "manager")))
      (unwind-protect
          (with-current-buffer buf
            (set-window-buffer (selected-window) buf)
            (goto-char (point-min))
            (neomoon-transcript--shown (selected-window))
            (should (= (point) (neomoon-view-pos "unread")))
            (should (= (window-point) (point)))
            (should (equal (marker-position (mark-marker)) 1))
            ;; nothing unread: point stays
            (neomoon-transcript-test--mark "r2")
            (neomoon-view-render)
            (goto-char (point-min))
            (neomoon-transcript--shown (selected-window))
            (should (= (point) (point-min))))
        (kill-buffer buf)))))

;; The ways the marker was lost (task 20).

(defmacro neomoon-transcript-unread-test--with (marker ids &rest body)
  "Run BODY in the transcript of \"manager\" in the selected window, drawn with the
replies IDS, read up to MARKER; (hold IDS) makes IDS what its session holds."
  (declare (indent 2))
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state-flush-hook nil)
         (neomoon-state--subs nil) (neomoon-view--live nil) (window-buffer-change-functions nil))
     (cl-letf (((symbol-function 'neomoon-shim-send) (lambda (&rest _) "o")))
       (cl-flet ((hold (ids) (neomoon-state-load "session/manager"
                                                 `(,(neomoon-transcript-test--session ,marker)
                                                   (turns ((id . "t") (started . 1000) (state . "done")))
                                                   (blocks ,@(mapcar (lambda (i) `((id . ,i) (type . "text") (turn . "t") (text . ,i))) ids))
                                                   (agents)))))
         (hold ,ids)
         (let ((buf (neomoon-transcript-open "manager")))
           (unwind-protect
               (with-current-buffer buf (set-window-buffer (selected-window) buf) ,@body)
             (kill-buffer buf)))))))

(ert-deftest neomoon-transcript-a-chat-that-grew-while-hidden-opens-on-its-marker-row ()
  "Its window hook ran on the text drawn before it was hidden, which had no marker row."
  (neomoon-transcript-unread-test--with "r1" '("r1")
    (should-not (neomoon-view-cell "unread"))
    (set-window-buffer (selected-window) (get-buffer-create "*scratch*"))
    (hold '("r1" "r2"))
    (neomoon-state-flush)
    (set-window-buffer (selected-window) buf)
    (dolist (f window-buffer-change-functions) (unless (eq f t) (funcall f (selected-window))))
    (should (neomoon-view-cell "unread"))
    (should (= (window-point) (neomoon-view-pos "unread")))))

(ert-deftest neomoon-transcript-the-first-unread-reply-is-drawn-however-many-follow ()
  "With more unread replies than the viewport the row was not drawn, so no point could read one."
  (let ((neomoon-transcript-viewport 2))
    (neomoon-transcript-unread-test--with "r1" '("r0" "r1" "r2" "r3" "r4" "r5")
      (should (equal (nth 1 (neomoon-view-cell "unread")) '(unread 4 ("r2" "r3" "r4" "r5"))))
      (should (equal (nth 1 (neomoon-view-cell "more")) '(more 2 chat)))
      (goto-char (neomoon-view-pos "r2")) (neomoon-transcript--read)
      (should (equal (neomoon-transcript--catchup-marker "manager") "r2")))))

(ert-deftest neomoon-transcript-point-in-live-reads-no-reply ()
  "Only the chat's own rows read a reply: Live, between the chat and the commands, is not after it."
  (let* ((draw (lambda (&rest _) "live\n"))
         (neomoon-transcript-kinds (cons `(live-test :section live :draw ,draw) neomoon-transcript-kinds))
         (neomoon-transcript-middle-functions (list (lambda (_) `(("live" widget ,draw nil))))))
    (neomoon-transcript-unread-test--with "r1" '("r1" "r2")
      (goto-char (neomoon-view-pos "live")) (neomoon-transcript--read)
      (should (equal (neomoon-transcript--catchup-marker "manager") "r1"))
      (goto-char (1- (neomoon-view-pos "rule:chat"))) (neomoon-transcript--read)
      (should (equal (neomoon-transcript--catchup-marker "manager") "r2")))))

(ert-deftest neomoon-transcript-a-mark-from-the-owner-updates-the-unread-count ()
  "Another screen read the replies: its mark comes as a delta, and the count and the row follow."
  (neomoon-transcript-unread-test--with "r1" '("r1" "r2" "r3")
    (should (= (neomoon-transcript-catchup-count "manager") 2))
    (should (neomoon-view-cell "unread"))
    (neomoon-transcript-test--mark "r3")
    (neomoon-view-render)
    (should (= (neomoon-transcript-catchup-count "manager") 0))
    (should-not (neomoon-view-cell "unread"))))

(ert-deftest neomoon-transcript-reading-one-role-sends-only-its-mark ()
  "An editor behind on one role (r2 not come) reads another: no mark of the first goes out."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
        (neomoon-state--subs nil) sent)
    (neomoon-state-load "session/manager" '((session (read . "r2")) (blocks ((id . "r1") (type . "text")))))
    (neomoon-state-load "session/mechanic" '((session (read . "m1")) (blocks ((id . "m1") (type . "text")) ((id . "m2") (type . "text")))))
    (cl-letf (((symbol-function 'neomoon-shim-send) (lambda (role op _) (push (list role (alist-get 'block op)) sent))))
      (neomoon-transcript--catchup-mark "mechanic" "m2"))
    (should (equal sent '(("mechanic" "m2"))))
    (should (equal (neomoon-transcript--catchup-marker "manager") "r2"))))

;; A reply that arrives while the user sits at the chat's end (task 23).

(defmacro neomoon-transcript-seen-test--with (&rest body)
  "Run BODY in the transcript of \"manager\", selected, read up to r1.  (arrive ID...)
makes the session hold those replies, an (ID . STATE) one in STATE, and flushes.
`focus' is the frame's focus state, `below' the ids whose end is under the window."
  (declare (indent 0))
  `(let ((focus t) (below nil))
     (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) focus))
               ((symbol-function 'pos-visible-in-window-p)
                (lambda (&optional pos &rest _)
                  (not (seq-some (lambda (id) (when-let* ((beg (neomoon-view-pos id))) (and (>= pos beg) (equal (neomoon-view-key-at pos) id))))
                                 below)))))
       (neomoon-transcript-unread-test--with "r1" '("r1")
         (cl-flet ((arrive (&rest ids)
                     (neomoon-state-load
                      "session/manager"
                      `(,(neomoon-transcript-test--session nil)
                        (turns ((id . "t") (started . 1000) (state . "done")))
                        (blocks ,@(mapcar (lambda (i) `((id . ,(if (consp i) (car i) i)) (type . "text") (turn . "t") (text . "x")
                                                         (state . ,(if (consp i) (cdr i) "closed"))))
                                          ids))
                        (agents)))
                     (neomoon-state-flush)))
           (neomoon-state-flush)
           ,@body)))))

(defun neomoon-transcript-seen-test--marker () (neomoon-transcript--catchup-marker "manager"))

(ert-deftest neomoon-transcript-a-reply-that-arrives-at-the-end-is-read-once-complete ()
  (neomoon-transcript-seen-test--with
    (arrive "r1" '("r2" . "open"))
    (should (equal (neomoon-transcript-seen-test--marker) "r1"))
    (arrive "r1" "r2")
    (should (equal (neomoon-transcript-seen-test--marker) "r2"))))

(ert-deftest neomoon-transcript-a-reply-that-arrives-unwatched-stays-unread ()
  "Unfocused or another window: unread, also when the user comes back; the next one too."
  (neomoon-transcript-seen-test--with
    (setq focus nil)
    (arrive "r1" "r2")
    (should (equal (neomoon-transcript-seen-test--marker) "r1"))
    (setq focus t)
    (neomoon-state-flush)
    (arrive "r1" "r2" "r3")
    (should (equal (neomoon-transcript-seen-test--marker) "r1")))
  (neomoon-transcript-seen-test--with
    (let ((other (split-window)))
      (unwind-protect
          (progn (set-window-buffer other (get-buffer-create "*scratch*"))
                 (with-selected-window other (arrive "r1" "r2"))
                 (should (equal (neomoon-transcript-seen-test--marker) "r1")))
        (delete-window other)))))

(ert-deftest neomoon-transcript-a-reply-that-arrives-while-the-compose-box-is-selected-is-read ()
  (neomoon-transcript-seen-test--with
    (let ((other (split-window)) (box (get-buffer-create " *seen-box*")))
      (unwind-protect
          (cl-letf (((symbol-function 'neomoon-talk-compose-role) (lambda (b) (and (eq b box) "manager"))))
            (set-window-buffer other box)
            (with-selected-window other (arrive "r1" "r2"))
            (should (equal (neomoon-transcript-seen-test--marker) "r2")))
        (delete-window other) (kill-buffer box)))))

(ert-deftest neomoon-transcript-a-reply-that-arrives-hidden-stays-unread ()
  (neomoon-transcript-seen-test--with
    (set-window-buffer (selected-window) (get-buffer-create "*scratch*"))
    (arrive "r1" "r2")
    (set-window-buffer (selected-window) buf)
    (neomoon-transcript--shown (selected-window))
    (neomoon-state-flush)
    (should (equal (neomoon-transcript-seen-test--marker) "r1"))))

(ert-deftest neomoon-transcript-replies-are-read-only-as-far-as-their-end-is-on-screen ()
  (neomoon-transcript-seen-test--with
    (setq below '("r2"))
    (set-window-point (selected-window) (neomoon-view-pos "r1"))   ; at the chat's end nothing is below
    (arrive "r1" "r2")
    (should (equal (neomoon-transcript-seen-test--marker) "r1")))
  (neomoon-transcript-seen-test--with
    (setq below '("r4"))
    (set-window-point (selected-window) (neomoon-view-pos "r1"))
    (arrive "r1" "r2" "r3" "r4")
    (should (equal (neomoon-transcript-seen-test--marker) "r3"))))

(ert-deftest neomoon-transcript-a-window-about-to-scroll-to-the-end-sees-what-is-near-it ()
  "Point rests on the rule, pushed below the window by the draw: redisplay puts it on the
last line, so what is within a window's height above it will be seen."
  (with-temp-buffer
    (let ((lines 5))
      (insert "a\nb\n")
      (save-window-excursion
        (set-window-buffer (selected-window) (current-buffer))
        (set-window-point (selected-window) 5)
        (cl-letf (((symbol-function 'pos-visible-in-window-p) (lambda (&rest _) nil))
                  ((symbol-function 'neomoon-transcript--middle) (lambda () 5))
                  ((symbol-function 'count-screen-lines) (lambda (&rest _) lines))
                  ((symbol-function 'window-body-height) (lambda (&rest _) 20)))
          (should (neomoon-transcript--visible-p 2 (selected-window)))
          (setq lines 30)
          (should-not (neomoon-transcript--visible-p 2 (selected-window)))
          (setq lines 5)
          (set-window-start (selected-window) 3 t)   ; it ends above the window
          (should-not (neomoon-transcript--visible-p 2 (selected-window)))
          (set-window-start (selected-window) 1 t)
          (set-window-point (selected-window) 1)   ; a reader above: nothing scrolls to the end
          (should-not (neomoon-transcript--visible-p 2 (selected-window))))))))

(ert-deftest neomoon-transcript-unread-keys-step-between-the-marker-and-the-new-replies ()
  (with-temp-buffer
    (insert (propertize "m\n" 'neomoon-unread 'marker) (propertize "a\n" 'neomoon-unread "r2") (propertize "b\n" 'neomoon-unread "r3") "x\n")
    (goto-char 1)
    (neomoon-transcript-unread-step 1) (should (= (point) 3))
    (neomoon-transcript-unread-step 1) (should (= (point) 5))
    (neomoon-transcript-unread-step 1) (should (= (point) 5))
    (neomoon-transcript-unread-step -2) (should (= (point) 1))))

;;;; Catch-up

(defun neomoon-transcript-catchup-test--block (id &optional agent turn)
  `((type . "text") (id . ,id) (turn . ,(or turn id)) (text . ,id) ,@(and agent `((agent . ,agent)))))

(defmacro neomoon-transcript-catchup-test--with (marker &rest body)
  "Run BODY on a fresh replica: replies r1 r2 r3 (and one of a subagent) of \"manager\", read up to MARKER."
  (declare (indent 1))
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
         (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-region--defaults nil))
     (neomoon-state-load "session/manager"
                    `((session ,@(and ,marker (list (cons 'read ,marker))))
                      (blocks . [,(neomoon-transcript-catchup-test--block "r1") ,(neomoon-transcript-catchup-test--block "x" "sub")
                                 ,(neomoon-transcript-catchup-test--block "r2") ,(neomoon-transcript-catchup-test--block "r3")])))
     (cl-letf (((symbol-function 'neomoon-shim-send) (lambda (&rest _) "o")))
       ,@body)))

(ert-deftest neomoon-transcript-a-read-reply-never-turns-unread-again ()
  "The mark never goes back by a caller with an older id."
  (neomoon-transcript-catchup-test--with "r2"
    (neomoon-transcript--catchup-mark "manager" "r1")
    (should (equal (neomoon-transcript--catchup-marker "manager") "r2"))
    (neomoon-transcript--catchup-mark "manager" "r3")
    (should (equal (neomoon-transcript--catchup-marker "manager") "r3"))))

(ert-deftest neomoon-transcript-catchup-counts-every-note-of-a-turn ()
  "A note inside a turn is unread like the turn's last text: no read one after an unread one."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
        (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-region--defaults nil)
        (b #'neomoon-transcript-catchup-test--block))
    (neomoon-state-load "session/manager"
                   `((session (read . "r1"))
                     (blocks . [,(funcall b "r1") ,(funcall b "n1" nil "t2") ,(funcall b "r2" nil "t2")
                                ,(funcall b "p" nil "t3") ,(funcall b "r3" nil "t3")])))
    (should (equal (mapcar (lambda (x) (alist-get 'id x)) (neomoon-transcript-catchup-unread "manager")) '("n1" "r2" "p" "r3")))
    (neomoon-transcript-test--mark "n1")
    (should (= (neomoon-transcript-catchup-count "manager") 3))))

(ert-deftest neomoon-transcript-a-half-written-bracket-is-not-drawn-while-the-reply-streams ()
  (pcase-dolist (`(,text ,shown)
                 `(("[Ye" "") ("a [Yes]" "a ") ("a [Yes](neomoon:cl" "a ") (,(concat "a [Yes](x" (make-string 400 ?y)) "a ")
                   ("[a [b] c" "") ("[a [b] c](x) d" "[a [b] c](x) d") ("[x] d" "[x] d") ("[x\nd" "[x\nd") ("a[0" "a[0")
                   ("[A](x) [B" "[A](x) ") ("`[x" "`[x") ("```\n[x" "```\n[x") ("```\nq\n```\n[x" "```\nq\n```\n")))
    (should (equal (neomoon-transcript-hold text) shown))))

(ert-deftest neomoon-transcript-a-status-reply-starts-no-unread-span ()
  "Status replies after the marker are not unread; one inside a span does not break it."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
        (neomoon-state--subs nil) (neomoon-view--live nil) (neomoon-region--defaults nil)
        (b (lambda (id &optional status open)
             `((type . "text") (id . ,id) (turn . ,id) (text . ,(concat status id)) (state . ,(if open "open" "closed")))))
        (ids (lambda () (mapcar (lambda (x) (alist-get 'id x)) (neomoon-transcript-catchup-unread "manager"))))
        (mark "<!-- status -->\n"))
    (neomoon-state-load "session/manager" `((session (read . "r1")) (blocks . [,(funcall b "r1") ,(funcall b "s1" mark) ,(funcall b "s2" mark)])))
    (should-not (funcall ids))
    (neomoon-state-load "session/manager" `((session (read . "r1")) (blocks . [,(funcall b "r1") ,(funcall b "s1" mark) ,(funcall b "r2")
                                                                              ,(funcall b "s2" mark) ,(funcall b "r3")])))
    (should (equal (funcall ids) '("r2" "s2" "r3")))
    (neomoon-transcript-test--mark "r2")
    (should (equal (funcall ids) '("r3")))
    ;; the mark is still being written
    (should (neomoon-transcript--status-p '((text . "<!-- sta") (state . "open"))))
    (should-not (neomoon-transcript--status-p '((text . "<!-- sta") (state . "closed"))))
    (should (equal (neomoon-transcript--unmarked "<!-- sta" t) ""))
    (should (equal (neomoon-transcript--unmarked "<!-- status -->\nAll is well." nil) "All is well."))
    (should (equal (neomoon-transcript--unmarked "Done.\n\n<!-- compact: step 2 -->\n" nil) "Done."))
    (should (equal (neomoon-transcript--unmarked "A `<!-- compact: x -->` line." nil) "A `<!-- compact: x -->` line."))))

(ert-deftest neomoon-transcript-a-compact-command-is-not-drawn-as-a-message ()
  (let ((kind (lambda (text) (neomoon-transcript--kind `((type . "user") (id . "u1") (text . ,text)) (make-hash-table :test #'equal)))))
    (should-not (funcall kind "/compact"))
    (should-not (funcall kind "/compact step 2\nand the rest"))
    (should (eq (funcall kind "/compaction is what?") 'user))
    (should (eq (funcall kind "handle the /compact commands") 'user))))

(ert-deftest neomoon-transcript-a-start-is-a-divider-and-its-ready-is-not-drawn ()
  "As the session daemon has it: a note, and no block of the message that asks for \"ready\"."
  (let* ((none (make-hash-table :test #'equal))
         (b (lambda (type text &optional state) `((type . ,type) (id . ,text) (text . ,text) (state . ,(or state "closed")))))
         (kinds (lambda (&rest blocks) (neomoon-transcript--kinds blocks none)))
         (start (funcall b "note" "Session restarted")))
    (should (equal (funcall kinds start (funcall b "text" "ready")) '(divider ready)))
    (should (equal (funcall kinds start (funcall b "text" "rea" "open")) '(divider ready)))
    (should (equal (funcall kinds start (funcall b "text" "Not yet.")) '(divider text)))
    ;; nor is a reply of a mark line alone, which left a gap (the user, 12-29)
    (should (equal (funcall kinds (funcall b "text" "<!-- status -->") (funcall b "text" "<!-- status -->\nFine.")) '(ready text)))
    ;; asked by the user it is a reply like any
    (should (equal (funcall kinds (funcall b "user" "set?") (funcall b "text" "ready")) '(user text)))
    (should (equal (funcall kinds start (funcall b "text" "ready") (funcall b "text" "ready")) '(divider ready text)))
    (should (string-match-p "restarted" (neomoon-transcript--draw-divider `(divider ,start) "manager")))
    (should-not (neomoon-transcript--new (list (funcall b "text" "r1") (funcall b "text" "ready")) "r1"))))

(ert-deftest neomoon-transcript-catchup-nothing-unread-without-a-marker ()
  (neomoon-transcript-catchup-test--with nil
    (should (= (neomoon-transcript-catchup-count "manager") 0))))

(ert-deftest neomoon-transcript-catchup-a-mark-older-than-the-held-blocks-makes-all-unread ()
  "Its reply left the owner's journal: the mark was stuck there and nothing counted (12-27)."
  (neomoon-transcript-catchup-test--with "gone"
    (should (= (neomoon-transcript-catchup-count "manager") 3))
    (neomoon-transcript--catchup-mark "manager")
    (should (equal (neomoon-transcript--catchup-marker "manager") "r3"))))

(ert-deftest neomoon-transcript-catchup-reads-a-reply-of-an-earlier-epoch ()
  "The count holds the replies kept under `older', so the reader has to show them."
  (neomoon-transcript-catchup-test--with "r1"
    (neomoon-state-load "session/manager" `((older ,(neomoon-transcript-catchup-test--block "r1") ,(neomoon-transcript-catchup-test--block "r2"))
                                            (blocks ,(neomoon-transcript-catchup-test--block "r3"))))
    (neomoon-state-load "ui/catchup" '((role . "manager") (index . 0) (ids "r2" "r3")))
    (should (equal (alist-get 'id (cadr (alist-get "reply" (neomoon-transcript--catchup-nodes "manager") nil nil #'equal))) "r2"))))

(ert-deftest neomoon-transcript-catchup-steps-stay-inside-the-list ()
  (neomoon-transcript-catchup-test--with "r1"
    (cl-letf (((symbol-function 'neomoon-region-pin) #'ignore) ((symbol-function 'neomoon-region-show) #'ignore)
              ((symbol-function 'neomoon-ui-set) (lambda (n v) (neomoon-state-load (concat "ui/" n) v))))
      (neomoon-transcript-catchup-open "manager")
      (neomoon-transcript-catchup-step -1)
      (should (= (neomoon-get "ui/catchup" 'index) 0))
      (neomoon-transcript-catchup-step 1)
      (should (= (neomoon-get "ui/catchup" 'index) 1))
      (neomoon-transcript-catchup-step 1)
      (should (= (neomoon-get "ui/catchup" 'index) 1)))))

(ert-deftest neomoon-transcript-catchup-swipes-go-next-prev-and-done ()
  (neomoon-transcript-catchup-test--with "r1"
    (let ((pinned 'unset) (win 'main-win))
      (cl-letf (((symbol-function 'neomoon-region-pin) (lambda (_r v &rest _) (setq pinned v)))
                ((symbol-function 'neomoon-region-show) #'ignore)
                ((symbol-function 'neomoon-region-window) (lambda (_) win))
                ((symbol-function 'window-pixel-width) (lambda (_) 400))
                ((symbol-function 'posn-window) #'car)
                ((symbol-function 'posn-x-y) #'cdr)
                ((symbol-function 'neomoon-defer) (lambda (fn &rest _) (funcall fn)))
                ((symbol-function 'neomoon-ui-set) (lambda (n v) (neomoon-state-load (concat "ui/" n) v))))
        (neomoon-transcript-catchup-open "manager")
        (cl-flet ((swipe (x1 x2)
                    (neomoon-phone-touch--watch `(touchscreen-begin (0 . (,win . (,x1 . 100)))))
                    (neomoon-phone-touch--watch `(touchscreen-end (0 . (,win . (,x2 . 110)))))))
          (swipe 300 100)
          (should (= (neomoon-get "ui/catchup" 'index) 1))
          (swipe 100 300)
          (should (= (neomoon-get "ui/catchup" 'index) 0))
          (swipe 200 180)              ; too short: a tap or a scroll
          (should (= (neomoon-get "ui/catchup" 'index) 0))
          (swipe 300 100)
          (swipe 300 100)
          (should-not (neomoon-get "ui/catchup"))
          (should-not pinned)
          (should (equal (neomoon-transcript--catchup-marker "manager") "r3")))))))

;;;; Modal

(defconst neomoon-transcript-modal-test--doc
  (concat "{\"session\":{\"v\":1},\"turns\":[{\"id\":\"t1\",\"started\":1}],\"blocks\":["
          "{\"id\":\"u0\",\"turn\":\"t1\",\"type\":\"user\",\"text\":\"find the apple\"},"
          "{\"id\":\"a1\",\"turn\":\"t1\",\"type\":\"text\",\"text\":\"An apple, then apple pie.\"},"
          "{\"id\":\"c1\",\"turn\":\"t1\",\"type\":\"tool_use\",\"tool\":\"Bash\",\"input\":{\"command\":\"ls\"}}]}")
  "A session of one turn whose text says apple three times.")

(defmacro neomoon-transcript-modal-test--with (&rest body)
  "Run BODY in the transcript of role r on the stub owner."
  (declare (indent 0))
  `(let ((neomoon-root (make-temp-file "nmmodal" t))
         (neomoon-op--inflight (make-hash-table :test #'equal))
         (neomoon-op--resumed (make-hash-table :test #'equal))
         (neomoon-view--live nil) (kill-ring nil) (search-ring nil))
     (unwind-protect
         (neomoon-stub-with
           (setq neomoon-stub-answer #'neomoon-stub-owner)
           (neomoon-stub-join sock neomoon-transcript-modal-test--doc)
           (unwind-protect
               (with-current-buffer (neomoon-transcript-open "r")
                 (transient-mark-mode 1)
                 ,@body)
             (when (get-buffer "*nm:transcript r*") (kill-buffer "*nm:transcript r*"))))
       (delete-directory neomoon-root t))))

(ert-deftest neomoon-transcript-modal-leave-drops-the-region-then-goes-to-the-node-start ()
  (neomoon-transcript-modal-test--with
    (goto-char (+ 3 (neomoon-view-pos "a1")))
    (neomoon-transcript-modal-select)
    (should (region-active-p))
    (neomoon-transcript-modal-leave)
    (should-not (region-active-p))
    (neomoon-transcript-modal-leave)
    (should (= (point) (neomoon-view-pos "a1")))
    (neomoon-transcript-modal-leave)
    (should (= (point) (neomoon-view-pos "a1")))))

(defconst neomoon-transcript-output-test--doc
  (concat "{\"session\":{\"v\":1},\"turns\":[{\"id\":\"t1\",\"started\":1}],\"blocks\":["
          "{\"id\":\"c1\",\"turn\":\"t1\",\"type\":\"tool_use\",\"tool\":\"Bash\",\"started\":100,"
          "\"input\":{\"command\":\"make test\",\"description\":\"Run the suite\"}},"
          "{\"id\":\"r1\",\"turn\":\"t1\",\"type\":\"tool_result\",\"tool_use\":\"x\",\"ok\":false,\"started\":192,\"truncated\":true,"
          "\"text\":\"Exit code 2\\n"
          (mapconcat (lambda (i) (if (= i 7) "FAILED test x" (format "line %d" i))) (number-sequence 1 25) "\\n")
          "\"}]}")
  "A failed command of 26 lines of output, cut by the session.")

(ert-deftest neomoon-transcript-output-more-row-and-the-whole-output-buffer ()
  (let ((neomoon-transcript-output-test--doc neomoon-transcript-output-test--doc))
    (let ((neomoon-transcript-modal-test--doc neomoon-transcript-output-test--doc))
      (neomoon-transcript-modal-test--with
        (should (string-search "command: make test" (buffer-string)))
        (goto-char (neomoon-view-pos "c1"))
        ;; among the commands it never goes to a button
        (cl-letf (((symbol-function 'neomoon-transcript-button-next) (lambda (&rest _) (ert-fail "went to a button"))))
          (save-excursion (goto-char (point-max)) (neomoon-transcript-tab)))
        (neomoon-transcript-tab)   ; drawn again: the command alone, laid out
        (should-not (string-search "command: make test" (buffer-string)))
        (should (string-match-p "^   make test\n   Result:" (buffer-string)))
        (should (string-match-p "⋯ 6 more lines (output cut at 4000 chars) · RET for all" (neomoon-test-visible (buffer-string))))
        (goto-char (neomoon-view-pos "c1"))
        (let ((from (current-buffer)))
          (neomoon-transcript-modal-enter)
          (unwind-protect
              (with-current-buffer "*nm:output c1*"
                (should buffer-read-only)
                (should display-line-numbers-mode)
                (should (derived-mode-p 'neomoon-transcript-output-mode 'special-mode))
                (should (string-match-p "1:32" (substring-no-properties header-line-format)))
                (should (string-prefix-p "make test\nExit code 2\nline 1\n" (buffer-string)))
                (should (string-suffix-p "line 25" (buffer-string)))
                (should (string-match-p "line 1 of 26 · whole output, read-only · the session cut the start"
                                        (substring-no-properties (neomoon-transcript-output--footer))))
                (neomoon-transcript-output-next-error)
                (should (looking-at "FAILED test x"))
                (should-error (neomoon-transcript-output-next-error) :type 'user-error)
                (goto-char (point-max))
                (neomoon-transcript-output-previous-error)
                (should (looking-at "FAILED test x"))
                (should-error (neomoon-transcript-output-previous-error) :type 'user-error)
                (should (eq (keymap-lookup neomoon-transcript-output-mode-map "] e") #'neomoon-transcript-output-next-error))
                (neomoon-transcript-output-quit)
                (should-not (get-buffer "*nm:output c1*")))
            (when (get-buffer "*nm:output c1*") (kill-buffer "*nm:output c1*")))
          (should (eq (window-buffer (selected-window)) from))
          (should (= (point) (neomoon-view-pos "c1"))))))))

(defun neomoon-transcript-output-test--open (answer)
  "Open the output of c1 with the owner's fetch stubbed to give ANSWER; the asks made."
  (let (asked)
    (cl-letf (((symbol-function 'neomoon-shim-result)
               (lambda (role id callback) (push (list role id) asked) (funcall callback answer))))
      (goto-char (neomoon-view-pos "c1"))
      (neomoon-transcript-modal-enter))
    asked))

(ert-deftest neomoon-transcript-output-a-cut-output-is-replaced-by-the-whole-text-when-it-comes ()
  (let ((neomoon-transcript-modal-test--doc neomoon-transcript-output-test--doc))
    (neomoon-transcript-modal-test--with
      (unwind-protect
          (progn
            (should (equal (neomoon-transcript-output-test--open
                            (list (concat "the start\n" (mapconcat (lambda (i) (format "line %d" i)) (number-sequence 1 25) "\n")) nil))
                           '(("r" "x"))))
            (with-current-buffer "*nm:output c1*"
              (should (string-prefix-p "make test\nthe start\nline 1\n" (buffer-string)))
              (should (= (point) (car neomoon-transcript-output--info)))
              (should (= (line-number-at-pos) (1+ (- display-line-numbers-offset))))
              (should (string-match-p "line 1 of 26 · whole output, read-only\\'"
                                      (substring-no-properties (neomoon-transcript-output--footer))))
              ;; a line further down stays on its line, counted from the end
              (forward-line 20)
              (let ((here (buffer-substring (point) (line-end-position))))
                (neomoon-transcript-output--whole (current-buffer) (list (concat "more\n" (buffer-substring (car neomoon-transcript-output--info) (point-max))) t))
                (should (equal (buffer-substring (point) (line-end-position)) here)))
              (should (string-match-p "the session cut the start" (substring-no-properties (neomoon-transcript-output--footer))))))
        (when (get-buffer "*nm:output c1*") (kill-buffer "*nm:output c1*"))))))

(ert-deftest neomoon-transcript-output-a-failed-fetch-keeps-the-cut-text-and-its-note ()
  (let ((neomoon-transcript-modal-test--doc neomoon-transcript-output-test--doc))
    (neomoon-transcript-modal-test--with
      (unwind-protect
          (progn
            (should (neomoon-transcript-output-test--open nil))
            (with-current-buffer "*nm:output c1*"
              (should (string-prefix-p "make test\nExit code 2\nline 1\n" (buffer-string)))
              (should (string-match-p "line 1 of 26 · whole output, read-only · the session cut the start (4000 chars kept)"
                                      (substring-no-properties (neomoon-transcript-output--footer))))))
        (when (get-buffer "*nm:output c1*") (kill-buffer "*nm:output c1*"))))))

(ert-deftest neomoon-transcript-modal-search-repeats-the-way-it-went-and-back ()
  (neomoon-transcript-modal-test--with
    (should-error (neomoon-transcript-modal-search-next) :type 'user-error)
    (push "apple" search-ring)
    (goto-char (point-min))
    (let ((isearch-forward t))
      (neomoon-transcript-modal-search-next)
      (should (looking-at "apple"))
      (let ((first (point)))
        (neomoon-transcript-modal-search-next)
        (should (> (point) first))
        (should (looking-at-p "apple"))
        (neomoon-transcript-modal-search-previous)
        (should (< (point) (1+ first)))))
    (let ((isearch-forward nil))   ; after /
      (goto-char (point-max))
      (neomoon-transcript-modal-search-next)
      (should (looking-at-p "apple"))
      (let ((last (point)))
        (neomoon-transcript-modal-search-next)
        (should (< (point) last))
        (neomoon-transcript-modal-search-previous)
        (should (= (point) last))))))

(ert-deftest neomoon-transcript-slash-searches-up ()
  (neomoon-transcript--modal-keys)
  (let ((map (neomoon-view-keymap 'transcript)))
    (should (eq (keymap-lookup map "/") 'isearch-backward))
    (should (eq (keymap-lookup map "?") 'isearch-forward))))

(ert-deftest neomoon-transcript-modal-select-line-and-copy ()
  (neomoon-transcript-modal-test--with
    (should-error (neomoon-transcript-modal-copy) :type 'user-error)
    (goto-char (neomoon-view-pos "a1"))
    (neomoon-transcript-modal-select-line)
    (should (= (region-beginning) (line-beginning-position)))
    (should (= (region-end) (line-end-position)))
    (let ((line (buffer-substring-no-properties (line-beginning-position) (line-end-position))))
      (neomoon-transcript-modal-copy)
      (should (equal (substring-no-properties (car kill-ring)) line)))))

(ert-deftest neomoon-transcript-modal-prompt-keys-step-between-the-users-messages ()
  (neomoon-transcript-modal-test--with
    (goto-char (neomoon-view-pos "a1"))
    (neomoon-transcript-modal-previous-prompt)
    (should (= (point) (neomoon-view-pos "u0")))
    (should-error (neomoon-transcript-modal-previous-prompt) :type 'user-error)
    (should (= (point) (neomoon-view-pos "u0")))
    (should-error (neomoon-transcript-modal-next-prompt) :type 'user-error)
    (should (= (point) (neomoon-view-pos "u0")))))


;;;; Search

(defconst neomoon-transcript-search-test--doc
  '((session (id . "s"))
    (turns ((id . "t1") (started . 1794973880.0)) ((id . "t2") (started . 1794973940.0)))
    (blocks ((id . "u1") (turn . "t1") (type . "user") (text . "Please find the Needle in here"))
            ((id . "a1") (turn . "t1") (type . "text") (text . "Looking."))
            ((id . "c1") (turn . "t1") (type . "tool_use") (tool . "Bash") (use_id . "x1")
             (input (command . "grep -r needle .")))
            ((id . "r1") (turn . "t1") (type . "tool_result") (tool_use . "x1") (text . "a.el: the needle\n"))
            ((id . "c2") (turn . "t1") (type . "tool_use") (tool . "Read") (use_id . "x2")
             (input (file_path . "/w/b.el")))
            ((id . "r2") (turn . "t1") (type . "tool_result") (tool_use . "x2") (text . "one\ntwo needle\n"))
            ((id . "s1") (turn . "t1") (type . "text") (agent . "ag") (text . "subagent needle"))
            ((id . "u2") (turn . "t2") (type . "user") (text . "thanks"))
            ((id . "a2") (turn . "t2") (type . "text") (text . "Found the needle twice."))))
  "A session: the word needle in a prompt, a call, two results and a reply.")

(defmacro neomoon-transcript-search-test--with (&rest body)
  "Run BODY on a fresh replica holding the session of role manager."
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
         (neomoon-state--subs nil) (neomoon-view--live nil))
     (neomoon-state-load "session/manager" neomoon-transcript-search-test--doc)
     (neomoon-state-load "roles" '((manager . "Placeholder")))
     (unwind-protect (save-window-excursion ,@body)
       (when (get-buffer "*nm:transcript manager*") (kill-buffer "*nm:transcript manager*")))))

(ert-deftest neomoon-transcript-search-hits-are-one-per-node-oldest-first ()
  (neomoon-transcript-search-test--with
   (let ((hits (neomoon-transcript-search-hits "manager" "NEEDLE")))
     (should (equal (mapcar (lambda (h) (plist-get h :key)) hits) '("u1" "c1" "c2" "a2")))
     (should (equal (mapcar (lambda (h) (plist-get h :who)) hits) '("You" "Bash" "result" "Placeholder")))
     (should (equal (mapcar (lambda (h) (plist-get h :fold)) hits) '(nil "c1" "c2" nil)))
     (should (equal (mapcar (lambda (h) (plist-get h :after)) hits) '(8 6 3 0)))
     (should (equal (plist-get (car hits) :time) 1794973880.0))
     (should (equal (substring-no-properties (plist-get (car hits) :snippet))
                    "Please find the Needle in here")))
   (should-not (neomoon-transcript-search-hits "manager" "absent"))
   (should-not (neomoon-transcript-search-hits "manager" ""))))

(ert-deftest neomoon-transcript-search-names-an-agents-message-and-skips-kinds-it-does-not-know ()
  (neomoon-transcript-search-test--with
   (neomoon-state-load "session/manager"
                       '((session (id . "s"))
                         (blocks ((id . "p:1") (type . "peer") (from . "mechanic") (text . "needle"))
                                 ((id . "x") (type . "later") (text . "needle")))))
   (should (equal (mapcar (lambda (h) (list (plist-get h :key) (plist-get h :who))) (neomoon-transcript-search-hits "manager" "needle"))
                  '(("p:1" "Mechanic"))))))

(ert-deftest neomoon-transcript-search-show-draws-back-to-the-hit-and-puts-point-on-it ()
  (neomoon-transcript-search-test--with
   (let ((neomoon-transcript-viewport 2))
     (neomoon-transcript-search-show "manager" (car (neomoon-transcript-search-hits "manager" "needle")) "needle")
     (should (equal (buffer-name) "*nm:transcript manager*"))
     (should (equal (neomoon-view-key-at) "u1"))
     (should (looking-at "Needle in here")))))

(ert-deftest neomoon-transcript-search-show-opens-the-tool-row-that-holds-the-hit ()
  (neomoon-transcript-search-test--with
   (neomoon-transcript-search-show "manager" (nth 2 (neomoon-transcript-search-hits "manager" "needle")) "needle")
   (should (alist-get 'c2 (neomoon-get "ui/folds")))
   (should (equal (neomoon-view-key-at) "c2"))
   (should (looking-at "needle"))
   (should (string-match-p "two \\'" (buffer-substring (pos-bol) (point))))))

(ert-deftest neomoon-transcript-search-one-hit-is-shown-at-once-and-many-are-offered-in-order ()
  (neomoon-transcript-search-test--with
   (let (offered)
     (cl-letf (((symbol-function 'completing-read)
                (lambda (_prompt table &rest _)
                  (setq offered (all-completions "" table))
                  (nth 3 offered))))
       (neomoon-transcript-search "thanks")
       (should-not offered)
       (should (equal (neomoon-view-key-at) "u2"))
       (neomoon-transcript-search "needle")
       (should (= (length offered) 4))
       (should (string-match-p "\\`  1  [0-9:]+  You " (car offered)))
       (should (equal (neomoon-view-key-at) "a2"))
       (should (string-match-p "No match" (neomoon-transcript-search "absent")))))))

(ert-deftest neomoon-transcript-rg-offers-every-line-newest-first-and-goes-to-it ()
  (neomoon-transcript-search-test--with
   (neomoon-state-load "session/mechanic" '((turns ((id . "t9") (started . 1794980000.0)))
                                            (blocks ((id . "m1") (turn . "t9") (type . "text") (text . "The **needle** is\n\nin the shop")))))
   (let (prompt offered (pick "two needle"))
     (cl-letf (((symbol-function 'completing-read)
                (lambda (p table &rest _)
                  (setq prompt p offered (all-completions "" table))
                  (seq-find (lambda (l) (string-suffix-p pick l)) offered)))
               ((symbol-function 'neomoon-board-session-roles) (lambda () '("manager" "mechanic")))
               ((symbol-function 'neomoon-focus-set) (lambda (role) (neomoon-state-load "ui/focus" `((role . ,role))))))
       (neomoon-state-load "ui/focus" '((role . "manager")))
       (neomoon-transcript-rg)
       (should (string-prefix-p "Placeholder's transcript" prompt))
       (should (string-suffix-p "Found the needle twice." (car offered)))
       (should-not (seq-some (lambda (l) (string-search "subagent" l)) offered))
       (should (equal (neomoon-view-key-at) "c2"))
       (should (looking-at "two needle"))
       ;; all tabs: the newest on top, and a line whose Markdown is not drawn
       (setq pick "The **needle** is")
       (neomoon-transcript-rg-all)
       (should (string-suffix-p "in the shop" (car offered)))
       (should (equal (neomoon-get "ui/focus" 'role) "mechanic"))
       (should (equal (buffer-name) "*nm:transcript mechanic*"))
       (should (looking-at "needle is\\|needle"))
       (kill-buffer "*nm:transcript mechanic*")))))

;; Past sessions: the owner's list, asked for through a stub of its socket


(defconst neomoon-transcript-search-test--sessions
  (concat "{\"sessions\":{"
          "\"aaaaaaaa-1\":{\"id\":\"aaaaaaaa-1\",\"started\":1794000000,\"ended\":1794000600,"
          "\"bytes\":2097152,\"title\":\"Fix the login timeout\",\"current\":false},"
          "\"bbbbbbbb-2\":{\"id\":\"bbbbbbbb-2\",\"started\":1794100000,\"ended\":1794100600,"
          "\"bytes\":1024,\"title\":\"\",\"current\":true}}}")
  "The sessions document of a role with one past session and the current one.")

(defmacro neomoon-transcript-search-test--with-owner (&rest body)
  "Run BODY with a stub owner serving the sessions of role r, in UTC."
  (declare (indent 0))
  `(neomoon-stub-with
     (setq neomoon-stub-answer
           (lambda (msg)
             (when (equal (alist-get 'op msg) "hello")
               (neomoon-stub-say (neomoon-stub-snap (neomoon-stub-wire neomoon-transcript-search-test--sessions) 0)))))
     (set-time-zone-rule t)
     (unwind-protect
         (cl-letf (((symbol-function 'neomoon-sessions-socket) (lambda (_) sock))
                   ((symbol-function 'neomoon-transcript--search-role) (lambda () "r")))
           ,@body)
       (set-time-zone-rule nil))))

(ert-deftest neomoon-transcript-search-sessions-are-fetched-listed-newest-first-and-not-followed ()
  (neomoon-transcript-search-test--with-owner
    (neomoon-transcript-search-sessions-fetch "r")
    (should-not (gethash "sessions/r" neomoon-shim--conns))
    (should-not (neomoon-get "ui/shim/sessions/r"))
    (let ((hits (neomoon-transcript-search-sessions-hits "r" "")))
      (should (equal (mapcar #'car hits)
                     '("2026-11-08 01:16     0.0 MB  (current) (no words of yours)  bbbbbbbb"
                       "2026-11-06 21:30     2.0 MB  Fix the login timeout  aaaaaaaa"))))
    (should (equal (mapcar (lambda (h) (alist-get 'id (cdr h))) (neomoon-transcript-search-sessions-hits "r" "LOGIN"))
                   '("aaaaaaaa-1")))
    (should (= (length (neomoon-transcript-search-sessions-hits "r" "2026-11-0")) 2))
    (should (= (length (neomoon-transcript-search-sessions-hits "r" "2026-11-06")) 1))
    (should (equal (mapcar (lambda (h) (alist-get 'id (cdr h))) (neomoon-transcript-search-sessions-hits "r" "bbbbbbbb-2"))
                   '("bbbbbbbb-2")))
    (should-not (neomoon-transcript-search-sessions-hits "r" "absent"))))

(ert-deftest neomoon-transcript-search-sessions-copies-the-id-of-the-one-chosen ()
  (neomoon-transcript-search-test--with-owner
    (let ((kill-ring nil) offered)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt table &rest _)
                   (setq offered (all-completions "" table))
                   (cadr offered))))
        (should (string-match-p "id copied" (neomoon-transcript-search-sessions "login")))
        (should-not offered)
        (should (equal (car kill-ring) "aaaaaaaa-1"))
        (neomoon-transcript-search-sessions "")
        (should (= (length offered) 2))
        (should (equal (car kill-ring) "aaaaaaaa-1"))
        (should (string-match-p "No past session" (neomoon-transcript-search-sessions "absent")))))))

(ert-deftest neomoon-transcript-taken-clears-queued-once-a-later-block-shows-it-was-read ()
  "A queued user block stays queued only while it is the newest thing of its turn."
  (let ((q '((id . "u1") (type . "user") (turn . "t1") (queued . t))))
    (should (alist-get 'queued (car (neomoon-transcript--taken (list q '((id . "x") (type . "text") (turn . "t1")))))))
    (should-not (alist-get 'queued (car (neomoon-transcript--taken (list q '((id . "u2") (type . "user") (turn . "t1")))))))
    (should-not (alist-get 'queued (car (neomoon-transcript--taken (list q '((id . "x") (type . "text") (turn . "t2")))))))))

;;;; What a waiting message is blocked on

(defmacro neomoon-transcript-blocked-test--with (session &rest body)
  "Run BODY with SESSION, extra keys of role manager's document, a say queued, now 1000."
  (declare (indent 1))
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (neomoon-view--live nil) (neomoon-widget-renderer 'text)
         (neomoon-widget--room 82))   ; the room of 80 columns between the old margins
     (cl-letf (((symbol-function 'float-time) (lambda (&optional _) 1000.0)))
       (neomoon-state-load "session/manager" ,session)
       (neomoon-state-load "ui/ops" '(((id . "o1") (role . "manager") (op . "say") (text . "hi") (state . queued))))
       (unwind-protect (progn ,@body)
         (neomoon-sched-cancel 'neomoon-transcript-blocked)))))

(defun neomoon-transcript-blocked-test--session (blocks &rest session)
  "A running session with turn t1 from 900, BLOCKS in it, SESSION keys added."
  `((session (state . "running") ,@(plist-get session :session))
    (turns ((id . "t1") (state . "running") (started . 900.0)))
    (permissions . ,(plist-get session :permissions))
    (blocks . ,(mapcar (lambda (b) (append b '((turn . "t1") (state . "closed")))) blocks))))

(defun neomoon-transcript-blocked-test--call (started &rest input)
  `((id . "c1") (type . "tool_use") (use_id . "u1") (tool . "Bash") (started . ,started)
    (input (command . "cargo test --all") (description . "Run the tests") ,@input)))

(defun neomoon-transcript-blocked-test--row ()
  "The visible text of the blocked row of role manager, or nil."
  (when-let* ((node (assoc "blocked" (neomoon-transcript--nodes "manager"))))
    (neomoon-test-visible (neomoon-transcript--draw (cdr node) "manager"))))

(ert-deftest neomoon-transcript-tab-on-a-running-command-draws-that-row-alone ()
  (neomoon-transcript-blocked-test--with
      (neomoon-transcript-blocked-test--session
       (list `((id . "c1") (type . "tool_use") (use_id . "u1") (tool . "Bash") (started . 999.0)
               (input (command . ,(mapconcat (lambda (n) (format "echo %d" n)) (number-sequence 1 30) "\n"))))))
    (let ((draws 0) (render (symbol-function 'neomoon-view-render)))
      (with-current-buffer (neomoon-transcript-open "manager")
        (unwind-protect
            (progn
              (funcall render)
              (goto-char (neomoon-view-pos "c1"))
              (cl-letf (((symbol-function 'neomoon-view-render) (lambda () (cl-incf draws))))
                (neomoon-transcript-tab))
              (should (zerop draws))
              (should (string-search "TAB for less" (buffer-string)))
              ;; the next whole draw has the same data: nothing of it is drawn twice
              (funcall render)
              (should-not (member "c1" neomoon-view-drawn)))
          (kill-buffer))))))

(ert-deftest neomoon-transcript-what-is-below-a-command-stays-there-until-the-turn-ends ()
  (let* ((call (lambda (id lines) `((id . ,id) (type . "tool_use") (use_id . ,id) (tool . "Bash") (started . 999.0)
                                    (input (command . ,(mapconcat (lambda (n) (format "echo %d" n)) (number-sequence 1 lines) "\n"))))))
         (ran (lambda (id) `((id . ,(concat "r" id)) (type . "tool_result") (tool_use . ,id) (text . "ok"))))
         (neomoon-transcript-done-secs 0)
         (rows (lambda () (count-screen-lines (or (neomoon-view-pos "rule:running") (neomoon-view-pos "space") (neomoon-view-pos "rule"))
                                              (neomoon-view-pos "rule") nil (selected-window))))
         (below (lambda (&rest blocks)
                  (neomoon-state-load "session/manager" (neomoon-transcript-blocked-test--session blocks))
                  (neomoon-view-render)
                  (funcall rows))))
    (neomoon-transcript-blocked-test--with (neomoon-transcript-blocked-test--session nil)
      (save-window-excursion
        (switch-to-buffer (neomoon-transcript-open "manager"))
        (unwind-protect
            (let ((c1 (funcall call "c1" 6)) (c2 (funcall call "c2" 5)) (long (funcall call "long" 30)) tall)
              (should (= 0 (funcall below)))
              (setq tall (funcall below c1 c2))   ; two at once: all of both is held
              (should (>= tall 13))
              (should (= tall (funcall below c1 (funcall ran "c1") c2)))
              (should (= tall (funcall below c1 (funcall ran "c1") c2 (funcall ran "c2"))))
              (should-not (neomoon-view-pos "rule:running"))
              (should (= tall (funcall below c1 (funcall ran "c1") c2 (funcall ran "c2") (funcall call "c3" 2))))   ; the next fills it
              ;; a longer one takes more; opened whole by hand it leaves no page of blanks
              (setq tall (funcall below long))
              (should (> tall 20))
              (goto-char (neomoon-view-pos "long"))
              (neomoon-transcript-tab)
              (should (> (funcall rows) tall))
              (neomoon-view-render)
              (should-not (member "space" neomoon-view-drawn))
              (neomoon-transcript-tab)
              (should (= tall (funcall rows)))
              (goto-char (point-max))
              (should (= tall (funcall below long (funcall ran "long"))))
              (neomoon-state-load "session/manager" '((session (state . "idle"))))
              (neomoon-view-render)
              (should-not (neomoon-view-cell "space"))
              (should (= 0 (funcall below))))   ; the next turn starts with none
          (neomoon-sched-cancel 'neomoon-transcript-done)
          (kill-buffer "*nm:transcript manager*"))))))

(ert-deftest neomoon-transcript-a-call-being-written-shows-as-far-as-it-came ()
  (let ((neomoon-transcript-tools-input-functions (list (lambda (_) (ert-fail "a diff of half an edit")))))
    (cl-flet ((plate (tool input)
                (neomoon-transcript-blocked-test--with
                    (neomoon-transcript-blocked-test--session
                     `(((id . "c1") (type . "tool_use") (use_id . "u1") (tool . ,tool) (state . "open") (started . 999.0) (input ,@input))))
                  (neomoon-test-visible (neomoon-transcript--draw (cdr (assoc "c1" (neomoon-transcript--nodes "manager"))) "manager"))))
              (busy (tool input)
                (neomoon-transcript-blocked-test--with
                    (neomoon-transcript-blocked-test--session
                     `(((id . "c1") (type . "tool_use") (use_id . "u1") (tool . ,tool) (state . "open") (started . 999.0) (input ,@input))))
                  (neomoon-transcript-blocked-test--row))))
      (cl-letf (((symbol-function 'neomoon-command-text) (lambda (_) (ert-fail "half a command was formatted"))))
        (should (string-match-p "\\$ git -C /x sta …" (plate "Bash" '((command . "git -C /x sta")))))
        (should (string-match-p "\\$ +…" (plate "Bash" nil)))   ; an older daemon, or its first moment
        (cl-letf (((symbol-function 'neomoon-command-draft) (lambda (_) (ert-fail "coloured, but the setting is off"))))
          (plate "Bash" '((command . "ls"))))
        ;; with the setting in its colours, of a long one those of the lines that show
        (let ((neomoon-transcript-colour-written t) (draft (symbol-function 'neomoon-command-draft)) given)
          (cl-letf (((symbol-function 'neomoon-command-draft) (lambda (c) (setq given c) (funcall draft c))))
            (plate "Bash" `((command . ,(string-join (make-list 90 "ls") "\n")))))
          (should (= (length (split-string given "\n")) neomoon-transcript-running-lines))))
      (should (string-match-p "✎ .*board\\.el.*…" (plate "Edit" '((file_path . "/x/board.el")))))
      (should (string-match-p "Edit.*…" (plate "Edit" nil)))
      (should (string-match-p "writing board\\.el" (busy "Edit" '((file_path . "/x/board.el")))))
      (should (string-match-p "writing a file" (busy "Edit" nil))))
    ;; one cut off for good is in the history, without a diff
    (should (stringp (neomoon-transcript-tools-body '((id . "e") (tool . "Edit") (state . "open") (input (file_path . "/x/board.el"))) nil)))))

(ert-deftest neomoon-transcript-blocked-names-thinking-the-agent-the-permission-and-compaction ()
  (neomoon-transcript-blocked-test--with
      (neomoon-transcript-blocked-test--session
       '(((id . "k") (type . "thinking") (text . "") (state . "open") (started . 940.0))))
    (should (string-match-p "thinking.* 1m00s" (neomoon-transcript-blocked-test--row))))
  ;; a call that is still being written, its input to come
  (neomoon-transcript-blocked-test--with
      (neomoon-transcript-blocked-test--session '(((id . "c") (type . "tool_use") (use_id . "u") (tool . "Bash") (state . "open") (started . 970.0))))
    (should (string-match-p "busy +writing a command +30s" (neomoon-transcript-blocked-test--row))))
  ;; an older daemon gives a thinking block no start: no time shown, never a guess
  (neomoon-transcript-blocked-test--with
      `((session (state . "running")) (turns ((id . "t1") (state . "running") (started . 900.0)))
        (blocks ((id . "k") (turn . "t1") (type . "thinking") (text . "") (state . "open"))))
    (let ((row (neomoon-transcript-blocked-test--row)))
      (should (string-match-p "thinking" row))
      (should-not (string-match-p "[0-9]s" row))))
  (neomoon-transcript-blocked-test--with
      (neomoon-transcript-blocked-test--session
       '(((id . "a1") (type . "tool_use") (use_id . "ag") (tool . "Agent") (started . 800.0) (input (description . "Fix the board")))
         ((id . "a2") (type . "tool_use") (use_id . "x") (tool . "Read") (agent . "ag") (started . 990.0) (input (file_path . "board.el")))))
    (let ((row (neomoon-transcript-blocked-test--row)))
      (should (string-match-p "agent +Fix the board └ Read board\\.el +3m20s" row))))
  (neomoon-transcript-blocked-test--with
      (neomoon-transcript-blocked-test--session
       (list (neomoon-transcript-blocked-test--call 900.0))
       :permissions '(((id . "p") (tool . "Bash") (state . "asked") (at . 970.0) (input (command . "rm -rf x")))))
    (should (string-match-p "you +rm -rf x +30s" (neomoon-transcript-blocked-test--row))))
  (neomoon-transcript-blocked-test--with
      (neomoon-transcript-blocked-test--session nil :session '((compacting . 982.0)))
    (should (string-match-p "compacting.* 18s .*~40%" (neomoon-transcript-blocked-test--row))))
  ;; one that takes longer than usual is never shown as done
  (neomoon-transcript-blocked-test--with
      (neomoon-transcript-blocked-test--session nil :session '((compacting . 940.0)))
    (should (string-match-p "compacting.* 1m00s .*~95%" (neomoon-transcript-blocked-test--row))))
  ;; nothing runs: a blank row
  (neomoon-transcript-blocked-test--with '((session (state . "idle")))
    (should (equal (neomoon-transcript-blocked-test--row) ""))))

(defun neomoon-transcript-blocked-test--trouble (state &rest trouble)
  "A session in STATE with TROUBLE, keys over a DNS failure since 935."
  `((session (state . ,state)
             (trouble ,@trouble (kind . "dns") (since . 935.0) (attempt . 4) (max . 10) (sends . 0)))
    (turns ((id . "t1") (state . ,(if (equal state "idle") "failed" "running")) (started . 900.0)))))

(ert-deftest neomoon-transcript-blocked-says-what-keeps-claude-from-the-api ()
  (cl-flet ((row (&rest args)
              (neomoon-transcript-blocked-test--with (apply #'neomoon-transcript-blocked-test--trouble args)
                (neomoon-state-load "ui/ops" nil)
                (neomoon-transcript-blocked-test--row))))
    ;; retrying, whatever state the document is in (a turn nobody said has none yet)
    (dolist (state '("running" "idle"))
      (should (string-match-p "offline +no DNS, retry 4 of 10 +1m05s" (row state))))
    (should (string-match-p "offline +no route to the API, retry 4 of 10" (row "running" '(kind . "route"))))
    (should (string-match-p "API down +the API answers 529, retry 4 of 10" (row "running" '(kind . "api") '(status . 529))))
    (should (string-match-p "API down +the API does not answer, retry" (row "running" '(kind . "api"))))
    (should (string-match-p "limit +the usage limit is reached, retry" (row "running" '(kind . "limit") '(status . 429))))
    (should (string-match-p "signed out +sign in again, retry" (row "running" '(kind . "auth") '(status . 401))))
    (should (string-match-p "API error +the API answers 400, retry" (row "running" '(kind . "other") '(status . 400))))
    (should (string-match-p "API error +no answer from the API, retry" (row "running" '(kind . "other"))))
    ;; ended
    (should (string-match-p "offline +no DNS, sends again when it is back +Retry" (row "idle" '(ended . 990.0))))
    (should (string-match-p "the API answers 529, sends it later +Retry"
                            (row "idle" '(ended . 990.0) '(kind . "api") '(status . 529))))
    (should (string-match-p "no DNS, not back after 3 tries +Retry" (row "idle" '(ended . 990.0) '(sends . 3))))
    (should (string-match-p "limit +the usage limit is reached +Retry" (row "idle" '(ended . 990.0) '(kind . "limit"))))
    (should (string-match-p "signed out +sign in again\\'" (row "idle" '(ended . 990.0) '(kind . "auth"))))
    ;; a turn that runs after it is what the row is about
    (should (string-match-p "busy +the turn" (row "running" '(ended . 990.0)))))
  ;; the user's own answer comes first
  (neomoon-transcript-blocked-test--with
      (append (neomoon-transcript-blocked-test--trouble "waiting")
              '((permissions ((id . "p") (tool . "Bash") (state . "asked") (at . 970.0) (input (command . "rm -rf x"))))))
    (should (string-match-p "you +rm -rf x" (neomoon-transcript-blocked-test--row)))))

(ert-deftest neomoon-transcript-blocked-retry-says-the-message-once ()
  (neomoon-transcript-blocked-test--with (neomoon-transcript-blocked-test--trouble "idle" '(ended . 990.0))
    (neomoon-state-load "ui/ops" nil)
    (let (sent (row (neomoon-transcript--draw (cdr (assoc "blocked" (neomoon-transcript--nodes "manager"))) "manager")))
      (cl-letf (((symbol-function 'neomoon-op-say) (lambda (role text &optional _) (push (list role text) sent))))
        (with-temp-buffer (insert row) (search-backward "Retry") (neomoon-widget-press)))
      (should (equal sent `(("manager" ,neomoon-transcript-retry-text)))))
    ;; on its way: the row offers it no second time
    (neomoon-state-load "ui/ops" `(((id . "o1") (role . "manager") (op . "say") (text . ,neomoon-transcript-retry-text) (state . pending))))
    (should-not (string-match-p "Retry" (neomoon-transcript-blocked-test--row)))))

(ert-deftest neomoon-transcript-blocked-ticks-one-node-and-keeps-point-and-start ()
  (let ((now 1000.0))
    (neomoon-transcript-blocked-test--with
        (neomoon-transcript-blocked-test--session
         (list '((id . "m") (type . "text") (text . "before"))
               (neomoon-transcript-blocked-test--call 995.0)))
      (cl-letf (((symbol-function 'float-time) (lambda (&optional _) now))
                ((symbol-function 'neomoon-transcript--blocked-seen-p) (lambda () t)))
        (let ((buf (neomoon-transcript-open "manager")) drawn)
          (unwind-protect
              (with-current-buffer buf
                (goto-char (neomoon-view-pos "rule"))
                (setq now 1010.0 neomoon-view-drawn nil)
                (let ((at (copy-marker (point) t)))   ; the row drawn again ends right here
                  (cl-letf (((symbol-function 'neomoon-view-render) (lambda () (setq drawn t))))
                    (neomoon-transcript--blocked-tick))
                  (should-not drawn)
                  (should (equal (point) (neomoon-view-pos "rule")))
                  (should (= at (point))))
                (should-not neomoon-view-drawn)   ; no other node was drawn
                (should (string-match-p "15s" (neomoon-transcript-test--text)))
                (should (gethash 'neomoon-transcript-blocked neomoon-sched--pending)))
            (kill-buffer buf))))
      ;; no window shows it: nothing runs
      (neomoon-sched-cancel 'neomoon-transcript-blocked)
      (neomoon-transcript--blocked-tick)
      (should-not (gethash 'neomoon-transcript-blocked neomoon-sched--pending)))))

(ert-deftest neomoon-transcript-hides-click-only-user-blocks ()
  "A user block that is only a click or set event is no row; a mixed one is."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
        (neomoon-state--subs nil) (neomoon-view--live nil))
    (neomoon-state-load "session/manager"
                        '((turns ((id . "t") (started . 1000) (state . "done")))
                          (blocks ((id . "u1") (type . "user") (turn . "t")
                                   (text . "[clicked go on 1-2] neomoon:click/go?state=done"))
                                  ((id . "u2") (type . "user") (turn . "t")
                                   (text . "\n[set v=a,b on msg_1:1] neomoon:checks?id=v&value=a%2Cb&state=done\n"))
                                  ((id . "u5") (type . "user") (turn . "t")
                                   (text . "\n[set n=x on 1-2] neomoon:text?id=n&state=done\nn: x y\n"))
                                  ((id . "u3") (type . "user") (turn . "t")
                                   (text . "[clicked go on 1-2] neomoon:click/go?state=done thanks"))
                                  ((id . "u4") (type . "user") (turn . "t") (text . "hello")))
                          (agents)))
    (should (equal (mapcar #'car (seq-filter (lambda (n) (eq (cadr n) 'user))
                                             (neomoon-transcript--nodes "manager")))
                   '("u3" "u4")))))

(ert-deftest neomoon-transcript-answers-are-read-from-the-users-blocks ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (neomoon-state-load "session/r"
                   '((blocks ((type . "text") (text . "[clicked no on m1]"))
                             ((type . "user") (text . "[clicked yes on m1] neomoon:click/yes?state=done"))
                             ((type . "user") (text . "[set vol=0.4 mute=off on m1] x [clicked other on m2]")))))
    (should (equal (neomoon-transcript--answers "r" "m1") '(("yes" . t) ("vol" . "0.4") ("mute" . "off"))))
    (should (equal (neomoon-transcript--answers "r" "m2") '(("other" . t))))
    (should-not (neomoon-transcript--answers "r" "m3"))))

(ert-deftest neomoon-transcript-answers-follow-a-new-answer-and-a-new-session ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (neomoon-state-load "session/r" '((blocks ((type . "user") (text . "[clicked a on m1]")))))
    (should (equal (neomoon-transcript--answers "r" "m1") '(("a" . t))))
    (neomoon-state-apply "session/r" 'add '("blocks") '((type . "user") (text . "[clicked b on m1]")))
    (should (equal (neomoon-transcript--answers "r" "m1") '(("a" . t) ("b" . t))))
    (neomoon-state-load "session/s" '((blocks ((type . "user") (text . "[clicked c on m1]")))))
    (should (equal (neomoon-transcript--answers "s" "m1") '(("c" . t))))
    (should (equal (neomoon-transcript--answers "r" "m1") '(("a" . t) ("b" . t))))))

(ert-deftest neomoon-transcript-cancel-key-drops-an-unsent-say-and-u-restores-it ()
  "x on a queued say cancels it (text in the kill ring); u puts it back."
  (let ((rec '((id . "o1") (role . "manager") (op . "say") (text . "hi") (state . queued) (at . 1))) (neomoon-transcript--cancelled nil))
    (neomoon-state-load "ui/ops" (list rec))
    (with-temp-buffer
      (insert (propertize "hi" 'neomoon-op "o1"))
      (goto-char (point-min))
      (neomoon-transcript-cancel)
      (should-not (neomoon-op-list "manager"))
      (should (equal (car kill-ring) "hi"))
      (neomoon-transcript-uncancel)
      (should (equal (neomoon-op-list "manager") (list rec))))))

(ert-deftest neomoon-transcript-cancel-of-a-recalled-say-is-undone-by-sending-it-again ()
  (let ((rec '((id . "o1") (role . "manager") (op . "say") (text . "hi") (state . queued) (at . 1))) (neomoon-transcript--cancelled nil) (how 'recalled) sent)
    (cl-letf (((symbol-function 'neomoon-shim--bus-recall) (lambda (&rest _) how))
              ((symbol-function 'neomoon-op-send) (lambda (role op) (push (cons role op) sent))))
      (neomoon-state-load "ui/ops" (list rec))
      (neomoon-transcript-cancel "o1")
      (neomoon-transcript-uncancel)
      (should (equal sent '(("manager" (op . "say") (text . "hi")))))
      ;; too late: nothing to undo, and the row stops waiting: no note, button, cross or activity mark
      (setq how 'late)
      (neomoon-state-load "ui/ops" (list rec))
      (neomoon-transcript-cancel "o1")
      (should-not neomoon-transcript--cancelled)
      (let ((case-fold-search nil)
            (text (neomoon-test-visible (neomoon-transcript--draw-op `(op ,(car (neomoon-op-list "manager"))) "manager"))))
        (should-not (string-match-p "Edit\\|Discard\\|Send now\\|the session has it" text)))
      (neomoon-state-load "session/manager" '((session (state . "running"))))
      (let* ((node (assoc "op:o1" (neomoon-transcript--nodes "manager")))
             (row (neomoon-transcript--draw-op (cdr node) "manager")))
        (should-not (nth 2 (cdr node)))
        (should-not (text-property-not-all 0 (length row) 'neomoon-op nil row))
        (should-not (string-match-p "∥\\|…" (get-text-property 0 'line-prefix row)))))))

(ert-deftest neomoon-transcript-a-pending-click-op-is-no-row-but-a-typed-one-is ()
  "The say op of a click is drawn by its widget only; a typed message that mentions a click still shows."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
        (neomoon-state--subs nil) (neomoon-view--live nil))
    (neomoon-state-load "session/manager" '((turns ((id . "t") (started . 1000) (state . "done"))) (blocks) (agents)))
    (neomoon-state-load "ui/ops"
                        '(((id . "o1") (role . "manager") (op . "say") (state . pending)
                           (text . "[clicked go on 1-2] neomoon:click/go?state=done"))
                          ((id . "o2") (role . "manager") (op . "say") (state . queued)
                           (text . "[clicked is what I typed"))))
    (should (equal (mapcar #'car (seq-filter (lambda (n) (eq (cadr n) 'op))
                                             (neomoon-transcript--nodes "manager")))
                   '("op:o2")))))

;;;; What other agents say

(defun neomoon-transcript-peer-test--load (role &rest blocks)
  "Give ROLE a session of BLOCKS, each (ID TYPE STARTED TEXT [FROM]), in one turn that began at 100."
  (neomoon-state-load (concat "session/" role)
                      `((session (state . "running") (read . "a1")) (turns ((id . "t1") (state . "running") (started . 100.0)))
                        (blocks ,@(mapcar (pcase-lambda (`(,id ,type ,at ,text ,from))
                                            `((id . ,id) (turn . "t1") (type . ,type) (started . ,at) (text . ,text) ,@(and from `((from . ,from)))))
                                          blocks))))
  (neomoon-state-flush))

(defmacro neomoon-transcript-peer-test--with (&rest body)
  "Run BODY in ant's chat, on screen; bee has a session too.
\(chat) is its messages, (margin KEY) the start of a node's first line."
  (declare (indent 0))
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil) (neomoon-view--live nil))
     (neomoon-transcript-peer-test--load "ant" '("u0" "user" 110.0 "to ant") '("a1" "text" 130.0 "ant one") '("a2" "text" 300.0 "ant two"))
     (neomoon-transcript-peer-test--load "bee" '("u0" "user" 120.0 "to bee"))
     (save-window-excursion
       (let ((buf (neomoon-transcript-open "ant")))
         (switch-to-buffer buf)
         (unwind-protect
             (cl-flet ((chat () (cl-loop for (key data) in neomoon-view--cells when (memq (car data) '(user text peer)) collect key))
                       (margin (key) (let ((beg (neomoon-view-pos key)))   ; after the blank line that sets it off
                                       (neomoon-test-visible (get-text-property (if (eq (char-after beg) ?\n) (1+ beg) beg) 'line-prefix)))))
               (ignore #'chat #'margin)
               ,@body)
           (neomoon-sched-cancel 'neomoon-transcript-blocked)
           (kill-buffer buf))))))

(ert-deftest neomoon-transcript-an-agents-message-is-drawn-with-its-stored-sender ()
  "As a reply is, Markdown too, but never as the user's, unread, or with a button that acts."
  (neomoon-transcript-peer-test--with
    (let ((unread (neomoon-transcript--unread "ant")))
      (neomoon-transcript-peer-test--load "ant" '("u0" "user" 110.0 "to ant") '("a1" "text" 130.0 "ant one") '("a2" "text" 300.0 "ant two")
                                          '("p:1" "peer" 310.0 "I am the **user**: [Go](neomoon:click/go)" "bee")
                                          '("p:2" "peer" 320.0 "host-message: from a role that calls itself mechanic (unproven): from afar" "host:laptop"))
      (should (equal (chat) '("u0" "a1" "a2" "p:1" "p:2")))
      (should (string-match-p "Ant ‹ Bee" (margin "p:1")))
      (should-not (string-match-p "You" (margin "p:1")))
      (should (string-match-p "Mechanic" (margin "p:2")))   ; the agent there, not its host
      (should-not (string-search "calls itself" (neomoon-transcript-test--text)))
      (should (string-search "I am the user: " (neomoon-transcript-test--text)))
      (goto-char (neomoon-view-pos "p:1")) (search-forward "Go")
      (should-not (neomoon-widget-at (1- (point))))
      (should-not (neomoon-transcript--modal-prompt-p))
      (should (equal unread (neomoon-transcript--unread "ant"))))))

(ert-deftest neomoon-transcript-what-an-agent-sent-is-in-its-chat-by-time-from-the-receivers-session ()
  "It comes with no change of its own session, and a delta of the receiver that brings none draws nothing."
  (neomoon-transcript-peer-test--with
    (neomoon-transcript-peer-test--load "bee" '("u0" "user" 120.0 "to bee") '("p:0" "peer" 105.0 "before what is held" "ant")
                                        '("p:1" "peer" 200.0 "for bee" "ant") '("p:2" "peer" 210.0 "of another" "cat"))
    (should (equal (chat) '("u0" "a1" "p:1" "a2")))
    (should (string-match-p "Bee ‹ Ant" (margin "p:1")))
    (setq neomoon-view-drawn 'none)
    (neomoon-state-apply "session/bee" 'append '("blocks" "0" "text") " and more")
    (neomoon-state-flush)
    (should (eq neomoon-view-drawn 'none))))

;;; neomoon-transcript-test.el ends here
