;;; neomoon-link-ops-test.el --- the ops of the link follow dev/spec/Shim/Ops.lean -*- lexical-binding: t -*-

;; Replays every trace of tests/contract/shim-ops-traces.json (written by the
;; model, dev/spec/Shim/OpsVectors.lean) through the real functions, step by step:
;; `neomoon-op-send', the ack handler, `neomoon-op-restore' and the resume
;; when the link is live again.  A stand-in owner dedupes by id.  Then the
;; lifecycle the traces do not name: a retry or an absent document, and the
;; kinds of `neomoon-op-unreplayed'.

(require 'ert)
(require 'cl-lib)
(require 'neomoon)
(require 'neomoon-link)

(defconst neomoon-ops-test--file
  (expand-file-name "../contract/shim-ops-traces.json"
                    (file-name-directory (or load-file-name buffer-file-name))))

(defconst neomoon-ops-test--snapshot
  "{\"type\":\"snapshot\",\"v\":1,\"epoch\":\"e1\",\"seq\":1,\"blocks_base\":0,\"state\":{\"session\":{\"v\":1},\"blocks\":[]}}")

(defvar neomoon-ops-test--sent nil "The op lines the client wrote, newest first.")

(defmacro neomoon-ops-test--with (conn &rest body)
  "Run BODY with a fresh replica and CONN, a link to role t that writes to
`neomoon-ops-test--sent' and is live."
  (declare (indent 1))
  `(let* ((neomoon-state--docs (make-hash-table :test #'equal))
          (neomoon-state--dirty nil) (neomoon-state--subs nil)
          (neomoon-shim--conns (make-hash-table :test #'equal))
          (neomoon-op--inflight (make-hash-table :test #'equal))
          (neomoon-op--resumed (make-hash-table :test #'equal))
          (neomoon-shim-say-via-bus nil)
          (neomoon-root (make-temp-file "nmops" t))
          (neomoon-ops-test--sent nil)
          (,conn (neomoon-shim--conn-make
                  :role "t" :closer #'ignore
                  :transport (cons (lambda (_c) #'ignore)
                                   (lambda (_c a)
                                     (unless (equal (alist-get 'op a) "hello")
                                       (push a neomoon-ops-test--sent)))))))
     (unwind-protect
         (progn (puthash "t" ,conn neomoon-shim--conns)
                (neomoon-op-restore)
                (neomoon-ops-test--live ,conn)
                (setq neomoon-ops-test--sent nil)
                ,@body)
       (neomoon-sched-cancel (list 'neomoon-shim "t"))
       (maphash (lambda (k _) (when (eq (car-safe k) 'neomoon-op) (neomoon-sched-cancel k))) neomoon-sched--pending)
       (delete-directory neomoon-root t))))

(defun neomoon-ops-test--live (conn)
  "The link of CONN is syncing, then live with a snapshot."
  (neomoon-shim--note conn 'syncing)
  (neomoon-state-flush)
  (neomoon-shim-line conn neomoon-ops-test--snapshot)
  (neomoon-state-flush))

(defun neomoon-ops-test--reopen (conn)
  "Open CONN as a transport does, and the owner sends its snapshot."
  (neomoon-shim--open conn)
  (neomoon-shim-line conn neomoon-ops-test--snapshot)
  (neomoon-state-flush))

(defun neomoon-ops-test--take ()
  "The op lines written since the last call, oldest first."
  (nreverse (prog1 neomoon-ops-test--sent (setq neomoon-ops-test--sent nil))))

(defun neomoon-ops-test--state (id)
  "The status of op ID in ui/ops: pending, refused, or settled (gone or queued)."
  (let ((rec (seq-find (lambda (r) (equal (alist-get 'id r) id)) (neomoon-op-list))))
    (cond ((or (null rec) (eq (alist-get 'state rec) 'queued)) "settled")
          ((eq (alist-get 'state rec) 'failed) "refused")
          (t "pending"))))

(defun neomoon-ops-test--ack (conn id ok)
  "The owner's ack of ID reaches CONN."
  (neomoon-shim-line conn (json-serialize `((type . "ack") (id . ,id) (ok . ,(if ok t :false))
                                            ,@(unless ok '((error . "no")))))))

;;;; The traces

(ert-deftest neomoon-link-ops-replays-the-traces-of-the-model ()
  (let* ((file (with-temp-buffer (insert-file-contents neomoon-ops-test--file)
                                 (neomoon-state-decode (buffer-string))))
         (traces (alist-get 'traces file)) (n 0))
    (should (>= (length traces) 4))
    (dolist (trace traces)
      (neomoon-ops-test--with conn
        (let (ids up down answered applied)   ; ids: (TID . ID) in order made
          (cl-flet ((real (tid) (cdr (assq tid ids)))
                    (tid (id) (car (rassoc id ids))))
            (dolist (step (alist-get 'steps trace))
              (let ((how (alist-get 'do step)) took)
                (cl-incf n)
                (pcase how
                  ("act" (let ((tid (alist-get 'id step)))
                           (unless (assq tid ids)
                             (setq ids (append ids (list (cons tid (neomoon-op-send "t" `((op . "say") (text . ,(format "t%d" tid)))))))))))
                  ("deliver"
                   (let* ((k (alist-get 'line step)) (tid (nth k up)))
                     (setq up (append (seq-take up k) (nthcdr (1+ k) up)))
                     (let ((seen (assq tid answered)))
                       (unless seen
                         (setq seen (cons tid (eq (alist-get 'ok step) t)) answered (append answered (list seen)))
                         (when (cdr seen) (setq applied (append applied (list tid)))))
                       (setq down (append down (list (cons tid (cdr seen))))))))
                  ("dup" (setq up (append up (list (nth (alist-get 'line step) up)))))
                  ("lose" (let ((k (alist-get 'line step)))
                            (setq up (append (seq-take up k) (nthcdr (1+ k) up)))))
                  ((or "ack" "dup ack")
                   (let* ((k (alist-get 'ack step)) (a (nth k down)))
                     (if (equal how "dup ack")
                         (setq down (append down (list a)))
                       (setq down (append (seq-take down k) (nthcdr (1+ k) down))
                             took a)
                       (neomoon-ops-test--ack conn (real (car a)) (cdr a)))))
                  ("reconnect"
                   (setq down nil)
                   (neomoon-shim--drop conn)
                   (setf (neomoon-shim--conn-closer conn) #'ignore)
                   (neomoon-ops-test--live conn))
                  ("restart"
                   (setq down nil)
                   (setf (neomoon-shim--conn-acks conn) nil)
                   (clrhash neomoon-op--inflight) (clrhash neomoon-op--resumed)
                   (setq neomoon-state--subs nil)
                   (neomoon-op-restore)))
                ;; what the client wrote this step is what the model sent
                (let ((sent (mapcar (lambda (a) (tid (alist-get 'id a))) (neomoon-ops-test--take))))
                  (ert-info ((format "%s: %s" (alist-get 'name trace) how))
                    (should (equal sent (alist-get 'sent step)))
                    (setq up (append up sent))
                    (should (equal up (alist-get 'up step)))
                    (should (equal (mapcar (lambda (p) (list (car p) (cdr p))) down)
                                   (mapcar (lambda (a) (list (alist-get 'id a) (eq (alist-get 'ok a) t)))
                                           (alist-get 'down step))))
                    (should (equal (and took (list (car took) (and (cdr took) t)))
                                   (let ((w (alist-get 'took step)))
                                     (and w (list (alist-get 'id w) (eq (alist-get 'ok w) t))))))
                    (should (equal (mapcar (lambda (p) (list (car p) (if (cdr p) t nil))) answered)
                                   (mapcar (lambda (a) (list (alist-get 'id a) (eq (alist-get 'ok a) t)))
                                           (alist-get 'answered (alist-get 'owner step)))))
                    (should (equal applied (alist-get 'applied (alist-get 'owner step))))
                    (let* ((want (alist-get 'client step))
                           (ops (mapcar (lambda (p) (list (car p) (neomoon-ops-test--state (cdr p)))) ids)))
                      (should (equal ops (mapcar (lambda (o) (list (alist-get 'id o) (alist-get 'status o)))
                                                 (alist-get 'ops want))))
                      (should (equal (seq-uniq (mapcar #'car (seq-remove (lambda (o) (equal (cadr o) "refused")) ops)))
                                     (alist-get 'view want)))
                      (should (equal (sort (delq nil (mapcar (lambda (p) (and (gethash (cdr p) neomoon-op--inflight) (car p))) ids)) #'<)
                                     (sort (copy-sequence (alist-get 'inflight want)) #'<))))))))))))
    (should (> n 20))))

;;;; The lifecycle the traces do not name

(ert-deftest neomoon-link-ops-a-restart-keeps-a-pending-op-and-replays-it-once ()
  (neomoon-ops-test--with conn
    (let ((id (neomoon-op-say "t" "keep me")))
      (should (equal (mapcar (lambda (a) (alist-get 'id a)) (neomoon-ops-test--take)) (list id)))
      ;; the editor stops with the op in flight: the records stay, nothing else
      (setf (neomoon-shim--conn-acks conn) nil)
      (clrhash neomoon-op--inflight) (clrhash neomoon-op--resumed)
      (setq neomoon-state--subs nil)
      (neomoon-op-restore)
      (should (eq (alist-get 'state (car (neomoon-op-list))) 'pending))
      (should-not (neomoon-ops-test--take))
      (neomoon-ops-test--live conn)
      (should (equal (mapcar (lambda (a) (alist-get 'id a)) (neomoon-ops-test--take)) (list id)))
      ;; live again with the op still in flight sends nothing more
      (neomoon-ops-test--live conn)
      (should-not (neomoon-ops-test--take)))))

(ert-deftest neomoon-link-ops-a-retry-or-an-absent-document-replays-once ()
  (dolist (how '(retry absent))
    (neomoon-ops-test--with conn
      (let ((id (neomoon-op-say "t" "in flight")))
        (neomoon-ops-test--take)
        (if (eq how 'retry) (neomoon-shim-retry "t") (neomoon-shim-absent conn "no owner"))
        (should (eq (alist-get 'state (car (neomoon-op-list))) 'pending))
        (when (eq how 'absent) (neomoon-shim--open conn))
        (neomoon-shim-line conn neomoon-ops-test--snapshot)
        (neomoon-state-flush)
        (should (equal (mapcar (lambda (a) (alist-get 'id a)) (neomoon-ops-test--take)) (list id)))
        (neomoon-ops-test--ack conn id t)
        (should (eq (alist-get 'state (car (neomoon-op-list))) 'queued))))))

;;;; A queued say

(defun neomoon-ops-test--user (text)
  "The session of role t gets a user block of TEXT."
  (neomoon-state-load "session/t" `((blocks ((type . "user") (text . ,text)))))
  (neomoon-state-flush))

(ert-deftest neomoon-link-ops-a-say-stays-queued-until-the-session-holds-it ()
  (neomoon-ops-test--with conn
    (let ((a (neomoon-op-say "t" "hello")) (b (neomoon-op-say "t" "hello")))
      (neomoon-ops-test--take)
      (neomoon-ops-test--ack conn a t)
      (neomoon-ops-test--ack conn b t)
      (should (equal (mapcar (lambda (r) (alist-get 'state r)) (neomoon-op-list)) '(queued queued)))
      ;; it is not sent again when the link comes back
      (neomoon-ops-test--live conn)
      (should-not (neomoon-ops-test--take))
      ;; the first user block takes the first one only
      (neomoon-ops-test--user "other")
      (should (= 2 (length (neomoon-op-list))))
      (neomoon-ops-test--user "hello")
      (should (equal (mapcar (lambda (r) (alist-get 'id r)) (neomoon-op-list)) (list b)))
      ;; one the timer refused as expired (below) is still cleared by a late arrival,
      ;; as a reader of the old image may deliver it after the wait
      (neomoon-op--edit b (lambda (r) (neomoon-op--fail r "expired")))
      (neomoon-state-load "session/t" '((blocks ((type . "user") (text . "hello")) ((type . "user") (text . "hello")))))
      (neomoon-state-flush)
      (should-not (neomoon-op-list)))))

(ert-deftest neomoon-link-ops-a-queued-say-expires-after-the-wait ()
  (neomoon-ops-test--with conn
    (let ((id (neomoon-op-say "t" "late")))
      (neomoon-ops-test--ack conn id t)
      (should (eq (alist-get 'state (car (neomoon-op-list))) 'queued))
      ;; the wait counts from the record's time, so a restart keeps the deadline
      (neomoon-sched-cancel (list 'neomoon-op id))
      (neomoon-op--edit id (lambda (r) (neomoon-op--field r 'at (- (float-time) neomoon-op-queued-wait 1))))
      ;; a say does not expire unheard: it goes to the bus once and waits again
      (let (sent)
        (cl-letf (((symbol-function 'neomoon-shim--bus-say) (lambda (_role op) (push (alist-get 'text op) sent) nil)))
          (neomoon-op--expire (car (neomoon-op-list)))
          (sleep-for 0.05)
          (should (equal sent '("late")))
          (should (eq (alist-get 'state (car (neomoon-op-list))) 'queued))
          (neomoon-sched-cancel (list 'neomoon-op id))
          (neomoon-op--edit id (lambda (r) (neomoon-op--field r 'at (- (float-time) neomoon-op-queued-wait 1))))
          (neomoon-op--expire (car (neomoon-op-list)))
          (sleep-for 0.05)
          (should (equal sent '("late")))))
      (let ((rec (car (neomoon-op-list))))
        (should (eq (alist-get 'state rec) 'failed))
        (should (equal (alist-get 'error rec) "expired"))))))

(ert-deftest neomoon-link-ops-a-say-taken-before-its-ack-is-not-queued ()
  (neomoon-ops-test--with conn
    (let ((id (neomoon-op-say "t" "quick")))
      (neomoon-ops-test--user "quick")
      (neomoon-ops-test--ack conn id t)
      (should-not (neomoon-op-list)))))

(ert-deftest neomoon-link-ops-a-say-taken-by-channel-trimmed-is-not-queued ()
  (neomoon-ops-test--with conn
    (let ((id (neomoon-op-say "t" "quick \n")))
      (neomoon-ops-test--ack conn id t)
      (should (eq (alist-get 'state (car (neomoon-op-list))) 'queued))
      (neomoon-ops-test--user "quick")
      (should-not (neomoon-op-list)))))

(ert-deftest neomoon-link-ops-an-unreplayed-kind-is-refused-with-a-retry ()
  (dolist (kind neomoon-op-unreplayed)
    (neomoon-ops-test--with conn
      (let ((id (neomoon-op-send "t" `((op . ,kind)))))
        (neomoon-ops-test--take)
        (neomoon-shim--lost conn "gone")
        (let ((rec (car (neomoon-op-list))))
          (should (eq (alist-get 'state rec) 'failed))
          (should (equal (alist-get 'error rec) "link lost before the owner answered")))
        (neomoon-ops-test--reopen conn)
        (should-not (neomoon-ops-test--take)) ; not sent again
        (neomoon-op-retry id)
        (let ((lines (neomoon-ops-test--take)))
          (should (equal (mapcar (lambda (a) (alist-get 'op a)) lines) (list kind)))
          (should-not (equal (alist-get 'id (car lines)) id)))))))

(ert-deftest neomoon-link-ops-a-restart-refuses-an-unreplayed-kind-and-keeps-a-say ()
  (neomoon-ops-test--with _conn
    (neomoon-ui-set "ops" '(((id . "a") (role . "t") (op . "stop") (state . pending))
                            ((id . "b") (role . "t") (op . "deny") (state . pending))))
    (neomoon-op-restore)
    (should (equal (mapcar (lambda (r) (alist-get 'state r)) (neomoon-op-list)) '(failed pending)))))

(ert-deftest neomoon-link-ops-journal-a-say-and-its-ack-leave-lines ()
  (neomoon-ops-test--with conn
    (make-directory (neomoon-service-file "claude-neomacs") t)
    (let* ((id (neomoon-op-say "t" "secret words"))
           (file (neomoon-service-file "claude-neomacs/ops.jsonl")))
      (neomoon-op--done id t nil)
      (let ((lines (with-temp-buffer (insert-file-contents file) (split-string (buffer-string) "\n" t))))
        (should (equal (mapcar (lambda (l) (alist-get 'state (json-parse-string l :object-type 'alist :array-type 'list))) lines)
                       '("made" "sent" "acked-ok" "queued")))
        (should-not (string-match-p "secret" (apply #'concat lines)))))))

(provide 'neomoon-link-ops-test)
;;; neomoon-link-ops-test.el ends here
