;;; neomoon-link.el --- Transports, the session shim's client and ops -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; How the editor reaches the owners of its documents and what it says to
;; them (P1).  A transport (`local': the shim sockets; `remote': the gateway,
;; `neomoon-remote') makes links and gives capabilities (`neomoon-can').  The
;; shim client: `hello' with our cursor <epoch>-<seq>, a snapshot or the deltas
;; after it, deltas +1 each; a seen seq is dropped; a gap, a bad delta or a
;; line that is not JSON asks for a snapshot; a `v' above ours is refused.
;; The replica is live (meta `:epoch' `:seq' `:base') or waiting (no `:seq'),
;; as dev/spec/Shim/Blocks.lean has it; blocks start at absolute index `:base'.
;; Each step is a line in ui/shim/ROLE (P4).  An op is input to an owner by
;; id (dev/spec/Shim/Ops.lean): pending until acked, kept across a restart, sent
;; again with its id so it acts once.  Terms: neomoon.el.

;;;; Structure:

;; Transports, the Shim protocol, the Local transport, Ops, relayed Sources.
;; Only here and core write the replica (dev/neomoon-next-check).  Hello lists
;; the kinds of `neomoon-shim-handlers' and `neomoon-state-ops'.  A lost socket
;; opens again after 1, 2, 4 ... 30 s.  `neomoon-shim-earlier': an old turn.

;;; Code:

(require 'cl-lib)
(require 'neomoon-core)

;;;; Customization

(defconst neomoon-shim-fill-after 1.5
  "Seconds after a windowed first snapshot before the older turns are asked for.")

(defconst neomoon-shim-absent-every 30
  "Seconds before a document that has no owner yet is looked for again.")

(defvar neomoon-shim-say-via-bus t
  "Non-nil: a local say, interrupt or background the session refuses as input
disabled takes its local way (`neomoon-shim--local-ways'): the role's bus inbox
or its stream FIFO.  A session socket keeps its input off (design/session-shim
decision 5).")

(defconst neomoon-op-ack-wait 5 "Seconds without an ack before an op is late.")

(defconst neomoon-op-device "host" "The device a say op names as its sender.")

;;;; Transports

;; A transport is OPEN (CONN), which starts following and returns the function that stops it, and SEND (CONN ALIST).
;; `local' (the shim's sockets) has files and cli, `remote' (the gateway's channel, neomoon-remote) has relay; an
;; app form says what it needs (:needs) and is not started where the transport cannot give it.

(defconst neomoon-transport-kinds
  '((local :provides (files cli) :where "here")
    (remote :provides (relay) :where "remotely" :window 3))
  "The transports, with what each gives the editor.
:window is the number of turns of a session's first snapshot, so that a slow
link draws at once; the rest follows (`neomoon-shim').  None: all the
owner holds.")

(defconst neomoon-transport-needs
  '((files . "host files") (cli . "the owner's CLI"))
  "What an app may need of its transport, with the words that say it.")

(defvar neomoon-transport 'local "The name of the transport in use.")

(defvar neomoon-transport--impls nil "The registered (OPEN . SEND) of each transport, by name.")

(defvar neomoon-transport--fetches nil "The FETCH function of each transport that has one, by name.")

(defun neomoon-transport-register (name open send &optional fetch)
  "Make the transport NAME: OPEN and SEND are what `neomoon-shim' calls.
FETCH, if given, is (ROLE WHAT ID CALLBACK): ask ROLE's owner once for the line
that answers `get WHAT' (\"result\" or \"turn\") of ID, CALLBACK with it or nil."
  (setf (alist-get name neomoon-transport--impls) (cons open send)
        (alist-get name neomoon-transport--fetches) fetch))

(defun neomoon-transport-use (name)
  "Use the transport NAME from now on; the connections made later take it."
  (unless (assq name neomoon-transport-kinds) (user-error "No transport %s" name))
  (setq neomoon-transport name))

(defun neomoon-transport-impl ()
  "The (OPEN . SEND) of the transport in use."
  (or (alist-get neomoon-transport neomoon-transport--impls)
      (error "The transport %s is not loaded" neomoon-transport)))

(defun neomoon-can (capability)
  "Non-nil when the transport in use gives CAPABILITY: `files', `cli' or `relay'."
  (memq capability (plist-get (alist-get neomoon-transport neomoon-transport-kinds) :provides)))

(defun neomoon-transport-lacks (needs)
  "Why the transport in use cannot give NEEDS (capabilities), else nil.
The reason is \"needs host files\" for the first one missing."
  (when-let* ((missing (cl-find-if-not #'neomoon-can needs)))
    (concat "needs " (alist-get missing neomoon-transport-needs))))

(defun neomoon-transport-where ()
  "The words for the transport in use: \"here\" or \"remotely\"."
  (plist-get (alist-get neomoon-transport neomoon-transport-kinds) :where))

(defun neomoon-transport-window ()
  "The turns the first snapshot of a session is asked to cover, or nil for all."
  (plist-get (alist-get neomoon-transport neomoon-transport-kinds) :window))

;;;; Shim protocol

;; The client of the session shim socket (design/session-shim): the one way a session reaches the editor.

(defconst neomoon-shim-version 1 "The highest session state `v' this client reads.")

(defconst neomoon-shim-schema 2
  "The version of the owner's list of kinds this client was written against.")

(defvar neomoon-shim-handlers
  '(("snapshot" . neomoon-shim--snapshot) ("delta" . neomoon-shim--delta) ("ack" . neomoon-shim--ack)
    ("turn" . neomoon-shim--turn) ("error" . neomoon-shim--said) ("notice" . neomoon-shim--said))
  "The function of (CONN MSG) for each type of line the owner sends.
`neomoon-shim-line' calls nothing else, and `neomoon-shim-kinds' is made
from it.")

(defun neomoon-shim-kinds ()
  "The kinds this client handles, as hello names them: its handlers' types,
a delta once per op of `neomoon-state-ops'."
  (mapcan (lambda (h)
            (if (equal (car h) "delta")
                (mapcar (lambda (op) (format "delta.%s" (car op))) neomoon-state-ops)
              (list (car h))))
          neomoon-shim-handlers))

(defvar neomoon-shim--conns (make-hash-table :test #'equal) "Connections by role.")

;; The slots of `neomoon-shim--conn' keep their order: a client that updates in
;; place holds connections made by the older definition, whose records are not
;; made again.  What is new lives beside them, not in them.
(defvar neomoon-shim--windowed (make-hash-table :test #'eq :weakness 'key)
  "The connections whose first snapshot was asked for as a window of turns.")

(cl-defstruct (neomoon-shim--conn (:constructor neomoon-shim--conn-make))
  role socket transport closer parts (backoff 1) awaiting off (resyncs 0) why acks (n 0) doc)

(defun neomoon-shim-roles ()
  "The roles that have a link."
  (hash-table-keys neomoon-shim--conns))

(defun neomoon-shim-key (conn)
  "The state key of the document CONN follows: a session's, or the one named."
  (or (neomoon-shim--conn-doc conn) (format "session/%s" (neomoon-shim--conn-role conn))))

(defun neomoon-shim--note (conn state)
  "Write the link document of CONN: STATE, the last resync line, the count.
A link that is live goes on with the refill that its loss had stopped."
  (let ((key (neomoon-shim-key conn)))
    (when (and (eq state 'live) (< (length (neomoon-get key 'blocks)) (or (plist-get (neomoon-state-meta key) :want) 0)))
      (neomoon-defer (lambda () (neomoon-shim--refill conn)) 0.5 (list 'neomoon-shim-refill key))))
  (neomoon-state-load (format "ui/shim/%s" (neomoon-shim--conn-role conn))
                 `((state . ,state) (text . ,(or (neomoon-shim--conn-why conn) ""))
                   (resyncs . ,(neomoon-shim--conn-resyncs conn)))))

(defun neomoon-shim--write (conn alist)
  "Send ALIST to the owner as one JSON line."
  (funcall (cdr (neomoon-shim--conn-transport conn)) conn alist))

(defun neomoon-shim--close (conn)
  "Stop what CONN follows through, with the function its transport gave."
  (let ((closer (neomoon-shim--conn-closer conn)))
    (setf (neomoon-shim--conn-closer conn) nil)
    (cond ((processp closer) (delete-process closer)) ; a record of the older definition
          ((functionp closer) (funcall closer)))))

(defun neomoon-shim--resync (conn why)
  "Show WHY, count a resync, wait (drop `:seq') and ask for a snapshot."
  (cl-incf (neomoon-shim--conn-resyncs conn))
  (setf (neomoon-shim--conn-why conn) (concat "resync: " why))
  (let ((meta (neomoon-state-meta (neomoon-shim-key conn))))
    (neomoon-state-set-meta (neomoon-shim-key conn) (list :epoch (plist-get meta :epoch) :base (plist-get meta :base) :want (plist-get meta :want))))
  (neomoon-shim--note conn 'syncing)
  (neomoon-shim--write conn '((op . "snapshot"))))

(defun neomoon-shim--refuse (conn v)
  "Stop following CONN: the owner speaks a state version above ours."
  (setf (neomoon-shim--conn-off conn) t (neomoon-shim--conn-why conn)
        (format "refused: state v%s is newer than v%d" v neomoon-shim-version))
  (neomoon-shim--note conn 'refused)
  (neomoon-shim--close conn))

(defconst neomoon-shim-older-max 600
  "The most blocks of earlier epochs a session keeps under key `older'.")

(defun neomoon-shim--gone (key turns)
  "The held blocks of session KEY whose turn is not in TURNS, a new epoch's.
A turn is known by its start: a shorter journal numbers them anew."
  (let* ((name (lambda (x) (or (alist-get 'started x) (alist-get 'id x))))
         (again (cl-loop with listed = (mapcar name turns) for x in (neomoon-get key 'turns)
                         when (member (funcall name x) listed) collect (alist-get 'id x))))
    (seq-remove (lambda (b) (and (consp b) (member (alist-get 'turn b) again))) (neomoon-get key 'blocks))))

(defun neomoon-shim--older (key was gone)
  "What session KEY keeps of earlier epochs: a divider, then GONE of WAS."
  (let ((old (neomoon-get key 'older)))
    (last (append old (and old gone `(((id . ,(format "divider:%s" was)) (type . "divider")))) gone)
          neomoon-shim-older-max)))

(defun neomoon-shim--snapshot (conn msg)
  "Take the snapshot MSG; of the same epoch, the blocks held below its base stay.
Of a new epoch, held blocks of turns it does not list stay under `older' and
leave `:want', the most the session had: with fewer blocks the refill starts."
  (let* ((state (alist-get 'state msg)) (key (neomoon-shim-key conn))
         (v (or (alist-get 'v msg) (alist-get 'v (alist-get 'session state))))
         (epoch (alist-get 'epoch msg)) (meta (neomoon-state-meta key)) (was (plist-get meta :epoch))
         (base (or (alist-get 'blocks_base msg) 0)) (lo (or (plist-get meta :base) 0))
         (held (neomoon-get key 'blocks))
         (gone (and was (not (equal was epoch)) (neomoon-shim--gone key (alist-get 'turns state))))
         (want (- (max (length held) (or (plist-get meta :want) 0)) (length gone)))
         (kept (and (equal was epoch) (<= lo base (+ lo (length held))) (seq-take held (- base lo)))))
    (if (and (integerp v) (> v neomoon-shim-version))
        (neomoon-shim--refuse conn v)
      ;; a new epoch is the owner's recycle, expected: a note, no resync
      (when (and was (not (equal was epoch)))
        (setf (neomoon-shim--conn-why conn) (format "new epoch %s" epoch)))
      (when kept (setf (alist-get 'blocks state) (append kept (alist-get 'blocks state))))
      (when-let* ((older (neomoon-shim--older key was gone)))
        (setf (alist-get 'older state) older))
      ;; held blocks of its epoch: one line, so a shrinking transcript is provable
      (when (and held (equal was epoch))
        (neomoon-report 'resync "neomoon-shim" (format "%s: %d -> %d blocks (%s)" key (length held)
                                                       (length (alist-get 'blocks state))
                                                       (or (neomoon-shim--conn-why conn) "snapshot"))))
      (neomoon-state-load key state (list :epoch epoch :seq (alist-get 'seq msg)
                                     :base (if kept lo base) :want want))
      (setf (neomoon-shim--conn-backoff conn) 1)
      (neomoon-shim--note conn 'live)
      (when (gethash conn neomoon-shim--windowed) (neomoon-shim--fill conn)))))

(defun neomoon-shim--fill (conn)
  "CONN's first snapshot held the newest turns only: ask for the rest later.
The plain snapshot that comes back holds the older turns (the owner's 20)."
  (remhash conn neomoon-shim--windowed)
  (neomoon-defer (lambda ()
              (when (and (eq conn (gethash (neomoon-shim--conn-role conn) neomoon-shim--conns))
                         (neomoon-shim--conn-closer conn))
                (neomoon-shim--write conn '((op . "snapshot")))))
            neomoon-shim-fill-after (list 'neomoon-shim-fill (neomoon-shim--conn-role conn))))

(defun neomoon-shim--segments (path base)
  "The pointer PATH as segments, a block index moved down by BASE (nil: not held)."
  (let ((segs (mapcar (lambda (s) (string-replace "~0" "~" (string-replace "~1" "/" s)))
                      (cdr (split-string path "/")))))
    (if (and (equal (car segs) "blocks") (cadr segs)
             (string-match-p "\\`[0-9]+\\'" (cadr segs)))
        (let ((i (- (string-to-number (cadr segs)) base)))
          (and (>= i 0) (cons "blocks" (cons (number-to-string i) (cddr segs)))))
      segs)))

(defun neomoon-shim--delta (conn msg)
  "Apply the delta MSG in order, once, or resync; waiting, ignore it."
  (let* ((key (neomoon-shim-key conn)) (meta (neomoon-state-meta key))
         (have (plist-get meta :seq)) (seq (alist-get 'seq msg))
         (path (alist-get 'path msg)) (epoch (alist-get 'epoch msg)) (op (alist-get 'op msg)))
    (cond ((null have))
          ((and epoch (not (equal epoch (plist-get meta :epoch))))
           (neomoon-shim--resync conn (format "delta of epoch %s, have %s" epoch
                                         (plist-get meta :epoch))))
          ((<= seq have))
          ((/= seq (1+ have))
           (neomoon-shim--resync conn (format "gap, have %d and got %d" have seq)))
          (t (condition-case nil
                 (let ((segs (neomoon-shim--segments path (plist-get meta :base))))
                   (when segs
                     (if (and (equal op "set") (equal segs `("blocks" ,(number-to-string (length (neomoon-get key 'blocks))))))
                         (neomoon-state-apply key 'add '("blocks") (alist-get 'value msg))
                       (neomoon-state-apply key (and op (intern op)) segs (alist-get 'value msg))))
                   (neomoon-state-set-meta key (plist-put (copy-sequence meta) :seq seq)))
               (neomoon-state-bad
                (neomoon-shim--resync conn (format "delta %d does not fit %s" seq path))))))))

(defun neomoon-shim--ack (conn msg)
  "Call back the op that the ack MSG answers."
  (let ((cell (assoc (alist-get 'id msg) (neomoon-shim--conn-acks conn))))
    (when cell
      (setf (neomoon-shim--conn-acks conn) (delq cell (neomoon-shim--conn-acks conn)))
      (funcall (cdr cell) (eq (alist-get 'ok msg) t) (alist-get 'error msg)))))

(defvar neomoon-shim--asked (make-hash-table :test #'eq :weakness 'key)
  "By connection, the (TURN EPOCH . CALLBACK) of the `get turn' in flight.")
(defun neomoon-shim-earlier-id (key)
  "The id of the newest turn of the session KEY whose blocks are not held."
  (let* ((turns (neomoon-get key 'turns)) (held (alist-get 'turn (car (neomoon-get key 'blocks)))) (meta (neomoon-state-meta key))
         (i (seq-position turns held (lambda (x id) (equal (alist-get 'id x) id)))))
    (and i (> i 0) (not (plist-get meta :lost)) (> (or (plist-get meta :base) 0) 0) (alist-get 'id (nth (1- i) turns)))))

(defun neomoon-shim--refill (conn &optional failed)
  "Hold CONN's earlier turns until it has `:want'.
FAILED is the number of asks in a row that held none.  One may fail as the
link goes, before the link knows: only a second on a live link is a fault."
  (let* ((key (neomoon-shim-key conn)) (id (neomoon-shim-earlier-id key)) (have (length (neomoon-get key 'blocks)))
         (meta (neomoon-state-meta key)) (want (or (plist-get meta :want) 0)))
    (cond ((or (>= have want) (plist-get meta :lost) (eql 0 (plist-get meta :base))
               (not (and (plist-get meta :seq) (neomoon-shim--conn-closer conn)))))   ; `neomoon-shim--note' goes on
          ((or (null id) (eql failed 2))
           (neomoon-report 'resync "neomoon-shim" (format "%s: refilled to %d of %d blocks" key have want)))
          (t (neomoon-shim-earlier
              (neomoon-shim--conn-role conn) id
              (lambda (held)
                (cond ((and held (> held 0)) (neomoon-shim--refill conn))
                      (failed (neomoon-shim--refill conn 2))
                      (t (neomoon-defer (lambda () (neomoon-shim--refill conn 1)) 5 (list 'neomoon-shim-refill key))))))))))

(defun neomoon-shim-earlier (role id callback)
  "Ask ROLE's owner for the turn ID, the newest one not held, and hold it.
CALLBACK gets the number of blocks held below the others, nil if none."
  (let* ((conn (gethash role neomoon-shim--conns))
         (meta (and conn (neomoon-state-meta (neomoon-shim-key conn))))
         (fetch (alist-get neomoon-transport neomoon-transport--fetches)))
    (if (not (and (plist-get meta :seq) (neomoon-shim--conn-closer conn) fetch))
        (funcall callback nil)
      (puthash conn (cons id (cons (plist-get meta :epoch) callback)) neomoon-shim--asked)
      (funcall fetch role "turn" id (lambda (line) (neomoon-shim--turn conn (and line (ignore-errors (neomoon-state-decode line)))))))))

(defun neomoon-state-hold-below (key epoch rows)
  "Hold ROWS, ((i . N) (block . B)) of the session KEY, below its blocks.
Only a live replica of EPOCH takes them, and only when the indices I run up
to its `:base' with no gap; the base is lowered with them.  The number of
blocks taken, or nil."
  (let* ((meta (neomoon-state-meta key)) (base (plist-get meta :base))
         (from (and rows base (- base (length rows)))))
    (when (and from (plist-get meta :seq) (equal epoch (plist-get meta :epoch))
               (equal (mapcar (lambda (r) (alist-get 'i r)) rows) (number-sequence from (1- base))))
      (neomoon-state-apply key 'set '("blocks")
                           (append (mapcar (lambda (r) (alist-get 'block r)) rows) (neomoon-get key 'blocks)))
      (neomoon-state-set-meta key (plist-put (copy-sequence meta) :base from))
      ;; the blocks now held are no longer `older' (a turn's id is another one's in the next epoch); a divider over nothing goes
      (let* ((ids (mapcar (lambda (r) (alist-get 'id (alist-get 'block r))) rows))
             (kept (seq-remove (lambda (b) (member (alist-get 'id b) ids)) (neomoon-get key 'older))))
        (neomoon-state-apply key 'set '("older") (and (seq-find (lambda (b) (alist-get 'turn b)) kept) kept)))
      (length rows))))

(defun neomoon-shim--turn (conn msg)
  "Take the turn MSG (nil: none came) that `neomoon-shim-earlier' asked for."
  (pcase-let ((`(,id ,epoch . ,done) (gethash conn neomoon-shim--asked)))
    (when (and done (or (null msg) (equal id (alist-get 'id msg))))
      (remhash conn neomoon-shim--asked)
      ;; the owner's journal lost its oldest file: what is held is all there is
      (when-let* (((equal (alist-get 'error msg) "no such turn")) (key (neomoon-shim-key conn)))
        (neomoon-state-set-meta key (plist-put (copy-sequence (neomoon-state-meta key)) :lost t)))
      (funcall done (neomoon-state-hold-below (neomoon-shim-key conn) epoch (alist-get 'blocks msg))))))

(defun neomoon-shim--said (conn msg)
  "Show what the owner says in MSG, an error or a notice, on CONN's link (P4)."
  (let ((kind (alist-get 'kind msg)))
    (setf (neomoon-shim--conn-why conn)
          (format "the owner: %s%s" (if kind (concat kind " ") "")
                  (or (alist-get 'error msg) (alist-get 'text msg) "?")))
    (neomoon-shim--note conn (or (neomoon-get (format "ui/shim/%s" (neomoon-shim--conn-role conn)) 'state)
                            'syncing))))

(defun neomoon-shim-line (conn line)
  "Handle one LINE from the owner of CONN, by its type (`neomoon-shim-handlers')."
  (let* ((msg (condition-case nil (neomoon-state-decode line) (error nil)))
         (type (and (consp msg) (alist-get 'type msg)))
         (handler (cdr (assoc type neomoon-shim-handlers))))
    (cond (handler (funcall handler conn msg))
          ;; the unit's answer, before the first line of a session on another host
          ((alist-get 'refused msg) (neomoon-shim-absent conn (alist-get 'refused msg)))
          ((eq (alist-get 'ok msg) t)
           (when (plist-get (neomoon-state-meta (neomoon-shim-key conn)) :seq) (neomoon-shim--note conn 'live)))
          ((and (null type) (plist-get (neomoon-state-meta (neomoon-shim-key conn)) :seq))
           (neomoon-shim--resync conn "a line that is not JSON")))))

(defun neomoon-shim--filter (conn chunk)
  "Take CHUNK from CONN's socket: whole lines in order, one flush at the end."
  (push chunk (neomoon-shim--conn-parts conn))
  (when (string-search "\n" chunk)
    (let ((lines (split-string (apply #'concat (reverse (neomoon-shim--conn-parts conn)))
                               "\n")))
      (setf (neomoon-shim--conn-parts conn) (and (not (string-empty-p (car (last lines))))
                                            (list (car (last lines)))))
      (dolist (line (butlast lines))
        (unless (or (string-empty-p line) (neomoon-shim--conn-off conn))
          (neomoon-shim-line conn line)))
      (neomoon-state-flush))))

(defalias 'neomoon-shim-feed #'neomoon-shim--filter
  "Take CHUNK from the owner of CONN, as a transport does: (CONN CHUNK).")

(defalias 'neomoon-shim-lost #'neomoon-shim--lost
  "The way to CONN's owner is gone for WHY: drop it, open it later.")

(defun neomoon-shim--reopen (conn secs)
  "Open CONN again in SECS seconds, if it is still its role's."
  (neomoon-defer (lambda () (when (eq conn (gethash (neomoon-shim--conn-role conn) neomoon-shim--conns))
                         (neomoon-shim--open conn)))
            secs (list 'neomoon-shim (neomoon-shim--conn-role conn))))

(defun neomoon-shim-absent (conn why)
  "The document CONN follows has no owner (yet): WHY.
That is the document's state, not the link's: it is noted as `absent', which
the strip and the compose header leave quiet, and looked for again later.
The other documents of the link go on."
  (unless (neomoon-shim--conn-off conn)
    (neomoon-shim--drop conn)
    (setf (neomoon-shim--conn-why conn) why)
    (neomoon-shim--note conn 'absent)
    (neomoon-state-flush)
    (neomoon-shim--reopen conn neomoon-shim-absent-every)))

(defun neomoon-shim--drop (conn)
  "Close CONN; its ops in flight are answered \"disconnected\", no ack comes."
  (neomoon-shim--close conn)
  (dolist (cell (prog1 (neomoon-shim--conn-acks conn) (setf (neomoon-shim--conn-acks conn) nil)))
    (funcall (cdr cell) nil "disconnected")))

(defun neomoon-shim--terminal-p (conn)
  "Whether CONN's role runs in terminal mode: no broker, so no shim."
  (and (not (neomoon-shim--conn-doc conn))
       (ignore-errors
         (equal (string-trim (neomoon-source-text (neomoon-service-file (format "%s/session-running" (neomoon-shim--conn-role conn)))))
                "terminal"))))

(defun neomoon-shim--lost (conn why)
  "The socket of CONN is gone for WHY: drop it, open it again later.
A role in terminal mode has no shim: `terminal', not `down' (inbox 25)."
  (neomoon-shim--drop conn)
  (unless (neomoon-shim--conn-off conn)
    (let* ((terminal (neomoon-shim--terminal-p conn)) (delay (neomoon-shim--conn-backoff conn)))
      (setf (neomoon-shim--conn-why conn) (if terminal "terminal mode: not followed (session-mode ROLE headless)" why))
      (neomoon-shim--note conn (if terminal 'terminal 'down))
      (neomoon-state-flush)
      (setf (neomoon-shim--conn-backoff conn) (min 30 (* 2 delay)))
      (neomoon-shim--reopen conn (if terminal neomoon-shim-absent-every delay)))))

(defun neomoon-shim--open (conn)
  "Open CONN's socket and say hello with the cursor we hold.
A resume is live at once: the owner sends only what came after the cursor."
  (setf (neomoon-shim--conn-parts conn) nil)
  (condition-case err
      (let* ((closer (funcall (car (neomoon-shim--conn-transport conn)) conn))
             (meta (neomoon-state-meta (neomoon-shim-key conn)))
             (since (and (plist-get meta :seq) (format "%s-%d" (plist-get meta :epoch) (plist-get meta :seq))))
             (window (and (not (plist-get meta :epoch)) (not (neomoon-shim--conn-doc conn)) (neomoon-transport-window))))
        (setf (neomoon-shim--conn-closer conn) closer)
        (if window (puthash conn t neomoon-shim--windowed) (remhash conn neomoon-shim--windowed))
        (neomoon-shim--write conn `((op . "hello") (v . [,neomoon-shim-version])
                               (kinds . ,(vconcat (neomoon-shim-kinds))) (schema . ,neomoon-shim-schema)
                               ,@(and window `((window . ,window))) ,@(and since `((since . ,since)))))
        (neomoon-shim--send-read (neomoon-shim--conn-role conn))
        ;; a failed resume comes back as a loss (12-14: the phone's link said down for good)
        (when (and since (neomoon-shim--conn-closer conn) (not (neomoon-role-host (neomoon-shim--conn-role conn))))
          (neomoon-shim--note conn 'live)))
    (error (neomoon-shim--lost conn (error-message-string err)))))

(defun neomoon-shim-connect (role &optional socket doc)
  "Follow ROLE's session through the transport in use (`neomoon-transport').
The local one connects SOCKET (default: ROLE's shim socket).  With DOC,
that state key (tasks, inbox) is what is followed and ROLE names the link."
  (neomoon-shim-disconnect role)
  (let ((conn (neomoon-shim--conn-make :role role :doc doc :transport (neomoon-transport-impl)
                                  :socket (or socket (neomoon-shim-socket role)))))
    (puthash role conn neomoon-shim--conns)
    (neomoon-shim--open conn)
    conn))

(defun neomoon-shim-disconnect (role)
  "Stop following ROLE; its document stays as it was."
  (when-let* ((conn (gethash role neomoon-shim--conns)))
    (setf (neomoon-shim--conn-off conn) t)
    (remhash role neomoon-shim--conns)
    (neomoon-sched-cancel (list 'neomoon-shim role))
    (neomoon-sched-cancel (list 'neomoon-shim-fill role))
    (neomoon-shim--close conn)))

(defun neomoon-shim-forget (role)
  "Stop following ROLE and drop its session document."
  (neomoon-shim-disconnect role)
  (neomoon-state-drop (concat "session/" role)))

(defun neomoon-shim-retry (role)
  "Open ROLE's connection again now, instead of at the end of its backoff."
  (when-let* ((conn (gethash role neomoon-shim--conns)) ((not (neomoon-shim--conn-off conn))))
    (neomoon-sched-cancel (list 'neomoon-shim role))
    (neomoon-shim--drop conn)
    (neomoon-shim--note conn 'syncing)     ; so its being live again is news
    (setf (neomoon-shim--conn-backoff conn) 1)
    (neomoon-shim--open conn)))

(defconst neomoon-shim--local-ways '(("say") ("interrupt" . "interrupt") ("background" . "background_tasks"))
  "Ops a socket with input off takes from the owner's editor, with subtype.")

(defun neomoon-op--log (state rec &optional err)
  "Append one line of the transition of REC to STATE to the slot's ops.jsonl.
The fields: time, slot, id, role, op, state, error, place; of a say its
length and a short sha1, never its text.  One old file ops.jsonl.1 is kept
when it passes 1 MB.  Nothing is written where the service directory is
absent.  A failure to write is ignored: it is only a journal."
  (ignore-errors
    (let* ((file (neomoon-service-file (concat (neomoon-slot-service (neomoon-slot)) "/ops.jsonl")))
           (text (alist-get 'text rec))
           (line (seq-filter #'cdr `((time . ,(float-time)) (slot . ,(neomoon-slot)) (state . ,(symbol-name state))
                                     (id . ,(alist-get 'id rec)) (role . ,(alist-get 'role rec)) (op . ,(alist-get 'op rec))
                                     (error . ,err) (place . ,(alist-get 'place rec))
                                     (len . ,(and text (length text))) (sha . ,(and text (substring (sha1 text) 0 8)))))))
      (when (> (or (file-attribute-size (file-attributes file)) 0) 1000000) (rename-file file (concat file ".1") t))
      (let ((coding-system-for-write 'utf-8))
        (write-region (concat (json-serialize line) "\n") nil file t 'silent))))) ; writes: append (a log)

(defun neomoon-shim-send (role op callback)
  "Send OP, an alist such as ((op . \"say\") (text . \"hi\")), to ROLE's owner.
CALLBACK is called with (OK ERROR) on the ack, or with nil at once when
there is no connection.  An `id' in OP is kept, so that a resend of an op
the owner may have taken acts once (the owner answers a seen id again
without acting); without one it is numbered here.  Returns the id."
  (let* ((conn (gethash role neomoon-shim--conns))
         ;; a remote's op, for another host's role too, is its gateway's to pass on
         (local (and conn (eq (cdr (neomoon-shim--conn-transport conn)) #'neomoon-shim--socket-send)))
         (id (and conn (or (alist-get 'id op)
                           (format "nm-%d" (cl-incf (neomoon-shim--conn-n conn)))))))
    (cond
     ((not (and conn (neomoon-shim--conn-closer conn))) (funcall callback nil "not connected"))
     ((and local (neomoon-role-host role) (equal (alist-get 'op op) "say")) (neomoon-shim--words role id op callback) id)
     (t
      (when (and local neomoon-shim-say-via-bus (assoc (alist-get 'op op) neomoon-shim--local-ways))
        (let ((cb callback))
          (setq callback (lambda (ok err)
                           (if (or ok (not (equal err "input disabled"))) (funcall cb ok err)
                             (neomoon-op--log 'local-way op)
                             (neomoon-shim--local-way role op cb))))))
      (push (cons id callback) (neomoon-shim--conn-acks conn))
      (neomoon-shim--write conn (cons (cons 'id id) (assq-delete-all 'id (copy-sequence op))))
      (neomoon-op--log (if local 'sent-socket 'sent) `((id . ,id) (role . ,role) ,@op))
      id))))

;; A mark the owner has not answered is kept by role in ui/reads (`neomoon-op-restore' keeps
;; that in a file) and sent again whenever the role's connection opens.

(defun neomoon-shim--kept-read (role)
  "The block ROLE was read up to here and its owner has not answered, or nil."
  (alist-get role (neomoon-get "ui/reads") nil nil #'equal))

(defun neomoon-shim--keep-read (role block)
  "Keep BLOCK as ROLE's unanswered read mark; with nil, keep none."
  (let ((rest (assoc-delete-all role (copy-alist (neomoon-get "ui/reads")))))
    (neomoon-ui-set "reads" (if block (cons (cons role block) rest) rest))))

(defun neomoon-shim--read-at (role block)
  "Where BLOCK is among the blocks held of ROLE's session, -1 when it is not."
  (let ((key (concat "session/" role)))
    (or (seq-position (append (neomoon-get key 'older) (neomoon-get key 'blocks)) block
                      (lambda (b id) (equal (alist-get 'id b) id)))
        -1)))

(defun neomoon-shim-read-mark (role)
  "The newest reply of ROLE that was read, by its owner or here, or nil."
  (let ((read (neomoon-get (concat "session/" role) 'session 'read))
        (kept (neomoon-shim--kept-read role)))
    (if (and kept (> (neomoon-shim--read-at role kept) (neomoon-shim--read-at role read))) kept read)))

(defun neomoon-shim--send-read (role)
  "Send ROLE's kept read mark, if it has one and a connection.
It is dropped once the owner has it or says it never will."
  (when-let* ((block (neomoon-shim--kept-read role)))
    (neomoon-shim-send role `((op . "read") (block . ,block))
                       (lambda (ok err)
                         (when (and (or ok (member err '("unknown block" "not a reply")))
                                    (equal block (neomoon-shim--kept-read role)))
                           (neomoon-shim--keep-read role nil))))))

(defun neomoon-shim-read (role block)
  "Move ROLE's read mark to the reply BLOCK.
The owner keeps the mark (`session.read'); it is here at once, for what reads it
next, and is kept until the owner answers, over a connection that is not there."
  (let ((key (concat "session/" role)) (kept (neomoon-shim--kept-read role)))
    (unless (and kept (> (neomoon-shim--read-at role kept) (neomoon-shim--read-at role block)))
      (neomoon-shim--keep-read role block)
      (when (assq 'session (neomoon-get key))
        (neomoon-state-apply key 'set '("session" "read") block)
        (neomoon-state-flush))
      (neomoon-shim--send-read role))))

;; What the user says to a role of another host goes to this host's unit through a socket that only the editor's
;; containers have (docs/session-shim.md); there an editor puts it in the role's box.
(defvar neomoon-shim-words-socket "/run/neomoon-words/sock" "The unit's socket for the user's words.")

(defun neomoon-shim-words-p (host)
  "Whether the user can write to the roles of HOST from here."
  (and (member host (neomoon-get "ui/hosts" 'words))
       (or (not (neomoon-can 'files)) (file-exists-p neomoon-shim-words-socket))))

(defun neomoon-shim--words (role id op callback)
  "Send the say OP with ID to ROLE, one of another host; CALLBACK gets (OK ERROR).
No answer within 40 seconds is a lost link: the op stays pending and goes again
with its ID, which the other end takes once."
  (let* ((name (list 'neomoon-shim-words id)) parts
         (done (lambda (proc ok err)
                 (when callback
                   (neomoon-sched-cancel name)
                   (funcall (prog1 callback (setq callback nil)) ok err)
                   (when proc (delete-process proc))))))
    (condition-case err
        (let ((proc (make-network-process
                     :name "neomoon-shim-words" :family 'local :service neomoon-shim-words-socket :coding 'utf-8 :noquery t
                     :filter (lambda (p s) (push s parts)
                               (when (string-search "\n" s)
                                 (let ((said (ignore-errors (neomoon-state-decode (apply #'concat (reverse parts))))))
                                   (funcall done p (stringp (alist-get 'ok said)) (or (alist-get 'refused said) "disconnected")))))
                     :sentinel (lambda (p _) (unless (process-live-p p) (funcall done p nil "disconnected"))))))
          (neomoon-defer (lambda () (funcall done proc nil "disconnected")) 40 name)
          (process-send-string proc (concat (json-serialize `((host . ,(neomoon-role-host role))
                                                              (words . ((to . ,(neomoon-role-key role)) (id . ,id) (text . ,(alist-get 'text op))))))
                                            "\n"))
          (neomoon-op--log 'sent-words `((id . ,id) (role . ,role) ,@op)))
      (error (funcall done nil nil (format "no way to write there: %s" (error-message-string err)))))))

(defun neomoon-shim--local-way (role op done)
  "Do OP for ROLE its local way (input off); DONE gets (OK ERROR).
A say goes to the bus inbox, an interrupt or background (see
`neomoon-shim--local-ways') is a control request on the role's stream FIFO,
as the old tree sent it, with 5 s to find a broker reading."
  (let ((fifo (neomoon-service-file (format "%s/stream/in" role)))
        (sub (cdr (assoc (alist-get 'op op) neomoon-shim--local-ways))))
    (cond ((not sub) (let ((err (neomoon-shim--bus-say role op))) (funcall done (not (stringp err)) (and (stringp err) err))))
          ((not (file-exists-p fifo)) (funcall done nil "no broker"))
          (t (let ((proc (make-process :name "neomoon-stream-send" :noquery t :connection-type 'pipe
                                       :command (list "timeout" "5" "sh" "-c" "cat >\"$1\"" "send" fifo)
                                       :sentinel (lambda (p _) (unless (process-live-p p)
                                                                 (let ((ok (eql 0 (process-exit-status p))))
                                                                   (funcall done ok (unless ok "the stream is not reading"))))))))
               (process-send-string proc (concat (json-serialize `((type . "control_request") (request . ((subtype . ,sub))))) "\n"))
               (process-send-eof proc))))))

(defun neomoon-shim--bus-say (role op)
  "Write the say OP to bus/ROLE/user/DEVICE/NS once per op id (marker
bus/ROLE/user-ids/ID; readers take digit names): nil, `skipped' or the error."
  (let* ((dir (neomoon-service-file (format "bus/%s/user/%s/" role (or (alist-get 'device op) "host"))))
         (file (expand-file-name (format "%d" (truncate (* 1e9 (float-time)))) dir))   ; Neomacs has no %N: two says of one second had one name
         (id (alist-get 'id op))
         (mark (and id (string-match-p "\\`[A-Za-z0-9-]+\\'" id) (neomoon-service-file (format "bus/%s/user-ids/%s" role id)))))
    (condition-case e
        (if (and mark (file-exists-p mark))
            (progn (neomoon-op--log 'bus-skipped-marker `((role . ,role) ,@op)) 'skipped)
          (neomoon-file-write file (alist-get 'text op) #o600)
          (when mark (neomoon-file-write mark (file-relative-name file (neomoon-service-file (format "bus/%s/user/" role))) #o600))
          (neomoon-op--log 'bus-written `((role . ,role) ,@op)) nil)
      (error (error-message-string e)))))

(defun neomoon-shim--bus-marked (role id &rest kinds)
  "The bus file, DEVICE/NAME, of the say ID of ROLE when written here; with
KINDS, only when a reader has put a marker of one of them on it (the markers are
in user-state/DEVICE/, which only it writes)."
  (when-let* (((string-match-p "\\`[A-Za-z0-9-]+\\'" id)) (bus (neomoon-service-file (format "bus/%s/" role)))
              (at (ignore-errors (neomoon-source-text (concat bus "user-ids/" id))))
              ((string-match "\\`\\([a-z0-9-]+\\)/\\([0-9]+\\)\\'" at))
              (dev (match-string 1 at)) (name (match-string 2 at)))
    (and (or (null kinds) (seq-some (lambda (kind) (file-exists-p (format "%suser-state/%s/%s/%s" bus dev kind name))) kinds))
         at)))

(defun neomoon-shim--bus-recall (role id)
  "Take the say ID back from ROLE's bus box: `recalled', `late' when a reader
has it already, nil when this device did not write it there.  A reader that
claims a file just gone lets it go."
  (when-let* ((at (neomoon-shim--bus-marked role id)))
    (let ((taken (lambda () (neomoon-shim--bus-marked role id "sending" "claimed"))))
      (if (funcall taken) 'late
        (ignore-errors (delete-file (neomoon-service-file (format "bus/%s/user/%s" role at))))
        (if (funcall taken) 'late 'recalled)))))

;;;; Local transport

;; The owner's socket: one JSON line each way.

(defvar neomoon-shim--procs (make-hash-table :test #'eq :weakness 'key)
  "The socket process of each connection of the local transport.")

(defun neomoon-shim--dial (role socket &rest props)
  "Connect SOCKET, ROLE's, with PROPS of `make-network-process'.
For a role of another host it is the unit's, which is told first whom to join."
  (let ((proc (apply #'make-network-process :name (format "neomoon-shim-%s" role) :family 'local :service socket
                     :coding 'utf-8 :noquery t props)))
    (when-let* ((host (neomoon-role-host role)))
      (process-send-string proc (concat (json-serialize `((host . ,host) (session . ,(neomoon-role-key role)))) "\n")))
    proc))

(defun neomoon-shim--socket-open (conn)
  "OPEN of the local transport: connect CONN's socket; the function that closes it."
  (let ((proc (neomoon-shim--dial
               (neomoon-shim--conn-role conn) (neomoon-shim--conn-socket conn)
               :filter (lambda (_ s) (neomoon-shim--filter conn s))
               :sentinel (lambda (p _)
                           (when (and (eq p (gethash conn neomoon-shim--procs))
                                      (not (process-live-p p)))
                             (remhash conn neomoon-shim--procs)
                             (neomoon-shim--lost conn "the socket closed"))))))
    (puthash conn proc neomoon-shim--procs)
    (lambda () (remhash conn neomoon-shim--procs) (delete-process proc))))

(defun neomoon-shim--socket-send (conn alist)
  "SEND of the local transport: ALIST as one JSON line on CONN's socket."
  (process-send-string (gethash conn neomoon-shim--procs) (concat (json-serialize alist) "\n")))

(defun neomoon-shim--socket-get (role what id callback)
  "FETCH of the local transport: one `get WHAT' line on ROLE's socket.
It needs no hello; CALLBACK gets the answer's line, or nil when the socket
closes first or 30 seconds pass."
  (let* ((parts nil) (name (list 'neomoon-shim-get role what id)) (skip (if (neomoon-role-host role) 1 0)) ; the unit's line
         (done (lambda (proc line)
                 (when callback
                   (neomoon-sched-cancel name)
                   (funcall (prog1 callback (setq callback nil)) line)
                   (when proc (delete-process proc))))))
    (condition-case nil
        (let ((proc (neomoon-shim--dial
                     role (neomoon-shim-socket role)
                     :filter (lambda (p s) (push s parts)
                               (when (string-search "\n" s)
                                 (let ((lines (split-string (apply #'concat (reverse parts)) "\n")))
                                   (when (> (length lines) (1+ skip)) (funcall done p (nth skip lines))))))
                     :sentinel (lambda (p _) (unless (process-live-p p) (funcall done p nil))))))
          (neomoon-defer (lambda () (funcall done proc nil)) 30 name)
          (process-send-string proc (concat (json-serialize `((op . "get") (what . ,what) (id . ,id))) "\n")))
      (error (funcall done nil nil)))))

(neomoon-transport-register 'local #'neomoon-shim--socket-open #'neomoon-shim--socket-send #'neomoon-shim--socket-get)

(defun neomoon-shim-result (role id callback)
  "Ask ROLE's owner for the whole text of the result of the tool_use ID.
The session document keeps its last 4000 characters; the owner's journal has
it all.  CALLBACK gets (TEXT CAPPED), or nil when the transport has no way
to ask, the owner does not know the op (it is older) or it is not there."
  (if-let* ((fetch (alist-get neomoon-transport neomoon-transport--fetches)))
      (funcall fetch role "result" id
               (lambda (line)
                 (let ((msg (and line (condition-case nil (neomoon-state-decode line) (error nil)))))
                   (funcall callback (and (consp msg) (equal (alist-get 'type msg) "result")
                                          (stringp (alist-get 'text msg))
                                          (list (alist-get 'text msg) (eq (alist-get 'capped msg) t)))))))
    (funcall callback nil)))

;;;; Ops

;; Input to an owner: a record in ui/ops, written before it is sent, acked by the owner.

(defun neomoon-op--report (kind rec)
  "Report the op REC as KIND, `late' or `failed', its text left out."
  (neomoon-report (intern (format "op-%s" kind)) (alist-get 'op rec)
                  (format "op %s %s" (alist-get 'op rec) (or (alist-get 'error rec) kind))))

(defconst neomoon-op--wire '(op id text spoken permission message device agent block action)
  "The fields of a record that go to the owner.")

(defvar neomoon-op--inflight (make-hash-table :test #'equal) "Ids sent, awaiting their ack.")

(defvar neomoon-op--resumed (make-hash-table :test #'equal) "Roles whose link is watched.")

(defvar neomoon-op--serial 0 "Ops made in this run.")

(defvar neomoon-op--boot (format "%x%04x" (floor (float-time)) (random 65536))
  "Makes an id differ from every id of an earlier run.")

(defun neomoon-op-list (&optional role)
  "The records of ui/ops, those of ROLE when given."
  (seq-filter (lambda (r) (or (null role) (equal (alist-get 'role r) role))) (neomoon-get "ui/ops")))

(defun neomoon-op--edit (id fn)
  "Replace the record ID by FN of it (drop it when FN gives nil)."
  (neomoon-ui-set "ops" (delq nil (mapcar (lambda (r) (if (equal (alist-get 'id r) id) (funcall fn r) r))
                                     (neomoon-get "ui/ops")))))

(defun neomoon-op--field (rec key value)
  "The record REC with KEY set to VALUE."
  (cons (cons key value) (assq-delete-all key (copy-sequence rec))))

(defconst neomoon-op-unreplayed '("interrupt" "background" "stop" "rewind" "recreate")
  "The kinds of op that are not sent again after a link loss or a restart.
Their late effect would surprise the user and the daemon cannot yet tell a
late replay from a first send (P4, #518): such an op is refused with a Retry.
Says (and so clicks) and denials are replayed.  Empty it when the daemon can.")

(defun neomoon-op--fail (rec err)
  "The record REC refused for ERR, and reported.
A say that expires does not just fail: it goes once to the role's bus inbox and
waits queued again; only when that fails too (or it already went) does the user
see ERR.  One the owner refused shows at once, with its Retry."
  (let* ((bus (and (equal err "expired") (equal (alist-get 'op rec) "say") (not (alist-get 'bus rec))
                   (not (neomoon-role-host (alist-get 'role rec)))))   ; its box is on the other host
         (werr (and bus (neomoon-shim--bus-say (alist-get 'role rec) rec))))
    (when (equal err "expired") (neomoon-op--log 'expired rec))
    (if (and bus (not werr))
        (progn (neomoon-op--expire (setq rec (neomoon-op--field (neomoon-op--field (neomoon-op--field rec 'bus t) 'at (float-time)) 'state 'queued)))
               (neomoon-op--log 'queued rec "expired")
               rec)
      (let ((new (neomoon-op--field (neomoon-op--field rec 'state 'failed) 'error (if (stringp werr) werr err))))
        (neomoon-op--report 'failed new)
        (neomoon-op--log 'failed new (alist-get 'error new))
        new))))

(defun neomoon-op--lose (rec err)
  "The pending record REC after its link was lost (ERR): pending still.
An op of `neomoon-op-unreplayed' is refused instead."
  (if (member (alist-get 'op rec) neomoon-op-unreplayed)
      (neomoon-op--fail rec "link lost before the owner answered")
    (neomoon-op--field (neomoon-op--field rec 'late nil) 'error err)))

(defvar neomoon-op-settled-functions nil
  "Called with the record of an op the owner accepted (a say may stay `queued').")

(defconst neomoon-op-queued-wait 330 "Seconds a queued say waits for its text (readers send none past 300).")

(defun neomoon-op--clean (text)
  "TEXT without escape sequences and control characters but newline and tab,
as the session daemon keeps it (`clean' of session/broker.rs): a say is sent,
stored and compared as one text."
  (let ((case-fold-search nil))
    (replace-regexp-in-string
     "\e\\(?:\\[[^@-~]*[@-~]?\\|[]PX^_][^\a\u009c\e]*\\(?:\a\\|\u009c\\|\e\\\\?\\)?\\|.\\|\n\\)?\\|[\0-\b\u000b-\u001f\u007f-\u009f]"
     "" (or text "") t t)))

(defun neomoon-op--taken (rec)
  "How many user blocks of REC's role, each channel message of one, hold its text."
  (let ((text (string-trim (neomoon-op--clean (alist-get 'text rec)))) (sep "</channel>[ \t\n]*<channel[^>]*>"))
    (seq-reduce (lambda (n b) (+ n (if (equal (alist-get 'type b) "user") (seq-count (lambda (s) (equal (string-trim s) text)) (split-string (or (alist-get 'text b) "") sep)) 0)))
                (neomoon-get (concat "session/" (alist-get 'role rec)) 'blocks) 0)))

(defun neomoon-op--sweep (role &optional id)
  "Drop ROLE's queued or expired says the session holds or its reader claimed;
a queued ID expires."
  (let* ((ops (neomoon-get "ui/ops"))
         (new (delq nil (mapcar (lambda (r)
                                  (cond ((not (and (equal (alist-get 'role r) role)
                                                   (or (eq (alist-get 'state r) 'queued) (equal (alist-get 'error r) "expired")))) r)
                                        ((> (neomoon-op--taken r) (alist-get 'seen r 0)) (neomoon-op--log 'settled r "taken") nil)
                                        ((neomoon-shim--bus-marked role (alist-get 'id r) "claimed") (neomoon-op--log 'settled r "claimed") nil)
                                        ((and (equal (alist-get 'id r) id) (eq (alist-get 'state r) 'queued)) (neomoon-op--fail r "expired"))
                                        (t r)))
                                ops))))
    (unless (equal new ops) (neomoon-ui-set "ops" new))))

(defun neomoon-op--expire (rec)
  "Sweep with REC's id `neomoon-op-queued-wait' after REC was made."
  (let ((id (alist-get 'id rec)) (role (alist-get 'role rec)))
    (neomoon-defer (lambda () (neomoon-op--sweep role id)) (max 0 (- (+ (alist-get 'at rec 0) neomoon-op-queued-wait) (float-time))) (list 'neomoon-op id))))

(defun neomoon-op-at (place)
  "The record of the op made at PLACE (a string), or nil once settled.
Its `state' is `pending', `queued' or `failed' (with an `error'): what that
place of the UI shows.  An op sent from a place replaces an older one of it."
  (seq-find (lambda (r) (equal (alist-get 'place r) place)) (neomoon-get "ui/ops")))

(defun neomoon-op--done (id ok err)
  "The owner answered op ID with OK, or the transport failed with ERR."
  (remhash id neomoon-op--inflight)
  (neomoon-sched-cancel (list 'neomoon-op id))
  (neomoon-op--edit id (lambda (rec)
                    (neomoon-op--log (if ok 'acked-ok 'acked-error) rec err)
                    (neomoon-op--finish rec (cond (ok (run-hook-with-args 'neomoon-op-settled-functions rec)
                              (when (and (equal (alist-get 'op rec) "say") (or (not (alist-get 'place rec)) (neomoon-role-host (alist-get 'role rec))) ; another host's OK: only in its box
                                         (<= (neomoon-op--taken rec) (alist-get 'seen rec 0)))
                                (neomoon-op--expire rec)
                                (neomoon-op--field rec 'state 'queued)))
                          ((member err '("disconnected" "not connected")) (neomoon-op--lose rec err))
                          (t (neomoon-op--fail rec (or err "refused"))))))))

(defun neomoon-op--finish (rec new)
  "NEW, the record after REC's ack; its state is logged unless it failed."
  (unless (eq (alist-get 'state new) 'failed) (neomoon-op--log (alist-get 'state new 'settled) (or new rec)))
  new)

(defun neomoon-op--late (id)
  "Mark op ID late when its ack has not come."
  (when (gethash id neomoon-op--inflight)
    (neomoon-op--edit id (lambda (rec) (neomoon-op--report 'late rec) (neomoon-op--field rec 'late t)))))

(defun neomoon-op--transmit (rec)
  "Send the pending record REC to its owner unless it is in flight."
  (let ((id (alist-get 'id rec)))
    (unless (gethash id neomoon-op--inflight)
      (puthash id t neomoon-op--inflight)
      (neomoon-defer (lambda () (neomoon-op--late id)) neomoon-op-ack-wait (list 'neomoon-op id))
      (neomoon-shim-send (alist-get 'role rec) (seq-filter (lambda (c) (memq (car c) neomoon-op--wire)) rec)
                         (lambda (ok err) (neomoon-op--done id ok err))))))

(defun neomoon-op--resume (role)
  "Send ROLE's pending ops again, with their ids, if its link is live."
  (when (eq (neomoon-get (concat "ui/shim/" role) 'state) 'live)
    (dolist (rec (neomoon-op-list role))
      (when (eq (alist-get 'state rec) 'pending) (neomoon-op--transmit rec)))))

(defun neomoon-op--watch (role)
  "Call `neomoon-op--resume' for ROLE whenever its link changes, and
`neomoon-op--sweep' whenever its session or its reader's claims do (by name, so
a reload changes what they do).  The claims are a file source, watched again
here since their directory appears with the first one."
  (dolist (what '("ui/shim/" "session/" "claimed/"))
    (let ((key (concat what role)))
      (unless (gethash key neomoon-op--resumed)
        (puthash key t neomoon-op--resumed)
        (neomoon-subscribe (list key) (lambda (_) (if (equal what "ui/shim/") (neomoon-op--resume role) (neomoon-op--sweep role)))))))
  (let ((claims (concat "claimed/" role)))
    (neomoon-source-define claims (lambda () (neomoon-service-file (format "bus/%s/user-state/%s/claimed/" role neomoon-op-device)))
                           (lambda (dir) (directory-files dir nil "\\`[0-9]+\\'")))
    (neomoon-source-watch claims)))

(defun neomoon-op-send (role op)
  "Make OP, an alist such as ((op . \"say\") (text . \"hi\")), for ROLE; its id.
The record is in ui/ops, and in its file, before the op is sent; fields
outside `neomoon-op--wire' stay here, `place' among them (see `neomoon-op-at')."
  (let* ((id (format "o%s-%d" neomoon-op--boot (cl-incf neomoon-op--serial)))
         (rec `((id . ,id) (role . ,role) ,@op (state . pending) (at . ,(float-time)))))
    (when (equal (alist-get 'op op) "say")
      (setq rec (neomoon-op--field rec 'text (neomoon-op--clean (alist-get 'text rec))))
      (setq rec (neomoon-op--field (neomoon-op--field rec 'device neomoon-op-device) 'seen
                                   (+ (neomoon-op--taken rec)
                                      (seq-count (lambda (r) (and (equal (alist-get 'role r) role) (equal (alist-get 'text r) (alist-get 'text rec))))
                                                 (neomoon-get "ui/ops"))))))
    (neomoon-op--watch role)
    (neomoon-ui-set "ops" (append (seq-remove (lambda (r) (and (alist-get 'place op) (equal (alist-get 'place r) (alist-get 'place op))))
                                              (neomoon-get "ui/ops"))
                                  (list rec)))
    (neomoon-op--log 'made rec)
    (neomoon-op--transmit rec)
    id))

(defun neomoon-op-say (role text &optional place &rest fields)
  "Say TEXT to ROLE as the user; the UI shows it at PLACE; FIELDS go in the op."
  (neomoon-op-send role `((op . "say") (text . ,text) ,@(and place `((place . ,place))) ,@fields)))

(defun neomoon-op-interrupt (role) "Interrupt ROLE's turn." (neomoon-op-send role '((op . "interrupt"))))

(defun neomoon-op-background (role) "Move ROLE's running foreground commands to the background." (neomoon-op-send role '((op . "background"))))

(defun neomoon-op-deny (role permission &optional message)
  "Deny PERMISSION of ROLE, telling the agent MESSAGE."
  (neomoon-op-send role `((op . "deny") (permission . ,permission) ,@(and message `((message . ,message))))))

(defun neomoon-op-discard (id)
  "Drop the record ID, a message the user gives up on, and take a queued one back.
What became of it: `recalled' from the bus; `late', the session has it, so it
goes, or while the reader is still sending it stays, marked `taken', until the
claim; else nil, dropped here only."
  (when-let* ((rec (seq-find (lambda (r) (equal (alist-get 'id r) id)) (neomoon-get "ui/ops"))))
    (let* ((role (alist-get 'role rec))
           (claimed (neomoon-shim--bus-marked role id "claimed"))
           (queued (and (eq (alist-get 'state rec) 'queued) (not (alist-get 'taken rec))))
           (how (cond (claimed 'late) (queued (neomoon-shim--bus-recall role id)))))
      (neomoon-op--log (if (eq how 'late) 'discard-late 'discarded) rec how)
      (neomoon-op--edit id (if (and (eq how 'late) (not claimed)) (lambda (r) (neomoon-op--field r 'taken t)) #'ignore))
      (cond ((eq how 'late) (message "Already delivered, so it can't be taken back"))
            ((and queued (not how)) (message "Dropped here only: the message was sent and may still be read")))
      how)))

(defun neomoon-op-again (rec)
  "Send the op of the record REC as a new one, with a new id."
  (neomoon-op-send (alist-get 'role rec) (assq-delete-all 'id (seq-filter (lambda (c) (memq (car c) neomoon-op--wire)) rec))))

(defun neomoon-op-retry (id)
  "Send the failed record ID again as a new op, with a new id."
  (when-let* ((rec (seq-find (lambda (r) (and (equal (alist-get 'id r) id)
                                              (eq (alist-get 'state r) 'failed)))
                             (neomoon-get "ui/ops"))))
    (unless (eq (neomoon-op-discard id) 'late) (neomoon-op-again rec))))

(defun neomoon-op-restore ()
  "Load ui/ops from its file; what was in flight is sent again.
A pending op goes again with its id (`neomoon-op-unreplayed' ones are refused)."
  (neomoon-state-persist "ui/ops" (neomoon-ui-file "ops"))
  (neomoon-state-persist "ui/reads" (neomoon-ui-file "reads"))
  (neomoon-ui-set "ops" (mapcar (lambda (rec)
                             (if (eq (alist-get 'state rec) 'pending) (neomoon-op--lose rec nil) rec))
                           (neomoon-get "ui/ops")))
  (dolist (rec (neomoon-get "ui/ops"))
    (when (eq (alist-get 'state rec) 'queued) (neomoon-op--expire rec))
    (neomoon-op--watch (alist-get 'role rec))))

;;;; Sources

;; Core leaves `neomoon-source-relayed-docs' to the link: followed here, the
;; desktop's from the docs daemon's sockets; one read on demand is fetched once.

(defun neomoon-shim--relaying ()
  "Non-nil when the transport relays documents."
  (and (neomoon-can 'relay) t))

(defun neomoon-shim--relay-start ()
  "Follow each relayed document not followed yet, at start or a reload."
  (dolist (doc (seq-remove (lambda (d) (gethash d neomoon-shim--conns)) (neomoon-source-relayed-docs)))
    (neomoon-shim-connect doc (neomoon-service-file (format "docs/%s.sock" doc)) doc)))

(defun neomoon-shim--relay-stop ()
  "Let every relayed document go."
  (mapc #'neomoon-shim-disconnect (neomoon-source-relayed-docs)))

(add-hook 'neomoon-source-relay-functions #'neomoon-shim--relaying)
(add-hook 'neomoon-source-start-hook #'neomoon-shim--relay-start)
(add-hook 'neomoon-source-stop-hook #'neomoon-shim--relay-stop)
(when (bound-and-true-p neomoon-source--watches) (neomoon-shim--relay-start))

(defun neomoon-source-fetch (key socket)
  "Ask the owner at SOCKET once for the document KEY; non-nil when it came.
For a document that is read on demand and not followed (P9): the link is
closed again, whatever came, and an owner that does not answer within two
seconds leaves no document."
  (let ((tries 0))
    (neomoon-state-drop key)
    (neomoon-shim-connect key socket key)
    (unwind-protect
        (while (and (not (neomoon-state-meta key)) (< (cl-incf tries) 40))
          (accept-process-output nil 0.05))
      (neomoon-shim-disconnect key)
      (neomoon-state-drop (concat "ui/shim/" key)))
    (and (neomoon-state-meta key) t)))

;;;; Host browser

;; The daemon runs in a container with no browser: a link opens on the host through the
;; xdg-desktop-portal's OpenURI, called with gdbus (GLib's own bus client; Emacs' D-Bus is refused by
;; the bus the container is given) on the session bus of DBUS_SESSION_BUS_ADDRESS.  Where the
;; variable is unset (a phone) or the system is Android, `browse-url' keeps the device's browser.

(defun neomoon-browse-portal (url &rest _)
  "Open URL on the host through the OpenURI portal, without waiting.
A failure copies URL to the kill ring and says so (P4)."
  (let* ((url (substring-no-properties url)) (gdbus (executable-find "gdbus"))
         (fail (lambda (why)
                 (kill-new url)
                 (message "Could not open %s on the host (%s); URL copied to the kill ring" url why))))
    (if (not gdbus) (funcall fail "gdbus is not installed")
      (neomoon-proc-run
       (list gdbus "call" "--session" "--timeout" "5"
             "--dest" "org.freedesktop.portal.Desktop" "--object-path" "/org/freedesktop/portal/desktop"
             "--method" "org.freedesktop.portal.OpenURI.OpenURI" "" (format "%S" url) "@a{sv} {}")
       (lambda (code out)
         (unless (eql code 0) (funcall fail (string-trim (if (eq code 'failed) "gdbus did not start" (format "%s" out))))))
       8))))

(defun neomoon-browse-install ()
  "Make `browse-url' open on the host where the session bus is the host's."
  (unless (member (getenv "DBUS_SESSION_BUS_ADDRESS") '(nil ""))
    (setq browse-url-browser-function #'neomoon-browse-portal)))

(provide 'neomoon-link)
;;; neomoon-link.el ends here
