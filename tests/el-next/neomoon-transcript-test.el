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


;;;; Tools

(ert-deftest neomoon-transcript-tools-generic-row-and-mcp-label ()
  (should (equal (neomoon-transcript-tools-label "mcp__plugin_x_emacs__buffer_get") "emacs buffer_get")))

(ert-deftest neomoon-transcript-each-running-command-has-a-gap-above-it ()
  (cl-flet ((keys (&rest ids) (mapcar #'car (neomoon-transcript--running-nodes (mapcar (lambda (id) (list id 'tool nil nil)) ids) nil))))
    (should-not (keys))
    (should (equal (keys "c1") '("rule:running" "c1")))
    (should (equal (keys "c3" "c2" "c1") '("rule:running" "c3" "rule:c2" "c2" "rule:c1" "c1")))))

(ert-deftest neomoon-transcript-a-command-seen-written-settles-once-when-complete ()
  (with-temp-buffer
    (cl-letf* ((neomoon-transcript-effect t) (neomoon-reduced-motion nil)
               ((symbol-function 'neomoon-fx-available-p) #'always)
               (note (lambda (id state)
                       (neomoon-transcript--note-written id `((tool . "Bash") (state . ,state)))
                       (gethash id neomoon-transcript--written))))
      ;; one that was never seen half-written just stands there
      (should-not (funcall note "c0" "done"))
      (should (eq (funcall note "c1" "open") 'open))
      (should (eq (funcall note "c1" "done") 'complete))
      ;; drawn again it does not start over
      (puthash "c1" 'played neomoon-transcript--written)
      (should (eq (funcall note "c1" "done") 'played))
      (let ((neomoon-transcript-effect nil))
        (funcall note "c2" "open")
        (should-not (funcall note "c2" "done"))))))

(ert-deftest neomoon-transcript-inline-a-code-block-has-its-languages-colours ()
  (let ((text (neomoon-transcript-inline-fence "sh later" "git log -1\n\nls  'a'")))
    (should (equal (substring-no-properties text) "git log -1\n\nls  'a'"))   ; as it was written
    (should (equal (get-text-property 0 'face text) '(font-lock-function-call-face neomoon-code)))
    (should (equal (ensure-list (get-text-property 4 'face text)) '(neomoon-code))))
  (should (neomoon-transcript-inline-fence "python" "import os"))
  (dolist (lang '("" "text" "mermaid")) (should-not (neomoon-transcript-inline-fence lang "a"))))

(ert-deftest neomoon-transcript-tools-body-of-an-open-command-is-the-command ()
  (let ((body (neomoon-transcript-tools-body '((tool . "Bash") (input . ((command . "ls") (description . "List") (timeout . 9000)))) nil nil t)))
    (should (equal (substring-no-properties body) "ls\ntimeout: 9000\n(no result yet)\n"))))

(ert-deftest neomoon-transcript-tools-body-shows-input-then-a-cut-result ()
  (let ((body (neomoon-test-visible
               (neomoon-transcript-tools-body '((tool . "Bash") (input . ((command . "ls"))))
                              `((ok . t) (text . ,(mapconcat #'number-to-string (number-sequence 1 30) "\n")))
                              3))))
    (should (equal body "command: ls\nResult:\n1\n2\n3\n⋯ 27 more lines · RET for all")))
  (should (string-match-p "⋯ 1 more lines (output cut at 4000 chars) · RET for all"
                          (neomoon-test-visible (neomoon-transcript-tools-body '((tool . "Bash") (input . ((command . "ls"))))
                                                                          '((ok . t) (truncated . t) (text . "1\n2\n3")) 2))))
  (should-not (string-match-p "more lines" (neomoon-test-visible (neomoon-transcript-tools-body '((tool . "Bash") (input . ((command . "ls"))))
                                                                                          '((ok . t) (text . "1\n2")) 2))))
  (should (string-match-p "no result yet" (neomoon-transcript-tools-body '((tool . "Bash") (input . ((command . "ls")))) nil))))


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

(ert-deftest neomoon-transcript-inline-a-checklist-that-is-wrong-says-why ()
  (let ((neomoon-transcript--inline-seen (make-hash-table :test #'equal)) (neomoon-report-functions nil))
    (should (string-match-p "not drawn: a checklist needs rows" (neomoon-transcript-inline-fence "widgetry" "(checklist a \"What?\")")))
    (should (string-match-p "not drawn: a checklist row is" (neomoon-transcript-inline-fence "widgetry" "(checklist a \"What?\" (b))")))))

(defun neomoon-transcript-inline-test--said ()
  "The text of the one answer sent."
  (neomoon-transcript-inline-test--settle)
  (should (= (length neomoon-stub-acts) 1))
  (alist-get 'text (car neomoon-stub-acts)))

(ert-deftest neomoon-transcript-inline-a-table-lines-up-its-columns-and-can-ask-for-one ()
  (neomoon-transcript-inline-test--with "Pick:\n```widgetry\n(table disk \"Which?\" (\"Name\" \"Size\") :pick one (a \"cargo\" 12) (b \"node modules\" \"3 GB\" :on t))\n```"
    (let ((lines (split-string (substring-no-properties (neomoon-transcript-inline-test--text)) "\n")))
      (should (= (string-search "Size" (seq-find (lambda (l) (string-search "Size" l)) lines))
                 (string-search "12" (seq-find (lambda (l) (string-search "cargo" l)) lines))
                 (string-search "3 GB" (seq-find (lambda (l) (string-search "node" l)) lines)))))
    (neomoon-transcript-inline-test--press "cargo")
    (should (equal (neomoon-widget-value "m1" "disk") "a"))
    (neomoon-transcript-inline-test--press "Send")
    (should (string-prefix-p "[set disk=a on m1] neomoon:checks" (neomoon-transcript-inline-test--said)))))

(ert-deftest neomoon-transcript-inline-a-wide-table-is-cut-to-the-room ()
  (let ((neomoon-widget-context '("r" . "m1")) (neomoon-md-room 40) (neomoon-state--docs (make-hash-table :test #'equal)))
    (dolist (line (split-string (neomoon-transcript-inline-fence "widgetry" (format "(table t \"T\" (\"A\" \"B\") (a \"abc\" \"%s\"))" (make-string 90 ?x))) "\n"))
      (should (<= (string-width line) 40)))))

(ert-deftest neomoon-transcript-inline-lists-are-on-the-forms-card ()
  "A checklist, table and ranking have the plate, and no row is longer than it (the user, 12-26)."
  (let ((neomoon-widget-context '("r" . "m1")) (neomoon-md-room 50) (neomoon-state--docs (make-hash-table :test #'equal)) (long (mapconcat #'identity (make-list 30 "word") " ")))
    (cl-letf (((symbol-function 'neomoon-widget-svg-p) #'always) ((symbol-function 'frame-char-width) (lambda (&rest _) 8)) ((symbol-function 'frame-char-height) (lambda (&rest _) 16)))
      (dolist (form (list (format "(checklist c \"%s\" (a \"One\" \"%s\") (b \"Two\" \"short\"))" long long) "(table t \"T\" (\"A\" \"B\") (a \"x\" \"y\"))"
                          (format "(ranking r \"R\" (a \"One\" \"%s\") (b \"Two\"))" long)))
        (let* ((text (neomoon-transcript-inline-fence "widgetry" form)) (lines (split-string text "\n")))
          (should (equal (get-text-property 0 'neomoon-plate (car lines)) (plist-get neomoon-transcript--plate-look :cap)))
          (should (seq-find (lambda (l) (string-match-p "Send" l)) lines))
          (dolist (l lines) (should (<= (string-width l) 50)))))
      ;; Send is beside Tick all, and what fits stays beside its title
      (let ((text (substring-no-properties (neomoon-transcript-inline-fence "widgetry" "(checklist c \"C\" (a \"One\" \"more\"))"))))
        (should (string-match-p "Tick all.*Send none" text))
        (should (string-match-p "One +more" text))))))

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
  (neomoon-transcript-inline-test--with "Set up:\n```widgetry\n(form box \"New box\" (text name \"Name\" :value \"tally\") (toggle ssh \"SSH\") (checklist parts \"Parts\" (a \"One\" :on t) (b \"Two\")) (ranking ord \"Order\" (x \"X\") (y \"Y\")))\n```"
    (should (= 1 (cl-count-if (lambda (l) (string-search "Send" l)) (split-string (neomoon-transcript-inline-test--text) "\n"))))
    (neomoon-transcript-inline-test--press "off")
    (neomoon-transcript-inline-test--press "Send")
    (should (equal (neomoon-transcript-inline-test--said)
                   "[set name=tally ssh=on parts=a ord=x,y on m1] neomoon:form?id=box&state=done\nname: tally"))
    ;; what was answered, in plain text
    (should (string-match-p "Name +tally\n.*SSH +on\n.*Parts +One\n.*Order +X, Y +✓ sent" (neomoon-transcript-inline-test--text)))))

(ert-deftest neomoon-transcript-inline-a-form-is-on-a-plate ()
  "Its ends are low rows with the timeline, whether text is round it or not; on a phone it is a band (12-26)."
  (dolist (around '(("Set up:\n" . "\nafter") ("" . "")))
    (dolist (neomoon-region-shape '(wide narrow))
      (cl-letf (((symbol-function 'neomoon-widget-svg-p) #'always) ((symbol-function 'frame-char-width) (lambda (&rest _) 8)) ((symbol-function 'frame-char-height) (lambda (&rest _) 16)))
        (let* ((neomoon-widget-context '("r" . "m1")) (neomoon-state--docs (make-hash-table :test #'equal))
               (text (neomoon-transcript-logged
                      (neomoon-md-render (concat (car around) "```widgetry\n(form box \"New box\" (toggle ssh \"SSH\") (selector size \"The size\" \"s\" \"m\"))\n```" (cdr around)))
                      "#ffffff" "12:00" "●" "Rivet" (neomoon-transcript-token :cols :speaker)))
               (low (neomoon-transcript-cap-face)) (tint (neomoon-transcript-tint-of 'live)) (pos 0) lines)
          (while (< pos (length text))
            (let ((end (1+ (string-search "\n" text pos)))) (push (substring text pos end) lines) (setq pos end)))
          (setq lines (nreverse lines))
          (should (string-search "Rivet" (get-text-property 0 'line-prefix (car lines))))
          (let* ((low-p (lambda (l) (get-text-property 0 'neomoon-plate l))) (ends (seq-filter (lambda (l) (and (funcall low-p l) (string-search "\u00a0\u00a0" l))) lines))
                 (ground (neomoon-transcript-ground tint)) (has (lambda (face at) (or (equal at face) (and (member face (ensure-list at)) t)))) (narrow (eq neomoon-region-shape 'narrow)))
            (if narrow (should-not (seq-some low-p lines))
              (should (= (length ends) 2))
              (dolist (l ends)
                (should (equal (mapcar (lambda (i) (car (get-text-property i 'display l))) '(0 1 2)) '(image space image)))
                (should (equal (get-text-property (1- (length l)) 'face l) low))
                (should (equal (get-text-property 0 'face (get-text-property 0 'line-prefix l)) low))
                (should-not (string-search "Rivet" (get-text-property 0 'line-prefix l)))))
            (should (seq-find (lambda (l) (string-search "New box" l)) lines))
            (dolist (l lines) (when (string-match-p "New box\\|SSH\\|size\\|Send" l)
                                (should (funcall has (if narrow tint ground) (get-text-property 0 'face l)))
                                ;; the plate stops before the edge, a band does not
                                (should (eq (funcall has tint (get-text-property (1- (length l)) 'face l)) narrow))))
            ;; a low row between every two of its four
            (unless narrow (should (= (length (seq-filter low-p lines)) (+ 2 3))))
            ;; both controls start at one column
            (let ((gaps (delq nil (mapcar (lambda (l) (when (string-match "SSH\\|The size" l) (get-text-property (1+ (match-end 0)) 'display l))) lines))))
              (should (= (length gaps) 2))
              (should (equal (car gaps) (cadr gaps))))))))))

(ert-deftest neomoon-transcript-inline-a-wrong-form-says-why ()
  (let ((neomoon-transcript--inline-seen (make-hash-table :test #'equal)) (neomoon-report-functions nil))
    (pcase-dolist (`(,form . ,why) '(("(form f \"F\")" . "needs widgets") ("(form f \"F\" (secret s \"S\"))" . "cannot hold a secret")
                                     ("(form f \"F\" (toggle a \"A\") (toggle a \"B\"))" . "there twice")
                                     ("(table t \"T\" (a \"x\"))" . "needs its columns") ("(ranking r \"R\" (a \"x\") (a \"y\"))" . "there twice")))
      (should (string-match-p why (neomoon-transcript-inline-fence "widgetry" form))))))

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

(ert-deftest neomoon-transcript-inline-a-more-block-is-a-fold-that-tab-and-a-press-toggle ()
  (neomoon-transcript-inline-test--with "Summary\n```more\nthe **detail**\n- two\n```\nafter"
    (goto-char (point-min)) (search-forward "more")
    (neomoon-transcript-fold)
    (neomoon-state-flush)
    (should (string-match-p "the detail" (neomoon-transcript-inline-test--text)))
    ;; the state is a document, keyed by message and text: it outlives a redraw
    (should (string-prefix-p "m1/" (symbol-name (caar (neomoon-get "ui/folds")))))
    (neomoon-view-render)
    (should (string-match-p "the detail" (neomoon-transcript-inline-test--text)))
    ;; za anywhere in the open body closes it; a press on the row opens it again
    (goto-char (point-min)) (search-forward "the det")
    (neomoon-transcript-fold)
    (neomoon-state-flush)
    (should-not (string-match-p "the detail" (neomoon-transcript-inline-test--text)))
    (neomoon-transcript-inline-test--press "more")
    (neomoon-state-flush)
    (should (string-match-p "the detail" (neomoon-transcript-inline-test--text)))))

(ert-deftest neomoon-transcript-inline-a-more-block-outside-a-message-is-its-text ()
  (should (equal (substring-no-properties (neomoon-transcript-inline-fence "more" "a\nb")) "  a\n  b")))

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
                 (at (string-match " \nthe login" s)) (spec (get-text-property at 'display s)))
            (should (equal (substring-no-properties s) "look\n \nthe login"))
            (should (eq (car spec) 'image))
            (should (equal (plist-get (cdr spec) :file) (file-truename file)))
            (should (eq (plist-get (cdr spec) :type) 'png))
            (should (>= (plist-get (cdr spec) :max-width) 50))
            (should (equal (get-text-property at 'neomoon-image s) (file-truename file)))
            ;; the open link names the same file
            (should (get-text-property 0 'display
                                       (neomoon-md-render (format "![](neomoon:open?path=%s)" (url-hexify-string file)))))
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


;;;; Transcript

;; The fixtures (edits, mixed, toolrows) are session documents the owner would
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

(ert-deftest neomoon-transcript-parallel-results-pair-by-tool-use-id ()
  (neomoon-transcript-test--with "parallel"
    (let ((text (neomoon-transcript-test--text)))
      (should (string-match-p "\\$ sleep 5" text))
      (should-not (string-match-p "✓\\|3 lines" text)))))   ; the dot says it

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

(ert-deftest neomoon-transcript-fold-opens-a-tool-row-and-closes-it ()
  (neomoon-transcript-test--with "edits"
    (goto-char (neomoon-view-pos "m1:0"))
    (neomoon-transcript-fold)
    (should (equal (neomoon-get "ui/folds") '((m1:0 . t))))
    (should (string-match-p "^   file_path: /w/run.nu" (neomoon-transcript-test--text)))
    (should (string-match-p "Result:\n   ok" (neomoon-transcript-test--text)))
    (goto-char (neomoon-view-pos "m1:0"))
    (neomoon-transcript-fold)
    (should-not (string-match-p "file_path: /w/run.nu" (neomoon-transcript-test--text)))))

(ert-deftest neomoon-transcript-folds-keep-the-body-in-the-buffer-and-toggle-it-without-a-redraw ()
  (neomoon-transcript-test--with "edits"
    (let ((body "file_path: /w/run.nu"))
      (should-not (string-match-p body (neomoon-transcript-test--text)))
      (should (string-match-p body (buffer-string)))           ; folded, not absent
      (goto-char (neomoon-view-pos "m1:0"))
      (let ((serial (get-text-property (point) 'neomoon-node)))
        (neomoon-transcript-fold)
        (should (string-match-p body (neomoon-transcript-test--text)))
        (should (= serial (get-text-property (point) 'neomoon-node))))        ; the same cell, not redrawn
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

(ert-deftest neomoon-transcript-a-command-has-the-logo-of-its-language ()
  (let ((row (lambda (command) (substring-no-properties (neomoon-transcript-tools-row `((tool . "Bash") (input (command . ,command))) nil) 0 1))))
    (dolist (kind (cons 'sh (mapcar #'car neomoon-command--kinds))) (should (alist-get kind neomoon-transcript-icons)))
    (cl-letf (((symbol-function 'neomoon-transcript-icons-p) #'always))
      (should (equal (mapcar row '("tracker" "git log" "python3 a.py" "nu a.nu")) '("\ue760" "\ue702" "\ue73c" ">"))))
    ;; no font for them: as before
    (cl-letf (((symbol-function 'neomoon-transcript-icons-p) #'ignore))
      (should (equal (mapcar row '("ls" "python3 a.py" "nu a.nu")) '("$" "p" ">"))))))

(ert-deftest neomoon-transcript-logos-come-with-the-first-screen-that-has-them ()
  "A start draws before a window connects: `py' and dollars stayed (12-26)."
  (let* ((neomoon-transcript--icons-p nil) (neomoon-transcript--icons-missed nil) (screen nil) (fonts nil) (drawn 0) told
        (neomoon-report-functions (list (lambda (kind _source message &rest _) (push (cons kind message) told)))))
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) screen)) ((symbol-function 'font-family-list) (lambda (&rest _) fonts))
              ((symbol-function 'neomoon-defer) (lambda (fn &rest _) (funcall fn)))
              ((symbol-function 'neomoon-view-redraw-all) (lambda () (cl-incf drawn))))
      (neomoon-transcript-icons-look) (should (= drawn 0))   ; nothing to mend
      (should (equal (substring-no-properties (neomoon-transcript-command-sign 'python)) "py"))
      (neomoon-transcript-icons-look) (should-not told)   ; no window yet: nothing is wrong
      (setq screen t) (neomoon-transcript-icons-look) (should (= drawn 0))   ; a screen without the font
      (should (eq (caar told) 'fallback))
      (let ((system-type 'android)) (setq told nil) (neomoon-transcript-icons-look) (should-not told))
      (setq fonts (list neomoon-transcript-icon-family)) (neomoon-transcript-icons-look) (should (= drawn 1))
      (should (equal (substring-no-properties (neomoon-transcript-command-sign 'python)) "\ue73c"))
      (neomoon-transcript-icons-look) (should (= drawn 1)))))

(ert-deftest neomoon-transcript-every-rows-text-starts-at-one-column ()
  "However wide its sign is (12-26), which is in the middle of its column; in the plate a command's other lines too."
  (cl-flet ((lead (sign) (caadr (memq :align-to (get-text-property 0 'display (neomoon-transcript-sign sign 9))))))
    (should (equal (lead "$") 10.0))
    (should (< 9.6 (lead "\ue702") 9.7)))
  (dolist (neomoon-region-shape '(wide narrow))
    (let ((want (lambda (at) `(space :align-to (,(+ at 3) . width)))) (text (neomoon-transcript-token :cols :text)))
      (dolist (b '(((tool . "Bash") (input (command . "ls"))) ((tool . "Bash") (input (command . "nu a.nu"))) ((tool . "Read") (input (file_path . "/a")))
                   ((tool . "mcp__a__b") (input)) ((tool . "Other") (input (query . "x")))))
        (let ((row (neomoon-transcript-tools-row b nil '(:at 11))))
          (should (equal (get-text-property (string-search " " row 1) 'display row) (funcall want 11)))))
      (let ((plate (neomoon-transcript--draw-running '(:id "c" :block ((tool . "Bash") (input (command . "ls\npwd")))) "r")))
        (should (equal (get-text-property (string-search " " plate 1) 'display plate) (funcall want text)))
        (should (string-search "\npwd\n" plate))
        (dolist (p '(line-prefix wrap-prefix))
          (let ((prefix (get-text-property (string-search "pwd" plate) p plate)))
            (should (equal (get-text-property (1- (length prefix)) 'display prefix) (funcall want text)))))))))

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

(ert-deftest neomoon-transcript-earlier-turns-row-shows-only-when-something-is-earlier ()
  (neomoon-transcript-test--with "edits"
    (should-not (neomoon-view-cell "earlier"))
    (neomoon-transcript-test--older 0)          ; a turn header with no blocks below the base
    (should-not (neomoon-view-cell "earlier"))
    (neomoon-transcript-test--older 2)
    (should (equal (nth 1 (neomoon-view-cell "earlier")) '(earlier "t0" nil)))
    (should (string-match-p "\\`.*earlier turns" (neomoon-transcript-test--section 'chat)))))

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

(ert-deftest neomoon-transcript-earlier-says-so-when-the-owner-has-no-blocks-for-the-turn ()
  (neomoon-transcript-test--with "edits"
    (neomoon-transcript-test--older 2)
    (cl-letf (((symbol-function 'neomoon-shim-earlier) (lambda (_role _id cb) (funcall cb nil))))
      (neomoon-transcript-earlier))
    (should (string-match-p "turn t0 is not available" (neomoon-transcript-test--text)))
    (should (neomoon-view-cell "earlier"))))

(ert-deftest neomoon-transcript-says-when-the-link-is-not-live ()
  (neomoon-transcript-test--with "edits"
    (neomoon-state-load "ui/shim/manager" '((state . down) (text . "the socket closed") (resyncs . 0)))
    (neomoon-state-flush)
    (neomoon-state-load "ui/shim/manager" '((state . live) (text . "") (resyncs . 0)))
    (neomoon-state-flush)
    (should-not (string-match-p "link" (neomoon-transcript-test--text)))))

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

(ert-deftest neomoon-transcript-an-old-expand-answer-is-a-message-without-its-marker ()
  (neomoon-transcript-test--with "edits"
    (neomoon-transcript-test--say "<!-- expands 0a1b2c3d-0000-4000-8000-000000000000#2 -->\nThe detail of item two.")
    (should (string-suffix-p "\nThe detail of item two." (neomoon-transcript-test--section 'chat)))
    (should-not (string-match-p "expands" (neomoon-transcript-test--text)))
    ;; only a first line is a marker
    (neomoon-transcript-test--say "As typed: <!-- expands a#1 -->")
    (should (string-suffix-p "As typed: <!-- expands a#1 -->" (neomoon-transcript-test--section 'chat)))))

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

(ert-deftest neomoon-transcript-gg-from-below-the-chat-bar-goes-to-it ()
  "With something in Live, gg from the commands or from inside Live is the chat's
bar; from the bar, above it and on the commands' bar it is the start of the chat."
  (neomoon-transcript-test--with "toolrows"
    (let* ((draw (lambda (_data _r) "a card\n"))
           (neomoon-transcript-kinds (cons (cons 'test-card (list :section 'live :board "none" :draw draw)) neomoon-transcript-kinds))
           (neomoon-transcript-middle-functions (list (lambda (_role) (list (list "w1" 'widget draw nil))))))
      (neomoon-view-render)
      (let ((chat (neomoon-view-pos "rule:chat")) (commands (neomoon-view-pos "rule")))
        (dolist (from (list (point-max) (1+ commands) (neomoon-view-pos "w1") (1+ chat)))
          (goto-char from)
          (neomoon-transcript-top) (should (= (point) chat)))
        (neomoon-transcript-top) (should (bobp))
        (dolist (from (list (1- chat) commands))
          (goto-char from)
          (neomoon-transcript-top) (should (bobp)))
        ;; G does not stop at the chat's bar
        (goto-char chat)
        (neomoon-transcript-bottom) (should (= (point) commands))))))

(ert-deftest neomoon-transcript-live-holds-the-widgets-of-its-point-above-the-commands ()
  (neomoon-transcript-test--with "toolrows"
    (let* ((draw (lambda (data r) (format "%s for %s\n" data r)))
           (neomoon-transcript-kinds (cons (cons 'test-card (list :section 'live :board "none" :draw draw)) neomoon-transcript-kinds))
           (neomoon-transcript-middle-functions
            (list (lambda (_role) (list (list "w1" 'widget draw "a card"))))))
      (neomoon-view-render)
      (should (< (neomoon-view-pos "w1") (neomoon-view-pos "rule")))
      (should (string-match-p "a card for manager" (neomoon-transcript-test--section 'middle)))
      (setq neomoon-transcript-middle-functions nil)
      (neomoon-view-render)
      (should-not (string-match-p "a card" (neomoon-transcript-test--text))))))

(ert-deftest neomoon-transcript-live-has-a-gap-at-each-end-and-empty-is-one ()
  "Nothing in Live: one gap, no line.  Something in it: a gap, the widgets, a
gap, and no line or word.  The rule the window rests on is there in both."
  (neomoon-transcript-test--with "toolrows"
    (let* ((draw (lambda (_data _r) "a card\n"))
           (neomoon-transcript-kinds (cons (cons 'test-card (list :section 'live :board "none" :draw draw)) neomoon-transcript-kinds))
           (card (lambda (_role) (list (list "w1" 'widget draw nil))))
           (middle (lambda () (let (keys)
                                (dolist (c neomoon-view--cells (nreverse keys))
                                  (when (or (member (car c) '("rule" "rule:chat")) (equal (car c) "w1"))
                                    (push (car c) keys))))))
           (line (lambda (key) (save-excursion
                                 (goto-char (neomoon-view-pos key))
                                 (string-trim (neomoon-test-visible (buffer-substring (point) (line-beginning-position 2))))))))
      (let ((neomoon-transcript-middle-functions nil))
        (neomoon-view-render)
        (should (equal (funcall middle) '("rule")))
        (should (equal (funcall line "rule") ""))
        (should-not (get-text-property (neomoon-view-pos "rule") 'display))
        (should-not (string-match-p "nothing running\\| commands \\| chat " (neomoon-transcript-test--text)))
        (should (= (point) (neomoon-view-pos "rule")))
        (setq neomoon-transcript-middle-functions (list card))
        (neomoon-view-render)
        (should (equal (funcall middle) '("rule:chat" "w1" "rule")))
        (dolist (key '("rule:chat" "rule"))
          (should (equal (funcall line key) ""))
          (should-not (get-text-property (neomoon-view-pos key) 'display)))
        (neomoon-transcript-top) (neomoon-transcript-bottom)
        (should (= (point) (neomoon-view-pos "rule")))
        (setq neomoon-transcript-middle-functions nil)
        (neomoon-view-render)
        (should (equal (funcall middle) '("rule")))
        (should (equal (funcall line "rule") ""))))))

(ert-deftest neomoon-transcript-live-splitting-and-collapsing-moves-no-reader ()
  "A reader above or below Live keeps point and window start; one resting on
the rule stays on it."
  (neomoon-transcript-test--with "toolrows"
    (let* ((draw (lambda (_data _r) "a card\n"))
           (neomoon-transcript-kinds (cons (cons 'test-card (list :section 'live :board "none" :draw draw)) neomoon-transcript-kinds))
           (card (lambda (_role) (list (list "w1" 'widget draw nil))))
           (neomoon-transcript-middle-functions nil)
           (window (selected-window)))
      (set-window-buffer window (current-buffer))
      (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (list window))))
        (neomoon-view-render)
        (let* ((at (lambda (pos) (list (neomoon-view-key-at pos)
                                       (buffer-substring-no-properties pos (min (point-max) (+ pos 9))))))   ; within its row
               (above (point-min))
               (below (save-excursion (goto-char (neomoon-view-pos "rule")) (forward-line 2) (point))))
          (dolist (pos (list above below))
            (set-window-start window pos) (set-window-point window pos) (goto-char pos)
            (let ((was (funcall at pos)))
              (dolist (functions (list (list card) nil))
                (setq neomoon-transcript-middle-functions functions)
                (neomoon-view-render)
                (should (equal (funcall at (window-start window)) was))
                (should (equal (funcall at (window-point window)) was)))))
          (set-window-start window above)
          (set-window-point window (neomoon-view-pos "rule"))
          (dolist (functions (list (list card) nil))
            (setq neomoon-transcript-middle-functions functions)
            (neomoon-view-render)
            (should (= (window-point window) (neomoon-view-pos "rule")))
            (should (= (window-start window) above))))))))

(ert-deftest neomoon-transcript-a-milestone-alone-leaves-live-one-plain-bar ()
  "The end of the last running item takes the milestone's row and both bars with
it; a reader's point and window start stay."
  (neomoon-transcript-test--with "toolrows"
    (let* ((rows '((:key "c" :depth 2 :kind cmd :state "running" :label "C" :since 1)))
           (running rows)
           (neomoon-transcript-middle-functions (list #'neomoon-board-middle))
           (window (selected-window)))
      (set-window-buffer window (current-buffer))
      (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (list window)))
                ((symbol-function 'neomoon-board--role-rows) (lambda (_) running))
                ((symbol-function 'neomoon-board--projects) (lambda () '(("Now" 1 2)))))
        (neomoon-view-render)
        (should (neomoon-view-pos "live/project/Now"))
        (let ((above (point-min)))
          (set-window-start window above) (set-window-point window above) (goto-char above)
          (dolist (now (list nil rows))
            (setq running now)
            (neomoon-view-render)
            (should (eq (not now) (not (neomoon-view-pos "live/project/Now"))))
            (should (eq (not now) (not (neomoon-view-pos "rule:chat"))))
            (should (= (window-start window) above))
            (should (= (window-point window) above))))))))

(ert-deftest neomoon-transcript-an-agent-calls-type-has-no-plugin-prefix ()
  (should (equal (neomoon-transcript--tools-agent "Agent" '((description . "Fix it") (subagent_type . "neomoon:implementer")) nil nil)
                 "Fix it · implementer")))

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


(ert-deftest neomoon-transcript-nodes-name-a-run-once-and-show-a-time-when-it-changes ()
  "Adjacent messages of one speaker draw the name on the first only, and a
time whenever it differs from the last one shown; a message of the user mid-turn
ends the run, so the next text names the reply again (12-13); every message
but the first is after a blank line."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
        (neomoon-state--subs nil) (neomoon-view--live nil))
    (neomoon-state-load "session/manager"
                        '((turns ((id . "t") (started . 1000) (state . "running")) ((id . "t2") (started . 5000) (state . "running")))
                          (blocks ((id . "a1") (type . "text") (turn . "t") (text . "one"))
                                  ((id . "a2") (type . "text") (turn . "t") (text . "two"))
                                  ((id . "a3") (type . "text") (turn . "t2") (text . "next turn"))
                                  ((id . "u") (type . "user") (turn . "t2") (text . "mid"))
                                  ((id . "a4") (type . "text") (turn . "t2") (text . "three")))
                          (agents)))
    (let ((runs (mapcar (lambda (n) (list (car n) (and (nth 2 (cdr n)) t) (nth (if (eq (cadr n) 'user) 3 4) (cdr n))))
                        (seq-filter (lambda (n) (memq (cadr n) '(user text))) (neomoon-transcript--nodes "manager")))))
      (should (equal runs '(("a1" t name) ("a2" nil more) ("a3" t more) ("u" nil gap) ("a4" nil gap)))))))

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

(ert-deftest neomoon-transcript-a-mark-ahead-of-what-is-held-is-never-moved-back ()
  "The mark is of a reply this replica does not hold: nothing counts as unread, and point
on an older reply, or marking the newest held, does not move it."
  (neomoon-transcript-unread-test--with "r9" '("r1" "r2" "r3")
    (should (= (neomoon-transcript-catchup-count "manager") 0))
    (goto-char (neomoon-view-pos "r1")) (neomoon-transcript--read)
    (neomoon-transcript--catchup-mark "manager")
    (should (equal (neomoon-transcript--catchup-marker "manager") "r9"))))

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
    (arrive "r1" "r2")
    (should (equal (neomoon-transcript-seen-test--marker) "r1")))
  (neomoon-transcript-seen-test--with
    (setq below '("r4"))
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

(ert-deftest neomoon-transcript-catchup-counts-replies-after-the-marker ()
  (neomoon-transcript-catchup-test--with "r1"
    (should (equal (mapcar (lambda (b) (alist-get 'id b)) (neomoon-transcript-catchup-unread "manager")) '("r2" "r3")))))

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
    (should (equal (neomoon-transcript--unmarked "<!-- status -->\nAll is well." nil) "All is well."))))

(ert-deftest neomoon-transcript-catchup-no-pill-on-the-phone ()
  (neomoon-transcript-catchup-test--with "r1"
    (let ((neomoon-roles '("manager")))
      (should (neomoon-transcript-catchup-pill))
      (let ((neomoon-region-shape 'narrow)) (should-not (neomoon-transcript-catchup-pill))))))

(ert-deftest neomoon-transcript-catchup-nothing-unread-without-a-marker ()
  (neomoon-transcript-catchup-test--with nil
    (should (= (neomoon-transcript-catchup-count "manager") 0))))

(ert-deftest neomoon-transcript-catchup-a-mark-older-than-the-held-blocks-makes-all-unread ()
  "Older blocks not held (a windowed snapshot, the owner's pruning): the mark is one of them."
  (neomoon-transcript-catchup-test--with "gone"
    (neomoon-state-set-meta "session/manager" '(:epoch "e" :seq 1 :base 5))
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

(ert-deftest neomoon-transcript-modal-enter-opens-the-row-and-leave-folds-it ()
  (neomoon-transcript-modal-test--with
    (goto-char (neomoon-view-pos "c1"))
    (neomoon-transcript-fold)
    (should (alist-get 'c1 (neomoon-get "ui/folds")))
    (neomoon-transcript-modal-leave)
    (should-not (alist-get 'c1 (neomoon-get "ui/folds")))))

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

(ert-deftest neomoon-transcript-modal-search-repeats-forward-and-back ()
  (neomoon-transcript-modal-test--with
    (should-error (neomoon-transcript-modal-search-next) :type 'user-error)
    (push "apple" search-ring)
    (goto-char (point-min))
    (neomoon-transcript-modal-search-next)
    (should (looking-at "apple"))
    (let ((first (point)))
      (neomoon-transcript-modal-search-next)
      (should (> (point) first))
      (should (looking-at-p "apple"))
      (neomoon-transcript-modal-search-previous)
      (should (< (point) (1+ first))))))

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

(ert-deftest neomoon-transcript-modal-keys-are-on-the-transcript ()
  (neomoon-transcript--modal-keys)
  (let ((map (neomoon-view-keymap 'transcript)))
    (dolist (b '(("<escape>" . neomoon-transcript-modal-leave) ("RET" . neomoon-transcript-modal-enter)
                 ("/" . isearch-forward) ("n" . neomoon-transcript-command-next) ("p" . neomoon-transcript-command-previous)
                 ("N" . neomoon-transcript-modal-search-previous) ("v" . neomoon-transcript-modal-select)
                 ("V" . neomoon-transcript-modal-select-line) ("y" . neomoon-transcript-modal-copy)
                 ("M-j" . neomoon-transcript-modal-next-prompt) ("M-k" . neomoon-transcript-modal-previous-prompt)))
      (should (eq (keymap-lookup map (car b)) (cdr b))))))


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

(ert-deftest neomoon-transcript-search-snippet-is-one-line-around-the-match ()
  (should (equal (substring-no-properties
                  (neomoon-transcript--search-snippet (concat (make-string 40 ?a) "\nXY\n" (make-string 80 ?b)) "xy"))
                 (concat "…" (make-string 29 ?a) " XY " (make-string 49 ?b))))
  (should-not (neomoon-transcript--search-snippet "abc" "z")))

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

(ert-deftest neomoon-transcript-search-s-is-a-key-of-the-transcript ()
  (neomoon-transcript--search-keys)
  (should (eq (keymap-lookup (neomoon-view-keymap 'transcript) "s") #'neomoon-transcript-search)))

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

(ert-deftest neomoon-transcript-search-sessions-say-why-there-is-no-list ()
  (neomoon-transcript-search-test--with-owner
    (cl-letf (((symbol-function 'neomoon-sessions-socket) (lambda (_) (concat sock ".none"))))
      (should (string-match-p "serves no list"
                              (cadr (should-error (neomoon-transcript-search-sessions-fetch "r") :type 'user-error)))))
    (let ((neomoon-transport 'remote))
      (should (string-match-p "not available remotely"
                              (cadr (should-error (neomoon-transcript-search-sessions-fetch "r") :type 'user-error)))))
    (setq neomoon-stub-answer nil)
    (should (string-match-p "did not answer"
                            (cadr (should-error (neomoon-transcript-search-sessions-fetch "r") :type 'user-error))))
    (should-not (gethash "sessions/r" neomoon-shim--conns))))

(ert-deftest neomoon-transcript-search-S-is-a-key-of-the-transcript ()
  (neomoon-transcript--search-keys)
  (should (eq (keymap-lookup (neomoon-view-keymap 'transcript) "S") #'neomoon-transcript-search-sessions)))

(ert-deftest neomoon-transcript-binds-its-marks-to-the-view ()
  (should (eq (alist-get 'transcript neomoon-fx--binds) #'neomoon-transcript--fx)))

(ert-deftest neomoon-transcript-catchup-is-off-until-it-is-on ()
  (let ((neomoon-roles '("manager")) (neomoon-region-strip-functions nil) (neomoon-state--subs nil)
        (neomoon-transcript-catchup nil) (neomoon-state-flush-hook nil) (global-mode-string nil))
    (neomoon-transcript--catchup-start)
    (should-not (memq #'neomoon-transcript-catchup-pill neomoon-region-strip-functions))
    (cl-letf (((symbol-function 'neomoon-state-persist) #'ignore))
      (let ((neomoon-transcript-catchup t))
        (neomoon-transcript--catchup-start)))
    (should (memq #'neomoon-transcript-catchup-pill neomoon-region-strip-functions))))

(ert-deftest neomoon-transcript-transcript-refresh-is-an-api-entry ()
  (should (assoc "transcript refresh" neomoon-api-entries)))

(ert-deftest neomoon-transcript-taken-clears-queued-once-a-later-block-shows-it-was-read ()
  "A queued user block stays queued only while it is the newest thing of its turn."
  (let ((q '((id . "u1") (type . "user") (turn . "t1") (queued . t))))
    (should (alist-get 'queued (car (neomoon-transcript--taken (list q '((id . "x") (type . "text") (turn . "t1")))))))
    (should-not (alist-get 'queued (car (neomoon-transcript--taken (list q '((id . "u2") (type . "user") (turn . "t1")))))))
    (should-not (alist-get 'queued (car (neomoon-transcript--taken (list q '((id . "x") (type . "text") (turn . "t2")))))))))

(defun neomoon-transcript-busy-test--mark (row)
  "The gutter of ROW's first line, as text."
  (substring-no-properties (get-text-property 0 'line-prefix row)))

(ert-deftest neomoon-transcript-busy-marks-what-waits-for-a-busy-session ()
  "A message that waits wears the activity mark, a state and no words, until it is taken."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (cl-flet ((row (state)
                (neomoon-state-load "session/manager" `((session (state . ,state)) (turns ((id . "t") (started . 0)))))
                (neomoon-state-load "ui/ops" '(((id . "o1") (role . "manager") (op . "say") (text . "hi") (state . queued))))
                (let ((node (assoc "op:o1" (neomoon-transcript--nodes "manager"))))
                  (cons (cdr node) (neomoon-transcript-busy-test--mark (neomoon-transcript--draw-op (cdr node) "manager"))))))
      (let ((running (row "running")) (idle (row "idle")))
        (should (string-match-p "…" (cdr running)))
        (should-not (string-match-p "…" (cdr idle)))
        (should-not (equal (car running) (car idle)))))   ; so the row is drawn again
    ;; a message the session holds behind its turn, on any of its lines' speaker runs
    (dolist (lead '(name more))
      (should (string-match-p "…" (neomoon-transcript-busy-test--mark
                                   (string-trim-left (neomoon-transcript--draw-user `(user ((queued . t) (text . "hi")) nil ,lead nil) "manager") "\n")))))
    (should-not (string-match-p "…" (neomoon-transcript-busy-test--mark
                                     (neomoon-transcript--draw-user '(user ((text . "hi")) nil name nil) "manager"))))))

(ert-deftest neomoon-transcript-messages-are-set-apart-and-lists-hang ()
  "A blank line is before the next message of a speaker, and a list item, a
number and a quote wrap to below their own text, on a phone too (12-26)."
  (dolist (neomoon-region-shape '(wide narrow))
    (let* ((col (neomoon-transcript-token :cols :speaker))
           (text (neomoon-transcript--draw-text
                  '(text ((id . "m") (state . "done") (text . "Plain\n\n- item\n  - nested\n10. ten\n> said")) nil nil more nil) "manager"))
           (at (lambda (word)
                 (let* ((p (get-text-property (string-search word text) 'wrap-prefix text)))
                   (car (nth 2 (get-text-property (1- (length p)) 'display p)))))))
      (should (string-prefix-p "\nPlain" text))
      (should (= (funcall at "Plain") col))
      (should (= (funcall at "item") (+ col 2)))
      (should (= (funcall at "nested") (+ col 4)))
      (should (= (funcall at "ten") (+ col 4)))
      (should (= (funcall at "said") (+ col 2))))))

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

(ert-deftest neomoon-transcript-blocked-shows-the-call-and-the-message-behind-it ()
  (neomoon-transcript-blocked-test--with
      (neomoon-transcript-blocked-test--session (list (neomoon-transcript-blocked-test--call 995.0)))
    (let ((row (neomoon-transcript-blocked-test--row)))
      (should (string-match-p "tool +Run the tests +5s" row))
      (should-not (string-match-p "limit" row)))
    ;; what goes on, the message behind it, then the command itself
    (should (equal (mapcar #'car (neomoon-transcript--nodes "manager")) '("blocked" "op:o1" "rule:running" "c1" "rule")))
    (neomoon-state-load "session/manager"
                        (neomoon-transcript-blocked-test--session
                         (list (neomoon-transcript-blocked-test--call 935.0 '(timeout . 600000)))))
    (let ((row (neomoon-transcript-blocked-test--row)))
      (should (string-match-p "1m05s · limit 10m" row)))
    ;; a timeout around the command is the limit when it is the shorter one
    (neomoon-state-load "session/manager"
                        (neomoon-transcript-blocked-test--session
                         (list (append '((input (command . "timeout 2m make") (timeout . 600000))) (neomoon-transcript-blocked-test--call 935.0)))))
    (should (string-match-p "1m05s · limit 2m" (neomoon-transcript-blocked-test--row)))))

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

(ert-deftest neomoon-transcript-a-running-command-is-first-and-open-and-folds-when-done ()
  (let ((call (lambda (n command)
                `((id . ,(format "c%d" n)) (type . "tool_use") (use_id . ,(format "u%d" n)) (tool . "Bash") (started . 999.0)
                  (input (command . ,command) (description . ,(format "Job %d" n))))))
        (done '((id . "r2") (type . "tool_result") (tool_use . "u2") (ok . t) (text . "ok"))))
    (cl-flet ((rows () (cdr (member "blocked" (mapcar #'car (neomoon-transcript--nodes "manager")))))
              (row (key) (neomoon-test-visible (neomoon-transcript--draw (cdr (assoc key (neomoon-transcript--nodes "manager"))) "manager"))))
      ;; the first call still runs, the second is done: what runs is right below the box, above the gap
      (neomoon-transcript-blocked-test--with
          (neomoon-transcript-blocked-test--session (list (funcall call 1 "echo one; echo two") (funcall call 2 "pwd") done))
        (should (equal (rows) '("op:o1" "rule:running" "c1" "rule" "c2")))
        (should (string-match-p "^ *\\$ echo one" (row "c1")))   ; at once, with no wait
        (should-not (string-search ":background" (format "%S" (neomoon-transcript--draw (cdr (assoc "c1" (neomoon-transcript--nodes "manager"))) "manager"))))
        (should-not (string-search "Job 1" (row "c1")))
        (should (string-match-p "^ *\\$ Job 2" (row "c2")))
        ;; a turn that ended leaves nothing running
        (neomoon-state-load "session/manager" `((session (state . "idle")) (turns ((id . "t1") (state . "interrupted")))
                                                (blocks (,@(funcall call 1 "echo one") (turn . "t1")))))
        (should (string-match-p "^ *\\$ Job 1" (row "c1"))))
      (neomoon-transcript-blocked-test--with
          (neomoon-transcript-blocked-test--session
           (list (funcall call 1 (mapconcat (lambda (n) (format "echo %d" n)) (number-sequence 1 30) "\n"))))
        (should (string-match-p "echo 20\n.*10 more lines · TAB for all" (row "c1")))
        (should-not (string-search "echo 21" (row "c1")))
        ;; TAB on it shows the rest; that is over with the command, which goes to the history folded
        (with-temp-buffer
          (insert (neomoon-transcript--draw (cdr (assoc "c1" (neomoon-transcript--nodes "manager"))) "manager"))
          (goto-char (point-min)) (search-forward "echo 2")
          (cl-letf (((symbol-function 'neomoon-view-key-at) (lambda (&rest _) "c1"))
                    ((symbol-function 'neomoon-view-cell) (lambda (key) (assoc key (mapcar (lambda (n) (list (car n) (cdr n) 1)) (neomoon-transcript--nodes "manager"))))))
            (neomoon-transcript-tab)))
        (should (string-match-p "echo 30\n.*TAB for less" (row "c1")))
        (should-not (alist-get 'c1 (neomoon-get "ui/folds")))))))

(ert-deftest neomoon-transcript-a-finished-command-keeps-its-place-marked-for-a-few-seconds ()
  (dolist (ok '(t :false))
    (let* ((now 1000.0) (neomoon-transcript--ran nil) (neomoon-transcript--kept nil)
           (call '((id . "c1") (type . "tool_use") (use_id . "u1") (tool . "Bash") (started . 990.0) (input (command . "echo one"))))
           (done `((id . "r1") (type . "tool_result") (tool_use . "u1") (ok . ,ok) (text . "x")))
           (load (lambda (&rest blocks) (neomoon-state-load "session/manager" (neomoon-transcript-blocked-test--session blocks))))
           (placed (lambda () (and (assoc "rule:running" (neomoon-transcript--nodes "manager")) t))))
      (neomoon-transcript-blocked-test--with (neomoon-transcript-blocked-test--session (list call done))
        (cl-letf (((symbol-function 'float-time) (lambda (&optional _) now)))
          (unwind-protect
              (progn
                (should-not (funcall placed))   ; an old one, never seen to run
                (funcall load call) (should (funcall placed))
                (funcall load call done) (should (funcall placed))
                (let* ((row (neomoon-transcript--draw (cdr (assoc "c1" (neomoon-transcript--nodes "manager"))) "manager"))
                       (margin (get-text-property (string-search "echo one" row) 'line-prefix row))
                       (dot (string-search (neomoon-transcript-glyph :dot) margin)))
                  (should (string-search "$ echo one" (neomoon-test-visible row)))   ; its sign stays
                  (should (string-search (neomoon-widget--hex (if (eq ok t) :ok :error)) (format "%S" (get-text-property dot 'face margin)))))
                (setq now 1003.0) (should (funcall placed))
                ;; not while point is in it; it folds as point leaves
                (let ((at '("c1")) folded)
                  (cl-letf (((symbol-function 'neomoon-transcript--read-in-p) (lambda (key) (member key at)))
                            ((symbol-function 'neomoon-transcript--done-fold) (lambda () (setq folded t))))
                    (setq now 1009.0) (should (funcall placed))
                    (neomoon-transcript--leave) (should-not folded)
                    (setq at nil) (neomoon-transcript--leave) (should folded)))
                (should-not (funcall placed))
                (should-not (funcall placed)))
            (neomoon-sched-cancel 'neomoon-transcript-done)))))))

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

(ert-deftest neomoon-transcript-busy-row-is-one-line-when-no-message-waits ()
  (neomoon-transcript-blocked-test--with
      (neomoon-transcript-blocked-test--session
       (list (neomoon-transcript-blocked-test--call 935.0 '(timeout . 600000))))
    (neomoon-state-load "ui/ops" nil)
    (let ((row (neomoon-transcript-blocked-test--row)))
      (should (string-match-p "tool +Run the tests +1m05s" row))
      (should-not (string-search "Interrupt" row))
      (should-not (string-search "\n" row)))
    (neomoon-state-load "session/manager" (neomoon-transcript-blocked-test--session nil))
    (should (string-match-p "busy +the turn +1m40s" (neomoon-transcript-blocked-test--row)))
    ;; it goes blank with the turn
    (neomoon-state-load "session/manager" '((session (state . "idle")) (turns ((id . "t1") (state . "done") (started . 900.0)))))
    (should (equal (neomoon-transcript-blocked-test--row) ""))))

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
      (neomoon-transcript-blocked-test--session nil :session '((compacting . 940.0)))
    (let ((row (neomoon-transcript-blocked-test--row)))
      (should (string-match-p "compacting.* 1m00s" row))))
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
    (should (string-match-p "the API answers 529, sends again in a while +Retry"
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

(ert-deftest neomoon-transcript-blocked-trouble-keeps-one-line-and-its-button-when-narrow ()
  (let ((neomoon-region-shape 'narrow))
    (cl-letf (((symbol-function 'neomoon-widget-room) (lambda () 38)))
      (dolist (trouble '(((kind . "dns")) ((kind . "route")) ((kind . "api") (status . 529))))
        (neomoon-transcript-blocked-test--with
            (apply #'neomoon-transcript-blocked-test--trouble "idle" '(ended . 990.0) trouble)
          (neomoon-state-load "ui/ops" nil)
          (let ((row (neomoon-transcript-blocked-test--row)))
            (should (string-match-p "… +Retry" row))
            (should (<= (string-width row) 38))))))))

(ert-deftest neomoon-transcript-busy-row-keeps-its-height ()
  "One line, idle or busy, a message waiting or not, whatever runs and for how long."
  (cl-flet ((lines () (cl-count ?\n (neomoon-transcript--draw (cdr (assoc "blocked" (neomoon-transcript--nodes "manager"))) "manager"))))
    (dolist (session (list (neomoon-transcript-blocked-test--session (list (neomoon-transcript-blocked-test--call 999.0)))
                           (neomoon-transcript-blocked-test--session (list (neomoon-transcript-blocked-test--call 900.0 '(timeout . 600000))
                                                                           '((id . "c2") (type . "tool_use") (use_id . "u2") (tool . "Read") (started . 990.0))))
                           (neomoon-transcript-blocked-test--session '(((id . "k") (type . "thinking") (text . "") (started . 940.0))))
                           (neomoon-transcript-blocked-test--session nil :session '((compacting . 940.0)))
                           (neomoon-transcript-blocked-test--trouble "running")
                           (neomoon-transcript-blocked-test--session nil)))
      (dolist (neomoon-region-shape '(wide narrow))
        (neomoon-transcript-blocked-test--with session
          (should (= (lines) 1))
          (neomoon-state-load "ui/ops" nil)
          (should (= (lines) 1)))))
    (dolist (session (list '((session (state . "idle"))) (neomoon-transcript-blocked-test--trouble "idle" '(ended . 990.0))))
      (neomoon-transcript-blocked-test--with session
        (neomoon-state-load "ui/ops" nil)
        (should (= (lines) 1))))))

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

;;; neomoon-transcript-test.el ends here

(ert-deftest neomoon-transcript-has-no-mode-line ()
  (let ((buf (neomoon-transcript-open "mline")))
    (unwind-protect
        (with-current-buffer buf
          (should (local-variable-p 'mode-line-format))
          (should-not mode-line-format))
      (kill-buffer buf))
    (should (default-value 'mode-line-format))))

(ert-deftest neomoon-transcript-hides-click-only-user-blocks ()
  "A user block that is only a click or set event is no row; a mixed one is."
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
        (neomoon-state--subs nil) (neomoon-view--live nil))
    (neomoon-state-load "session/manager"
                        '((turns ((id . "t") (started . 1000) (state . "done")))
                          (blocks ((id . "u1") (type . "user") (turn . "t")
                                   (text . "[clicked go on 1-2] neomoon:click/go?state=done"))
                                  ((id . "u2") (type . "user") (turn . "t")
                                   (text . "[set v=3 on 1-2] neomoon:meter?id=v&value=3\n"))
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

(ert-deftest neomoon-transcript-unsent-mark-is-a-cancel-button-with-a-cross ()
  "The gutter mark of a queued say is the queued glyph, a button; the hot prefix has the cross."
  (let* ((op (neomoon-transcript--draw-op '(op ((id . "o1") (op . "say") (text . "hi") (state . queued))) "manager"))
         (cold (get-text-property 0 'neomoon-prefix-cold op)) (hot (get-text-property 0 'neomoon-prefix-hot op)))
    (should (string-match-p "∥" cold))
    (should (equal (get-text-property 1 'neomoon-cancel cold) "o1"))
    (should (string-match-p "[×x]" hot))
    (should-not (string-match-p "∥" hot))))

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

;;;; Held brackets while a reply streams

(ert-deftest neomoon-transcript-hold-rules ()
  (cl-flet ((h (text &optional done) (neomoon-transcript-hold text done)))
    (should (equal (h "see [Yes") '("see " . t)))
    (should (equal (h "[Yes") '("" . t)))
    (should (equal (h "see [1] and") '("see [1] and" . nil)))
    (should (equal (h "see [1]") '("see " . t)))        ; `]' last: the next char decides
    (should (equal (h "a [b](neomoon:click/x") '("a " . t)))
    (should (equal (h "a [b](c) d") '("a [b](c) d" . nil)))
    (should (equal (h "a [b\n\nmore") '("a [b\n\nmore" . nil)))
    (should (equal (h "foo[bar") '("foo[bar" . nil)))
    (should (equal (h "a `[b" ) '("a `[b" . nil)))
    (should (equal (h "```\n[b\n") '("```\n[b\n" . nil)))
    (should (equal (h "a [b" t) '("a [b" . nil)))
    (let ((long (concat "x [" (make-string 250 ?y))))
      (should (equal (h long) (cons long nil))))))

(ert-deftest neomoon-transcript-draw-text-holds-only-open-blocks ()
  (cl-flet ((draw (state)
              (substring-no-properties
               (neomoon-transcript--draw-text
                (list 'text `((id . "m1") (text . "pick [Yes](neomoon:click/y") (state . ,state)) nil nil nil nil)
                "manager"))))
    (should (string-match-p "pick \\[…" (draw "open")))
    (should-not (string-match-p "neomoon:click" (draw "open")))
    (should-not (string-match-p "\\[…" (draw "done")))
    (should (string-match-p "Yes" (draw "done")))))
