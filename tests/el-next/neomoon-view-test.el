;;; neomoon-view-test.el --- the palette and faces, Markdown, the render core, widgets and the countdown -*- lexical-binding: t -*-

(require 'ert)
(require 'neomoon-view)
(require 'neomoon-frame)
(require 'neomoon-transcript)


;;;; Palette and faces

(ert-deftest neomoon-theme-faces-exist-and-inherit ()
  (dolist (f '(neomoon-title neomoon-you neomoon-name neomoon-time neomoon-tool neomoon-error neomoon-pending neomoon-note
                        neomoon-code neomoon-heading neomoon-bold neomoon-italic neomoon-quote neomoon-link neomoon-rule neomoon-table
                        neomoon-button neomoon-button-primary neomoon-button-danger neomoon-button-on neomoon-button-off
                        neomoon-status-ok neomoon-status-run))
    (should (facep f))
    (should (stringp (face-documentation f)))))

(ert-deftest neomoon-theme-palette-names-a-colour-by-role ()
  (should (color-defined-p (neomoon-theme-color 'accent)))
  (should (equal (neomoon-theme-color 'accent) (neomoon-theme-color 'manager)))
  (should-not (neomoon-theme-color 'nope)))

(ert-deftest neomoon-theme-a-role-has-a-colour ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil))
    (neomoon-state-load "role-colours" '((colours (scout . "#336699"))))
    (should (equal (neomoon-role-colour "manager") (neomoon-theme-color 'manager)))
    (should (equal (neomoon-role-colour "nobody") (neomoon-theme-color 'dim)))
    (should (string-prefix-p "#" (neomoon-role-colour "scout")))))


;;;; Text

(ert-deftest neomoon-md-inline-spans-lose-their-markers ()
  (let ((s (neomoon-md-render "a `code` **strong** *em* _it_ [site](https://x.y/z) b")))
    (should (equal (substring-no-properties s) "a code strong em it site b"))
    (should (equal (get-text-property (string-match "site" s) 'neomoon-url s) "https://x.y/z"))))

(ert-deftest neomoon-md-a-bare-address-under-emphasis-is-a-link ()
  (let ((s (neomoon-md-render "open **https://h.x:8443/f.bin** now")))
    (should (equal (get-text-property (string-match "https" s) 'neomoon-url s) "https://h.x:8443/f.bin"))
    (should (memq 'neomoon-bold (ensure-list (get-text-property (string-match "https" s) 'face s))))))

;; 2026-12-25: such a line in a transcript never ended, and both editors hung at every start
(ert-deftest neomoon-md-an-address-before-a-span-ends ()
  (dolist (span '("`code`" "**strong**" "*em*" "[a](b)" "![a](b)"))
    (let* ((calls 0) (plain (symbol-function 'neomoon-md-plain))
           (neomoon-md-emphasis t)
           (text (format "at http://127.0.0.1:8080/x/ (not %s; /a/b/c 12:30) see http://b.example/ or %s." span span)))
      (cl-letf (((symbol-function 'neomoon-md-plain)
                 (lambda (s) (when (> (cl-incf calls) 20) (error "It goes round: %s" span)) (funcall plain s))))
        (should (string-match-p "at http://127\\.0\\.0\\.1:8080/x/ (not \\(?:.\\|\n\\)*http://b\\.example/ or"
                                (substring-no-properties (neomoon-md-render text))))))))

(ert-deftest neomoon-md-fences-and-links-can-be-drawn-by-a-function ()
  (let ((neomoon-md-fence-function (lambda (lang body) (and (equal lang "status") (concat "<" body ">"))))
        (neomoon-md-link-function (lambda (label url) (and (string-prefix-p "neomoon:" url) (concat "[" label "]")))))
    (should (equal (neomoon-md-render "a\n```status\n(done \"x\")\n```\n```nu\nls\n```\n[Go](neomoon:click/go) [w](https://w.x)")
                   "a\n<(done \"x\")>\nls\n[Go] w"))))

(ert-deftest neomoon-md-code-under-an-indented-fence-loses-the-fence-indent ()
  (should (equal (substring-no-properties (neomoon-md-render "1. Run:\n   ```\n   ls -la\n     deeper\n   ```\nok"))
                 "1. Run:\nls -la\n  deeper\nok")))

(ert-deftest neomoon-md-a-snake-case-word-and-a-star-sum-stay-as-typed ()
  (should (equal (substring-no-properties (neomoon-md-render "snake_case_name and 2 * 3 * 4"))
                 "snake_case_name and 2 * 3 * 4")))

(ert-deftest neomoon-md-blocks ()
  (let ((s (neomoon-md-render "# Title\n- one\n  - two\n> quoted\n---\n```nu\nlet a = **1**\n```\nend")))
    (should (string-prefix-p "Title\n" (substring-no-properties s)))
    ;; a fence keeps its text as typed
    (should (string-suffix-p "\nlet a = **1**\nend" (substring-no-properties s)))))

(ert-deftest neomoon-md-tables-align-their-columns ()
  (let ((s (neomoon-md-render "| a | bbb |\n|---|---|\n| cc | d |")))
    (should (equal (substring-no-properties s) "a  │ bbb\n───┼────\ncc │ d  "))))

(ert-deftest neomoon-md-a-wide-table-wraps-in-its-columns ()
  (let* ((neomoon-md-room 40)
         (s (neomoon-md-render "| tool | what it does |\n|---|---|\n| **one** | stops a program long before the memory runs out, builds first |\n| two | `code` |"))
         (lines (split-string (substring-no-properties s) "\n")))
    (should (cl-every (lambda (l) (= (string-width l) 40)) lines))
    ;; the bars stand in one column on every line, and no word is lost
    (should (= 1 (length (delete-dups (mapcar (lambda (l) (string-match-p "[│┼]" l)) lines)))))
    (dolist (w '("one" "stops" "memory" "builds" "first" "code")) (should (string-search w s)))
    (should (= 2 (cl-count-if (lambda (l) (string-prefix-p "─" l)) lines)))))   ; under the header and between the rows

(ert-deftest neomoon-md-a-table-keeps-its-cells-faces-and-reads-in-the-text-colour ()
  (let* ((s (let ((neomoon-md-emphasis t)) (neomoon-md-render "| a | b |\n|---|---|\n| `x` | at 12:30 |")))
         (faces (lambda (w) (flatten-tree (get-text-property (string-search w s) 'face s)))))
    (should (memq 'neomoon-code (funcall faces "x")))
    (should (memq 'neomoon-bold (funcall faces "a")))
    (should-not (memq 'neomoon-time (funcall faces "12:30")))        ; smaller type would move the columns
    (should (equal (face-attribute 'neomoon-table :foreground) (neomoon-theme-color 'text)))))

(ert-deftest neomoon-md-a-table-of-only-its-rule-is-the-text ()
  (should (equal (substring-no-properties (neomoon-md-render "a\n|---|---|\nb")) "a\n|---|---|\nb")))

(ert-deftest neomoon-md-a-table-keeps-short-rows-and-bars-in-code ()
  (should (equal (substring-no-properties (neomoon-md-render "| a | b |\n|---|---|\n| `x|y` |\n| p\\|q | z |"))
                 "a   │ b\n────┼──\nx|y │  \np|q │ z")))

(ert-deftest neomoon-md-leaves-an-open-fence-as-code-to-the-end ()
  (should (equal (substring-no-properties (neomoon-md-render "x\n```\ny\nz"))
                 "x\ny\nz")))

(ert-deftest neomoon-md-an-image-is-a-dim-line-of-its-own-unless-a-function-draws-it ()
  ;; the old renderer's words for a picture it cannot show
  (should (equal (substring-no-properties (neomoon-md-render "see ![shot](/w/a.png) here\n![](https://x.y/b.png)"))
                 "see \nshot (image not reachable: /w/a.png)\n here\nimage not reachable: https://x.y/b.png"))
  (should (equal (substring-no-properties (neomoon-md-render "`![a](/b.png)`")) "![a](/b.png)"))
  (let ((neomoon-md-image-function (lambda (caption target) (and (equal target "/w/a.png") (concat "<" caption ">")))))
    (should (equal (substring-no-properties (neomoon-md-render "![shot](/w/a.png)\n![no](/w/c.png)"))
                   "<shot>\nno (image not reachable: /w/c.png)"))))

(ert-deftest neomoon-md-emphasis-never-changes-the-text ()
  (let* ((source "# Title\n### Small\n- ✓ built ab12cd3 at 12:30\n✗ failed in ~/w/run.nu and /a/b/c.el\n⚠ slow, 7 times, deadbeef")
         (plain (neomoon-md-render source))
         (s (let ((neomoon-md-emphasis t)) (neomoon-md-render source))))
    (should (equal (substring-no-properties s) (substring-no-properties plain)))))

(ert-deftest neomoon-md-a-web-link-opens-and-another-target-is-refused ()
  (let (opened)
    (cl-letf (((symbol-function 'browse-url) (lambda (u) (setq opened u))))
      (with-temp-buffer
        (insert (neomoon-md-render "[a](https://x.y/z) [b](file:///etc/passwd)"))
        (goto-char (point-min))
        (should (eq (lookup-key (get-text-property (point) 'keymap) (kbd "RET"))
                    #'neomoon-md-open-link))
        (neomoon-md-open-link)
        (should (equal opened "https://x.y/z"))
        (search-forward "b")
        (goto-char (match-beginning 0))
        (should-error (neomoon-md-open-link) :type 'user-error)
        (should (equal opened "https://x.y/z"))))))

(defun neomoon-md-test--url-at (s word)
  "The `neomoon-url' of S where WORD stands."
  (get-text-property (string-search word s) 'neomoon-url s))

(ert-deftest neomoon-md-a-bare-web-address-is-a-link ()
  (let* ((neomoon-md-emphasis t)
         (s (neomoon-md-render "see https://x.y/a_b?q=1. Also (http://z.org/p), https://w.io/f_(g)! and http://h.io/a;")))
    (should (equal (neomoon-md-test--url-at s "x.y") "https://x.y/a_b?q=1"))
    (should (equal (neomoon-md-test--url-at s "z.org") "http://z.org/p"))
    (should (equal (neomoon-md-test--url-at s "w.io") "https://w.io/f_(g)"))
    (should (equal (neomoon-md-test--url-at s "h.io") "http://h.io/a"))
    (should-not (get-text-property (string-search ". Also" s) 'neomoon-url s))
    (should (eq (get-text-property (string-search "x.y" s) 'face s) 'neomoon-link))
    (should (equal (get-text-property (string-search "x.y" s) 'help-echo s) "https://x.y/a_b?q=1"))
    (should (eq (lookup-key (get-text-property (string-search "x.y" s) 'keymap s) (kbd "RET")) #'neomoon-md-open-link))
    (should (eq (lookup-key (get-text-property (string-search "x.y" s) 'keymap s) (kbd "<mouse-1>")) #'neomoon-md-open-link))))

(ert-deftest neomoon-md-a-web-address-in-code-is-not-a-link ()
  (dolist (text '("`https://a.b/c` x" "```\nhttps://d.e/f\n```"))
    (should-not (text-property-not-all 0 (length (neomoon-md-render text)) 'neomoon-url nil
                                       (neomoon-md-render text)))))

(ert-deftest neomoon-md-a-bare-web-address-opens-with-ret ()
  (let (opened)
    (cl-letf (((symbol-function 'browse-url) (lambda (u) (setq opened u))))
      (with-temp-buffer
        (insert (neomoon-md-render "go https://x.y/z now"))
        (goto-char (1+ (string-search "https" (buffer-string))))
        (neomoon-md-open-link)
        (should (equal opened "https://x.y/z"))))))

(ert-deftest neomoon-md-an-open-fence-is-code-until-it-closes ()
  "A fence still streaming is not handed to the drawer (12-12: a half widgetry block)."
  (let* ((seen nil)
         (neomoon-md-fence-function (lambda (lang body) (push (cons lang body) seen) "DRAWN")))
    (should (equal (substring-no-properties (neomoon-md-render "```widgetry\n(buttons (a \"A\")"))
                   "(buttons (a \"A\")"))
    (should-not seen)
    (should (equal (substring-no-properties (neomoon-md-render "```widgetry\n(buttons (a \"A\"))\n```")) "DRAWN"))
    (should (equal seen '(("widgetry" . "(buttons (a \"A\"))"))))))


;;;; Views

(neomoon-defview neomoon-view-test
  :reads (lambda (arg) (list (list (concat "d/" arg))))
  :nodes (lambda (arg) (mapcar (lambda (b) (cons (alist-get 'id b) (alist-get 'text b)))
                               (neomoon-get (concat "d/" arg) 'blocks)))
  :draw (lambda (text _) (concat text "\n"))
  :args (lambda () '("x")))

(defmacro neomoon-view-test--with (&rest body)
  "Run BODY with document d/x of blocks a b c, its view open and on screen."
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
         (neomoon-state--subs nil) (neomoon-view--live nil) (shown t))
     (neomoon-state-load "d/x" '((blocks . (((id . "a") (text . "one")) ((id . "b") (text . "two"))
                                       ((id . "c") (text . "three"))))))
     (cl-letf (((symbol-function 'get-buffer-window)
                (lambda (&rest _) shown))
               ((symbol-function 'get-buffer-window-list) (lambda (&rest _) nil)))
       (let ((buf (neomoon-view-open 'neomoon-view-test "x")))
         (unwind-protect (progn ,@body) (kill-buffer buf))))))

(defun neomoon-view-test--text ()
  (with-current-buffer "*nm:neomoon-view-test x*" (substring-no-properties (buffer-string))))

(ert-deftest neomoon-view-draws-nodes-and-knows-their-keys ()
  (neomoon-view-test--with
   (should (equal (neomoon-view-test--text) "one\ntwo\nthree\n"))
   (with-current-buffer "*nm:neomoon-view-test x*"
     (goto-char (point-min)) (forward-line 1)
     (should (equal (neomoon-view-key-at) "b")))
   (should (equal (neomoon-view-args 'neomoon-view-test) '("x")))))

(ert-deftest neomoon-view-a-delta-redraws-one-node ()
  (neomoon-view-test--with
   (neomoon-state-apply "d/x" 'append '("blocks" "1" "text") "!")
   (neomoon-state-flush)
   (should (equal (neomoon-view-test--text) "one\ntwo!\nthree\n"))
   (should (equal (with-current-buffer "*nm:neomoon-view-test x*" neomoon-view-drawn) '("b")))))

(ert-deftest neomoon-view-revert-buffer-draws-the-view-again ()
  "g r in a view is revert-buffer; a view has no file (12-12, #503)."
  (neomoon-view-test--with
   (with-current-buffer "*nm:neomoon-view-test x*"
     (let ((inhibit-read-only t)) (erase-buffer))
     (revert-buffer)
     (should (equal (neomoon-view-test--text) "one\ntwo\nthree\n")))))

(ert-deftest neomoon-view-node-update-draws-one-node-and-keeps-point ()
  (neomoon-view-test--with
   (with-current-buffer buf
     (goto-char (neomoon-view-pos "c"))
     (forward-char 2)
     (neomoon-view-node-update "b" "two more")
     (should (equal (buffer-substring-no-properties (point-min) (point-max)) "one\ntwo more\nthree\n"))
     (should (equal (neomoon-view-key-at) "c"))
     (should (= (point) (+ 2 (neomoon-view-pos "c")))))))

(ert-deftest neomoon-view-a-window-of-another-frame-does-not-take-point-along ()
  "In Neomacs `set-window-point' on the selected window of another frame moves the
buffer's point as well: each tick put the reader where the daemon's hidden first
frame rests, on the \"commands\" line (#61).  Here a second window stands for it."
  (neomoon-view-test--with
   (let* ((mine (selected-window)) (was (window-buffer mine)) (other (split-window)) (real (symbol-function 'set-window-point)))
     (unwind-protect
         (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (list mine other)))
                   ((symbol-function 'set-window-point)
                    (lambda (w pos) (funcall real w pos)
                      (when (eq w other) (with-current-buffer (window-buffer w) (goto-char pos))))))
           (set-window-buffer mine buf) (set-window-buffer other buf)
           (with-current-buffer buf
             (funcall real other (neomoon-view-pos "c"))
             (goto-char (1+ (neomoon-view-pos "a")))
             (neomoon-view-node-update "b" "two more")
             (should (= (point) (1+ (neomoon-view-pos "a"))))
             (should (= (window-point other) (neomoon-view-pos "c")))
             ;; a full draw too: the reader at the end, the other window above
             (funcall real other (neomoon-view-pos "a"))
             (goto-char (point-max))
             (neomoon-view-render)
             (should (= (point) (point-max)))
             (should (= (window-point other) (neomoon-view-pos "a")))))
       (delete-window other) (set-window-buffer mine was)))))

(neomoon-defview neomoon-view-test-gaps
  :reads (lambda (arg) (list (list (concat "d/" arg))))
  :nodes (lambda (arg) (mapcar (lambda (b) (cons (alist-get 'id b) (alist-get 'text b)))
                               (neomoon-get (concat "d/" arg) 'blocks)))
  :draw (lambda (text _) (if (equal text "") "" (concat text "\n"))))

(ert-deftest neomoon-view-a-node-that-draws-nothing-keeps-the-others-in-step ()
  "An empty node has no text: skipping it jumped over the next node, so a later cut
took the wrong one and left an old drawing in the buffer (12-12, a pinned widget)."
  (neomoon-view-test--with
   (neomoon-state-apply "d/x" 'set '("blocks" "0" "text") "")
   (let ((buf (neomoon-view-open 'neomoon-view-test-gaps "x")))
     (unwind-protect
         (with-current-buffer buf
           (should (equal (buffer-string) "two\nthree\n"))
           (neomoon-state-apply "d/x" 'append '("blocks" "1" "text") "!")
           (neomoon-state-flush)
           (should (equal (substring-no-properties (buffer-string)) "two!\nthree\n")))
       (kill-buffer buf)))))

(ert-deftest neomoon-view-a-draw-drops-text-no-node-owns-at-the-end ()
  "Text after the last node is stale: a draw removes it (12-12, a widget pinned below)."
  (neomoon-view-test--with
   (with-current-buffer "*nm:neomoon-view-test x*"
     (let ((inhibit-read-only t)) (goto-char (point-max)) (insert "stale\n"))
     (neomoon-view-render)
     (should (equal (neomoon-view-test--text) "one\ntwo\nthree\n")))))

(ert-deftest neomoon-view-a-buffer-out-of-step-is-drawn-from-nothing ()
  "Text no cell owns before a node: the draw starts again rather than trim good nodes (12-12)."
  (neomoon-view-test--with
   (with-current-buffer "*nm:neomoon-view-test x*"
     (let ((inhibit-read-only t)) (goto-char (point-min)) (insert "stale\n"))
     (neomoon-state-apply "d/x" 'append '("blocks" "2" "text") "!")
     (neomoon-state-flush)
     (should (equal (neomoon-view-test--text) "one\ntwo\nthree!\n")))))

(ert-deftest neomoon-view-a-node-whose-text-is-gone-is-drawn-again ()
  "A draw cut short by a quit deleted the older nodes' text and kept their cells; the
next draw took them for empty nodes and the transcript lost its older chat (12-13)."
  (neomoon-view-test--with
   (with-current-buffer "*nm:neomoon-view-test x*"
     (let ((inhibit-read-only t)) (delete-region (point-min) (neomoon-view-pos "b")))
     (neomoon-state-apply "d/x" 'append '("blocks" "2" "text") "!")
     (neomoon-state-flush)
     (should (equal (neomoon-view-test--text) "one\ntwo\nthree!\n")))))

(ert-deftest neomoon-view-inserts-and-removes-nodes-by-key ()
  (neomoon-view-test--with
   (neomoon-state-apply "d/x" 'add '("blocks") '((id . "d") (text . "four")))
   (neomoon-state-apply "d/x" 'remove '("blocks" "0") nil)
   (neomoon-state-flush)
   (should (equal (neomoon-view-test--text) "two\nthree\nfour\n"))
   (should (equal (with-current-buffer "*nm:neomoon-view-test x*" neomoon-view-drawn) '("d")))))

(ert-deftest neomoon-view-hidden-view-costs-nothing-until-shown ()
  (neomoon-view-test--with
   (setq shown nil)
   (neomoon-state-apply "d/x" 'set '("blocks" "0" "text") "uno")
   (neomoon-state-flush)
   (should (equal (neomoon-view-test--text) "one\ntwo\nthree\n"))
   (setq shown t)
   (with-current-buffer "*nm:neomoon-view-test x*" (neomoon-view--shown nil))
   (should (equal (neomoon-view-test--text) "uno\ntwo\nthree\n"))))

(ert-deftest neomoon-view-draws-once-per-flush-and-makes-no-timer ()
  (neomoon-view-test--with
   (let ((timers (length timer-list)) (idle (length timer-idle-list)) (n 0))
     (cl-letf (((symbol-function 'neomoon-view-render) (let ((f (symbol-function 'neomoon-view-render)))
                                                    (lambda () (cl-incf n) (funcall f)))))
       (neomoon-state-apply "d/x" 'set '("blocks" "0" "text") "uno")
       (neomoon-state-apply "d/x" 'set '("blocks" "2" "text") "tres")
       (neomoon-state-flush))
     (should (= n 1))
     (should (= timers (length timer-list)))
     (should (= idle (length timer-idle-list))))))

(neomoon-defview neomoon-view-test-every
  :reads (lambda (_) '(("d/x") ("ui/y"))) :every 10
  :nodes (lambda (_) (mapcar (lambda (b) (cons (alist-get 'id b) (alist-get 'text b)))
                             (neomoon-get "d/x" 'blocks)))
  :draw (lambda (text _) (concat text "\n")))

(ert-deftest neomoon-view-every-holds-a-feed-but-not-the-user ()
  "A view with :every draws a feed's change only when that time is up, and a ui/ change at once."
  (neomoon-view-test--with
   (neomoon-state-load "ui/y" '((v . 1)))
   (let ((buf (neomoon-view-open 'neomoon-view-test-every)) deferred)
     (unwind-protect
         (cl-letf (((symbol-function 'neomoon-defer) (lambda (fn secs name) (push (list fn secs name) deferred))))
           (neomoon-state-flush)            ; the load of ui/y
           (neomoon-state-apply "d/x" 'set '("blocks" "0" "text") "uno")
           (neomoon-state-flush)
           (should (equal (with-current-buffer buf (substring-no-properties (buffer-string))) "one\ntwo\nthree\n"))
           (should (eq (nth 2 (car deferred)) 'neomoon-view-flush))
           (should (> (nth 1 (car deferred)) 9))
           (neomoon-state-apply "ui/y" 'set '("v") 2)
           (neomoon-state-flush)
           (should (equal (with-current-buffer buf (substring-no-properties (buffer-string))) "uno\ntwo\nthree\n")))
       (kill-buffer buf)))))

(neomoon-defview neomoon-view-test-anchor
  :reads (lambda (_) '(("d/x"))) :anchor "b"
  :nodes (lambda (_) (mapcar (lambda (b) (cons (alist-get 'id b) (alist-get 'text b)))
                             (neomoon-get "d/x" 'blocks)))
  :draw (lambda (text _) (concat text "\n")))

(ert-deftest neomoon-view-a-window-at-the-anchor-stays-on-it ()
  "A window on the :anchor node stays on it when the node before it is drawn again (#504)."
  (neomoon-view-test--with
   (let ((buf (neomoon-view-open 'neomoon-view-test-anchor)) (window (selected-window)))
     (unwind-protect
         (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (list window))))
           (set-window-buffer window buf)
           (set-window-point window (with-current-buffer buf (neomoon-view-pos "b")))
           (neomoon-state-apply "d/x" 'set '("blocks" "0" "text") "one\nmore\nlines")
           (neomoon-state-flush)
           (with-current-buffer buf (should (= (window-point window) (neomoon-view-pos "b")))))
       (kill-buffer buf)))))

(ert-deftest neomoon-view-a-window-scrolled-off-the-anchor-stops-following ()
  "A pixel scroll moves vscroll, not window-start, and leaves point on the anchor;
the next draw pulled the reader back to the end (12-19, three times)."
  (neomoon-view-test--with
   (let ((buf (neomoon-view-open 'neomoon-view-test-anchor)) (window (selected-window)) (visible t))
     (unwind-protect
         (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (list window)))
                   ((symbol-function 'pos-visible-in-window-p) (lambda (&rest _) visible))
                   ((symbol-function 'window-vscroll) (lambda (&rest _) (if visible 0 5))))
           (set-window-buffer window buf)
           (set-window-start window (point-min))
           (set-window-point window (with-current-buffer buf (neomoon-view-pos "b")))
           (neomoon-state-apply "d/x" 'set '("blocks" "0" "text") "uno")
           (neomoon-state-flush)       ; followed: the window's start is recorded
           (with-current-buffer buf (should (= (window-point window) (neomoon-view-pos "b"))))
           (setq visible nil)          ; scrolled 5 pixels: same start, the anchor's line cut off
           (neomoon-state-apply "d/x" 'set '("blocks" "0" "text") "one\nmore\nlines")
           (neomoon-state-flush)
           (with-current-buffer buf
             (should (= (window-start window) (point-min)))
             (should-not (= (window-point window) (neomoon-view-pos "b")))))
       (kill-buffer buf)))))

(ert-deftest neomoon-view-a-window-mid-buffer-stays-on-its-node ()
  "A reader's window keeps node and offset when a node above is cut or the buffer erased (12-13)."
  (neomoon-view-test--with
   (let ((buf (neomoon-view-open 'neomoon-view-test-anchor)) (window (selected-window)))
     (unwind-protect
         (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (and (eq (window-buffer window) (current-buffer)) (list window)))))
           (set-window-buffer window buf)
           (neomoon-state-apply "d/x" 'set '("blocks" "2" "text") "three\nlines\nhere")
           (neomoon-state-flush)
           (let ((at (with-current-buffer buf (+ 2 (neomoon-view-pos "c")))))
             (set-window-start window at) (set-window-point window at))
           (neomoon-state-apply "d/x" 'set '("blocks" "0" "text") "a much\nlonger\nfirst")
           (neomoon-state-flush)
           (with-current-buffer buf
             (should (= (window-start window) (+ 2 (neomoon-view-pos "c"))))
             ;; out of step: the next draw erases the buffer
             (let ((inhibit-read-only t)) (put-text-property (point-min) (1+ (point-min)) 'neomoon-node nil)))
           (neomoon-state-apply "d/x" 'set '("blocks" "0" "text") "short")
           (neomoon-state-flush)
           (with-current-buffer buf
             (should (= (window-start window) (+ 2 (neomoon-view-pos "c"))))
             (should (= (window-point window) (+ 2 (neomoon-view-pos "c"))))))
       (kill-buffer buf)))))

(ert-deftest neomoon-view-a-window-gets-its-node-back-when-it-returns ()
  "A session filled again draws without the reader's node for a moment: the place comes back with it."
  (neomoon-view-test--with
   (let* ((buf (neomoon-view-open 'neomoon-view-test-anchor)) (window (selected-window))
          (block (lambda (id) `((id . ,id) (text . ,(concat id " one\ntwo\nthree")))))
          (show (lambda (&rest ids) (neomoon-state-load "d/x" `((blocks . ,(mapcar block ids)))) (neomoon-state-flush)))
          (at (lambda (key) (with-current-buffer buf (+ 2 (neomoon-view-pos key))))))
     (unwind-protect
         (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (and (eq (window-buffer window) (current-buffer)) (list window)))))
           (set-window-buffer window buf)
           (dolist (between '(("d" "e") ()))
             (funcall show "a" "b" "c" "d" "e")
             (set-window-start window (funcall at "c")) (set-window-point window (funcall at "c"))
             (apply show between)
             (funcall show "a" "b" "c" "d" "e")
             (should (= (window-point window) (funcall at "c")))
             (should (= (window-start window) (funcall at "c"))))
           ;; moved while it was gone: she stays where she went
           (funcall show "d" "e")
           (set-window-point window (funcall at "e"))
           (funcall show "a" "b" "c" "d" "e")
           (should (= (window-point window) (funcall at "e"))))
       (kill-buffer buf)))))

(ert-deftest neomoon-view-a-window-scrolled-since-its-node-went-stays-there ()
  "zz moves the start and not point: the next draw put the old start back (12-26)."
  (neomoon-view-test--with
   (let* ((buf (neomoon-view-open (quote neomoon-view-test-anchor))) (window (selected-window))
          (show (lambda (&rest ids)
                  (neomoon-state-load "d/x" `((blocks . ,(mapcar (lambda (id) `((id . ,id) (text . ,(concat id " one\ntwo\nthree")))) ids))))
                  (neomoon-state-flush)))
          (at (lambda (key) (with-current-buffer buf (+ 2 (neomoon-view-pos key))))))
     (unwind-protect
         (cl-letf (((symbol-function (quote get-buffer-window-list)) (lambda (&rest _) (and (eq (window-buffer window) (current-buffer)) (list window))))
                   ((symbol-function (quote pos-visible-in-window-p)) (lambda (&rest _) t)))
           (set-window-buffer window buf)
           (funcall show "a" "b" "c" "d" "e")
           (set-window-start window (funcall at "b")) (set-window-point window (funcall at "d"))
           (funcall show "a" "b" "c" "e")
           (should (= (window-start window) (funcall at "b")))
           (set-window-start window (funcall at "a"))
           (funcall show "a" "b" "c" "e" "f")
           (should (= (window-start window) (funcall at "a"))))
       (kill-buffer buf)))))

(ert-deftest neomoon-view-point-on-a-node-that-ends-never-lands-on-the-anchor ()
  "A row of Live ends under point: point goes to the row above it.  It fell to the
next text, the anchor, and every later draw held it there (#51)."
  (neomoon-view-test--with
   (let* ((buf (neomoon-view-open 'neomoon-view-test-anchor)) (window (selected-window))
          (show (lambda (&rest ids) (neomoon-state-load "d/x" `((blocks . ,(mapcar (lambda (id) `((id . ,id) (text . ,(concat id " row")))) ids))))
                  (neomoon-state-flush)))
          (at (lambda (key) (with-current-buffer buf (neomoon-view-pos key))))
          (on (lambda () (with-current-buffer buf (neomoon-view-key-at (window-point window))))))
     (unwind-protect
         (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (and (eq (window-buffer window) (current-buffer)) (list window)))))
           (set-window-buffer window buf)
           (funcall show "chat" "live1" "live2" "b" "cmd2" "cmd1")
           (set-window-point window (+ 2 (funcall at "live2")))
           (funcall show "chat" "live1" "b" "cmd2" "cmd1")
           (should (equal (funcall on) "live1"))
           ;; the last row too, and no draw after it pulls point on
           (funcall show "chat" "b" "cmd2" "cmd1")
           (should (equal (funcall on) "chat"))
           (funcall show "chat" "live3" "b" "cmd3" "cmd2" "cmd1")
           (should (equal (funcall on) "chat"))
           ;; under the anchor nothing changes: the next row takes its place
           (set-window-point window (funcall at "cmd3"))
           (funcall show "chat" "b" "cmd2" "cmd1")
           (should (equal (funcall on) "cmd2")))
       (kill-buffer buf)))))

;; "a" is the anchor, so a window at the buffer's end is a reader's, kept on its node
(neomoon-defview neomoon-view-test-gaps-anchor
  :reads (lambda (arg) (list (list (concat "d/" arg))))
  :nodes (lambda (arg) (mapcar (lambda (b) (cons (alist-get 'id b) (alist-get 'text b)))
                               (neomoon-get (concat "d/" arg) 'blocks)))
  :draw (lambda (text _) (if (equal text "") "" (concat text "\n")))
  :anchor "a")

(ert-deftest neomoon-view-a-window-on-no-node-is-on-no-key ()
  "Text no node owns (the buffer's end) is no node: beside a node that draws nothing
it was that node, whose start is nil, and every draw of the phone's manager
transcript failed with number-or-marker-p, nil (12-20, #652)."
  (neomoon-view-test--with
   (neomoon-state-apply "d/x" 'set '("blocks" "1" "text") "")
   (let ((buf (neomoon-view-open 'neomoon-view-test-gaps-anchor "x")) (window (selected-window)))
     (unwind-protect
         (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (list window))))
           (set-window-buffer window buf)
           (with-current-buffer buf
             (should-not (neomoon-view-key-at (point-max)))
             (set-window-point window (point-max))
             (neomoon-state-apply "d/x" 'set '("blocks" "0" "text") "one\nmore")
             (neomoon-view-render)
             (should (equal (substring-no-properties (buffer-string)) "one\nmore\nthree\n"))))
       (kill-buffer buf)))))

(ert-deftest neomoon-view-a-window-stays-on-its-node-beside-a-twin-key ()
  "Two nodes of one key, the first drawing nothing: a window on the second keeps
its offset in it; the start was looked up by key, the first one's, nil."
  (neomoon-view-test--with
   (neomoon-state-apply "d/x" 'set '("blocks") '(((id . "a") (text . "one")) ((id . "c") (text . ""))
                                                ((id . "c") (text . "three\nlines"))))
   (let ((buf (neomoon-view-open 'neomoon-view-test-gaps-anchor "x")) (window (selected-window)))
     (unwind-protect
         (cl-letf (((symbol-function 'get-buffer-window-list) (lambda (&rest _) (list window))))
           (set-window-buffer window buf)
           (with-current-buffer buf
             (set-window-point window (- (point-max) 3))
             (neomoon-state-apply "d/x" 'set '("blocks" "0" "text") "one\nmore")
             (neomoon-view-render)
             (should (equal (substring-no-properties (buffer-string)) "one\nmore\nthree\nlines\n"))))
       (kill-buffer buf)))))

(ert-deftest neomoon-view-node-next-and-prev-step-by-node ()
  (neomoon-view-test--with
   (with-current-buffer "*nm:neomoon-view-test x*"
     (goto-char (point-min))
     (neomoon-view-node-next)
     (should (equal (neomoon-view-key-at) "b"))
     (neomoon-view-node-next 1)
     (should (equal (neomoon-view-key-at) "c"))
     (neomoon-view-node-prev)
     (should (equal (neomoon-view-key-at) "b"))
     (should (bolp))
     (neomoon-view-node-prev 5)
     (should (= (point) (point-min))))))


;;;; Widgets

(ert-deftest neomoon-widget-a-button-is-text-with-an-action-and-a-face ()
  (let ((b (neomoon-widget-button "Send" 'primary #'ignore :help "go")))
    (should (eq (get-text-property 1 'keymap b) neomoon-widget-map))
    (should (equal (get-text-property 1 'help-echo b) "go")))
  (dolist (b (list (neomoon-widget-button "Wait" 'disabled #'ignore) (neomoon-widget-button "Show" 'secondary nil)))
    (should-not (get-text-property 1 'neomoon-widget b))
    (should-not (get-text-property 1 'keymap b))))

;; TAB did the old thing in every open transcript after a reload (12-26)
(ert-deftest neomoon-view-defined-again-gives-the-open-buffers-its-keys ()
  (let ((neomoon-view--defs (make-hash-table)) buf)
    (cl-flet ((define (command) (neomoon-view-define 'neomoon-view-test-keys :nodes #'ignore :keys (define-keymap "TAB" command "C-c a" command))))
      (define #'forward-char)
      (keymap-set (neomoon-view-keymap 'neomoon-view-test-keys) "C-c b" #'undo)   ; another app's
      (unwind-protect
          (progn
            (setq buf (neomoon-view-open 'neomoon-view-test-keys))
            (define #'backward-char)
            (neomoon-view-redefine)
            (with-current-buffer buf
              (should (eq (keymap-lookup (current-local-map) "TAB") #'backward-char))
              (should (eq (keymap-lookup (current-local-map) "C-c a") #'backward-char))
              (should (eq (keymap-lookup (current-local-map) "C-c b") #'undo))
              ;; one that still has a map of before, and one with an app's own keys for now
              (use-local-map (make-composed-keymap (list (define-keymap "TAB" #'forward-char)) neomoon-view-mode-map))
              (neomoon-view-redefine)
              (should (eq (keymap-lookup (current-local-map) "TAB") #'backward-char))
              (let ((own (define-keymap "TAB" #'ignore)))
                (use-local-map own) (neomoon-view-redefine) (should (eq (current-local-map) own)))))
        (when (buffer-live-p buf) (kill-buffer buf))))))

;; the wisps panel could not be loaded again: its one map went into itself without end (12-26)
(ert-deftest neomoon-view-defined-again-reads-what-it-says-now ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
        (neomoon-view--defs (copy-hash-table neomoon-view--defs)) (neomoon-view--live nil))
    (neomoon-defview reads-test :reads '(("old")) :nodes (lambda (_) '(("a" x))) :draw (lambda (_ _) "a\n"))
    (let ((buf (neomoon-view-open 'reads-test)))
      (unwind-protect
          (cl-flet ((dirty-by (doc) (with-current-buffer buf
                                      (setq neomoon-view--dirty nil)
                                      (neomoon-state-load doc '((n . 1)))
                                      (let ((neomoon-state-flush-hook nil)) (neomoon-state-flush))
                                      (and neomoon-view--dirty t))))
            (should (dirty-by "old"))
            (neomoon-defview reads-test :reads '(("new")) :nodes (lambda (_) '(("a" x))) :draw (lambda (_ _) "a\n"))
            (neomoon-view-redefine)
            (should-not (dirty-by "old"))
            (should (dirty-by "new")))
        (kill-buffer buf)))))

(ert-deftest neomoon-view-defined-again-with-the-same-keymap-keeps-it ()
  (let ((neomoon-view--defs (make-hash-table)) (map (define-keymap "a" #'undo "C-c b" #'undo)))
    (define-key map [normal-state] map)   ; evil's keys can hold the map they are on
    (dotimes (_ 3) (neomoon-view-define 'neomoon-view-test-same :nodes #'ignore :keys map))
    (should (eq (neomoon-view-keymap 'neomoon-view-test-same) map))
    (should (eq (keymap-lookup map "C-c b") #'undo))))

;; RET held on a button sent six interrupts (12-26)
(ert-deftest neomoon-widget-press-of-a-held-key-is-one ()
  (with-temp-buffer
    (let ((n 0) (now 100.0) (neomoon-widget--key-time 0) (last-command 'next-line))
      (insert (neomoon-widget-button "Go" 'primary (lambda () (cl-incf n))))
      (goto-char 2)
      (cl-letf* ((clock (symbol-function 'float-time))
                 ((symbol-function 'float-time) (lambda (&optional at) (if at (funcall clock at) now))))
        (neomoon-widget-press ?\r)
        (setq last-command 'neomoon-widget-press)
        (dotimes (_ 20) (cl-incf now 0.04) (neomoon-widget-press ?\r))
        (should (= n 1))
        ;; let go and pressed again
        (cl-incf now 0.4) (neomoon-widget-press ?\r)
        (should (= n 2))))))

(ert-deftest neomoon-widget-press-acts-only-on-a-widget ()
  (with-temp-buffer
    (let (pressed)
      (insert "plain text " (neomoon-widget-button "Go" 'primary (lambda () (push 'go pressed))))
      (goto-char 3)
      (neomoon-widget-press)
      (should-not pressed)                  ; the click rule: elsewhere nothing happens
      (should (= (point) 3))
      (goto-char (point-max))
      (goto-char (- (point) 2))
      (neomoon-widget-press)
      (should (equal pressed '(go))))))

(ert-deftest neomoon-widget-a-failing-or-running-press-is-not-silent ()
  (with-temp-buffer
    (let (warned msgs)
      (insert (neomoon-widget-button "Bad" 'primary (lambda () (error "boom"))))
      (goto-char 2)
      (cl-letf (((symbol-function 'display-warning) (lambda (_ text &rest _) (push text warned))))
        (neomoon-widget-press))
      (should (string-match-p "boom" (car warned)))
      ;; a press while another runs is refused out loud
      (cl-letf (((symbol-function 'message) (lambda (f &rest a) (push (apply #'format f a) msgs))))
        (let ((neomoon-widget--running t)) (neomoon-widget-press)))
      (should (equal msgs '("Already pressed"))))))

(ert-deftest neomoon-widget-a-mouse-click-presses-the-widget-under-the-pointer ()
  (save-window-excursion
    (with-temp-buffer
      (let (pressed)
        (insert "plain text " (neomoon-widget-button "Go" 'primary (lambda () (push 'go pressed))))
        (set-window-buffer nil (current-buffer))
        (goto-char (point-min))
        (let ((click (lambda (pos) `(mouse-1 (,(selected-window) ,pos (0 . 0) 0 nil ,pos nil nil nil nil)))))
          ;; mouse-1 is bound by the widget's own keymap
          (should (eq (lookup-key (get-text-property 13 'keymap) [mouse-1]) #'neomoon-widget-press))
          (neomoon-widget-press (funcall click 3))
          (should-not pressed)
          (should (= (point) 3))                ; off a widget a click only moves point
          (neomoon-widget-press (funcall click 13))
          (should (equal pressed '(go)))
          (should (= (point) 13)))))))

(defvar neomoon-region-shape)
(ert-deftest neomoon-click-a-slow-click-only-moves-point ()
  (let* ((neomoon-click--down nil) (neomoon-region-shape 'wide) (neomoon-click-max-time 0.3)
         (after (lambda (command ms)
                  (cl-flet ((ev (type at) `(,type (,(selected-window) 1 (0 . 0) ,at nil 1 nil nil nil nil))))
                    (let ((last-command-event (ev 'down-mouse-1 1000)) (this-command 'mouse-drag-region))
                      (neomoon-click-keep)
                      (should (eq this-command 'mouse-drag-region)))
                    (let ((last-command-event (ev 'mouse-1 (+ 1000 ms))) (this-command command))
                      (neomoon-click-keep)
                      this-command)))))
    (should (memq #'neomoon-click-keep (default-value 'pre-command-hook)))
    (dolist (c '(neomoon-widget-press neomoon-md-open-link))
      (should (eq (funcall after c 120) c))
      (should (eq (funcall after c 500) 'mouse-set-point)))
    (should (eq (funcall after 'neomoon-confirm-up 700) 'neomoon-confirm-up))   ; a hold button
    (let ((neomoon-click-max-time nil)) (should (eq (funcall after 'neomoon-widget-press 5000) 'neomoon-widget-press)))
    (let ((neomoon-region-shape 'narrow)) (should (eq (funcall after 'neomoon-widget-press 500) 'neomoon-widget-press)))
    ;; a key presses
    (let ((last-command-event ?\r) (this-command 'neomoon-widget-press))
      (neomoon-click-keep) (should (eq this-command 'neomoon-widget-press)))))

(ert-deftest neomoon-widget-confirm-arms-on-the-first-press ()
  (with-temp-buffer
    (let (n)
      (insert (neomoon-widget-button "Drop" 'danger (lambda () (push 1 n)) :confirm t))
      (goto-char 2)
      (neomoon-widget-press)
      (should-not n)
      (neomoon-widget-press)
      (should (equal n '(1)))
      (neomoon-widget-press)                     ; armed again, not acted
      (should (equal n '(1))))))

(ert-deftest neomoon-widget-values-are-state-and-an-answer-is-an-op ()
  (let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil) said)
    (should (eq (neomoon-widget-value "u1" "vol" 'none) 'none))
    (neomoon-widget-set "u1" "vol" 0.4)
    (neomoon-widget-set "u1" "vol" 0.6)
    (neomoon-widget-set "u2" "vol" 1)
    (should (= (neomoon-widget-value "u1" "vol") 0.6))
    (should (= (length (neomoon-get "ui/widgets")) 2))
    (cl-letf (((symbol-function 'neomoon-op-say) (lambda (role text &optional _) (push (list role text) said) "id")))
      (should (equal (neomoon-widget-answer "r" "[clicked yes on u1]") "id")))
    (should (equal said '(("r" "[clicked yes on u1]"))))))

(defmacro neomoon-widget-test--with (&rest body)
  "Run BODY on a fresh replica; `sent' collects what the link would transmit."
  (declare (indent 0))
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (neomoon-op--resumed (make-hash-table :test #'equal)) (neomoon-widget--answered (make-hash-table :test #'equal)) (neomoon-widget-context '("r" . "m1")) sent)
     (cl-letf (((symbol-function 'neomoon-op--transmit) (lambda (rec) (push (alist-get 'text rec) sent))))
       ,@body)))

(defun neomoon-widget-test--ack (ok &optional err)
  "The owner answers the newest op: accepted when OK, else refused for ERR."
  (neomoon-op--done (alist-get 'id (car (last (neomoon-op-list)))) ok err)
  (neomoon-state-flush))

(ert-deftest neomoon-widget-a-click-sends-once-and-an-answered-group-is-inert ()
  (neomoon-widget-test--with
    (with-temp-buffer
      (insert (neomoon-transcript--click "Yes" "yes" '("yes" "no")))
      (goto-char 2)
      (neomoon-widget-press)
      (neomoon-widget-press)                   ; pending in ui/ops: no second op
      (should (equal sent '("[clicked yes on m1] neomoon:click/yes?state=done"))))
    (neomoon-state-load "session/r" '((blocks ((type . "user") (text . "[clicked no on m1]")))))
    (should-not (get-text-property 1 'neomoon-widget (neomoon-transcript--click "Yes" "yes" '("yes" "no"))))
    (should (string-match-p "✓ No" (neomoon-transcript--click "No" "no" '("yes" "no"))))
    (let ((neomoon-widget-context nil))
      (should-not (get-text-property 1 'neomoon-widget (neomoon-transcript--click "Yes" "yes"))))))

(ert-deftest neomoon-widget-a-pending-click-is-dim-and-inert-and-stays-so-once-settled ()
  (neomoon-widget-test--with
    (let ((before (neomoon-transcript--click "Yes" "yes")))
      (should (get-text-property 1 'neomoon-widget before))
      (with-temp-buffer (insert before) (goto-char 2) (neomoon-widget-press))
      (let ((b (neomoon-transcript--click "Yes" "yes")))
        (should (string-match-p "… Yes" b))
        (should-not (get-text-property 1 'neomoon-widget b)))
      (neomoon-widget-test--ack t)             ; settled: still inert, the answer's block may be a turn away
      (should-not (get-text-property 1 'neomoon-widget (neomoon-transcript--click "Yes" "yes"))))))

(ert-deftest neomoon-widget-a-refused-click-is-the-button-as-it-was-and-says-why ()
  (neomoon-widget-test--with
    (let ((before (neomoon-transcript--click "Yes" "yes")))
      (with-temp-buffer (insert before) (goto-char 2) (neomoon-widget-press))
      (neomoon-widget-test--ack nil "owner said no")
      (let ((b (neomoon-transcript--click "Yes" "yes")))
        (should (string-prefix-p (substring-no-properties before) (substring-no-properties b)))
        (should (get-text-property 1 'neomoon-widget b))         ; pressable again
        (should (string-match-p "✗ owner said no" b))
        (should-not (string-match-p "…" b)))
      ;; pressed again, the refusal goes and the op is pending
      (with-temp-buffer (insert (neomoon-transcript--click "Yes" "yes")) (goto-char 2) (neomoon-widget-press))
      (should (= (length (neomoon-op-list)) 1))
      (should (string-match-p "… Yes" (neomoon-transcript--click "Yes" "yes"))))))

(ert-deftest neomoon-widget-an-accepted-op-keeps-its-widget-value ()
  (neomoon-widget-test--with
    (neomoon-op-send "r" '((op . "say") (text . "x") (widget "u1" "vol" 0.4)))
    (should-not (neomoon-widget-value "u1" "vol"))
    (neomoon-widget-test--ack t)
    (should (= (neomoon-widget-value "u1" "vol") 0.4))))


;;;; Countdown

(ert-deftest neomoon-countdown-draws-and-ticks-in-place ()
  "A countdown fence shows `Label · m:ss', counts down in its buffer and ends at `now'."
  (let* ((now 1000.0) (neomoon-countdown-time-function (lambda () now)))
    (cl-letf (((symbol-function 'neomoon-defer) #'ignore))
      (let ((s (neomoon-transcript-inline-fence "widgetry" "(countdown t1 \"Cache\" :until 1582)")))
        (should (equal (substring-no-properties s) "Cache · 9:42"))
        (with-temp-buffer
          (insert "x " s " y")
          (cl-letf (((symbol-function 'window-list) (lambda (&rest _) (list 'w)))
                    ((symbol-function 'window-buffer) (lambda (_) (current-buffer))))
            (setq now 1100.0)
            (neomoon-countdown--tick)
            (should (equal (buffer-substring-no-properties 1 (point-max)) "x Cache · 8:02 y"))
            (setq now 1600.0)
            (neomoon-countdown--tick)
            (should (equal (buffer-substring-no-properties 1 (point-max)) "x Cache · now y"))))))))

(ert-deftest neomoon-countdown-needs-until ()
  "A countdown without a time is shown as source with the reason."
  (should (string-match-p "not drawn" (neomoon-transcript-inline-fence "widgetry" "(countdown t1 \"Cache\")"))))

(provide 'neomoon-view-test)
(ert-deftest neomoon-widget-a-button-does-not-wrap-inside ()
  "Its first space stayed on the line before, its text began the next (12-26)."
  (let ((neomoon-widget-space ?\u00a0))
    (should (equal (substring-no-properties (neomoon-widget-button "Edit it" 'secondary #'ignore)) "\u00a0Edit\u00a0it\u00a0"))
    ;; one as wide as a phone has to
    (should (string-search " " (neomoon-widget-button (make-string 50 ?a) 'secondary #'ignore))))
  (with-temp-buffer (neomoon-view-mode) (should-not nobreak-char-display)))

;;; neomoon-view-test.el ends here

(ert-deftest neomoon-widget-a-click-taken-stays-inert-until-the-session-shows-it ()
  (neomoon-widget-test--with
    (cl-flet ((yes () (neomoon-transcript--click "Yes" "yes" '("yes" "no")))
              (no () (neomoon-transcript--click "No" "no" '("yes" "no")))
              (live (s) (get-text-property 1 'neomoon-widget s)))
      (with-temp-buffer (insert (yes)) (goto-char 2) (neomoon-widget-press))
      (neomoon-widget-test--ack t)
      (puthash "click m1/yes" (- (float-time) 5) neomoon-widget--answered)   ; past the 2 s guard
      (should-not (live (yes)))
      (should (string-match-p "… Yes" (yes)))
      (should-not (live (no)))
      (neomoon-state-load "session/r" '((blocks ((type . "user") (text . "[clicked yes on m1]")))))
      (should (string-match-p "✓ Yes" (yes)))
      ;; an answer that never shows gives the button back
      (neomoon-state-load "session/r" '((blocks ((type . "text") (text . "x")))))
      (puthash "click m1/yes" (- (float-time) 601) neomoon-widget--answered)
      (should (live (yes))))))

(ert-deftest neomoon-widget-a-refused-click-can-be-pressed-again ()
  (neomoon-widget-test--with
    (with-temp-buffer (insert (neomoon-transcript--click "Yes" "yes")) (goto-char 2) (neomoon-widget-press))
    (neomoon-widget-test--ack nil "no")
    (should (get-text-property 1 'neomoon-widget (neomoon-transcript--click "Yes" "yes")))))

(ert-deftest neomoon-widget-answer-guards-a-place-answered-twice-within-two-seconds ()
  (let (said (neomoon-widget--answered (make-hash-table :test #'equal)))
    (cl-letf (((symbol-function 'neomoon-op-say) (lambda (role text &optional _) (push (list role text) said) "id")))
      (neomoon-widget-answer "r" "[clicked a on u]" "click u/a")
      (should-not (neomoon-widget-answer "r" "[clicked a on u]" "click u/a"))
      (should (neomoon-widget-answer "r" "[clicked b on u]" "click u/b"))
      (puthash "click u/a" (- (float-time) 3) neomoon-widget--answered)
      (should (neomoon-widget-answer "r" "[clicked a on u]" "click u/a")))
    (should (= (length said) 3))))
