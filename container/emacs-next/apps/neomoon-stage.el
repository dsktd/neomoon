;;; neomoon-stage.el --- Scenes agents show: model, validator, store, patches, view -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; A scene is data (P2: built on the fly): a tree of nodes as decoded JSON,
;; each an alist with a `type' and an optional string `id'.  The types are
;; col and row (children), text and md (text), table (rows), stepper
;; (steps), widget (kind button, toggle, check, selector, chips or meter,
;; pressed by the user), meter, and the pictures: bar, ring, spark, pulse,
;; gauge, arc, area, trail, heat, slots, bars.  A
;; value is a literal or {"bind": "topic.path"}, read from the published
;; topics (`neomoon-stage-publish', the document ui/topics).
;;
;; The scenes are the document ui/stage, a list of scene alists, most
;; recently used first, kept in a file (P1: UI state is state).  Every
;; change is refused whole or applied whole: a refusal signals
;; `neomoon-stage-refused' with (ERROR FIELD LIMIT), which the API answers as
;; {error, field, limit}.  Nothing is drawn before a change is accepted.
;; Patch paths are by id: /ID, /ID/FIELD, /ID/LIST/ITEM and
;; /ID/LIST/ITEM/FIELD, an item `-' appends.  Only the owner patches or
;; closes a scene; a role of `neomoon-stage-user-roles' may close any.
;;
;; The view `stage' (argument: a scene id) is drawn from the replica
;; only: a publish redraws just the nodes whose resolved value changed.
;; A picture node is its label and value as text, complete without any
;; effect (P8).  A press of a widget is an event, a
;; `say' op to `neomoon-stage-event-role', `[stage SCENE/NODE KIND VALUE]'.
;; The nine API entries are `neomoon-stage-api', for `neomoon-api' to register.  Terms: see neomoon.el.


;;;; Structure:

;; One app, `neomoon-stage'.  The sections are the data and their limits,
;; validation, patches, topics, the store (the scenes are restored at
;; `neomoon-start-hook', where the file is read or the relay followed, not by core),
;; the relay to the gateway, events, drawing, the view, the calls and the API
;; entries.  The point `neomoon-stage-closed-functions' is run with a scene after
;; it was closed.


;;;; Configuration:

;; `neomoon-stage-event-role' is told of a press of a widget, `-user-roles' may
;; close any scene (the old nm-stage- names work).  The limits are constants:
;; 256 kB and 2000 nodes a scene, 64 ops a patch, 20 patches a second.


;;;; Usage:

;; The agents' API entries (`stage show', `patch', `publish', `focus', `get',
;; `snapshot', `close', `reset', `list') are the user interface; a scene shows in
;; the stage region, RET on a node describes it.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'neomoon-core)
(require 'neomoon-link)
(require 'neomoon-view)
(require 'neomoon-frame)
(require 'neomoon-live)
(require 'neomoon)

(define-error 'neomoon-stage-refused "Stage call refused")

(defconst neomoon-stage-lifetimes '("turn" "ephemeral" "pinned" "system"))
(defconst neomoon-stage-max-bytes (* 256 1024) "Largest scene, as JSON.")
(defconst neomoon-stage-max-nodes 2000)
(defconst neomoon-stage-max-ops 64 "Ops in one patch.")
(defconst neomoon-stage-max-rate 20 "Patches a second for one scene.")
(defconst neomoon-stage-max-tabs 6 "Open turn and ephemeral scenes; the least recently used goes first.")
(defconst neomoon-stage-max-pinned 48 "Open pinned and system scenes.")
(defconst neomoon-stage-max-topics 500)

(defconst neomoon-stage-types
  '(("col" . children) ("row" . children) ("text" . text) ("md" . text) ("table" . rows)
    ("stepper" . steps) ("widget" . kind) ("meter" . nil)
    ("bar") ("ring") ("spark") ("pulse") ("gauge") ("arc") ("area") ("trail") ("heat") ("slots") ("bars"))
  "Each node type with the field it needs, if any.")

(defconst neomoon-stage-widget-kinds '("button" "toggle" "check" "selector" "chips" "meter"))

(defvar neomoon-stage-time-function #'float-time "Gives the time, for the patch rate.")
(defvar neomoon-stage-closed-functions nil "Run with the scene after `neomoon-stage-close' removed it.")
(defvar neomoon-stage--rates (make-hash-table :test #'equal) "Scene id to the times of its last patches.")
(defvar neomoon-stage--events (make-hash-table :test #'equal) "Scene id to the events its widgets sent, newest first.")

(defun neomoon-stage--refuse (error field &optional limit)
  "Refuse the call: ERROR is the problem, FIELD the path, LIMIT the bound."
  (signal 'neomoon-stage-refused (list error field limit)))

(defun neomoon-stage-refusal (data)
  "The answer {error, field, limit?} for the DATA of `neomoon-stage-refused'."
  `((error . ,(nth 0 data)) (field . ,(nth 1 data)) ,@(and (nth 2 data) `((limit . ,(nth 2 data))))))

;;;; Customization

(defgroup neomoon-stage nil "The scenes agents show."
  :group 'neomoon :prefix "neomoon-stage-")      ; `neomoon' once neomoon.el has it (step 20)

(defcustom neomoon-stage-event-role "manager"
  "The role a press of a scene's widget is told to."
  :type 'string :group 'neomoon-stage)
(defcustom neomoon-stage-user-roles '("user")
  "The callers that may close any scene."
  :type '(repeat string) :group 'neomoon-stage)


;;;; Data

(defun neomoon-stage--data (x field)
  "X as scene data: JSON text is decoded (FIELD names it in a refusal)."
  (if (not (stringp x)) x
    (condition-case nil (neomoon-state-decode x) (error (neomoon-stage--refuse "not JSON" field)))))

(defun neomoon-stage--jsonable (x)
  "X ready for `json-encode': an alist is an object, any list an array."
  (cond ((eq x :false) :json-false)
        ((null x) x)
        ((and (consp x) (cl-every (lambda (e) (and (consp e) (car e) (symbolp (car e)))) x))
         (mapcar (lambda (e) (cons (car e) (neomoon-stage--jsonable (cdr e)))) x))
        ((listp x) (vconcat (mapcar #'neomoon-stage--jsonable x)))
        (t x)))

(defun neomoon-stage-encode (x) "X as JSON text." (json-encode (neomoon-stage--jsonable x)))

(defun neomoon-stage--obj-p (x) "Non-nil when X is an object." (and (consp x) (consp (car x)) (symbolp (caar x))))
(defun neomoon-stage--bind-p (v) "Non-nil when V is {bind: TOPIC}." (and (neomoon-stage--obj-p v) (eq (caar v) 'bind)))

;;;; Validation

(defun neomoon-stage--check-node (node path ids)
  "Refuse NODE at PATH unless it is a node of a known type.
IDS is a hash of the ids seen.  The count of nodes under it."
  (unless (and (neomoon-stage--obj-p node) (stringp (alist-get 'type node)))
    (neomoon-stage--refuse "not a node with a type" path))
  (let* ((type (alist-get 'type node)) (spec (assoc type neomoon-stage-types)) (id (alist-get 'id node)))
    (unless spec (neomoon-stage--refuse (format "unknown type %s" type) (concat path "/type")))
    (when (and (cdr spec) (null (assq (cdr spec) node)))
      (neomoon-stage--refuse (format "%s needs %s" type (cdr spec)) (format "%s/%s" path (cdr spec))))
    (when id
      (unless (and (stringp id) (not (string-empty-p id))) (neomoon-stage--refuse "id: a string" (concat path "/id")))
      (when (gethash id ids) (neomoon-stage--refuse (format "duplicate id %s" id) (concat path "/id")))
      (puthash id t ids))
    (dolist (c node)
      (when (and (neomoon-stage--bind-p (cdr c)) (not (stringp (cdar (cdr c)))))
        (neomoon-stage--refuse "bind is not a string" (format "%s/%s" path (car c)))))
    (when (and (equal type "widget") (not (member (alist-get 'kind node) neomoon-stage-widget-kinds)))
      (neomoon-stage--refuse (format "widget kind: one of %s" (string-join neomoon-stage-widget-kinds ", ")) (concat path "/kind")))
    (if (member type '("col" "row"))
        (let ((kids (alist-get 'children node)))
          (unless (listp kids) (neomoon-stage--refuse "children: a list" (concat path "/children")))
          (1+ (cl-loop for c in kids for i from 0
                       sum (neomoon-stage--check-node c (format "%s/children/%d" path i) ids))))
      1)))

(defun neomoon-stage-validate (root)
  "ROOT, or a refusal naming the first bad field; the size limits apply too."
  (when (> (string-bytes (neomoon-stage-encode root)) neomoon-stage-max-bytes)
    (neomoon-stage--refuse "scene too large" "root" "max_bytes"))
  (when (> (neomoon-stage--check-node root "/root" (make-hash-table :test #'equal)) neomoon-stage-max-nodes)
    (neomoon-stage--refuse "too many nodes" "root" "max_nodes"))
  root)

;;;; Patches

(defun neomoon-stage--find (node id)
  "The node with ID in the tree NODE, as (NODE . LIST-CELL-OF-ITS-PARENT)."
  (if (equal (alist-get 'id node) id) (cons node nil)
    (cl-loop for cell in node
             thereis (and (consp (cdr cell)) (neomoon-stage--obj-p (cadr cell))
                          (cl-loop for c in (cdr cell)
                                   thereis (if (and (neomoon-stage--obj-p c) (equal (alist-get 'id c) id))
                                               (cons c cell)
                                             (and (neomoon-stage--obj-p c) (assq 'type c) (neomoon-stage--find c id))))))))

(defun neomoon-stage--put (obj key value)
  "Set KEY of the alist OBJ to VALUE, in place."
  (if-let* ((cell (assq key obj))) (setcdr cell value) (nconc obj (list (cons key value)))))

(defun neomoon-stage--drop (obj key)
  "Remove KEY from the alist OBJ in place (OBJ keeps at least one key)."
  (when-let* ((cell (assq key obj)))
    (if (and (eq (car obj) cell) (cdr obj))
        (progn (setcar obj (cadr obj)) (setcdr obj (cddr obj)))
      (delq cell obj))))

(defun neomoon-stage--replace (obj new)
  "Make the alist OBJ be NEW, in place."
  (setcar obj (car new)) (setcdr obj (cdr new)))

(defun neomoon-stage--list-op (verb cell item-id item value field)
  "Apply VERB to ITEM (ITEM-ID) of the list CELL, with VALUE.
FIELD names a refusal."
  (pcase verb
    ('insert (let ((new (copy-tree value)))
               (setcdr cell (if item (let ((pos (cl-position item (cdr cell))))
                                       (append (take pos (cdr cell)) (list new) (nthcdr pos (cdr cell))))
                              (append (cdr cell) (list new))))))
    ('remove (unless item (neomoon-stage--refuse "nothing to remove" item-id))
             (setcdr cell (delq item (cdr cell))))
    (_ (unless item (neomoon-stage--refuse "use insert to append" item-id))
       (unless (neomoon-stage--obj-p value) (neomoon-stage--refuse "not an object" field))
       (neomoon-stage--replace item (copy-tree value)))))

(defun neomoon-stage--apply (root op i)
  "Apply the I'th OP to ROOT, a private copy, in place."
  (let* ((field (format "ops/%d" i))
         (verbs (cl-remove-if-not (lambda (k) (assq k op)) '(set insert remove animate)))
         (verb (car verbs))
         (value (if (eq verb 'animate)
                    (let ((a (alist-get 'animate op)))
                      (unless (and (neomoon-stage--obj-p a) (assq 'to a))
                        (neomoon-stage--refuse "animate needs to" (concat field "/animate")))
                      (alist-get 'to a))
                  (alist-get verb op)))
         (path (alist-get 'path op))
         (segs (and (stringp path) (string-prefix-p "/" path) (split-string (substring path 1) "/"))))
    (unless (= 1 (length verbs)) (neomoon-stage--refuse "one of set, insert, remove, animate" field))
    (unless (and segs (<= (length segs) 4) (cl-notany #'string-empty-p segs))
      (neomoon-stage--refuse "bad path" (concat field "/path")))
    (let* ((at (lambda (n) (concat "/" (string-join (take n segs) "/"))))
           (hit (or (neomoon-stage--find root (nth 0 segs)) (neomoon-stage--refuse "no such node" (funcall at 1))))
           (node (car hit)) (key (and (nth 1 segs) (intern (nth 1 segs)))))
      (pcase (length segs)
        (1 (pcase verb
             ((or 'set 'animate)
              (unless (neomoon-stage--obj-p value) (neomoon-stage--refuse "not an object" field))
              (neomoon-stage--replace node (copy-tree value)))
             ('remove (let ((cell (or (cdr hit) (neomoon-stage--refuse "the root stays" (funcall at 1)))))
                        (setcdr cell (delq node (cdr cell)))))
             (_ (neomoon-stage--refuse "insert needs a list path" (funcall at 1)))))
        (2 (pcase verb
             ('remove (neomoon-stage--drop node key))
             ('insert (neomoon-stage--refuse "insert needs a list path" (funcall at 2)))
             (_ (neomoon-stage--put node key (copy-tree value)))))
        (_ (let* ((cell (assq key node))
                  (_ (unless (and cell (listp (cdr cell))) (neomoon-stage--refuse "no such list" (funcall at 2))))
                  (item-id (nth 2 segs))
                  (item (unless (equal item-id "-")
                          (or (cl-find-if (lambda (x) (and (neomoon-stage--obj-p x) (equal (alist-get 'id x) item-id))) (cdr cell))
                              (neomoon-stage--refuse "no such item" (funcall at 3))))))
             (if (= (length segs) 3)
                 (neomoon-stage--list-op verb cell (funcall at 3) item value field)
               (unless item (neomoon-stage--refuse "no such item" (funcall at 3)))
               (let ((k (intern (nth 3 segs))))
                 (pcase verb
                   ('remove (neomoon-stage--drop item k))
                   ('insert (neomoon-stage--refuse "insert needs a list path" (funcall at 4)))
                   (_ (neomoon-stage--put item k (copy-tree value))))))))))))

(defun neomoon-stage-apply-ops (root ops)
  "A new tree: ROOT with OPS applied, all or none; ROOT is not changed."
  (unless (and (listp ops) ops) (neomoon-stage--refuse "ops: a non-empty list" "ops"))
  (when (> (length ops) neomoon-stage-max-ops) (neomoon-stage--refuse "too many ops" "ops" "max_ops"))
  (let ((copy (copy-tree root)))
    (cl-loop for op in ops for i from 0
             do (unless (neomoon-stage--obj-p op) (neomoon-stage--refuse "not an object" (format "ops/%d" i)))
             (neomoon-stage--apply copy op i))
    (neomoon-stage-validate copy)))

;;;; Topics

(defun neomoon-stage--topics (node)
  "The topics NODE and its children are bound to."
  (let (out)
    (dolist (c node)
      (cond ((neomoon-stage--bind-p (cdr c)) (push (cdar (cdr c)) out))
            ((and (eq (car c) 'children) (listp (cdr c)))
             (dolist (k (cdr c)) (setq out (append (neomoon-stage--topics k) out))))))
    (delete-dups out)))

(defun neomoon-stage--topic (topic)
  "The value published under TOPIC, or in the object its path goes into."
  (let* ((docs (neomoon-get "ui/topics")) (hit (assoc topic docs)))
    (if hit (cdr hit)
      (let ((parts (split-string topic "\\.")))
        (cl-loop for n from (1- (length parts)) downto 1
                 for base = (assoc (string-join (take n parts) ".") docs)
                 when base
                 return (let ((v (cdr base)))
                          (dolist (seg (nthcdr n parts) v)
                            (setq v (and (listp v) (alist-get (intern seg) v))))))))))

(defun neomoon-stage-publish (topic value)
  "Set TOPIC (stage.NAME or state.OWNER, then dots) to VALUE.
VALUE is JSON text or data."
  (unless (and (stringp topic) (string-match-p "\\`\\(stage\\|state\\)\\.[[:alnum:]_.-]+\\'" topic))
    (neomoon-stage--refuse "a stage. or state. topic" "topic"))
  (let ((v (if (stringp value) (condition-case nil (neomoon-state-decode value) (error value)) value)))
    (neomoon-ui-set "topics" (take neomoon-stage-max-topics
                              (cons (cons topic v) (cl-remove topic (neomoon-get "ui/topics") :key #'car :test #'equal))))))

;;;; The store

(defun neomoon-stage-scenes () "The open scenes, most recently used first." (neomoon-get "ui/stage"))

(defun neomoon-stage-scene (id) "The scene ID, or nil." (cl-find id (neomoon-stage-scenes) :key (lambda (s) (alist-get 'id s)) :test #'equal))

(defun neomoon-stage--scene! (id)
  "The scene ID, or a refusal."
  (or (neomoon-stage-scene id) (neomoon-stage--refuse "no such scene" "id")))

(defun neomoon-stage--may (caller scene)
  "Refuse CALLER unless it owns SCENE or is a user."
  (unless (or (member caller neomoon-stage-user-roles) (equal caller (alist-get 'owner scene)))
    (neomoon-stage--refuse "not owner" "id")))

(defun neomoon-stage--commit (scenes) "Make SCENES the open scenes." (neomoon-ui-set "stage" scenes))

(defun neomoon-stage--with (scene &rest pairs)
  "SCENE with the PAIRS (KEY VALUE ...) set."
  (let ((s (copy-sequence scene)))
    (while pairs (setq s (cons (cons (car pairs) (cadr pairs)) (assq-delete-all (car pairs) s)) pairs (cddr pairs)))
    s))

(defun neomoon-stage--front (scene scenes)
  "SCENES with SCENE, replacing its earlier self, first."
  (cons scene (cl-remove (alist-get 'id scene) scenes :key (lambda (s) (alist-get 'id s)) :test #'equal)))

(defun neomoon-stage--archive (scene)
  "Keep the last state of SCENE in the closed/ directory."
  (let ((file (neomoon-ui-file (concat "stage-closed/" (alist-get 'id scene)))))
    (neomoon-file-write file (let ((print-length nil) (print-level nil)) (prin1-to-string scene)))))

(defun neomoon-stage--room (id lifetime scenes)
  "SCENES with room for scene ID of LIFETIME: the oldest tab goes."
  (let* ((others (cl-remove id scenes :key (lambda (s) (alist-get 'id s)) :test #'equal))
         (tab (lambda (s) (member (alist-get 'lifetime s) '("turn" "ephemeral")))))
    (if (member lifetime '("turn" "ephemeral"))
        (let ((tabs (cl-remove-if-not tab others)))
          (when (>= (length tabs) neomoon-stage-max-tabs)
            (let ((old (car (last tabs))))
              (neomoon-stage--archive old)
              (setq others (delq old others))))
          others)
      (when (>= (length (cl-remove-if tab others)) neomoon-stage-max-pinned)
        (neomoon-stage--refuse "too many pinned scenes" "lifetime" "max_pinned"))
      others)))

(defun neomoon-stage-show (caller id title root &optional lifetime stale-ms session)
  "Create or replace the scene ID for CALLER; its version."
  (unless (and (stringp id) (string-match-p "\\`[[:alnum:]_.-]\\{1,64\\}\\'" id)) (neomoon-stage--refuse "id: 1 to 64 letters, digits, . _ -" "id"))
  (unless (and (stringp title) (not (string-empty-p title))) (neomoon-stage--refuse "title: a string" "title"))
  (let* ((lifetime (or lifetime "turn")) (old (neomoon-stage-scene id))
         (root (neomoon-stage-validate (neomoon-stage--data root "root"))))
    (unless (member lifetime neomoon-stage-lifetimes) (neomoon-stage--refuse (format "lifetime: one of %s" (string-join neomoon-stage-lifetimes ", ")) "lifetime"))
    (when old (neomoon-stage--may caller old))
    (let ((scene `((id . ,id) (title . ,title) (owner . ,caller) (lifetime . ,lifetime)
                   (version . ,(1+ (or (alist-get 'version old) 0))) (root . ,root)
                   (stale_ms . ,stale-ms) (session . ,session) (patches . 0))))
      (neomoon-stage--commit (cons scene (neomoon-stage--room id lifetime (neomoon-stage-scenes))))
      (alist-get 'version scene))))

(defun neomoon-stage--rate (id)
  "Refuse the patch of scene ID when it comes too fast."
  (let* ((now (funcall neomoon-stage-time-function))
         (recent (cl-remove-if (lambda (at) (> (- now at) 1.0)) (gethash id neomoon-stage--rates))))
    (when (>= (length recent) neomoon-stage-max-rate) (neomoon-stage--refuse "too many patches a second" "ops" "max_rate"))
    (puthash id (cons now recent) neomoon-stage--rates)))

(defun neomoon-stage-patch (caller id ops &optional if-version)
  "Change the scene ID by OPS, all or none; its new version."
  (let ((scene (neomoon-stage--scene! id)))
    (neomoon-stage--may caller scene)
    (when (and if-version (not (equal if-version (alist-get 'version scene))))
      (neomoon-stage--refuse "stale version" "if_version"))
    (neomoon-stage--rate id)
    (let* ((root (neomoon-stage-apply-ops (alist-get 'root scene) (neomoon-stage--data ops "ops")))
           (new (neomoon-stage--with scene 'root root 'version (1+ (alist-get 'version scene))
                                'patches (1+ (or (alist-get 'patches scene) 0)))))
      (neomoon-stage--commit (neomoon-stage--front new (neomoon-stage-scenes)))
      (alist-get 'version new))))

(defun neomoon-stage-close (caller id)
  "Close the scene ID; its last state is kept in the closed/ directory."
  (let ((scene (neomoon-stage--scene! id)))
    (neomoon-stage--may caller scene)
    (neomoon-stage--archive scene)
    (neomoon-stage--commit (cl-remove id (neomoon-stage-scenes) :key (lambda (s) (alist-get 'id s)) :test #'equal))
    (run-hook-with-args 'neomoon-stage-closed-functions scene)
    t))

(defun neomoon-stage-restore ()
  "Load the scenes from their file and keep it equal to them.
Where the stage is relayed (`neomoon-source-docs') the scenes come from the
gateway instead and are never written."
  (if (neomoon-source-relayed-p "stage")
      (neomoon-subscribe '("stage") (lambda (_) (neomoon-stage--from-relay)))
    (neomoon-state-persist "ui/stage" (neomoon-ui-file "stage") t)
    (when (neomoon-can 'files)
      (dolist (key '("ui/stage" "ui/topics"))
        (neomoon-subscribe (list key) (lambda (_) (neomoon-idle #'neomoon-stage--mirror-write '(neomoon-stage-mirror))))))))

;;;; The relay
;;
;; The gateway serves the stage read only as the document "stage"
;; ({scenes: {ID: scene + rank}, topics: {TOPIC: value}}) from a file the
;; desktop keeps equal to its scenes and published topics, so a remote client
;; draws the same stage and the gateway needs no Emacs to answer.

(defun neomoon-stage--mirror-doc ()
  "The open scenes and the published topics as the relayed document."
  `((scenes . ,(cl-loop for s in (neomoon-stage-scenes) for i from 0
                        collect (cons (intern (alist-get 'id s)) (cons (cons 'rank i) s))))
    (topics . ,(mapcar (lambda (c) (cons (intern (car c)) (cdr c))) (neomoon-get "ui/topics")))))

(defun neomoon-stage--mirror-write ()
  "Write the relayed document whole, through a temporary file and a rename."
  (let ((file (neomoon-service-file "emacs/next/stage.json")))
    (neomoon-file-write file (neomoon-stage-encode (neomoon-stage--mirror-doc)))))

(defun neomoon-stage--from-relay ()
  "Make the relayed document \"stage\" the scenes and topics the views read."
  (let ((scenes (alist-get 'scenes (neomoon-get "stage"))))
    (neomoon-ui-set "topics" (mapcar (lambda (c) (cons (symbol-name (car c)) (cdr c)))
                                (alist-get 'topics (neomoon-get "stage"))))
    (neomoon-ui-set "stage"
                   (mapcar (lambda (c) (assq-delete-all 'rank (copy-sequence (cdr c))))
                           (sort (copy-sequence scenes)
                                 (lambda (a b) (< (or (alist-get 'rank (cdr a)) 0) (or (alist-get 'rank (cdr b)) 0))))))))

;;;; Events

(defun neomoon-stage--place (scene node &optional value)
  "Where the op of a press of NODE of SCENE (a choice VALUE) shows."
  (format "stage %s/%s%s" scene node (if value (format "=%s" value) "")))

(defun neomoon-stage-event (scene node kind value)
  "Tell the manager that NODE of SCENE got a KIND (click or set) with VALUE.
A set's value is kept in ui/widgets once the manager accepts it."
  (let* ((e `((node . ,node) (kind . ,kind) (value . ,value))) (set (equal kind "set")))
    (puthash scene (take 20 (cons e (gethash scene neomoon-stage--events))) neomoon-stage--events)
    (neomoon-op-send neomoon-stage-event-role
                `((op . "say") (place . ,(neomoon-stage--place scene node (and set (neomoon-stage--s value))))
                  (text . ,(format "[stage %s/%s %s %s]" scene node kind
                                   (cond ((stringp value) value) ((eq value :false) "false") (t (json-encode value)))))
                  ,@(and set `((widget ,scene ,node ,value)))))))

;;;; Drawing

(defconst neomoon-stage--faces
  '(("title" . neomoon-heading) ("dim" . neomoon-time) ("ok" . neomoon-status-ok) ("warn" . neomoon-pending)
    ("err" . neomoon-error) ("accent" . neomoon-name) ("now" . neomoon-status-run))
  "The faces a text node may name.")

(defconst neomoon-stage--marks '(("done" . "✓") ("now" . "▸") ("next" . "·") ("failed" . "✗") ("you" . "▲")))

(defun neomoon-stage--s (v) "V as text." (cond ((null v) "") ((stringp v) v) ((eq v :false) "false") (t (format "%s" v))))
(defun neomoon-stage--num (v) "V as a number, else 0." (if (numberp v) v 0))

(defun neomoon-stage--picture (node)
  "The text of the picture NODE: label and value."
  (format "%s %s" (neomoon-stage--s (alist-get 'label node)) (neomoon-stage--s (alist-get 'value node))))

(defun neomoon-stage--toggle (sid id on label value)
  "The button of a toggle or a choice.
A press tells the manager VALUE; the button changes when it accepts."
  (neomoon-widget-op-button (neomoon-stage--place sid id (neomoon-stage--s value)) label (if on 'chip-on 'secondary)
                       (and id (lambda () (neomoon-stage-event sid id "set" value)))))

(defun neomoon-stage--widget (node sid)
  "The text of the widget NODE of scene SID.
Its state is in `value', set while resolving."
  (let* ((id (alist-get 'id node)) (kind (alist-get 'kind node)) (label (neomoon-stage--s (alist-get 'label node)))
         (value (alist-get 'value node)))
    (pcase kind
      ("button" (neomoon-widget-op-button (neomoon-stage--place sid id) label
                                     (pcase (alist-get 'face node) ("ok" 'primary) ("err" 'danger) (_ 'secondary))
                                  (and id (lambda () (neomoon-stage-event sid id "click" "t")))))
      ((or "toggle" "check")
       (let ((on (and value (not (eq value :false)))))
         (neomoon-stage--toggle sid id on (format "%s %s" (if on "[x]" "[ ]") label) (if on :false t))))
      ((or "selector" "chips")
       (concat (and (not (string-empty-p label)) (concat label " "))
               (mapconcat (lambda (c) (neomoon-stage--toggle sid id (equal c value) (neomoon-stage--s c) c))
                          (alist-get 'choices node) " ")))
      (_ (neomoon-stage--picture node)))))

(defun neomoon-stage--draw-node (node sid)
  "The text of NODE of scene SID, children included."
  (let* ((type (alist-get 'type node)) (face (cdr (assoc (alist-get 'face node) neomoon-stage--faces)))
         (text
          (pcase type
            ("col" (mapconcat (lambda (c) (neomoon-stage--draw-node c sid)) (alist-get 'children node) "\n"))
            ("row" (mapconcat (lambda (c) (neomoon-stage--draw-node c sid)) (alist-get 'children node) "  "))
            ("text" (propertize (neomoon-stage--s (alist-get 'text node)) 'face face))
            ("md" (string-trim-right (neomoon-md-render (neomoon-stage--s (alist-get 'text node)))))
            ("table" (propertize (mapconcat (lambda (r) (mapconcat #'neomoon-stage--s (ensure-list r) " │ ")) (alist-get 'rows node) "\n")
                                 'face 'neomoon-table))
            ("stepper" (neomoon-stage--stepper node))
            ("widget" (neomoon-stage--widget node sid))
            (_ (neomoon-stage--picture node)))))
    (concat text (when-let* ((c (alist-get 'callout node))) (propertize (concat "  ◀ " c) 'face 'neomoon-pending)))))

(defun neomoon-stage--stepper (node)
  "The text of the stepper NODE: a line of arrows, or a step a line."
  (let* ((steps (alist-get 'steps node)) (states (alist-get 'states node)) (notes (alist-get 'notes node))
         (rows (cl-loop for s in steps for i from 0
                        collect (list (or (cdr (assoc (or (nth i states) "next") neomoon-stage--marks)) "·")
                                      (neomoon-stage--s s) (neomoon-stage--s (nth i notes))))))
    (if (equal (alist-get 'layout node) "line")
        (mapconcat (lambda (r) (concat (car r) " " (cadr r))) rows " → ")
      (mapconcat (lambda (r) (string-trim-right (format "%s %s  %s" (car r) (cadr r) (caddr r)))) rows "\n"))))

;;;; Resolving and the view

(defun neomoon-stage--resolve (node sid callout)
  "NODE of scene SID with bound values read, widget state, and CALLOUT.
Equal results mean nothing on screen changes (P9)."
  (let ((out (mapcar (lambda (c)
                       (cond ((neomoon-stage--bind-p (cdr c)) (cons (car c) (neomoon-stage--topic (cdar (cdr c)))))
                             ((and (eq (car c) 'children) (listp (cdr c)))
                              (cons 'children (mapcar (lambda (k) (neomoon-stage--resolve k sid callout)) (cdr c))))
                             (t c)))
                     node)))
    (when (and (equal (alist-get 'type out) "widget") (alist-get 'id out))
      ;; the ops at this node are in its data, so a pending or refused one redraws it
      (setq out (neomoon-stage--with out 'ops (seq-filter (lambda (r) (string-prefix-p (neomoon-stage--place sid (alist-get 'id out))
                                                                                       (or (alist-get 'place r) "")))
                                                          (neomoon-get "ui/ops"))))
      (when (member (alist-get 'kind out) '("toggle" "check" "selector" "chips"))
        (setq out (neomoon-stage--with out 'value (neomoon-widget-value sid (alist-get 'id out) (alist-get 'value out))))))
    (if (and callout (equal (alist-get 'id out) (car callout))) (neomoon-stage--with out 'callout (cdr callout)) out)))

(defun neomoon-stage--cells (scene)
  "The nodes of SCENE: its title, then each child of a root col."
  (let* ((sid (alist-get 'id scene)) (callout (alist-get 'callout scene))
         (root (alist-get 'root scene))
         (nodes (if (equal (alist-get 'type root) "col") (alist-get 'children root) (list root))))
    (cons (cons "title" (list 'title (alist-get 'title scene)))
          (cl-loop for n in nodes for i from 0
                   collect (cons (or (alist-get 'id n) (format "#%d" i)) (neomoon-stage--resolve n sid callout))))))

(defun neomoon-stage--nodes (sid)
  "The cells of scene SID for the view."
  (if-let* ((scene (neomoon-stage-scene sid))) (neomoon-stage--cells scene) (list (cons "gone" '(gone)))))

(defun neomoon-stage--draw (data sid)
  "The text of the cell DATA of scene SID."
  (concat (pcase data
            (`(title ,title) (propertize title 'face 'neomoon-title))
            ('(gone) (propertize "This scene is closed." 'face 'neomoon-time))
            (_ (neomoon-stage--draw-node data sid)))
          "\n"))

(defun neomoon-stage-describe (&optional event)
  "Say the value of the scene node at point, or under the mouse EVENT.
A widget under it acts on its own press; this is for the rest."
  (interactive (list last-nonmenu-event))
  (when (mouse-event-p event) (posn-set-point (event-start event)))
  (let* ((cell (neomoon-view-cell (neomoon-view-key-at)))
         (data (cadr cell)))
    (if (or (null data) (memq (car-safe data) '(title gone)))
        (user-error "No scene node here")
      (message "%s" (string-trim (substring-no-properties
                                  (neomoon-stage--draw-node data neomoon-view-arg)))))))

(neomoon-defview stage
  :keys (define-keymap "RET" #'neomoon-stage-describe "<mouse-1>" #'neomoon-stage-describe)
  :reads (lambda (_) '(("ui/stage") ("ui/topics") ("ui/widgets") ("ui/ops")))
  :nodes #'neomoon-stage--nodes
  :draw #'neomoon-stage--draw
  :args (lambda () (mapcar (lambda (s) (alist-get 'id s)) (neomoon-stage-scenes))))

(defun neomoon-stage-text (scene)
  "SCENE as plain text: what its view shows."
  (substring-no-properties (mapconcat (lambda (c) (neomoon-stage--draw (cdr c) (alist-get 'id scene))) (neomoon-stage--cells scene) "")))

(defun neomoon-stage-display (id)
  "Show scene ID in the stage region, first of the open ones.
The window, or nil."
  (when-let* ((scene (neomoon-stage-scene id)))
    (neomoon-stage--commit (neomoon-stage--front scene (neomoon-stage-scenes)))
    (neomoon-region-pin 'stage 'stage id)
    (neomoon-region-window 'stage)))

;;;; The calls

(defun neomoon-stage-list ()
  "The open scenes: id, title, owner_role, lifetime, version, shown."
  (let ((shown (and (neomoon-region-window 'stage) (window-parameter (neomoon-region-window 'stage) 'neomoon-region)
                    (neomoon-get "ui/regions" 'stage))))
    (mapcar (lambda (s) `((id . ,(alist-get 'id s)) (title . ,(alist-get 'title s)) (owner_role . ,(alist-get 'owner s))
                          (lifetime . ,(alist-get 'lifetime s)) (version . ,(alist-get 'version s))
                          (shown . ,(if (equal shown (concat "stage " (alist-get 'id s))) t :false))))
            (neomoon-stage-scenes))))

(defun neomoon-stage-get (id)
  "The scene ID: spec, bound values, events, patches, text and size."
  (let* ((scene (neomoon-stage--scene! id)) (text (neomoon-stage-text scene)))
    `((spec . ,(seq-remove (lambda (c) (memq (car c) '(patches callout))) scene))
      (bound . ,(mapcar (lambda (tp) (cons (intern tp) (neomoon-stage--topic tp))) (neomoon-stage--topics (alist-get 'root scene))))
      (events . ,(reverse (gethash id neomoon-stage--events))) (patches . ,(or (alist-get 'patches scene) 0))
      (text . ,text) (size . ((chars . ,(length text)) (lines . ,(1+ (cl-count ?\n text))))))))

(defun neomoon-stage--pulse (target)
  "Light the lines of TARGET, PATH:FROM[-TO], in the buffer of PATH.
Non-nil when a buffer visits it."
  (when (string-match "\\`\\(.+\\):\\([0-9]+\\)\\(?:-\\([0-9]+\\)\\)?\\'" target)
    (let ((buf (find-buffer-visiting (match-string 1 target)))
          (from (string-to-number (match-string 2 target))) (to (string-to-number (or (match-string 3 target) (match-string 2 target)))))
      (when buf
        (with-current-buffer buf
          (save-excursion
            (goto-char (point-min)) (forward-line (1- from))
            (let ((o (make-overlay (point) (progn (forward-line (- to from -1)) (point)))))
              (overlay-put o 'face 'highlight)
              (neomoon-defer (lambda () (delete-overlay o)) 2)
              t)))))))

(defun neomoon-stage-focus (id &optional node note target)
  "Bring scene ID forward, with NOTE on NODE.
Or light TARGET, file:PATH:FROM[-TO].  Non-nil when shown."
  (cond ((and target (string-prefix-p "file:" target)) (neomoon-stage--pulse (substring target 5)))
        (target (neomoon-stage--refuse "target: file:PATH:FROM[-TO]" "target"))
        (id (let ((scene (neomoon-stage--scene! id)))
              (when (and node note) (neomoon-stage--commit (neomoon-stage--front (neomoon-stage--with scene 'callout (cons node note)) (neomoon-stage-scenes))))
              (and (neomoon-stage-display id) t)))
        (t (neomoon-stage--refuse "id or target" "id"))))

(defun neomoon-stage--png (frame file)
  "Write FRAME's pixels to FILE, or refuse."
  (cond ((fboundp 'neomacs--write-frame-snapshot) (funcall 'neomacs--write-frame-snapshot file frame 'png))
        ((fboundp 'x-export-frames)
         (let ((data (funcall 'x-export-frames frame 'png)))
           (unless data (neomoon-stage--refuse "frame export gave nothing" "id"))
           (neomoon-file-write file data nil 'no-conversion)))
        (t (neomoon-stage--refuse "no graphic frame export" "id"))))

(defun neomoon-stage-snapshot (id)
  "A PNG of scene ID as shown, its window cropped out of the frame.
The answer is ((path) (frame) (cropped) (crop))."
  (let ((win (neomoon-stage-display id)) (dir (neomoon-service-file "emacs/shots/")))
    (unless (and win (display-graphic-p (window-frame win))) (neomoon-stage--refuse "not shown: no graphic frame" "id"))
    (redisplay t)
    (make-directory dir t)
    (let* ((stamp (format-time-string "%H%M%S"))
           (frame-file (expand-file-name (format "stage-%s-%s-frame.png" id stamp) dir))
           (file (expand-file-name (format "stage-%s-%s.png" id stamp) dir))
           (e (window-pixel-edges win))
           (crop (list (nth 0 e) (nth 1 e) (- (nth 2 e) (nth 0 e)) (- (nth 3 e) (nth 1 e))))
           (magick (executable-find "magick")))
      (neomoon-stage--png (window-frame win) frame-file)
      (let ((cropped (and magick (eql 0 (car (neomoon-proc-sync (list magick frame-file "-crop"
                                                                  (format "%dx%d+%d+%d" (nth 2 crop) (nth 3 crop) (nth 0 crop) (nth 1 crop))
                                                                  "+repage" file)))))))
        `((path . ,(if cropped file frame-file)) (frame . ,frame-file) (cropped . ,(if cropped t :false)) (crop . ,crop))))))

(defun neomoon-stage-reset ()
  "Erase and draw again every stage buffer; (DRAWN FAILED) buffer names."
  (let (drawn failed)
    (dolist (buf (neomoon-view-buffers))
      (with-current-buffer buf
        (when (eq (neomoon-view-name) 'stage)
          (condition-case nil
              (progn (neomoon-view-clear) (push (buffer-name) drawn))
            (error (push (buffer-name) failed))))))
    (list (nreverse drawn) (nreverse failed))))

;;;; The API entries

(defun neomoon-stage--arg (args key) "The value of KEY in the alist ARGS." (alist-get key args))
(defun neomoon-stage--caller (args) "The caller named in ARGS, else the manager." (or (neomoon-stage--arg args 'caller) "manager"))

(defconst neomoon-stage-api
  `(("stage show" "Create or replace the Stage scene ID titled TITLE: ROOT is the node tree (JSON), LIFETIME turn (default), ephemeral, pinned or system, STALE_MS the time a binding may go unpublished. Shown in the stage region. Answers {ok, version}; a refusal is {error, field, limit?}."
     ((id string :required t) (title string :required t) (root json :required t)
      (lifetime enum :choices ("turn" "ephemeral" "pinned" "system")) (stale_ms int) (session string)
      (caller string :default "manager" :hidden t))
     ,(lambda (a)
        (let ((v (neomoon-stage-show (neomoon-stage--caller a) (neomoon-stage--arg a 'id) (neomoon-stage--arg a 'title) (neomoon-stage--arg a 'root)
                                (neomoon-stage--arg a 'lifetime) (neomoon-stage--arg a 'stale_ms) (neomoon-stage--arg a 'session))))
          (neomoon-stage-display (neomoon-stage--arg a 'id))
          `((ok . t) (version . ,v)))))
    ("stage patch" "Change the scene ID by OPS (JSON list, at most 64), all or none: each {path, set|insert|remove|animate:{to,ms,ease}}, paths by id (/node/field, /node/list/item-id/field, /node/list/- appends). IF_VERSION refuses a stale edit. Only the scene's owner. Answers {ok, version}."
     ((id string :required t) (ops json :required t) (if_version int) (caller string :default "manager" :hidden t))
     ,(lambda (a) `((ok . t) (version . ,(neomoon-stage-patch (neomoon-stage--caller a) (neomoon-stage--arg a 'id) (neomoon-stage--arg a 'ops)
                                                         (neomoon-stage--arg a 'if_version))))))
    ("stage publish" "Feed the {bind} values of the Stage: set TOPIC (stage.<name>.* or state.<owner>.*) to VALUE (JSON); scenes bound to it redraw at once. A bind path may go into a published object (`stage.job.p.phase` reads field phase of `stage.job.p`)."
     ((topic string :required t) (value json :required t))
     ,(lambda (a) (neomoon-stage-publish (neomoon-stage--arg a 'topic) (neomoon-stage--arg a 'value)) '((ok . t))))
    ("stage focus" "Bring the scene ID forward in the stage region; NODE with NOTE puts a callout on that node. TARGET file:PATH:FROM[-TO] instead lights those lines of the buffer visiting PATH (no ID), moving neither point nor windows; shown is false when no buffer visits it."
     ((id string) (node string) (note string) (target string))
     ,(lambda (a) `((ok . t) (shown . ,(if (neomoon-stage-focus (neomoon-stage--arg a 'id) (neomoon-stage--arg a 'node) (neomoon-stage--arg a 'note)
                                                           (neomoon-stage--arg a 'target))
                                           t :false)))))
    ("stage get" "The scene ID as JSON: spec, bound values, events, patch count, its text render and size."
     ((id string :required t))
     ,(lambda (a) (neomoon-stage-get (neomoon-stage--arg a 'id))))
    ("stage snapshot" "A PNG of the scene ID exactly as Neomoon shows it (its window cropped out of the frame), under ~/claude/.services/emacs/shots/; answers {path, frame, cropped, crop}."
     ((id string :required t))
     ,(lambda (a) (neomoon-stage-snapshot (neomoon-stage--arg a 'id))))
    ("stage close" "Close the scene ID: its last state is kept in closed/. Only its owner (or the user)."
     ((id string :required t) (caller string :default "manager" :hidden t))
     ,(lambda (a) (neomoon-stage-close (neomoon-stage--caller a) (neomoon-stage--arg a 'id)) '((ok . t))))
    ("stage reset" "Erase and draw again every stage buffer, making the ones that are gone; the layout and windows stay. Answers {drawn, failed}."
     ()
     ,(lambda (_) (pcase-let ((`(,drawn ,failed) (neomoon-stage-reset))) `((drawn . ,drawn) (failed . ,failed)))))
    ("stage list" "The open scenes, most recently used first: id, title, owner_role, lifetime, version, shown."
     ()
     ,(lambda (_) (neomoon-stage-list))))
  "The nine stage API entries, each (NAME DOC PARAMS FUNCTION), for `neomoon-api'.
FUNCTION takes an alist of arguments and answers data.")

(defun neomoon-stage-call (name args)
  "Call the entry NAME with the alist ARGS; the answer as JSON text.
A refusal signals `neomoon-stage-refused'; `neomoon-stage-refusal' makes
its answer."
  (neomoon-stage-encode (funcall (nth 3 (or (assoc name neomoon-stage-api) (error "No stage entry %s" name))) args)))

(defun neomoon-stage--handler (entry)
  "The `neomoon-api' handler of ENTRY: positional arguments in, JSON text out.
A refusal is an API error `invalid' whose text is {error, field, limit?}."
  (lambda (&rest vals)
    (when (equal (car entry) "stage get") (setq neomoon-api-result-max 60000))
    (condition-case err
        (neomoon-stage-encode (funcall (nth 3 entry) (cl-mapcar (lambda (p v) (cons (car p) v)) (nth 2 entry) vals)))
      (neomoon-stage-refused (neomoon-api-fail 'invalid "%s" (neomoon-stage-encode (neomoon-stage-refusal (cdr err))))))))

(dolist (e neomoon-stage-api)
  (neomoon-api-register (car e) (nth 1 e) (nth 2 e) (neomoon-stage--handler e)))


;;;; Apps
;; One form: the scenes come back from their file at start, and the points it offers.

(neomoon-app neomoon-stage
  :offers (neomoon-stage-closed-functions)
  :aliases ((nm-stage-event-role . neomoon-stage-event-role) (nm-stage-user-roles . neomoon-stage-user-roles))
  :points ((neomoon-start-hook . neomoon-stage-restore)))
(provide 'neomoon-stage)
;;; neomoon-stage.el ends here
