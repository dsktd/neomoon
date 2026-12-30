;;; neomoon-link-earlier-test.el --- an old turn is held below the blocks, or dropped -*- lexical-binding: t -*-

;; `neomoon-shim-earlier' asks the owner for a turn below the held blocks; the
;; reply is prepended only to a replica that is live at the epoch it was asked
;; at, when its indices end exactly at `:base'.  Anything else is dropped.

(require 'ert)
(require 'cl-lib)
(require 'neomoon)
(require 'neomoon-link)
(require 'neomoon-transcript)

(defun neomoon-earlier-test--block (i) `((id . ,(format "b%d" i)) (turn . ,(format "t%d" (/ i 2))) (type . "text")))

(defun neomoon-earlier-test--snapshot (epoch base n)
  "A snapshot line of EPOCH holding N blocks from the index BASE."
  (json-serialize
   `((type . "snapshot") (v . 1) (epoch . ,epoch) (seq . 5) (blocks_base . ,base)
     (state . ((session . ((v . 1)))
               (turns . ,(vconcat (mapcar (lambda (i) `((id . ,(format "t%d" i)))) '(0 1 2))))
               (blocks . ,(vconcat (mapcar #'neomoon-earlier-test--block (number-sequence base (+ base n -1))))))))))

(defun neomoon-earlier-test--reply (id from to)
  "The `turn' line for ID with the blocks FROM to TO."
  (json-serialize
   `((type . "turn") (id . ,id) (turn . ((id . ,id)))
     (blocks . ,(vconcat (mapcar (lambda (i) `((i . ,i) (block . ,(neomoon-earlier-test--block i)))) (number-sequence from to)))))))

(defmacro neomoon-earlier-test--with (&rest body)
  "Run BODY with CONN live on the blocks 2 and 3 of epoch e1, WRITES and GOT bound."
  (declare (indent 0))
  `(let* ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
          (neomoon-shim--conns (make-hash-table :test #'equal)) (neomoon-shim--asked (make-hash-table :test #'eq))
          (writes nil) (got 'none)
          (pending nil)
          (neomoon-transport 'fake)
          (neomoon-transport--fetches `((fake . ,(lambda (_role what id cb) (push (list what id) writes) (setq pending cb)))))
          (conn (neomoon-shim--conn-make :role "t" :closer t)))
     (puthash "t" conn neomoon-shim--conns)
     (neomoon-shim-line conn (neomoon-earlier-test--snapshot "e1" 2 2))
     (cl-flet ((answer (line) (funcall pending line))
               (ask () (neomoon-shim-earlier "t" "t0" (lambda (n) (setq got n))))
               (ids () (mapcar (lambda (b) (alist-get 'id b)) (neomoon-get "session/t" 'blocks))))
       ,@body)))

(ert-deftest neomoon-earlier-contiguous-reply-of-the-same-epoch-is-prepended ()
  (neomoon-earlier-test--with
    (ask)
    (should (equal (car writes) '("turn" "t0")))
    (answer (neomoon-earlier-test--reply "t0" 0 1))
    (should (equal got 2))
    (should (equal (ids) '("b0" "b1" "b2" "b3")))
    (should (= (plist-get (neomoon-state-meta "session/t") :base) 0))
    (should (plist-get (neomoon-state-meta "session/t") :seq))))

(ert-deftest neomoon-earlier-a-reply-that-does-not-end-at-the-base-is-dropped ()
  (neomoon-earlier-test--with
    (ask)
    (answer (neomoon-earlier-test--reply "t0" 0 0))   ; a gap: ends at 0, the base is 2
    (should-not got)
    (should (equal (ids) '("b2" "b3")))
    (should (= (plist-get (neomoon-state-meta "session/t") :base) 2))))

(ert-deftest neomoon-earlier-an-empty-reply-or-none-is-dropped ()
  (neomoon-earlier-test--with
    (ask)
    (answer (json-serialize '((type . "turn") (id . "t0") (turn . ((id . "t0"))) (blocks . []))))
    (should-not got)
    (setq got 'none)
    (ask)
    (answer nil)       ; the wait ran out
    (should-not got)
    (should (equal (ids) '("b2" "b3")))))

(ert-deftest neomoon-earlier-a-reply-for-another-turn-waits-for-its-own ()
  (neomoon-earlier-test--with
    (ask)
    (answer (neomoon-earlier-test--reply "t9" 0 1))
    (should (eq got 'none))
    (answer (neomoon-earlier-test--reply "t0" 0 1))
    (should (equal got 2))))

(ert-deftest neomoon-earlier-a-reply-after-another-epoch-is-dropped ()
  (neomoon-earlier-test--with
    (ask)
    (neomoon-shim-line conn (neomoon-earlier-test--snapshot "e2" 2 2))
    (answer (neomoon-earlier-test--reply "t0" 0 1))
    (should-not got)
    (should (equal (ids) '("b2" "b3")))
    (should (= (plist-get (neomoon-state-meta "session/t") :base) 2))))

(ert-deftest neomoon-earlier-a-waiting-replica-takes-nothing-and-asks-nothing ()
  (neomoon-earlier-test--with
    (ask)
    (neomoon-state-set-meta "session/t" '(:epoch "e1" :base 2))     ; waiting: no :seq
    (answer (neomoon-earlier-test--reply "t0" 0 1))
    (should-not got)
    (should (equal (ids) '("b2" "b3")))
    (setq got 'none writes nil)
    (ask)
    (should-not got)
    (should-not writes)))

(defun neomoon-earlier-test--want (n)
  "Have the session want N blocks."
  (neomoon-state-set-meta "session/t" (plist-put (copy-sequence (neomoon-state-meta "session/t")) :want n)))

(ert-deftest neomoon-earlier-a-refill-goes-on-when-its-link-is-back ()
  "The other host's containers restarted in the middle of it: that was reported
as a fault, and the older turns stayed away (12-30)."
  (neomoon-earlier-test--with
    (let* ((said nil) (jobs nil) (neomoon-report-functions (list (lambda (_k _s message &rest _) (push message said)))))
      (cl-letf (((symbol-function 'neomoon-defer) (lambda (fn _s name) (push (cons name fn) jobs))))
        (cl-flet ((run () (funcall (cdr (assoc '(neomoon-shim-refill "session/t") (prog1 jobs (setq jobs nil)))))))
          (neomoon-earlier-test--want 4)
          (neomoon-shim--refill conn)
          (answer nil)                                   ; the socket closed
          (setf (neomoon-shim--conn-closer conn) nil)    ; and the link with it
          (setq writes nil)
          (run)
          (should-not (or said writes jobs))
          (setf (neomoon-shim--conn-closer conn) t)
          (neomoon-shim-line conn "{\"ok\":true}")
          (run)
          (should (equal (car writes) '("turn" "t0")))
          (answer (neomoon-earlier-test--reply "t0" 0 1))
          (should (equal (ids) '("b0" "b1" "b2" "b3")))
          (should-not said))))))

(ert-deftest neomoon-earlier-a-refill-that-fails-twice-on-a-live-link-is-a-fault ()
  (neomoon-earlier-test--with
    (let* ((said nil) (jobs nil) (neomoon-report-functions (list (lambda (_k _s message &rest _) (push message said)))))
      (cl-letf (((symbol-function 'neomoon-defer) (lambda (fn _s _name) (push fn jobs))))
        (neomoon-earlier-test--want 4)
        (neomoon-shim--refill conn)
        (answer nil)
        (should-not said)
        (funcall (pop jobs))
        (answer nil)
        (should (equal said '("session/t: refilled to 2 of 4 blocks")))
        (should-not jobs)))))

(ert-deftest neomoon-earlier-a-restart-in-the-middle-of-a-refill-keeps-its-target ()
  (neomoon-earlier-test--with
    (neomoon-earlier-test--want 4)
    (neomoon-shim-line conn (neomoon-earlier-test--snapshot "e2" 2 2))
    (should (= (plist-get (neomoon-state-meta "session/t") :want) 4))))

(ert-deftest neomoon-earlier-a-turn-the-journal-lost-ends-the-transcript ()
  "The owner lists it but its file was rotated away: no repair, and no more asking."
  (neomoon-earlier-test--with
    (let* ((said nil) (neomoon-report-functions (list (lambda (_k _s message &rest _) (push message said)))))
      (neomoon-earlier-test--want 99)
      (neomoon-shim--refill conn)
      (answer "{\"type\":\"turn\",\"id\":\"t0\",\"error\":\"no such turn\"}")
      (should-not said)
      (should-not (neomoon-shim-earlier-id "session/t"))
      (should (equal (ids) '("b2" "b3"))))))

(provide 'neomoon-link-earlier-test)
;;; neomoon-link-earlier-test.el ends here

(ert-deftest neomoon-earlier-the-full-snapshot-after-a-window-refills-again ()
  ;; a new epoch's windowed snapshot and the full one after it each refill to the epoch's most
  (neomoon-earlier-test--with
    (neomoon-shim-line conn (neomoon-earlier-test--snapshot "e1" 0 6))
    (let ((jobs nil))
      (cl-letf (((symbol-function 'neomoon-defer) (lambda (_fn _s name) (push name jobs))))
        (neomoon-shim-line conn (neomoon-earlier-test--snapshot "e2" 4 2))
        (should (equal (pop jobs) '(neomoon-shim-refill "session/t")))
        (neomoon-shim-line conn (neomoon-earlier-test--snapshot "e2" 2 4))
        (should (equal (plist-get (neomoon-state-meta "session/t") :want) 6))
        (should (member '(neomoon-shim-refill "session/t") jobs))))))

(defun neomoon-earlier-test--epoch-line (epoch turn-ids block-ids)
  "A snapshot of EPOCH listing TURN-IDS and holding the blocks BLOCK-IDS from 0."
  (json-serialize
   `((type . "snapshot") (v . 1) (epoch . ,epoch) (seq . 1) (blocks_base . 0)
     (state . ((session . ((v . 1)))
               (turns . ,(vconcat (mapcar (lambda (id) `((id . ,id))) turn-ids)))
               (blocks . ,(vconcat (mapcar #'neomoon-earlier-test--block block-ids))))))))

(ert-deftest neomoon-earlier-a-new-epoch-keeps-the-blocks-it-does-not-list ()
  ;; b2 and b3 are of t1; the new epoch lists only t0, so they stay, below a divider
  (neomoon-earlier-test--with
    (neomoon-shim-line conn (neomoon-earlier-test--epoch-line "e2" '("t0") '(0 1)))
    (should (equal (ids) '("b0" "b1")))
    (should (equal (mapcar (lambda (b) (alist-get 'id b)) (neomoon-get "session/t" 'older))
                   '("b2" "b3")))
    ;; the full snapshot of the same epoch after a window carries them on
    (neomoon-shim-line conn (neomoon-earlier-test--epoch-line "e2" '("t0") '(0 1 4)))
    (should (= (length (neomoon-get "session/t" 'older)) 2))
    ;; a third epoch: the second's blocks join them after a divider of its own
    (neomoon-shim-line conn (neomoon-earlier-test--epoch-line "e3" '("t9") '(8)))
    (should (equal (mapcar (lambda (b) (alist-get 'id b)) (neomoon-get "session/t" 'older))
                   '("b2" "b3" "divider:e2" "b0" "b1" "b4")))))

(ert-deftest neomoon-earlier-a-new-epoch-drops-the-blocks-it-lists-again ()
  ;; t1's blocks come back by the refill: held twice they would show twice
  (neomoon-earlier-test--with
    (neomoon-shim-line conn (neomoon-earlier-test--epoch-line "e2" '("t0" "t1") '(0 1)))
    (should-not (neomoon-get "session/t" 'older))))

(ert-deftest neomoon-earlier-the-transcript-draws-older-blocks-above-a-divider ()
  (neomoon-earlier-test--with
    (neomoon-shim-line conn (neomoon-earlier-test--epoch-line "e2" '("t0") '(0 1)))
    (should (equal (mapcar (lambda (b) (alist-get 'id b)) (neomoon-transcript--held "session/t"))
                   '("b2" "b3" "divider:now" "b0" "b1")))))

(ert-deftest neomoon-earlier-the-refill-takes-a-turn-out-of-older ()
  ;; e2 keeps b2 and b3 (t1) under older; the refill then holds t1 below the blocks: once, no divider
  (neomoon-earlier-test--with
    (neomoon-shim-line conn (neomoon-earlier-test--epoch-line "e2" '("t0") '(4)))
    (should (equal (mapcar (lambda (b) (alist-get 'id b)) (neomoon-get "session/t" 'older)) '("b2" "b3")))
    (neomoon-state-set-meta "session/t" (plist-put (copy-sequence (neomoon-state-meta "session/t")) :base 2))
    (neomoon-shim-earlier "t" "t1" (lambda (n) (setq got n)))
    (answer (json-serialize
             `((type . "turn") (id . "t1") (turn . ((id . "t1")))
               (blocks . ,(vconcat (mapcar (lambda (i) `((i . ,(- i 2)) (block . ,(neomoon-earlier-test--block i)))) '(2 3)))))))
    (should (equal got 2))
    (should-not (neomoon-get "session/t" 'older))
    (should (equal (mapcar (lambda (b) (alist-get 'id b)) (neomoon-transcript--held "session/t"))
                   '("b2" "b3" "b4")))))

(ert-deftest neomoon-earlier-the-refill-takes-its-blocks-out-of-older-not-a-turn-of-its-number ()
  "Numbered anew, the turn t0 that comes is t7 under `older', whose t0 is another:
that one was lost, and t7 stood in the transcript twice (183)."
  (neomoon-earlier-test--with
    (neomoon-state-apply "session/t" 'set '("older")
                         '(((id . "a") (turn . "t0") (type . "text")) ((id . "b0") (turn . "t7") (type . "text"))
                           ((id . "b1") (turn . "t7") (type . "text"))))
    (ask)
    (answer (neomoon-earlier-test--reply "t0" 0 1))
    (should (equal (mapcar (lambda (b) (alist-get 'id b)) (neomoon-transcript--held "session/t"))
                   '("a" "divider:now" "b0" "b1" "b2" "b3")))))

(ert-deftest neomoon-earlier-a-shorter-journal-numbers-its-turns-anew-and-holds-no-reply-twice ()
  "The owner's journal lost its oldest file: after its restart the same turns have
lower ids.  By id t2 looked gone and stayed under `older' too, so the replies
after it, all read, came as unread again (task 20)."
  (neomoon-earlier-test--with
    (cl-flet ((snap (epoch turns blocks)
                (neomoon-shim-line conn (json-serialize
                                         `((type . "snapshot") (v . 1) (epoch . ,epoch) (seq . 1) (blocks_base . 0)
                                           (state . ((session . ((v . 1)))
                                                     (turns . ,(vconcat (mapcar (lambda (x) `((id . ,(car x)) (started . ,(cdr x)))) turns)))
                                                     (blocks . ,(vconcat (mapcar (lambda (x) `((id . ,(car x)) (turn . ,(cdr x)) (type . "text"))) blocks)))))))))
              (held () (mapcar (lambda (b) (alist-get 'id b)) (neomoon-transcript--held "session/t"))))
      (snap "e2" '(("t0" . 10.5) ("t1" . 20.5) ("t2" . 30.5)) '(("m0" . "t0") ("m1" . "t1") ("m2" . "t2")))
      (neomoon-state-load "ui/read" '(("t" . "m2")))
      (snap "e3" '(("t0" . 20.5) ("t1" . 30.5)) '(("m1" . "t0") ("m2" . "t1")))
      (should (equal (seq-filter (lambda (id) (string-prefix-p "m" id)) (held)) '("m0" "m1" "m2")))
      (should (= (neomoon-transcript-catchup-count "t") 0)))))
