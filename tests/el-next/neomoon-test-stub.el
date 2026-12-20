;;; neomoon-test-stub.el --- a stub of the shim socket for the tests of the new tree -*- lexical-binding: t -*-

;; A Unix socket server in this Emacs standing in for a role's `shim.sock'.
;; `neomoon-stub-with' binds a fresh replica and the socket `sock'; the role is r.
;; Every line the client sends is decoded into `neomoon-stub-got' (newest first)
;; and passed to `neomoon-stub-answer', a function of the decoded line that a test
;; sets to play the owner (`neomoon-stub-owner' is one).

(require 'ert)
(require 'cl-lib)
(require 'neomoon-link)

(defvar neomoon-stub-got nil "Lines the stub received, newest first.")
(defvar neomoon-stub-client nil "The stub's side of the connection.")
(defvar neomoon-stub-answer nil "A function of each decoded line the stub receives, or nil.")

(defun neomoon-stub-wire (text)
  "TEXT, JSON, as hash tables and vectors, as json-serialize takes it."
  (json-parse-string text :object-type 'hash-table :array-type 'array
                     :null-object :null :false-object :false))

(defun neomoon-stub-wait (pred)
  "Let the sockets run until PRED holds; fail after three seconds."
  (let ((end (+ (float-time) 3)))
    (while (and (not (funcall pred)) (< (float-time) end))
      (accept-process-output nil 0.02))
    (should (funcall pred))))

(defun neomoon-stub-say (line)
  "Send LINE, a string, to the client."
  (process-send-string neomoon-stub-client (concat line "\n")))

(defun neomoon-stub-snap (state seq &optional epoch base v)
  "A snapshot line of the wire STATE at SEQ."
  (json-serialize `((type . "snapshot") (v . ,(or v 1)) (epoch . ,(or epoch "e1"))
                    (seq . ,seq) (blocks_base . ,(or base 0)) (state . ,state))))

(defun neomoon-stub-delta (seq op path value &optional epoch)
  "A delta line, of EPOCH when given."
  (json-serialize `((type . "delta") (seq . ,seq) (op . ,op) (path . ,path)
                    (value . ,value) ,@(and epoch `((epoch . ,epoch))))))

(defmacro neomoon-stub-with (&rest body)
  "Run BODY with a fresh replica, a stub server and `sock' naming its socket."
  (declare (indent 0))
  `(let* ((neomoon-state--docs (make-hash-table :test #'equal))
          (neomoon-state--dirty nil) (neomoon-state--subs nil)
          (neomoon-shim--conns (make-hash-table :test #'equal))
          (dir (make-temp-file "nmshim" t)) (sock (expand-file-name "s" dir))
          (server (make-network-process
                   :name "neomoon-stub" :server t :family 'local :service sock
                   :noquery t :coding 'utf-8
                   :filter (lambda (_p s)
                             (dolist (l (split-string s "\n" t))
                               (let ((msg (neomoon-state-decode l)))
                                 (push msg neomoon-stub-got)
                                 (when neomoon-stub-answer (funcall neomoon-stub-answer msg)))))
                   :log (lambda (_s c _m) (setq neomoon-stub-client c)))))
     (setq neomoon-stub-got nil neomoon-stub-client nil neomoon-stub-answer nil)
     (neomoon-stub-reset)
     (unwind-protect (progn ,@body)
       (neomoon-shim-disconnect "r")
       (delete-process server)
       (delete-directory dir t))))

(defun neomoon-stub-join (sock &optional state)
  "Connect role r to SOCK, answer its hello with a snapshot of STATE at seq 0."
  (neomoon-shim-connect "r" sock)
  (neomoon-stub-wait (lambda () (and neomoon-stub-client neomoon-stub-got)))
  (neomoon-stub-say (neomoon-stub-snap
                (neomoon-stub-wire
                 (or state "{\"session\":{\"v\":1},\"blocks\":[{\"id\":\"a\",\"text\":\"ab\"}]}"))
                0))
  (neomoon-stub-wait (lambda () (neomoon-get "session/r"))))

(defun neomoon-stub-seq ()
  "The seq the replica of r holds, -1 while it waits for a snapshot."
  (or (plist-get (neomoon-state-meta "session/r") :seq) -1))

;;; The owner: set `neomoon-stub-answer' to `neomoon-stub-owner' to play the broker.

(defvar neomoon-stub-mode 'on
  "How the owner answers input: `on', `off' (input disabled) or `mute' (acts, sends no ack).")
(defvar neomoon-stub-acts nil "The ops the owner acted on, newest first.")
(defvar neomoon-stub-acks nil "The ack of each id the owner has seen, as (ID . ACK).")
(defvar neomoon-stub-next 1 "The seq of the next delta the owner sends.")

(defun neomoon-stub-reset ()
  "Forget what the owner did, and number its next delta 1."
  (setq neomoon-stub-mode 'on neomoon-stub-acts nil neomoon-stub-acks nil neomoon-stub-next 1))

(defun neomoon-stub-owner (msg)
  "Play the broker for MSG: act once per id, answer a seen id again, refuse when off.
A say adds a user block, an approve or deny sets permission 0 (the effect is a delta)."
  (let ((op (alist-get 'op msg)) (id (alist-get 'id msg)))
    (when (member op '("say" "interrupt" "background" "stop" "rewind" "approve" "deny"))
      (let ((ack (cond ((eq neomoon-stub-mode 'off)
                        `((type . "ack") (id . ,id) (ok . :false) (error . "input disabled")))
                       ((cdr (assoc id neomoon-stub-acks)))
                       (t (push msg neomoon-stub-acts)
                          (pcase op
                            ("say" (neomoon-stub--effect "add" "/blocks"
                                                    `((id . ,(format "u%d" (length neomoon-stub-acts)))
                                                      (type . "user") (text . ,(alist-get 'text msg))
                                                      (device . ,(or (alist-get 'device msg) ""))
                                                      (state . "closed"))))
                            ("approve" (neomoon-stub--effect "set" "/permissions/0/state" "allowed"))
                            ("deny" (neomoon-stub--effect "set" "/permissions/0/state" "denied")))
                          (let ((a `((type . "ack") (id . ,id) (ok . t))))
                            (push (cons id a) neomoon-stub-acks)
                            a)))))
        (unless (eq neomoon-stub-mode 'mute) (neomoon-stub-say (json-serialize ack)))))))

(defun neomoon-stub--effect (op path value)
  "Send the delta that is the effect of an op."
  (neomoon-stub-say (neomoon-stub-delta neomoon-stub-next op path value))
  (cl-incf neomoon-stub-next))

(provide 'neomoon-test-stub)
;;; neomoon-test-stub.el ends here
