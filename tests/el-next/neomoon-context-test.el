;;; neomoon-context-test.el --- the meter in the header, what is in the context, what is only a summary -*- lexical-binding: t -*-

(require 'ert)
(require 'cl-lib)
(require 'neomoon)
(require 'neomoon-context)

(defun neomoon-context-test--block (id type &rest props)
  "A block ID of TYPE in the turn t1 with PROPS, an alist's cells."
  `((id . ,id) (turn . "t1") (type . ,type) (state . "closed") ,@props))

(defmacro neomoon-context-test--with (usage blocks &rest body)
  "Run BODY with the session t of USAGE and BLOCKS."
  (declare (indent 2))
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-region-shape 'wide))
     (neomoon-state-load "session/t" (list '(session . ((v . 1) (state . "idle"))) '(turns . (((id . "t1") (started . 1))))
                                              (cons 'usage ,usage) (cons 'blocks ,blocks)))
     ,@body))

(defun neomoon-context-test--header ()
  "The header's right end as a header line shows it: there a lone % is a code, %% a %.
`format-mode-line' gives nothing in batch."
  (let ((text (substring-no-properties (or (neomoon-context-header "t") ""))))
    (should-not (string-search "%" (string-replace "%%" "" text)))
    (string-replace "%%" "%" text)))

(ert-deftest neomoon-context-the-header-says-how-full-it-is ()
  (neomoon-context-test--with '((context_tokens . 312000)) nil
    (should (string-suffix-p " 31% · 312k" (neomoon-context-test--header)))
    (let ((neomoon-region-shape 'narrow)) (should (equal (neomoon-context-test--header) " 31%"))))
  ;; near the compaction, which is well before the window is full
  (neomoon-context-test--with '((context_tokens . 380000) (context_window . 1000000)) nil
    (should (string-match-p "compacts soon.* 38% · 380k" (neomoon-context-test--header))))
  (neomoon-context-test--with '((context_tokens . 100000) (context_window . 200000)) nil
    (should-not (string-match-p "compacts soon" (neomoon-context-test--header))))
  (neomoon-context-test--with '((context_tokens . 0)) nil
    (should (equal (neomoon-context-test--header) "")))
  (neomoon-context-test--with '((context_tokens . 0) (compacted . 60.0)) nil
    (should (equal (neomoon-context-test--header) (format-time-string " compacted %H:%M" 60)))))

(defconst neomoon-context-test--blocks
  (list (neomoon-context-test--block "u0" "user" `(text . ,(make-string 7000 ?o)))
        (neomoon-context-test--block "n1" "note" '(text . "Context compacted"))
        (neomoon-context-test--block "u2" "user" `(text . ,(make-string 350 ?u)))
        (neomoon-context-test--block "c3" "tool_use" '(tool . "Bash") '(use_id . "x") '(input . ((command . "ls"))))
        (neomoon-context-test--block "r:x" "tool_result" '(tool_use . "x") '(text . "end") '(truncated . t) '(size . 35000))
        (neomoon-context-test--block "m4" "text" `(text . ,(make-string 700 ?a)))))

(ert-deftest neomoon-context-the-parts-are-those-since-the-compaction ()
  (neomoon-context-test--with '((context_tokens . 50000)) neomoon-context-test--blocks
    (let ((parts (neomoon-context-parts "t")))
      (should (equal (mapcar (lambda (p) (plist-get (plist-get p :hit) :key)) parts) '("m4" "c3" "u2")))
      ;; the whole result counts, not the end that is held, and the call says what it was
      (should (<= 10000 (plist-get (nth 1 parts) :size) 10002))
      (should (equal (plist-get (nth 1 parts) :text) "ls"))
      (should (equal (plist-get (nth 1 parts) :who) (neomoon-transcript-tools-label "Bash")))))
  ;; never more than the whole
  (neomoon-context-test--with '((context_tokens . 5000)) neomoon-context-test--blocks
    (should (= (apply #'+ (mapcar (lambda (p) (plist-get p :size)) (neomoon-context-parts "t"))) 5000))))

(ert-deftest neomoon-context-the-view-lists-the-largest-first ()
  (neomoon-context-test--with '((context_tokens . 50000)) neomoon-context-test--blocks
    (let ((nodes (neomoon-context--nodes "t")))
      (should (equal (mapcar #'car (seq-drop nodes (- (length nodes) 4))) '("largest" "c3" "m4" "u2")))
      (should (equal (car (nth 1 nodes)) "kind:Instructions, tools, summary"))
      (dolist (n nodes) (should (stringp (neomoon-context--draw (cdr n) "t"))))))
  (neomoon-context-test--with nil nil (should (equal (neomoon-context--nodes "t") '(("none" none))))))

(ert-deftest neomoon-context-what-is-above-the-compaction-is-dim ()
  (neomoon-context-test--with '((context_tokens . 50000)) neomoon-context-test--blocks
    (let ((buf (neomoon-view-open 'transcript "t")))
      (unwind-protect
          (with-current-buffer buf
            (neomoon-context--dim-all)
            (let ((faces (lambda (key) (mapcar (lambda (o) (overlay-get o 'face)) (overlays-at (neomoon-view-pos key))))))
              (should (string-match-p "compacted: " (buffer-string)))
              (should (funcall faces "u0"))
              (should-not (funcall faces "u2")))
            ;; a session begun anew has nothing dim
            (neomoon-state-apply "session/t" 'set '("blocks") (last neomoon-context-test--blocks))
            (neomoon-view-render)
            (neomoon-context--dim-all)
            (should-not (overlays-in (point-min) (point-max))))
        (kill-buffer buf)))))

(ert-deftest neomoon-context-dims-after-the-views-drew ()
  (let ((neomoon-state-flush-hook '(neomoon-context--dim-all neomoon-view-flush)))   ; as a reload finds it
    (neomoon-context--start)
    (should (equal neomoon-state-flush-hook '(neomoon-view-flush neomoon-context--dim-all)))))

(provide 'neomoon-context-test)
;;; neomoon-context-test.el ends here
