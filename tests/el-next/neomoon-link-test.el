;;; neomoon-link-test.el --- the transports, the shim client against a stub socket and the ops with ids -*- lexical-binding: t -*-

(require 'ert)
(require 'neomoon)
(require 'neomoon-remote)
(require 'neomoon-talk)
(require 'neomoon)
(require 'cl-lib)
(require 'neomoon-link)
(require 'neomoon-test-stub)
(require 'neomoon-test-util)


;;;; Transports

;; The desktop and a remote client are one editor with a transport each
;; (neomoon-link.el): the capabilities they give, the app list that starts on
;; both, the reason an app gives where it cannot run, and the table of documents.

(defmacro neomoon-transport-test--with (&rest body)
  "Run BODY with a fresh replica and a temporary root, the transport put back after."
  (declare (indent 0))
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (neomoon-root (make-temp-file "nmtr" t)) (neomoon-transport neomoon-transport)
         (neomoon-apps nil) (neomoon-apps-disabled nil) (neomoon-roles '("r"))
         (neomoon-remote-link-request-function #'ignore)) ; the remote start asks the gateway for an update
     (unwind-protect (neomoon-test-apps-put-back ,@body) (delete-directory neomoon-root t))))

(defun neomoon-transport-test--start (transport)
  "Start the editor on TRANSPORT with every link stubbed; the links made, in order."
  (let (links)
    (cl-letf (((symbol-function 'neomoon-shim-connect)
               (lambda (role &optional _socket doc) (push (or doc role) links))))
      (neomoon-start transport)
      (neomoon-stop))
    (nreverse links)))

(ert-deftest neomoon-transport-capabilities ()
  (let ((neomoon-transport 'local))
    (should (neomoon-can 'files)) (should (neomoon-can 'cli)) (should-not (neomoon-can 'relay))
    (should-not (neomoon-transport-lacks '(files cli))))
  (let ((neomoon-transport 'remote))
    (should-not (neomoon-can 'files)) (should-not (neomoon-can 'cli)) (should (neomoon-can 'relay))
    (should (equal (neomoon-transport-lacks '(cli files)) "needs the owner's CLI"))
    (should (equal (neomoon-transport-lacks '(files)) "needs host files"))
    (should-not (neomoon-transport-lacks nil))))

(ert-deftest neomoon-transport-both-are-registered-and-an-unknown-one-is-refused ()
  (should (functionp (car (alist-get 'local neomoon-transport--impls))))
  (should (functionp (cdr (alist-get 'remote neomoon-transport--impls))))
  (let ((neomoon-transport 'local)) (should-error (neomoon-transport-use 'carrier-pigeon) :type 'user-error)))

(ert-deftest neomoon-start-leaves-a-mode-off-that-was-kept-off ()
  "The wisps' start is their mode: called after the kept nil was applied, it switched them on (inbox 38)."
  (dolist (kept '("((neomoon-presence-wisp-mode))" "nil"))
    (neomoon-transport-test--with
      (let ((neomoon-transport 'local) started)
        (neomoon-apps-load)   ; before the stubs, which else are put back to nothing
        (neomoon-file-write (neomoon-ui-file "settings") kept)
        (cl-letf (((symbol-function 'neomoon-presence-wisp-start) (lambda () (setq started t)))
                  ((symbol-function 'neomoon-presence-wisp-stop) #'ignore))
          (neomoon-transport-test--start 'local))
        (should (eq started (equal kept "nil")))))))

(ert-deftest neomoon-transport-the-same-app-list-starts-under-both ()
  "Every app of the index is started or named with its reason, on either transport."
  (neomoon-transport-test--with
    (let (listed)
      (let ((neomoon-transport 'local))
        (neomoon-transport-test--start 'local)
        (should (eq neomoon-transport 'local))
        (should-not neomoon-apps-unavailable)
        (setq listed (copy-sequence neomoon-apps-index))
        (should (> (length listed) 5))
        (dolist (app listed) (should (featurep app))))
      (let ((links (neomoon-transport-test--start 'remote)))
        (should (eq neomoon-transport 'remote))
        ;; the same index; nothing is lost between started and unavailable
        (should (equal neomoon-apps-index listed))
        (dolist (app listed)
          (should (or (featurep app) (assq app neomoon-apps-unavailable))))
        ;; and the relayed documents are followed through the transport
        (should (equal links (cons "r" (neomoon-source-relayed-docs))))))))

(ert-deftest neomoon-transport-the-table-of-documents ()
  (let ((neomoon-transport 'local) (neomoon-source--defs nil))
    (should (equal (neomoon-source-relayed-docs) '("tasks" "inbox" "queue" "tracker" "questions" "resolved" "role-colours"))))
  (let ((neomoon-transport 'remote))
    (should (equal (neomoon-source-relayed-docs) '("tasks" "inbox" "queue" "tracker" "questions" "doctor" "look" "resolved" "stage" "roles" "role-colours" "widget-repairs")))
    (should (neomoon-source-relayed-p "look"))
    (should-not (neomoon-source-relayed-p "usage")))
  ;; every document says what it is and who makes it
  (dolist (doc neomoon-source-docs)
    (should (stringp (plist-get (cdr doc) :what)))
    (should (stringp (plist-get (cdr doc) :from)))))

(ert-deftest neomoon-transport-the-first-snapshot-is-windowed-on-a-slow-link-only ()
  (let ((neomoon-transport 'local)) (should-not (neomoon-transport-window)))
  (let ((neomoon-transport 'remote)) (should (= (neomoon-transport-window) 3))))


;;;; Shim protocol

;; The stub is a Unix socket server in this Emacs.  It replays the session
;; daemon's golden states (tests/fixtures/session/*.state.json of its crate,
;; the fold of the streams) as a snapshot and deltas, and the replica must
;; equal an oracle at every cut point.  The oracle is a second, independent
;; apply on the wire form (hash tables and vectors), so the two
;; implementations check each other; the last cut is compared with the
;; daemon's own state file.

(defconst neomoon-shim-test--fixtures
  (car (file-expand-wildcards
        (expand-file-name "../../core/*/tests/fixtures/session/"
                          (file-name-directory (or load-file-name buffer-file-name)))))
  "The directory of the golden session states.")

;;; The oracle

(defun neomoon-shim-test--at (node k)
  (if (hash-table-p node) (gethash k node) (aref node (string-to-number k))))

(defun neomoon-shim-test--put (node k v)
  (if (hash-table-p node)
      (let ((c (copy-hash-table node))) (puthash k v c) c)
    (let ((c (copy-sequence node))) (aset c (string-to-number k) v) c)))

(defun neomoon-shim-test--edit (node segs op value)
  "NODE with the delta applied, on the wire form."
  (let ((k (car segs)))
    (cond ((cdr segs)
           (neomoon-shim-test--put node k (neomoon-shim-test--edit (neomoon-shim-test--at node k)
                                                         (cdr segs) op value)))
          ((equal op "set") (neomoon-shim-test--put node k value))
          ((equal op "add")
           (neomoon-shim-test--put node k (vconcat (neomoon-shim-test--at node k) (vector value))))
          ((equal op "append")
           (neomoon-shim-test--put node k (concat (neomoon-shim-test--at node k) value))))))

(defun neomoon-shim-test--canon (x)
  "X with the keys of every decoded object in order, to compare."
  (cond ((neomoon-state--obj-p x)
         (sort (mapcar (lambda (c) (cons (car c) (neomoon-shim-test--canon (cdr c)))) x)
               (lambda (a b) (string< (car a) (car b)))))
        ((consp x) (mapcar #'neomoon-shim-test--canon x))
        (t x)))

(defun neomoon-shim-test--decoded (wire)
  (neomoon-shim-test--canon (neomoon-state-decode (json-serialize wire))))

(defun neomoon-shim-test--deltas (final)
  "The deltas (OP PATH VALUE) that build the wire state FINAL from empty lists."
  (let (out (i 0))
    (cl-flet ((emit (op path v) (push (list op path v) out)))
      (seq-doseq (turn (gethash "turns" final)) (emit "add" "/turns" turn))
      (seq-doseq (b (gethash "blocks" final))
        (let ((open (copy-hash-table b)) (text (gethash "text" b)))
          (puthash "state" "open" open)
          (when (stringp text) (puthash "text" "" open))
          (emit "add" "/blocks" open)
          (when (and (stringp text) (not (string-empty-p text)))
            (let ((cut (/ (length text) 2)))
              (emit "append" (format "/blocks/%d/text" i) (substring text 0 cut))
              (emit "append" (format "/blocks/%d/text" i) (substring text cut))))
          (emit "set" (format "/blocks/%d/state" i) (gethash "state" b))
          (cl-incf i)))
      (dolist (list '("permissions" "todos" "agents"))
        (seq-doseq (x (gethash list final)) (emit "add" (concat "/" list) x)))
      (dolist (part '("usage" "stream" "session"))
        (emit "set" (concat "/" part) (gethash part final))))
    (nreverse out)))

(defun neomoon-shim-test--start-of (final)
  "FINAL with its lists emptied: the snapshot a replay starts from."
  (let ((s (copy-hash-table final)))
    (dolist (k '("turns" "blocks" "permissions" "todos" "agents")) (puthash k [] s))
    s))

(ert-deftest neomoon-shim-replica-equals-the-oracle-at-every-cut ()
  (dolist (name '("plain" "tools" "subagent" "permission" "interrupt"
                  "compaction" "restart"))
    (let* ((file (expand-file-name (concat name ".state.json") neomoon-shim-test--fixtures))
           (raw (with-temp-buffer (insert-file-contents file) (buffer-string)))
           (final (neomoon-stub-wire raw)))
      (neomoon-stub-with
        (let ((oracle (neomoon-shim-test--start-of final)) (seq 0)
              (epoch (gethash "epoch" (gethash "session" final))))
          (neomoon-shim-connect "r" sock)
          (neomoon-stub-wait (lambda () (and neomoon-stub-client neomoon-stub-got)))
          (neomoon-stub-say (neomoon-stub-snap oracle 0 epoch))
          (neomoon-stub-wait (lambda () (neomoon-get "session/r")))
          (should (equal (neomoon-shim-test--canon (neomoon-get "session/r"))
                         (neomoon-shim-test--decoded oracle)))
          (dolist (d (neomoon-shim-test--deltas final))
            (cl-incf seq)
            (setq oracle (neomoon-shim-test--edit oracle (cdr (split-string (nth 1 d) "/"))
                                             (nth 0 d) (nth 2 d)))
            (neomoon-stub-say (apply #'neomoon-stub-delta seq d))
            (neomoon-stub-wait (lambda () (= (neomoon-stub-seq) seq)))
            (should (equal (neomoon-shim-test--canon (neomoon-get "session/r"))
                           (neomoon-shim-test--decoded oracle))))
          (should (> seq 0))
          ;; the last cut is the daemon's own folded state
          (should (equal (neomoon-shim-test--canon (neomoon-get "session/r"))
                         (neomoon-shim-test--canon (neomoon-state-decode raw))))
          (should (= (alist-get 'resyncs (neomoon-get "ui/shim/r")) 0)))))))

(ert-deftest neomoon-shim-hello-names-our-version ()
  (neomoon-stub-with
    (neomoon-shim-connect "r" sock)
    (neomoon-stub-wait (lambda () neomoon-stub-got))
    (let ((hello (car (last neomoon-stub-got))))
      (should (equal (alist-get 'op hello) "hello"))
      (should (equal (alist-get 'v hello) '(1)))
      (should-not (alist-get 'since hello))
      ;; and what it handles, exactly as recorded for the owner's tests
      (let ((recorded (neomoon-shim-test--contract "shim-client-hello")))
        (should (equal (alist-get 'kinds hello) (alist-get 'kinds recorded)))
        (should (equal (alist-get 'schema hello) (alist-get 'schema recorded)))))))

;;; The kinds contract (tracker 322)

(defconst neomoon-shim-test--contracts
  (expand-file-name "../contract/" (file-name-directory (or load-file-name buffer-file-name)))
  "The directory of the recorded contracts, tests/contract.")

(defun neomoon-shim-test--contract (name)
  "The decoded tests/contract/NAME.json."
  (with-temp-buffer
    (insert-file-contents (expand-file-name (concat name ".json") neomoon-shim-test--contracts))
    (neomoon-state-decode (buffer-string))))

(ert-deftest neomoon-shim-every-kind-of-the-schema-has-a-handler-or-is-optional ()
  (let ((schema (neomoon-shim-test--contract "shim-kinds")) (ours (neomoon-shim-kinds)))
    (should (= (alist-get 'schema schema) neomoon-shim-schema))
    (dolist (k (alist-get 'kinds schema))
      (should (or (member (alist-get 'kind k) ours)
                  (equal (alist-get 'level k) "optional"))))
    ;; and nothing is claimed that the owner does not know
    (let ((known (mapcar (lambda (k) (alist-get 'kind k)) (alist-get 'kinds schema))))
      (dolist (kind ours) (should (member kind known))))))

(ert-deftest neomoon-shim-a-claimed-kind-is-a-handler-that-runs ()
  "The list is made from the tables, so a kind without a handler cannot be in it."
  (dolist (h neomoon-shim-handlers) (should (fboundp (cdr h))))
  (dolist (op neomoon-state-ops) (should (functionp (cdr op))))
  (let ((neomoon-shim-handlers (remq (assoc "ack" neomoon-shim-handlers) neomoon-shim-handlers))
        (neomoon-state-ops (remq (assq 'add neomoon-state-ops) neomoon-state-ops)))
    (should-not (member "ack" (neomoon-shim-kinds)))
    (should-not (member "delta.add" (neomoon-shim-kinds)))
    ;; and the dispatch agrees with the claim: such a delta does not fit
    (neomoon-state-load "k" '((blocks . nil)))
    (should-error (neomoon-state-apply "k" 'add '("blocks") "x") :type 'neomoon-state-bad)
    (neomoon-state-drop "k"))
  (should (equal (length (neomoon-shim-kinds)) (length (delete-dups (neomoon-shim-kinds))))))

(ert-deftest neomoon-shim-a-notice-or-an-error-of-the-owner-shows-on-the-link ()
  (neomoon-stub-with
    (neomoon-stub-join sock)
    (neomoon-stub-say "{\"type\":\"notice\",\"kind\":\"delta.add\",\"schema\":2,\"text\":\"unsupported: please update\"}")
    (neomoon-stub-wait (lambda () (string-match-p "please update" (neomoon-get "ui/shim/r" 'text))))
    (should (equal (neomoon-get "ui/shim/r" 'text) "the owner: delta.add unsupported: please update"))
    (should (eq (neomoon-get "ui/shim/r" 'state) 'live))
    (neomoon-stub-say "{\"type\":\"error\",\"error\":\"not json\"}")
    (neomoon-stub-wait (lambda () (equal (neomoon-get "ui/shim/r" 'text) "the owner: not json")))
    (should (= (alist-get 'resyncs (neomoon-get "ui/shim/r")) 0))))

(ert-deftest neomoon-shim-seen-delta-is-dropped ()
  (neomoon-stub-with
    (neomoon-stub-join sock)
    (let ((line (neomoon-stub-delta 1"append" "/blocks/0/text" "c")))
      (neomoon-stub-say line)
      (neomoon-stub-wait (lambda () (= (neomoon-stub-seq) 1)))
      (neomoon-stub-say line)
      (neomoon-stub-say (neomoon-stub-delta 2"append" "/blocks/0/text" "d"))
      (neomoon-stub-wait (lambda () (= (neomoon-stub-seq) 2)))
      (should (equal (neomoon-get "session/r" 'blocks 0 'text) "abcd")))))

(ert-deftest neomoon-shim-gap-asks-for-a-snapshot ()
  (neomoon-stub-with
    (neomoon-stub-join sock)
    (setq neomoon-stub-got nil)
    (neomoon-stub-say (neomoon-stub-delta 2"append" "/blocks/0/text" "x"))
    (neomoon-stub-wait (lambda () neomoon-stub-got))
    (should (equal (alist-get 'op (car neomoon-stub-got)) "snapshot"))
    (should (equal (neomoon-get "ui/shim/r" 'state) 'syncing))
    (should (string-match-p "gap" (neomoon-get "ui/shim/r" 'text)))
    ;; deltas that arrive before the snapshot are not applied
    (neomoon-stub-say (neomoon-stub-delta 3"append" "/blocks/0/text" "y"))
    (neomoon-stub-say (neomoon-stub-snap
                        (neomoon-stub-wire "{\"session\":{\"v\":1},\"blocks\":[{\"text\":\"fresh\"}]}")
                        3))
    (neomoon-stub-wait (lambda () (= (neomoon-stub-seq) 3)))
    (should (equal (neomoon-get "session/r" 'blocks 0 'text) "fresh"))
    (should (equal (neomoon-get "ui/shim/r" 'state) 'live))
    (should (= (neomoon-get "ui/shim/r" 'resyncs) 1))))

(ert-deftest neomoon-shim-a-docs-document-on-the-desktop-comes-through-the-link ()
  "On the local transport tasks is followed from its socket of `session docs':
a snapshot, a delta in order, and a gap that asks for one snapshot only."
  (neomoon-stub-with
    (let ((neomoon-transport 'local) (neomoon-source--defs nil) (neomoon-source--watches nil)
          (neomoon-source-docs '(("tasks" :what "t" :from "d" :relay t :docs t)))
          (snaps (lambda () (cl-count "snapshot" neomoon-stub-got :key (lambda (m) (alist-get 'op m)) :test #'equal)))
          (service (symbol-function 'neomoon-service-file)))
      (cl-letf (((symbol-function 'neomoon-service-file)
                 (lambda (f) (if (equal f "docs/tasks.sock") sock (funcall service f)))))
        (unwind-protect
            (progn
              (neomoon-source-start)
              (neomoon-stub-wait (lambda () (and neomoon-stub-client neomoon-stub-got)))
              (should (equal (alist-get 'op (car neomoon-stub-got)) "hello"))
              (neomoon-stub-say (neomoon-stub-snap (neomoon-stub-wire "{\"tasks\":{\"a\":{\"id\":\"a\"}}}") 0))
              (neomoon-stub-wait (lambda () (neomoon-get "tasks" 'tasks 'a)))
              (should (eq (neomoon-get "ui/shim/tasks" 'state) 'live))
              (neomoon-stub-say (neomoon-stub-delta 1 "set" "/tasks/b" (neomoon-stub-wire "{\"id\":\"b\"}") "e1"))
              (neomoon-stub-wait (lambda () (neomoon-get "tasks" 'tasks 'b)))
              ;; 3 after 1: a gap; the replica waits and drops what comes before
              ;; the snapshot
              (neomoon-stub-say (neomoon-stub-delta 3 "set" "/tasks/c" (neomoon-stub-wire "{\"id\":\"c\"}") "e1"))
              (neomoon-stub-say (neomoon-stub-delta 5 "set" "/tasks/d" (neomoon-stub-wire "{\"id\":\"d\"}") "e1"))
              (neomoon-stub-wait (lambda () (= 1 (funcall snaps))))
              (should-not (neomoon-get "tasks" 'tasks 'c))
              (neomoon-stub-say (neomoon-stub-snap (neomoon-stub-wire "{\"tasks\":{\"c\":{\"id\":\"c\"}}}") 5))
              (neomoon-stub-wait (lambda () (eql (plist-get (neomoon-state-meta "tasks") :seq) 5)))
              (should (equal (mapcar #'car (neomoon-get "tasks" 'tasks)) '(c)))
              (should (= 1 (funcall snaps)))
              (should (= 1 (neomoon-get "ui/shim/tasks" 'resyncs))))
          (neomoon-source-stop))))))

(ert-deftest neomoon-shim-delta-of-another-epoch-resyncs ()
  "After a restart seq starts again: the next seq of the old epoch is not one."
  (neomoon-stub-with
    (neomoon-stub-join sock)
    (setq neomoon-stub-got nil)
    (neomoon-stub-say (neomoon-stub-delta 1 "append" "/blocks/0/text" "x" "e2"))
    (neomoon-stub-wait (lambda () neomoon-stub-got))
    (should (equal (alist-get 'op (car neomoon-stub-got)) "snapshot"))
    (should (string-match-p "epoch" (neomoon-get "ui/shim/r" 'text)))
    (should (equal (neomoon-get "session/r" 'blocks 0 'text) "ab"))
    (should (= (neomoon-get "ui/shim/r" 'resyncs) 1))))

(ert-deftest neomoon-shim-delta-of-this-epoch-applies ()
  (neomoon-stub-with
    (neomoon-stub-join sock)
    (neomoon-stub-say (neomoon-stub-delta 1 "append" "/blocks/0/text" "x" "e1"))
    (neomoon-stub-wait (lambda () (= (neomoon-stub-seq) 1)))
    (should (equal (neomoon-get "session/r" 'blocks 0 'text) "abx"))))

(ert-deftest neomoon-shim-bad-delta-or-line-resyncs ()
  (neomoon-stub-with
    (neomoon-stub-join sock)
    (setq neomoon-stub-got nil)
    (neomoon-stub-say (neomoon-stub-delta 1"append" "/blocks/0/nope" "x"))
    (neomoon-stub-wait (lambda () neomoon-stub-got))
    (should (string-match-p "does not fit" (neomoon-get "ui/shim/r" 'text)))
    (should (equal (neomoon-get "session/r" 'blocks 0 'text) "ab"))
    (neomoon-stub-say (neomoon-stub-snap (neomoon-stub-wire "{\"session\":{\"v\":1}}") 1))
    (neomoon-stub-wait (lambda () (eq (neomoon-get "ui/shim/r" 'state) 'live)))
    (setq neomoon-stub-got nil)
    (neomoon-stub-say "this is not json")
    (neomoon-stub-wait (lambda () neomoon-stub-got))
    (should (string-match-p "not JSON" (neomoon-get "ui/shim/r" 'text)))
    (should (= (neomoon-get "ui/shim/r" 'resyncs) 2))))

(ert-deftest neomoon-shim-higher-version-is-refused-and-visible ()
  (neomoon-stub-with
    (neomoon-shim-connect "r" sock)
    (neomoon-stub-wait (lambda () (and neomoon-stub-client neomoon-stub-got)))
    (neomoon-stub-say (neomoon-stub-snap (neomoon-stub-wire "{\"session\":{\"v\":2}}")
                                           0 "e1" 0 2))
    (neomoon-stub-wait (lambda () (eq (neomoon-get "ui/shim/r" 'state) 'refused)))
    (should (string-match-p "refused: state v2" (neomoon-get "ui/shim/r" 'text)))
    (should-not (neomoon-get "session/r"))
    ;; and it does not reconnect
    (setq neomoon-stub-client nil)
    (accept-process-output nil 1.3)
    (should-not neomoon-stub-client)))

(ert-deftest neomoon-shim-new-epoch-replaces-the-document ()
  (neomoon-stub-with
    (neomoon-stub-join sock)
    (neomoon-stub-say (neomoon-stub-snap
                        (neomoon-stub-wire "{\"session\":{\"v\":1},\"blocks\":[]}") 0 "e2"))
    (neomoon-stub-wait (lambda () (null (neomoon-get "session/r" 'blocks))))
    (should (equal (plist-get (neomoon-state-meta "session/r") :epoch) "e2"))
    (should (string-match-p "new epoch" (neomoon-get "ui/shim/r" 'text)))
    (should (= (neomoon-get "ui/shim/r" 'resyncs) 0))))

(ert-deftest neomoon-shim-blocks-base-shifts-the-index ()
  (neomoon-stub-with
    (neomoon-shim-connect "r" sock)
    (neomoon-stub-wait (lambda () (and neomoon-stub-client neomoon-stub-got)))
    (neomoon-stub-say (neomoon-stub-snap
                        (neomoon-stub-wire "{\"session\":{\"v\":1},\"blocks\":[{\"text\":\"five\"},{\"text\":\"six\"}]}")
                        0 "e1" 5))
    (neomoon-stub-wait (lambda () (neomoon-get "session/r")))
    (neomoon-stub-say (neomoon-stub-delta 1"append" "/blocks/6/text" "!"))
    (neomoon-stub-say (neomoon-stub-delta 2"append" "/blocks/3/text" "old"))
    (neomoon-stub-wait (lambda () (= (neomoon-stub-seq) 2)))
    (should (equal (neomoon-get "session/r" 'blocks 1 'text) "six!"))
    (should (equal (neomoon-get "session/r" 'blocks 0 'text) "five"))
    (should (= (neomoon-get "ui/shim/r" 'resyncs) 0))))

(ert-deftest neomoon-shim-only-a-short-refill-is-a-failure ()
  "A transcript refilled whole is no fault: it sent the mechanic a repair (12-26)."
  (neomoon-stub-with
    (neomoon-stub-join sock)
    (let* ((conn (gethash "r" neomoon-shim--conns)) (have (length (neomoon-get "session/r" 'blocks))) said
           (neomoon-report-functions (list (lambda (_kind _source message &rest _) (push message said)))))
      (cl-flet ((want (n) (neomoon-state-set-meta "session/r" (append (list :want n :base 1) (neomoon-state-meta "session/r")))))
        (want have)
        (neomoon-shim--refill conn)
        (should-not said)
        (want (1+ have))
        (neomoon-shim--refill conn))
      (should (equal said (list (format "session/r: refilled to %d of %d blocks" have (1+ have))))))))

(ert-deftest neomoon-shim-a-refill-does-not-wait-for-the-turns-kept-as-older ()
  "They counted for its target, so each restart of a long session was a fault (12-27)."
  (neomoon-stub-with
    (neomoon-stub-join sock (concat "{\"session\":{\"v\":1},\"turns\":[{\"id\":\"t1\",\"started\":1},{\"id\":\"t2\",\"started\":2}],"
                                    "\"blocks\":[{\"id\":\"a\",\"turn\":\"t1\"},{\"id\":\"b\",\"turn\":\"t1\"},{\"id\":\"c\",\"turn\":\"t2\"}]}"))
    (neomoon-stub-say (neomoon-stub-snap (neomoon-stub-wire "{\"session\":{\"v\":1},\"turns\":[{\"id\":\"t1\",\"started\":2}],\"blocks\":[{\"id\":\"c\",\"turn\":\"t1\"}]}")
                                         0 "e2"))
    (neomoon-stub-wait (lambda () (equal (plist-get (neomoon-state-meta "session/r") :epoch) "e2")))
    (should (equal (mapcar (lambda (b) (alist-get 'id b)) (neomoon-get "session/r" 'older)) '("a" "b")))
    (should (= (plist-get (neomoon-state-meta "session/r") :want) 1))))

(ert-deftest neomoon-shim-lines-split-across-chunks ()
  (neomoon-stub-with
    (neomoon-stub-join sock)
    (let ((line (neomoon-stub-delta 1"append" "/blocks/0/text" "zz")))
      (process-send-string neomoon-stub-client (substring line 0 20))
      (accept-process-output nil 0.1)
      (should (= (neomoon-stub-seq) 0))
      (process-send-string neomoon-stub-client (concat (substring line 20) "\n"))
      (neomoon-stub-wait (lambda () (= (neomoon-stub-seq) 1)))
      (should (equal (neomoon-get "session/r" 'blocks 0 'text) "abzz")))))

(ert-deftest neomoon-shim-reconnects-with-the-cursor ()
  (neomoon-stub-with
    (neomoon-stub-join sock)
    (neomoon-stub-say (neomoon-stub-delta 1"append" "/blocks/0/text" "c"))
    (neomoon-stub-wait (lambda () (= (neomoon-stub-seq) 1)))
    (setq neomoon-stub-got nil)
    (delete-process neomoon-stub-client)
    (neomoon-stub-wait (lambda () (eq (neomoon-get "ui/shim/r" 'state) 'down)))
    (should (equal (neomoon-get "session/r" 'blocks 0 'text) "abc")) ; still shown
    (neomoon-stub-wait (lambda () neomoon-stub-got)) ; after one second
    (should (equal (alist-get 'since (car (last neomoon-stub-got))) "e1-1"))))

(ert-deftest neomoon-shim-ops-carry-an-id-and-wait-for-the-ack ()
  (neomoon-stub-with
    (neomoon-stub-join sock)
    (setq neomoon-stub-got nil)
    (let (answers)
      (let ((id (neomoon-shim-send "r" '((op . "say") (text . "hi"))
                              (lambda (ok err) (push (list ok err) answers)))))
        (neomoon-stub-wait (lambda () neomoon-stub-got))
        (should (equal (alist-get 'id (car neomoon-stub-got)) id))
        (should (equal (alist-get 'text (car neomoon-stub-got)) "hi"))
        (should-not answers)
        (neomoon-stub-say (json-serialize `((type . "ack") (id . ,id) (ok . t))))
        (neomoon-stub-wait (lambda () answers))
        (should (equal answers '((t nil)))))
      (let ((id (neomoon-shim-send "r" '((op . "interrupt"))
                              (lambda (ok err) (push (list ok err) answers)))))
        (neomoon-stub-say (json-serialize `((type . "ack") (id . ,id) (ok . :false)
                                             (error . "not yet"))))
        (neomoon-stub-wait (lambda () (= (length answers) 2)))
        (should (equal (car answers) '(nil "not yet"))))
      ;; an op in flight when the socket drops fails visibly
      (neomoon-shim-send "r" '((op . "say") (text . "x")) (lambda (ok err) (push (list ok err) answers)))
      (delete-process neomoon-stub-client)
      (neomoon-stub-wait (lambda () (= (length answers) 3)))
      (should (equal (car answers) '(nil "disconnected")))
      (neomoon-shim-disconnect "r")
      (neomoon-shim-send "r" '((op . "say")) (lambda (ok err) (push (list ok err) answers)))
      (should (equal (car answers) '(nil "not connected"))))))

(ert-deftest neomoon-shim-an-op-keeps-the-id-it-comes-with ()
  (neomoon-stub-with
    (neomoon-stub-join sock)
    (setq neomoon-stub-got nil)
    (should (equal (neomoon-shim-send "r" '((op . "say") (id . "mine-1") (text . "hi")) #'ignore)
                   "mine-1"))
    (neomoon-stub-wait (lambda () neomoon-stub-got))
    (should (equal (alist-get 'id (car neomoon-stub-got)) "mine-1"))))

(ert-deftest neomoon-shim-missing-socket-is-shown-and-retried ()
  (neomoon-stub-with
    (neomoon-shim-connect "r" (expand-file-name "absent" dir))
    (should (equal (neomoon-get "ui/shim/r" 'state) 'down))
    (should (neomoon-get "ui/shim/r" 'text))
    (neomoon-shim-disconnect "r")))

(ert-deftest neomoon-shim-terminal-mode-is-not-followed-not-down ()
  "No broker in terminal mode: its link says so, quietly (inbox 25)."
  (neomoon-stub-with
    (let ((neomoon-root (file-name-as-directory dir)))
      (make-directory (expand-file-name ".services/r" dir) t)
      (with-temp-file (expand-file-name ".services/r/session-running" dir) (insert "terminal\n"))
      (neomoon-shim-connect "r" (expand-file-name "absent" dir))
      (should (eq (neomoon-get "ui/shim/r" 'state) 'terminal))
      (should (string-prefix-p "terminal mode: not followed" (neomoon-get "ui/shim/r" 'text)))
      (should-not (neomoon-link-down "r"))
      (neomoon-shim-disconnect "r"))))

(ert-deftest neomoon-shim-a-connection-of-an-older-definition-still-works ()
  "A client that updates in place holds records made with the slots in this order:
role socket transport proc parts backoff awaiting off resyncs why acks n doc.
Its scheduled jobs (reopen, retry) must not trip over a changed layout."
  (let* ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
         (neomoon-shim--conns (make-hash-table :test #'equal))
         (conn (record 'neomoon-shim--conn "doctor" nil (neomoon-transport-impl) nil nil 1 nil nil 0 nil nil 0 "doctor")))
    (puthash "doctor" conn neomoon-shim--conns)
    (cl-letf (((symbol-function 'neomoon-defer) #'ignore))
      (neomoon-shim--lost conn "gone")
      (should (= (neomoon-shim--conn-backoff conn) 2))
      (should (equal (neomoon-get "ui/shim/doctor" 'state) 'down))
      (should (equal (neomoon-shim-key conn) "doctor")))))

(ert-deftest neomoon-shim-a-local-say-refused-as-input-disabled-goes-to-the-bus ()
  "A session keeps its input off: the say lands in the role's bus inbox, acked (12-12)."
  (let* ((neomoon-root (file-name-as-directory (make-temp-file "nmroot" t)))
         (conn (neomoon-shim--conn-make :role "manager" :closer #'ignore
                                   :transport (cons #'ignore #'neomoon-shim--socket-send)))
         (sent nil) (answer nil))
    (puthash "manager" conn neomoon-shim--conns)
    (unwind-protect
        (cl-letf (((symbol-function 'process-send-string) (lambda (&rest a) (push a sent))))
          (let ((id (neomoon-shim-send "manager" '((op . "say") (text . "h\u00e9llo") (device . "host"))
                                  (lambda (ok err) (setq answer (list ok err))))))
            (should (= 1 (length sent)))  ; the socket is asked first
            (neomoon-shim--ack conn `((id . ,id) (ok . :false) (error . "input disabled")))
            (should (equal answer '(t nil)))
            (let ((files (directory-files (neomoon-service-file "bus/manager/user/host/") t "\\`[0-9]+\\'")))
              (should (= 1 (length files)))
              (should (equal (with-temp-buffer (insert-file-contents (car files)) (buffer-string))
                             "h\u00e9llo")))
            ;; another refusal is passed on as it is
            (let ((id2 (neomoon-shim-send "manager" '((op . "say") (text . "x"))
                                     (lambda (ok err) (setq answer (list ok err))))))
              (neomoon-shim--ack conn `((id . ,id2) (ok . :false) (error . "answered")))
              (should (equal answer '(nil "answered"))))))
      (remhash "manager" neomoon-shim--conns))))

(ert-deftest neomoon-shim-a-refused-interrupt-is-a-control-request-on-the-stream-fifo ()
  "An interrupt the socket refuses reaches the broker as the old tree sent it."
  (let* ((neomoon-root (file-name-as-directory (make-temp-file "nmroot" t)))
         (fifo (neomoon-service-file "manager/stream/in")) (got (make-temp-file "nmgot")) (answer nil))
    (make-directory (file-name-directory fifo) t)
    (should (eql 0 (call-process "mkfifo" nil nil nil fifo)))
    (let ((reader (start-process "neomoon-reader" nil "sh" "-c" "head -n1 \"$1\" >\"$2\"" "r" fifo got)))
      (neomoon-shim--local-way "manager" '((op . "interrupt")) (lambda (ok err) (setq answer (list ok err))))
      (with-timeout (5 (error "no answer")) (while (or (null answer) (process-live-p reader)) (accept-process-output nil 0.05)))
      (should (equal answer '(t nil)))
      (should (equal (with-temp-buffer (insert-file-contents got) (json-parse-string (string-trim (buffer-string)) :object-type 'alist))
                     '((type . "control_request") (request . ((subtype . "interrupt")))))))
    (delete-file fifo)
    (neomoon-shim--local-way "manager" '((op . "background")) (lambda (ok err) (setq answer (list ok err))))
    (should (equal answer '(nil "no broker")))))

(ert-deftest neomoon-shim-two-bus-says-of-one-second-are-two-files ()
  "Neomacs prints %N as zeros, so the second say of a second took the first one's place."
  (let ((neomoon-root (file-name-as-directory (make-temp-file "nmroot" t))) (now 1797890834.25)
        (real (symbol-function 'format-time-string)))
    (cl-letf (((symbol-function 'float-time) (lambda (&rest _) (cl-incf now 0.001)))
              ((symbol-function 'format-time-string)
               (lambda (f &rest a) (apply real (string-replace "%N" "000000000" f) a))))
      (neomoon-shim--bus-say "manager" '((id . "o1-1") (text . "a") (device . "host")))
      (neomoon-shim--bus-say "manager" '((id . "o1-2") (text . "b") (device . "host"))))
    (let ((names (directory-files (neomoon-service-file "bus/manager/user/host/") nil "\\`[0-9]\\{19\\}\\'")))
      (should (= 2 (length names)))
      (should (string-prefix-p "1797890834" (car names))))))   ; its first ten digits are the time

(ert-deftest neomoon-op-discard-takes-a-queued-say-back-unless-the-session-has-it ()
  "Discard dropped the row only: the session still read the message (#8)."
  (let* ((neomoon-root (file-name-as-directory (make-temp-file "nmroot" t)))
         (neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (box (neomoon-service-file "bus/manager/user/host/"))
         (files (lambda () (directory-files box nil "\\`[0-9]+\\'")))
         (say (lambda (id) (let ((rec `((id . ,id) (role . "manager") (op . "say") (text . "x") (device . "host") (state . queued))))
                             (neomoon-shim--bus-say "manager" rec)
                             (neomoon-ui-set "ops" (list rec))))))
    (funcall say "o1-1")
    (should (= 1 (length (funcall files))))
    (should (eq 'recalled (neomoon-op-discard "o1-1")))
    (should-not (funcall files))
    (should-not (neomoon-op-list))
    ;; a reader is sending it: too late, the row stays, quiet
    (funcall say "o1-2")
    (neomoon-file-write (neomoon-service-file (concat "bus/manager/user-state/host/sending/" (car (funcall files)))) "")
    (should (eq 'late (neomoon-op-discard "o1-2")))
    (should (= 1 (length (funcall files))))
    (should (alist-get 'taken (car (neomoon-op-list))))
    ;; not written here (a remote, a session with its input on)
    (neomoon-ui-set "ops" '(((id . "o1-3") (role . "manager") (op . "say") (text . "x") (state . queued))))
    (should-not (neomoon-op-discard "o1-3"))
    (should-not (neomoon-op-list))))

(defmacro neomoon-op-test--bus (&rest body)
  "Run BODY with an empty replica and a temporary root, nothing sent."
  (declare (indent 0))
  `(let* ((neomoon-root (file-name-as-directory (make-temp-file "nmroot" t)))
          (neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
          (neomoon-source--defs neomoon-source--defs) (neomoon-source--watches nil)
          (neomoon-op--resumed (make-hash-table :test #'equal)))
     (unwind-protect
         (cl-letf (((symbol-function 'neomoon-op--transmit) #'ignore)) ,@body)
       (mapc (lambda (w) (file-notify-rm-watch (cdr w))) neomoon-source--watches)
       (delete-directory neomoon-root t))))

(defun neomoon-op-test--holds (text)
  "Make the manager's session hold one user block of TEXT."
  (neomoon-state-load "session/manager" `((blocks ((type . "user") (text . ,text))))))

(ert-deftest neomoon-op-what-is-said-while-a-message-waits-is-added-to-it ()
  (neomoon-op-test--bus
    (let ((queue (lambda (id text &rest more)
                   (let ((rec `((id . ,id) (role . "manager") (op . "say") (text . ,text) (device . "host") (state . queued) ,@more)))
                     (neomoon-shim--bus-say "manager" rec)
                     (neomoon-ui-set "ops" (append (neomoon-get "ui/ops") (list rec))))))
          (texts (lambda () (mapcar (lambda (r) (alist-get 'text r)) (neomoon-op-list)))))
      (funcall queue "o1-1" "first")
      (funcall queue "o1-2" "[to agent x] go")
      (funcall queue "o1-3" "a click" '(place . "w"))
      (funcall queue "o1-4" "second")
      (neomoon-talk-say "manager" "third")
      (should (equal (funcall texts) '("[to agent x] go" "a click" "first\n\nsecond\n\nthird")))
      (should (= 2 (length (directory-files (neomoon-service-file "bus/manager/user/host/") nil "\\`[0-9]+\\'"))))
      ;; one the session has goes as it is, and so does the new one
      (neomoon-ui-set "ops" nil)
      (funcall queue "o1-5" "taken already")
      (neomoon-op-test--claim "o1-5")
      (neomoon-talk-say "manager" "alone")
      (should (equal (car (last (funcall texts))) "alone")))))

(defun neomoon-op-test--claim (id)
  "Write the reader's claimed marker of the bus file of op ID."
  (let ((at (neomoon-source-text (neomoon-service-file (concat "bus/manager/user-ids/" id)))))
    (neomoon-file-write (neomoon-service-file (concat "bus/manager/user-state/host/claimed/" (file-name-nondirectory at))) "")))

;; what the daemon's `clean' makes of the raw text (session/broker.rs)
(defconst neomoon-op-test--raw
  "\e[1;32mok\e[0m \e]0;title\aa\r\nb\tc\0\u0085\u009b \e(Bd\ePq\e\\é 漢 🎉\ex\e[3")
(defconst neomoon-op-test--clean "ok a\nb\tc Bdé 漢 🎉")

(ert-deftest neomoon-op-a-say-with-escape-codes-is-one-text-sent-and-held ()
  "The session strips escapes and controls, so the row never matched its block."
  (neomoon-op-test--bus
    (neomoon-op-say "manager" neomoon-op-test--raw)
    (let ((rec (car (neomoon-op-list))))
      (should (equal (alist-get 'text rec) neomoon-op-test--clean))
      (neomoon-ui-set "ops" (list (neomoon-op--field rec 'state 'queued)))
      (neomoon-op-test--holds neomoon-op-test--clean)
      (neomoon-op--sweep "manager")
      (should-not (neomoon-op-list)))))

(ert-deftest neomoon-op-a-record-made-before-the-cleaning-settles-too ()
  (neomoon-op-test--bus
    (neomoon-ui-set "ops" `(((id . "o1-1") (role . "manager") (op . "say") (text . ,neomoon-op-test--raw)
                             (state . failed) (error . "expired"))))
    (neomoon-op-test--holds neomoon-op-test--clean)
    (neomoon-op--sweep "manager")
    (should-not (neomoon-op-list))))

(ert-deftest neomoon-op-a-claimed-say-is-never-not-sent ()
  "An expiry and a sweep find the reader's marker: the session has it."
  (neomoon-op-test--bus
    (dolist (rec '(((id . "o1-1") (state . queued) (bus . t)) ((id . "o1-2") (state . failed) (error . "expired"))))
      (setq rec (append rec '((role . "manager") (op . "say") (text . "x") (device . "host"))))
      (neomoon-shim--bus-say "manager" rec)
      (neomoon-op-test--claim (alist-get 'id rec))
      (neomoon-ui-set "ops" (list rec))
      (neomoon-op--sweep "manager" (alist-get 'id rec))
      (should-not (neomoon-op-list)))))

(ert-deftest neomoon-op-a-claim-settles-the-row-without-a-session-change ()
  "The claimed markers are a file source: no poll, and no Discard to press."
  (neomoon-op-test--bus
    (make-directory (neomoon-service-file "bus/manager/user-state/host/claimed/") t)
    (neomoon-op-say "manager" "x")
    (let ((rec (neomoon-op--field (car (neomoon-op-list)) 'state 'queued)))
      (neomoon-ui-set "ops" (list rec))
      (neomoon-shim--bus-say "manager" rec)
      (neomoon-op-test--claim (alist-get 'id rec))
      (with-timeout (5 (ert-fail "the claim was not seen"))
        (while (neomoon-op-list) (read-event nil nil 0.05) (accept-process-output nil 0.05))))))

(ert-deftest neomoon-op-a-late-discard-leaves-no-stuck-row ()
  (neomoon-op-test--bus
    (let ((rec '((id . "o1-1") (role . "manager") (op . "say") (text . "x") (device . "host") (state . failed) (error . "expired")))
          (said nil) (again nil))
      (neomoon-shim--bus-say "manager" rec)
      (neomoon-op-test--claim "o1-1")
      (cl-letf (((symbol-function 'message) (lambda (f &rest a) (push (apply #'format f a) said)))
                ((symbol-function 'neomoon-op-again) (lambda (r) (push r again))))
        (neomoon-ui-set "ops" (list rec))
        (should (eq 'late (neomoon-op-discard "o1-1")))
        (should-not (neomoon-op-list))
        (should (member "Already delivered, so it can't be taken back" said))
        ;; and a Retry does not send it twice
        (neomoon-ui-set "ops" (list rec))
        (neomoon-op-retry "o1-1")
        (should-not again)))))

(ert-deftest neomoon-shim-a-bus-say-is-written-once-per-op-id ()
  "A resent say with the same op id lands in the bus inbox once (#519)."
  (let ((neomoon-root (file-name-as-directory (make-temp-file "nmroot" t))))
    (should-not (neomoon-shim--bus-say "manager" '((id . "o1-7") (text . "a") (device . "host"))))
    (should (eq 'skipped (neomoon-shim--bus-say "manager" '((id . "o1-7") (text . "a") (device . "host")))))
    (should-not (neomoon-shim--bus-say "manager" '((id . "o1-8") (text . "b") (device . "host"))))
    (should (= 2 (length (directory-files (neomoon-service-file "bus/manager/user/host/")
                                          nil "\\`[0-9]+\\'"))))))


;;;; Ops

;; The stub plays the broker (`neomoon-stub-owner'): it acts once per id, answers
;; a seen id again, and refuses when input is off.  The plan's checks: a
;; conversation and a permission answer, a daemon killed mid-send loses no
;; text, and a double-sent id acts once.

(defconst neomoon-op-test--doc
  "{\"session\":{\"v\":1},\"blocks\":[],\"permissions\":[{\"id\":\"p1\",\"state\":\"asked\"}]}")

(defmacro neomoon-op-test--with (&rest body)
  "Run BODY on the stub owner, with the ops file in a temporary root and the owner playing the broker."
  (declare (indent 0))
  `(let ((neomoon-root (make-temp-file "nmop" t))
         (neomoon-op--inflight (make-hash-table :test #'equal))
         (neomoon-op--resumed (make-hash-table :test #'equal)))
     (unwind-protect
         (neomoon-stub-with
           (setq neomoon-stub-answer #'neomoon-stub-owner)
           ,@body)
       (delete-directory neomoon-root t))))

(defun neomoon-op-test--records () (neomoon-get "ui/ops"))

(ert-deftest neomoon-op-a-conversation-and-a-permission-answer ()
  (neomoon-op-test--with
    (neomoon-op-restore)
    (neomoon-stub-join sock neomoon-op-test--doc)
    (let ((id (neomoon-op-say "r" "hello there")))
      ;; pending until the owner answers, then gone; the user block is the effect
      (neomoon-stub-wait (lambda () (null (neomoon-op-test--records))))
      (should (equal (alist-get 'text (neomoon-get "session/r" 'blocks 0)) "hello there"))
      (should (equal (alist-get 'device (neomoon-get "session/r" 'blocks 0)) "host"))
      (should (equal (alist-get 'id (seq-find (lambda (m) (equal (alist-get 'op m) "say")) neomoon-stub-got)) id)))
    (neomoon-op-deny "r" "p1")
    (neomoon-stub-wait (lambda () (equal (neomoon-get "session/r" 'permissions 0 'state) "denied")))
    (neomoon-stub-wait (lambda () (null (neomoon-op-test--records))))
    (should (= (length neomoon-stub-acts) 2))))

(ert-deftest neomoon-op-a-record-is-on-disk-before-the-socket-sees-it ()
  (neomoon-op-test--with
    (neomoon-op-restore)
    (neomoon-stub-join sock neomoon-op-test--doc)
    (let (seen)
      (cl-letf (((symbol-function 'neomoon-shim-send)
                 (lambda (&rest _)
                   (setq seen (with-temp-buffer (insert-file-contents (neomoon-ui-file "ops")) (buffer-string))))))
        (neomoon-op-say "r" "first the file"))
      (should (string-match-p "first the file" seen)))))

(ert-deftest neomoon-op-input-disabled-is-shown-and-retry-acts-once ()
  ;; how a refusal is shown: without the bus fallback a local say has
  (let ((neomoon-shim-say-via-bus nil))
  (neomoon-op-test--with
    (neomoon-op-restore)
    (neomoon-stub-join sock neomoon-op-test--doc)
    (setq neomoon-stub-mode 'off)
    (let (signals)
      (add-hook 'neomoon-report-functions (lambda (kind _source message &rest _) (push (list kind message) signals)))
      (let ((id (neomoon-op-say "r" "anyone?")))
        (neomoon-stub-wait (lambda () (eq (alist-get 'state (car (neomoon-op-test--records))) 'failed)))
        (should (equal (alist-get 'error (car (neomoon-op-test--records))) "input disabled"))
        (should (equal signals '((op-failed "op say input disabled"))))
        (should-not neomoon-stub-acts)
        (setq neomoon-stub-mode 'on)
        (neomoon-op-retry id)
        (neomoon-stub-wait (lambda () (null (neomoon-op-test--records))))
        (should (= (length neomoon-stub-acts) 1)))
      (remove-hook 'neomoon-report-functions (car neomoon-report-functions))))))

(ert-deftest neomoon-op-a-kill-mid-send-loses-no-text-and-a-double-sent-id-acts-once ()
  (neomoon-op-test--with
    (neomoon-op-restore)
    (neomoon-stub-join sock neomoon-op-test--doc)
    (setq neomoon-stub-mode 'mute)               ; the owner takes the text, its ack is lost
    (let ((id (neomoon-op-say "r" "do not lose me")))
      (neomoon-stub-wait (lambda () neomoon-stub-acts))
      ;; the editor is killed: memory goes, the file stays
      (neomoon-shim-disconnect "r")
      (neomoon-sched-cancel (list 'neomoon-op id))
      (clrhash neomoon-op--inflight) (clrhash neomoon-op--resumed) (clrhash neomoon-state--docs)
      (setq neomoon-state--subs nil neomoon-stub-client nil neomoon-stub-got nil neomoon-stub-mode 'on)
      (should-not (neomoon-get "ui/ops"))
      ;; the next run restores it, pending, and sends it again with the same id once linked
      (neomoon-op-restore)
      (should (equal (alist-get 'text (car (neomoon-op-test--records))) "do not lose me"))
      (should (equal (alist-get 'id (car (neomoon-op-test--records))) id))
      (neomoon-stub-join sock "{\"session\":{\"v\":1},\"blocks\":[{\"id\":\"u1\",\"type\":\"user\",\"text\":\"do not lose me\"}]}")
      (neomoon-stub-wait (lambda () (null (neomoon-op-test--records))))
      (let ((says (seq-filter (lambda (m) (equal (alist-get 'op m) "say")) neomoon-stub-got)))
        (should (= (length says) 1))
        (should (equal (alist-get 'id (car says)) id)))
      (should (= (length neomoon-stub-acts) 1))
      (should (= (length (neomoon-get "session/r" 'blocks)) 1)))))

(ert-deftest neomoon-op-only-a-replayed-kind-waits-for-the-link ()
  (neomoon-op-test--with
    (neomoon-op-restore)
    ;; no connection at all: a say stays pending, an interrupt is refused where the user sees it
    (neomoon-op-say "r" "later")
    (neomoon-op-interrupt "r")
    (let ((recs (neomoon-op-test--records)))
      (should (eq (alist-get 'state (nth 0 recs)) 'pending))
      (should (equal (alist-get 'error (nth 0 recs)) "not connected"))
      (should (eq (alist-get 'state (nth 1 recs)) 'failed)))
    ;; and on restore an unacknowledged interrupt is not sent late
    (neomoon-ui-set "ops" `(((id . "x") (role . "r") (op . "interrupt") (state . pending))))
    (neomoon-op-restore)
    (should (eq (alist-get 'state (car (neomoon-op-test--records))) 'failed))
    (should (string-match-p "link lost" (alist-get 'error (car (neomoon-op-test--records)))))))

(ert-deftest neomoon-op-no-ack-in-time-is-marked-late-and-signalled ()
  (neomoon-op-test--with
    (neomoon-op-restore)
    (neomoon-stub-join sock neomoon-op-test--doc)
    (setq neomoon-stub-mode 'mute)
    (let ((neomoon-op-ack-wait 0.1) signals)
      (add-hook 'neomoon-report-functions (lambda (kind &rest _) (push kind signals)))
      (neomoon-op-say "r" "slow")
      (neomoon-stub-wait (lambda () (alist-get 'late (car (neomoon-op-test--records)))))
      (should (equal signals '(op-late)))
      (remove-hook 'neomoon-report-functions (car neomoon-report-functions)))))

;;;; Read marks

(defconst neomoon-read-test--doc
  "{\"session\":{\"v\":1,\"read\":\"a\"},\"blocks\":[{\"id\":\"a\"},{\"id\":\"b\"},{\"id\":\"c\"}]}")

(defun neomoon-read-test--sent ()
  "The blocks of the `read' ops the stub got, oldest first."
  (nreverse (cl-loop for m in neomoon-stub-got
                     when (equal (alist-get 'op m) "read") collect (alist-get 'block m))))

(defun neomoon-read-test--answer (ok &optional error)
  "Answer the last `read' with OK or ERROR, and wait until it is taken."
  (let ((id (alist-get 'id (seq-find (lambda (m) (equal (alist-get 'op m) "read")) neomoon-stub-got))))
    (neomoon-stub-say (json-serialize `((type . "ack") (id . ,id) (ok . ,(or ok :false)) ,@(and error `((error . ,error))))))
    (neomoon-stub-wait (lambda () (not (assoc id (neomoon-shim--conn-acks (gethash "r" neomoon-shim--conns))))))))

(ert-deftest neomoon-shim-a-read-mark-made-unconnected-goes-once-connected ()
  (neomoon-op-test--with
    (neomoon-op-restore)
    (neomoon-state-load "session/r" (neomoon-state-decode neomoon-read-test--doc))
    (neomoon-shim-read "r" "c")
    (neomoon-shim-read "r" "b")                 ; an older one does not replace it
    (should (equal (neomoon-shim-read-mark "r") "c"))
    ;; kept over a restart
    (should (string-match-p "\"c\"" (with-temp-buffer (insert-file-contents (neomoon-ui-file "reads")) (buffer-string))))
    (neomoon-stub-join sock neomoon-read-test--doc)
    (neomoon-stub-wait (lambda () (and (>= (neomoon-stub-seq) 0) (neomoon-read-test--sent))))
    ;; the owner's snapshot is behind: the reply stays read
    (should (equal (neomoon-get "session/r" 'session 'read) "a"))
    (should (equal (neomoon-shim-read-mark "r") "c"))
    (should (equal (neomoon-read-test--sent) '("c")))
    (neomoon-read-test--answer t)
    (should-not (neomoon-get "ui/reads"))))

(ert-deftest neomoon-shim-a-read-mark-is-kept-over-a-broken-link-and-dropped-when-unknown ()
  (neomoon-op-test--with
    (neomoon-stub-join sock neomoon-read-test--doc)
    (neomoon-stub-wait (lambda () (>= (neomoon-stub-seq) 0)))
    (neomoon-shim-read "r" "b")
    (neomoon-stub-wait (lambda () (neomoon-read-test--sent)))
    (neomoon-shim-lost (gethash "r" neomoon-shim--conns) "gone")
    (should (equal (neomoon-shim--kept-read "r") "b"))
    (setq neomoon-stub-got nil neomoon-stub-client nil)
    (neomoon-shim-retry "r")
    (neomoon-stub-wait (lambda () (and neomoon-stub-client (neomoon-read-test--sent))))
    (should (equal (neomoon-read-test--sent) '("b")))
    (neomoon-read-test--answer nil "unknown block")
    (should-not (neomoon-get "ui/reads"))))

;;;; Host browser

(ert-deftest neomoon-browse-portal-calls-open-uri-through-gdbus ()
  (let (argv)
    (cl-letf (((symbol-function 'executable-find) (lambda (_) "/bin/gdbus"))
              ((symbol-function 'make-process) (lambda (&rest a) (setq argv (plist-get a :command)) nil)))
      (neomoon-browse-portal "https://x.y/a\"b" 'new-window)
      (should (equal argv '("/bin/gdbus" "call" "--session" "--timeout" "5"
                            "--dest" "org.freedesktop.portal.Desktop" "--object-path" "/org/freedesktop/portal/desktop"
                            "--method" "org.freedesktop.portal.OpenURI.OpenURI" "" "\"https://x.y/a\\\"b\"" "@a{sv} {}"))))))

(ert-deftest neomoon-browse-portal-failing-copies-the-address-and-says-so ()
  (let ((kill-ring nil) said)
    (cl-letf (((symbol-function 'executable-find) (lambda (_) "/bin/gdbus"))
              ((symbol-function 'make-process) (lambda (&rest _) nil))
              ((symbol-function 'message) (lambda (f &rest a) (setq said (apply #'format f a)))))
      (neomoon-browse-portal "https://x.y/z")
      (should (equal (car kill-ring) "https://x.y/z"))
      (should (string-match-p "Could not open https://x.y/z" said)))
    (setq kill-ring nil said nil)
    (cl-letf (((symbol-function 'executable-find) (lambda (_) nil))
              ((symbol-function 'message) (lambda (f &rest a) (setq said (apply #'format f a)))))
      (neomoon-browse-portal "https://x.y/q")
      (should (equal (car kill-ring) "https://x.y/q"))
      (should (string-match-p "gdbus is not installed" said)))))

(ert-deftest neomoon-browse-install-only-on-the-hosts-bus ()
  (let ((browse-url-browser-function 'eww-browse-url))
    (cl-letf (((symbol-function 'getenv) (lambda (_ &rest _) nil)))
      (neomoon-browse-install)
      (should (eq browse-url-browser-function 'eww-browse-url)))
    (cl-letf (((symbol-function 'getenv) (lambda (_ &rest _) "unix:path=/run/bus")))
      (neomoon-browse-install)
      (should (eq browse-url-browser-function #'neomoon-browse-portal)))))

;;; get result: a tool result's whole text, asked once

(defun neomoon-shim-test--result (transport answer)
  "Ask role r for the result of tu1 on TRANSPORT, the owner playing ANSWER; what came."
  (let ((got 'none) (neomoon-transport transport))
    (neomoon-shim-result "r" "tu1" (lambda (a) (setq got a)))
    (funcall answer)
    (neomoon-stub-wait (lambda () (not (eq got 'none))))
    got))

(ert-deftest neomoon-shim-result-asks-the-local-socket-once-without-a-hello ()
  (neomoon-stub-with
    (cl-letf (((symbol-function 'neomoon-shim-socket) (lambda (_role) sock)))
      (setq neomoon-stub-answer
            (lambda (msg)
              (when (equal (alist-get 'what msg) "result")
                (neomoon-stub-say (if (equal (alist-get 'id msg) "tu1")
                                 "{\"type\":\"result\",\"id\":\"tu1\",\"ok\":true,\"text\":\"a\\nb\",\"capped\":true}"
                               "{\"type\":\"error\",\"error\":\"hello first\"}")))))
      (should (equal (neomoon-shim-test--result 'local #'ignore) '("a\nb" t)))
      (should (equal (car neomoon-stub-got) '((op . "get") (what . "result") (id . "tu1"))))
      (should (= (length neomoon-stub-got) 1))
      ;; an older owner refuses an op before hello: nothing, quietly
      (setq neomoon-stub-answer (lambda (_) (neomoon-stub-say "{\"type\":\"error\",\"error\":\"hello first\"}")))
      (should-not (neomoon-shim-test--result 'local #'ignore))
      ;; no owner at all
      (delete-file sock)
      (should-not (neomoon-shim-test--result 'local #'ignore)))))

(ert-deftest neomoon-shim-result-asks-the-gateway-on-the-remote-transport ()
  (let* ((asked nil)
         (neomoon-remote-link-request-function
          (lambda (method path _body _secs callback) (push (list method path callback) asked))))
    (should (equal (neomoon-shim-test--result
                    'remote (lambda () (funcall (nth 2 (car asked)) (cons 200 (cons "{\"type\":\"result\",\"id\":\"tu1\",\"ok\":false,\"text\":\"x\"}" "")))))
                   '("x" nil)))
    (should (equal (butlast (car asked)) '("GET" "result?role=r&id=tu1")))
    (should-not (neomoon-shim-test--result 'remote (lambda () (funcall (nth 2 (car asked)) (cons 503 "the owner does not answer")))))))

(ert-deftest neomoon-shim-earlier-asks-the-gateway-on-the-remote-transport ()
  (let* ((asked nil)
         (neomoon-transport 'remote)
         (neomoon-shim--conns (make-hash-table :test #'equal))
         (neomoon-shim--asked (make-hash-table :test #'eq))
         (neomoon-remote-link-request-function
          (lambda (method path _body _secs callback) (push (list method path callback) asked)))
         (conn (neomoon-shim--conn-make :role "r" :closer t)) (got 'none))
    (puthash "r" conn neomoon-shim--conns)
    (cl-letf (((symbol-function 'neomoon-state-meta) (lambda (_) '(:seq 1 :epoch "e1"))))
      (neomoon-shim-earlier "r" "t4" (lambda (n) (setq got n)))
      (should (equal (butlast (car asked)) '("GET" "turn?role=r&id=t4")))
      (funcall (nth 2 (car asked)) (cons 503 "the owner does not answer"))
      (should-not got))))

(provide 'neomoon-link-test)
;;; neomoon-link-test.el ends here
