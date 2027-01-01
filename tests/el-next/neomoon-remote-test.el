;;; neomoon-remote-test.el --- Tests of neomoon-remote.el: the link, the client, the offline start, the telemetry and the update -*- lexical-binding: t -*-

(require 'ert)
(require 'cl-lib)
(require 'neomoon)
(require 'neomoon-link)
(require 'neomoon-talk)
(require 'neomoon-transcript)
(require 'text-property-search)
(require 'neomoon-board)
(require 'neomoon-hosts)
(require 'neomoon-remote)
(require 'nm-boot-test-util)

;;;; The link: the transport against a scripted gateway

;; The request function is replaced by a queue: each request waits for the
;; test to answer it, as the gateway would, so the loop of polls and the
;; acks of ops are driven one step at a time.


(defvar neomoon-remote-link-test--queue nil "Requests not answered yet, oldest last.")

(defun neomoon-remote-link-test--request (method path body _secs callback)
  "Queue the request instead of sending it."
  (push (list method path body callback) neomoon-remote-link-test--queue))

(defun neomoon-remote-link-test--answer (code text &optional method)
  "Answer the oldest request (of METHOD) with CODE and TEXT, a body or a reason."
  (let ((req (car (last (seq-filter (lambda (r) (or (null method) (equal (car r) method)))
                                    neomoon-remote-link-test--queue)))))
    (setq neomoon-remote-link-test--queue (delq req neomoon-remote-link-test--queue))
    (funcall (nth 3 req) (if code (cons code (cons text "")) (cons nil text)))
    req))

(defmacro neomoon-remote-link-test--with (&rest body)
  "Run BODY with a fresh replica, a scripted gateway and a temporary root."
  (declare (indent 0))
  `(let* ((neomoon-state--docs (make-hash-table :test #'equal))
          (neomoon-state--dirty nil) (neomoon-state--subs nil)
          (neomoon-shim--conns (make-hash-table :test #'equal))
          (neomoon-remote-link--cells (make-hash-table :test #'eq))
          (neomoon-remote-link-mux nil) (neomoon-remote-link--home (neomoon-remote-peer--make))
          (neomoon-remote-link--via (make-hash-table :test #'eq))
          (neomoon-op--inflight (make-hash-table :test #'equal))
          (neomoon-op--resumed (make-hash-table :test #'equal))
          (neomoon-root (make-temp-file "nmpl" t))
          (neomoon-remote-link-url "https://gw.invalid/neomoon-gateway/")
          (neomoon-remote-link-key "k")
          (neomoon-transport 'remote)
          (neomoon-remote-link-request-function #'neomoon-remote-link-test--request)
          (neomoon-remote-link-test--queue nil))
     (unwind-protect (progn (neomoon-op-restore) ,@body)
       (neomoon-shim-disconnect "m")
       (delete-directory neomoon-root t))))

(defconst neomoon-remote-link-test--snap
  "{\"type\":\"snapshot\",\"epoch\":\"e1\",\"seq\":3,\"v\":1,\"state\":{\"session\":{\"v\":1},\"blocks\":[]}}\n")

(ert-deftest neomoon-remote-link-follows-with-the-cursor-and-applies-deltas ()
  (neomoon-remote-link-test--with
    (neomoon-shim-connect "m")
    (let ((req (neomoon-remote-link-test--answer 200 neomoon-remote-link-test--snap)))
      (should (equal (car req) "GET"))
      (should-not (string-match-p "since" (cadr req)))
      ;; every poll is a hello: it names the shim's own kinds and schema
      ;; the first snapshot of a session is asked for its newest turns only
      (should (string-suffix-p (format "&kinds=%s&schema=%d&window=3" (string-join (neomoon-shim-kinds) ",")
                                       neomoon-shim-schema)
                               (cadr req)))
      (should (string-match-p "\\`[a-z/?=&0-9.,]+\\'" (cadr req))))
    (should (eq (neomoon-get "ui/shim/m" 'state) 'live))
    (should (string-match-p "since=e1-3" (cadr (car neomoon-remote-link-test--queue))))
    (neomoon-remote-link-test--answer
     200 "{\"type\":\"delta\",\"seq\":4,\"op\":\"add\",\"path\":\"/blocks\",\"value\":{\"text\":\"hi\"}}\n")
    (should (equal (neomoon-get "session/m" 'blocks 0 'text) "hi"))
    (neomoon-remote-link-test--answer 204 "")
    (should (string-match-p "since=e1-4" (cadr (car neomoon-remote-link-test--queue))))))

(ert-deftest neomoon-remote-link-draws-the-newest-turns-first-then-fills-in ()
  "The first snapshot is windowed; the plain one follows and replaces it; a resume or a
document other than a session asks for no window."
  (neomoon-remote-link-test--with
    (let (later)
      (cl-letf (((symbol-function 'neomoon-defer) (lambda (fn &rest _) (push fn later))))
        (neomoon-shim-connect "m")
        (neomoon-shim-connect "tasks" nil "tasks")
        (let ((reqs (reverse neomoon-remote-link-test--queue)))
          (should (string-match-p "&window=3" (cadr (car reqs))))
          (should-not (string-match-p "window" (cadr (cadr reqs)))))
        (neomoon-remote-link-test--answer 200 neomoon-remote-link-test--snap)
        (neomoon-remote-link-test--answer 200 "{\"type\":\"snapshot\",\"epoch\":\"e2\",\"seq\":1,\"state\":{}}\n")
        (should (= (length later) 1))
        ;; the view is live on the newest turns; the older ones are asked for after a moment
        (should (eq (neomoon-get "ui/shim/m" 'state) 'live))
        (should (= (length later) 1))
        (funcall (car later))
        (let ((req (pop neomoon-remote-link-test--queue))) ; the newest: the plain snapshot's
          (should-not (string-match-p "since\\|window" (cadr req)))
          (funcall (nth 3 req)
                   (cons 200 (cons (replace-regexp-in-string
                                    "\"blocks\":\\[\\]" "\"blocks\":[{\"text\":\"old\"}]"
                                    neomoon-remote-link-test--snap)
                                   ""))))
        (should (equal (neomoon-get "session/m" 'blocks 0 'text) "old"))
        ;; the fill is asked once: a plain snapshot, with no window and no cursor
        (should-not (cl-find-if (lambda (r) (string-match-p "window" (cadr r)))
                                neomoon-remote-link-test--queue))))))

(ert-deftest neomoon-remote-link-a-say-is-composed-and-acked ()
  "A say goes to the gateway's compose action, not to the role's socket, where input is off."
  (neomoon-remote-link-test--with
    (neomoon-shim-connect "m")
    (neomoon-remote-link-test--answer 200 neomoon-remote-link-test--snap)
    (let ((id (neomoon-op-say "m" "héllo")))
      (should (neomoon-op-list "m"))
      (let* ((req (nth 0 (last neomoon-remote-link-test--queue 2)))
             (body (json-parse-string (nth 2 req) :object-type 'alist)))
        (should (equal (car req) "POST"))
        (should (equal (cadr req) "act"))
        (should (equal (alist-get 'id body) id))
        (should (equal (alist-get 'kind body) "compose"))
        (should (equal (alist-get 'role (alist-get 'args body)) "m"))
        (should (equal (alist-get 'text (alist-get 'args body)) "héllo"))
        (should-not (assq 'spoken (alist-get 'args body))))
      (neomoon-remote-link-test--answer 200 "{\"ok\":true}" "POST")
      (should (equal (mapcar (lambda (r) (alist-get 'state r)) (neomoon-op-list "m")) '(queued)))
      (neomoon-op-say "m" "right it down" nil '(spoken . t))
      (let ((body (json-parse-string (nth 2 (nth 0 (last neomoon-remote-link-test--queue 2))) :object-type 'alist)))
        (should (equal (alist-get 'spoken (alist-get 'args body)) "true"))))))

(defconst neomoon-remote-link-test--say-contract
  (expand-file-name "../contract/remote-say.json" (file-name-directory (or load-file-name buffer-file-name))))

(ert-deftest neomoon-remote-link-a-say-is-what-the-gateway-composes ()
  "The action a say posts is the one tests/contract/remote-say.json records; the gateway's
TestRemoteSayReachesTheRole delivers that file's action to the role's inbox."
  (neomoon-remote-link-test--with
    (neomoon-shim-connect "manager")
    (neomoon-remote-link-test--answer 200 neomoon-remote-link-test--snap)
    (let* ((want (alist-get 'act (with-temp-buffer
                                   (insert-file-contents neomoon-remote-link-test--say-contract)
                                   (json-parse-string (buffer-string) :object-type 'alist))))
           (id (neomoon-op-say "manager" (alist-get 'text (alist-get 'args want))))
           (body (json-parse-string (nth 2 (nth 0 (last neomoon-remote-link-test--queue 2))) :object-type 'alist)))
      (setq body (assq-delete-all 'ts body))
      (should (equal (assq-delete-all 'id body) (assq-delete-all 'id (copy-alist want))))
      (should (equal (alist-get 'id body) id)))))

(ert-deftest neomoon-remote-link-a-refusal-shows-and-link-loss-keeps-the-say ()
  (neomoon-remote-link-test--with
    (neomoon-shim-connect "m")
    (neomoon-remote-link-test--answer 200 neomoon-remote-link-test--snap)
    (let ((id (neomoon-op-say "m" "one")))
      (neomoon-remote-link-test--answer
       200 "{\"ok\":false,\"error\":\"denied\"}" "POST")
      (should (equal (alist-get 'error (car (neomoon-op-list "m"))) "denied"))
      (neomoon-op-discard id))
    ;; the poll fails: the reason is state, and a say made now waits
    (neomoon-remote-link-test--answer nil "cannot connect to the gateway")
    (should (eq (neomoon-get "ui/shim/m" 'state) 'down))
    (should (string-match-p "cannot connect" (neomoon-get "ui/shim/m" 'text)))
    (with-current-buffer (neomoon-talk-compose-open "m")
      (should (string-match-p "link down: cannot connect" (neomoon-talk-compose-status))))
    (neomoon-op-say "m" "two")
    (let ((rec (car (neomoon-op-list "m"))))
      (should (eq (alist-get 'state rec) 'pending))
      (should (string-match-p "two" (with-temp-buffer
                                      (insert-file-contents (neomoon-ui-file "ops"))
                                      (buffer-string)))))
    ;; retry now opens a new poll, from the cursor held
    (setq neomoon-remote-link-test--queue nil)
    (neomoon-shim-retry "m")
    (should (string-match-p "since=e1-3" (cadr (car neomoon-remote-link-test--queue))))))

(ert-deftest neomoon-remote-link-a-key-the-gateway-refuses-says-so ()
  (neomoon-remote-link-test--with
    (neomoon-shim-connect "m")
    (neomoon-remote-link-test--answer 401 "unknown device key")
    (should (eq (neomoon-get "ui/shim/m" 'state) 'down))
    (should (string-match-p "pair again" (neomoon-get "ui/shim/m" 'text)))))

(ert-deftest neomoon-remote-link-the-sentinel-takes-the-process-and-its-event ()
  ;; Emacs calls a sentinel with (PROC EVENT): a finished process is left alone
  (let ((proc (make-pipe-process :name "neomoon-remote-link-test" :noquery t)))
    (unwind-protect
        (progn (process-put proc 'done t)
               (should (neomoon-remote-link--step proc "open\n")))
      (delete-process proc))))

(ert-deftest neomoon-remote-link-a-real-request-reaches-a-server-and-brings-its-answer ()
  ;; the request itself, not the scripted queue: connect, send, read, parse
  (let* (got reply
         (server (make-network-process
                  :name "neomoon-remote-link-test-server" :server t :host "127.0.0.1" :service t
                  :family 'ipv4 :noquery t :coding 'binary
                  :filter (lambda (p s)
                            (setq got (concat got s))
                            (when (string-search "\r\n\r\n" got)
                              (process-send-string p "HTTP/1.0 200 OK\r\nX-Neomoon-Cursor: e1-1\r\n\r\nhello\n")
                              (delete-process p)))))
         (neomoon-remote-link-url (format "http://127.0.0.1:%d/neomoon-gateway/" (process-contact server :service)))
         (neomoon-remote-link-key "k"))
    (unwind-protect
        (progn
          (neomoon-remote-link--http "GET" "state/tasks?wait=0" nil 10 (lambda (r) (setq reply r)))
          (with-timeout (10 (ert-fail "no answer")) (while (not reply) (accept-process-output nil 0.05)))
          (should (eql (car reply) 200))
          (should (equal (cadr reply) "hello\n"))
          (should (string-match-p "\\`GET /neomoon-gateway/state/tasks\\?wait=0 HTTP/1.0\r\n" got))
          (should (string-match-p "X-Neomoon-Key: k\r\n" got)))
      (delete-process server))))

(ert-deftest neomoon-remote-link-http-calls-back-when-connect-signals ()
  (let (reply)
    (cl-letf (((symbol-function 'neomoon-remote-link--connect)
               (lambda (&rest _) (error "Network is unreachable"))))
      (neomoon-remote-link--http "GET" "client/bundle/manifest" nil 10 (lambda (r) (setq reply r))))
    (with-timeout (5 (ert-fail "no callback")) (while (not reply) (accept-process-output nil 0.05)))
    (should (null (car reply)))
    (should (string-match-p "Network is unreachable" (cdr reply)))))

(ert-deftest neomoon-remote-link-follows-a-document-that-is-no-session ()
  (neomoon-remote-link-test--with
    (unwind-protect
        (progn
          (neomoon-shim-connect "tasks" nil "tasks")
          (let ((req (neomoon-remote-link-test--answer
                      200 "{\"type\":\"snapshot\",\"epoch\":\"d1\",\"seq\":0,\"v\":1,\"state\":{\"tasks\":{}}}\n")))
            (should (string-prefix-p "state/tasks?" (cadr req))))
          (should (eq (neomoon-get "ui/shim/tasks" 'state) 'live))
          (neomoon-remote-link-test--answer
           200 "{\"type\":\"delta\",\"seq\":1,\"op\":\"set\",\"path\":\"/tasks/t1\",\"value\":{\"id\":\"t1\"}}\n")
          (should (equal (neomoon-get "tasks" 'tasks 't1 'id) "t1"))
          (should (string-match-p "state/tasks.*since=d1-1" (cadr (car neomoon-remote-link-test--queue))))
          ;; no socket at the owner: the document is absent, with the reason as state
          (neomoon-remote-link-test--answer 404 "no such document")
          (should (eq (neomoon-get "ui/shim/tasks" 'state) 'absent))
          (should (string-match-p "no such document" (neomoon-get "ui/shim/tasks" 'text))))
      (neomoon-shim-disconnect "tasks"))))

(ert-deftest neomoon-remote-link-a-request-that-cannot-start-ends-in-down-not-in-silence ()
  ;; the network is gone when the poll is renewed: the loop must not die
  (neomoon-remote-link-test--with
    (neomoon-shim-connect "m")
    (let ((neomoon-remote-link-request-function
           (lambda (&rest _) (error "Network is unreachable"))))
      (neomoon-remote-link-test--answer 200 neomoon-remote-link-test--snap))
    (should (eq (neomoon-get "ui/shim/m" 'state) 'down))
    (should (string-match-p "unreachable" (neomoon-get "ui/shim/m" 'text)))
    ;; the link comes back: retry opens a poll from the cursor, a snapshot makes it live
    (setq neomoon-remote-link-test--queue nil)
    (neomoon-shim-retry "m")
    (should (string-match-p "since=e1-3" (cadr (car neomoon-remote-link-test--queue))))
    (neomoon-remote-link-test--answer 200 neomoon-remote-link-test--snap)
    (should (eq (neomoon-get "ui/shim/m" 'state) 'live))))

(ert-deftest neomoon-remote-link-a-wake-or-network-change-retries-at-once ()
  (neomoon-remote-link-test--with
    (neomoon-shim-connect "m")
    (neomoon-remote-link-test--answer nil "cannot connect")
    (should (eq (neomoon-get "ui/shim/m" 'state) 'down))
    (setq neomoon-remote-link-test--queue nil)
    (cl-letf (((symbol-function 'neomoon-defer) (lambda (fn &rest _) (funcall fn))))
      (neomoon-remote-link-nudge))
    (should (= 1 (length neomoon-remote-link-test--queue)))))

;;; The one channel

(defvar neomoon-remote-link-test--streams nil "The streams opened, newest first: (PATH ON-LINE ON-END).")

(defun neomoon-remote-link-test--stream (path on-line on-end)
  "A fake stream: remember it, the test plays the gateway."
  (push (list path on-line on-end) neomoon-remote-link-test--streams)
  #'ignore)

(defmacro neomoon-remote-link-test--mux (&rest body)
  "Run BODY with the channel on, a fake stream and a scripted request function."
  (declare (indent 0))
  `(neomoon-remote-link-test--with
     (let ((neomoon-remote-link-mux t)
           (neomoon-remote-link-stream-function #'neomoon-remote-link-test--stream)
           (neomoon-remote-link-test--streams nil) (neomoon-remote-link-push-functions nil))
       (unwind-protect (progn ,@body)
         (neomoon-shim-disconnect "tasks")
         (neomoon-sched-cancel 'neomoon-remote-link-mux-hello)
         (neomoon-sched-cancel 'neomoon-remote-link-mux-flush)))))

(defun neomoon-remote-link-test--down (&rest lines)
  "The gateway of the newest stream says LINES."
  (dolist (l lines) (funcall (nth 1 (car neomoon-remote-link-test--streams)) l)))

(defun neomoon-remote-link-test--frame (doc epoch seq line)
  "The gateway's frame of DOC carrying the owner's LINE."
  (format "{\"doc\":\"%s\",\"epoch\":\"%s\",\"seq\":%d,\"line\":%s}" doc epoch seq (string-trim line)))

(defun neomoon-remote-link-test--posted ()
  "The frames of the oldest unanswered POST to mux/up, decoded; the request is answered."
  (let ((req (car (last (seq-filter (lambda (r) (string-prefix-p "mux/up" (cadr r)))
                                    neomoon-remote-link-test--queue)))))
    (neomoon-remote-link-test--answer 200 "{\"ok\":true}" "POST")
    (alist-get 'frames (json-parse-string (nth 2 req) :object-type 'alist :array-type 'list))))

(ert-deftest neomoon-remote-link-mux-one-connection-carries-every-document ()
  (neomoon-remote-link-test--mux
    (neomoon-shim-connect "m")
    (neomoon-shim-connect "tasks" nil "tasks")
    (should (= 1 (length neomoon-remote-link-test--streams)))
    (should (equal (car (car neomoon-remote-link-test--streams)) "mux?caps=mux&v=1"))
    (should-not neomoon-remote-link-test--queue)       ; no poll of any document
    (neomoon-remote-link-test--down "{\"type\":\"hello\",\"mux\":1,\"sid\":\"s1\"}")
    (should (neomoon-remote-link-mux-p))
    (let ((frames (neomoon-remote-link-test--posted)))
      (should (equal (sort (mapcar (lambda (f) (alist-get 'doc f)) frames) #'string<)
                     '("session/m" "tasks")))
      (should (equal (alist-get 'k (car frames)) "sub"))
      (should (equal (alist-get 'kinds (car frames)) (string-join (neomoon-shim-kinds) ","))))
    (neomoon-remote-link-test--down
     (neomoon-remote-link-test--frame "session/m" "e1" 3 neomoon-remote-link-test--snap)
     (neomoon-remote-link-test--frame "tasks" "e9" 1
                                "{\"type\":\"snapshot\",\"epoch\":\"e9\",\"seq\":1,\"v\":1,\"state\":{\"tasks\":{}}}")
     (neomoon-remote-link-test--frame
      "session/m" "e1" 4
      "{\"type\":\"delta\",\"epoch\":\"e1\",\"seq\":4,\"op\":\"add\",\"path\":\"/blocks\",\"value\":{\"text\":\"hi\"}}"))
    (should (equal (neomoon-get "session/m" 'blocks 0 'text) "hi"))
    (should (eq (neomoon-get "ui/shim/m" 'state) 'live))
    (should (eq (neomoon-get "ui/shim/tasks" 'state) 'live))
    ;; a say is one compose action on the channel and its ack comes back on the stream
    (let ((id (neomoon-op-say "m" "héllo")))
      (neomoon-remote-link--mux-flush)
      (let ((f (car (neomoon-remote-link-test--posted))))
        (should (equal (alist-get 'k f) "act"))
        (should (equal (alist-get 'id (alist-get 'body f)) id))
        (should (equal (alist-get 'kind (alist-get 'body f)) "compose"))
        (should (equal (alist-get 'role (alist-get 'args (alist-get 'body f))) "m")))
      (neomoon-remote-link-test--down (format "{\"type\":\"ack\",\"id\":\"%s\",\"ok\":true}" id))
      (should (equal (mapcar (lambda (r) (alist-get 'state r)) (neomoon-op-list "m")) '(queued))))
    ;; telemetry rides the channel too
    (neomoon-remote-link-act '((id . "a1") (kind . "telemetry")))
    (neomoon-remote-link--mux-flush)
    (should (equal (alist-get 'k (car (neomoon-remote-link-test--posted))) "act"))
    (should-not (seq-filter (lambda (r) (equal (car r) "GET")) neomoon-remote-link-test--queue))
    (should (= 1 (length neomoon-remote-link-test--streams)))
    ;; an action whose reply is wanted is posted: the channel's ack carries none
    (let (got)
      (neomoon-remote-link-act '((id . "a2") (kind . "api")) (lambda (r) (setq got r)))
      (neomoon-remote-link-test--answer 200 "{\"ok\":true,\"reply\":\"\\\"ok\\\\nr3\\\"\\n\"}" "POST")
      (should (equal got "\"ok\\nr3\"\n"))
      (neomoon-remote-link-act '((id . "a3") (kind . "api")) (lambda (r) (setq got r)))
      (neomoon-remote-link-test--answer nil "down" "POST")
      (should-not got))))

(ert-deftest neomoon-remote-link-mux-resumes-each-document-from-its-cursor ()
  (neomoon-remote-link-test--mux
    (neomoon-shim-connect "m")
    (neomoon-remote-link-test--down "{\"type\":\"hello\",\"mux\":1,\"sid\":\"s1\"}"
                              (neomoon-remote-link-test--frame "session/m" "e1" 3 neomoon-remote-link-test--snap)
                              (neomoon-remote-link-test--frame
                               "session/m" "e1" 4
                               "{\"type\":\"delta\",\"epoch\":\"e1\",\"seq\":4,\"op\":\"add\",\"path\":\"/blocks\",\"value\":{\"text\":\"hi\"}}"))
    (neomoon-remote-link-test--posted)
    ;; the stream drops: the link shows down, and a wake opens it again at once
    (funcall (nth 2 (car neomoon-remote-link-test--streams)) nil "the gateway closed the channel")
    (should (eq (neomoon-get "ui/shim/m" 'state) 'down))
    (should-not (neomoon-remote-peer-chan neomoon-remote-link--home))
    (neomoon-shim-retry "m")
    (should (= 2 (length neomoon-remote-link-test--streams)))
    (neomoon-remote-link-test--down "{\"type\":\"hello\",\"mux\":1,\"sid\":\"s2\"}")
    (let ((f (car (neomoon-remote-link-test--posted))))
      (should (equal (alist-get 'doc f) "session/m"))
      (should (equal (alist-get 'since f) "e1-4")))
    ;; the owner closing one document is a loss of that document only
    (neomoon-remote-link-test--down "{\"type\":\"lost\",\"doc\":\"session/m\",\"why\":\"the owner closed the connection\"}")
    (should (eq (neomoon-get "ui/shim/m" 'state) 'down))))

(ert-deftest neomoon-remote-link-mux-falls-back-to-the-poll-when-the-gateway-has-none ()
  (neomoon-remote-link-test--mux
    (neomoon-shim-connect "m")
    (funcall (nth 2 (car neomoon-remote-link-test--streams)) 404 "the gateway answered 404")
    (should (neomoon-remote-peer-mux-off neomoon-remote-link--home))
    (should (eq (neomoon-get "ui/shim/m" 'state) 'down))
    (neomoon-shim-retry "m")
    (should (= 1 (length neomoon-remote-link-test--streams)))
    (should (string-prefix-p "state/session/m" (cadr (car neomoon-remote-link-test--queue))))
    (neomoon-remote-link-test--answer 200 neomoon-remote-link-test--snap)
    (should (eq (neomoon-get "ui/shim/m" 'state) 'live))
    ;; a wake forgets that the gateway had none
    (let ((defer (symbol-function 'neomoon-defer)))
      (cl-letf (((symbol-function 'neomoon-defer)
                 (lambda (fn &optional secs name)
                   (if (eq name 'neomoon-remote-link-nudge) (funcall fn) (funcall defer fn secs name)))))
        (neomoon-remote-link-nudge)))
    (should-not (neomoon-remote-peer-mux-off neomoon-remote-link--home))
    (should (= 2 (length neomoon-remote-link-test--streams)))))

(ert-deftest neomoon-remote-link-mux-a-silent-gateway-is-a-gateway-without-a-channel ()
  (neomoon-remote-link-test--mux
    (neomoon-shim-connect "m")
    (neomoon-remote-link--mux-ended (neomoon-remote-peer-chan neomoon-remote-link--home) 'silent "no hello")
    (should (neomoon-remote-peer-mux-off neomoon-remote-link--home))
    (neomoon-shim-retry "m")
    (should (string-prefix-p "state/session/m" (cadr (car neomoon-remote-link-test--queue))))))

(ert-deftest neomoon-remote-link-a-missing-document-is-absent-not-a-link-down ()
  (neomoon-remote-link-test--mux
    (neomoon-shim-connect "m")
    (neomoon-shim-connect "stage" nil "stage")
    (neomoon-remote-link-test--down "{\"type\":\"hello\",\"mux\":1,\"sid\":\"s1\"}"
                              (neomoon-remote-link-test--frame "session/m" "e1" 3 neomoon-remote-link-test--snap)
                              "{\"type\":\"lost\",\"doc\":\"stage\",\"why\":\"no such document\",\"absent\":true}")
    (should (eq (neomoon-get "ui/shim/stage" 'state) 'absent))
    (should (eq (neomoon-get "ui/shim/m" 'state) 'live))
    (should (neomoon-remote-link-mux-p))                       ; the channel is untouched
    (should-not (string-match-p "link" (neomoon-link-strip)))   ; nothing is said of the link
    ;; the same for the per-document poll of a gateway that answers 404
    (neomoon-shim-disconnect "m")
    (neomoon-shim-disconnect "stage")
    (let ((neomoon-remote-link-mux nil))
      (neomoon-shim-connect "stage" nil "stage")
      (neomoon-remote-link-test--answer 404 "no such document")
      (should (eq (neomoon-get "ui/shim/stage" 'state) 'absent))
      (should-not (string-match-p "link" (neomoon-link-strip))))
    ;; a lost one (owner refused) still is a link down
    (neomoon-shim-disconnect "stage")
    (neomoon-shim-connect "m")
    (neomoon-remote-link-test--down "{\"type\":\"hello\",\"mux\":1,\"sid\":\"s2\"}"
                              "{\"type\":\"lost\",\"doc\":\"session/m\",\"why\":\"x\",\"absent\":false}")
    (should (string-match-p "link down" (neomoon-link-strip)))))

(ert-deftest neomoon-remote-link-mux-pushes-roles-and-versions ()
  (neomoon-remote-link-test--mux
    (let (pushed)
      (add-hook 'neomoon-remote-link-push-functions (lambda (type v) (push (cons type v) pushed)))
      (neomoon-shim-connect "m")
      (neomoon-remote-link-test--down "{\"type\":\"hello\",\"mux\":1,\"sid\":\"s1\"}"
                                "{\"type\":\"roles\",\"roles\":[\"manager\",\"scout\"]}"
                                "{\"type\":\"bundle\",\"version\":\"abc\"}"
                                "{\"type\":\"upgrade\"}"
                                "{\"type\":\"check\"}"
                                "{\"type\":\"ping\"}")
      (should (equal (reverse pushed) '(("roles" "manager" "scout") ("bundle" . "abc") ("upgrade") ("check"))))
      ;; the roles ask of neomoon-remote is answered from the push, not by a request
      (let (got)
        (neomoon-remote-link--request "GET" "roles" nil 15 (lambda (r) (setq got r)))
        (should (equal (car got) 200))
        (should (equal (alist-get 'roles (neomoon-state-decode (cadr got))) '("manager" "scout"))))
      (should-not (seq-filter (lambda (r) (equal (cadr r) "roles")) neomoon-remote-link-test--queue)))))

(ert-deftest neomoon-remote-link-timeout-is-re-armed ()
  "A line moves the stream's deadline: the first one does not stand."
  (let ((p (make-pipe-process :name "neomoon-remote-link-test" :noquery t)))
    (unwind-protect
        (progn
          (neomoon-remote-link--timeout p 20)
          (neomoon-remote-link--timeout p 45)
          (let ((timer (gethash (list 'neomoon-remote-link p) neomoon-sched--pending)))
            (should (> (float-time (time-subtract (timer--time timer) nil)) 30))))
      (neomoon-sched-cancel (list 'neomoon-remote-link p))
      (delete-process p))))

(ert-deftest neomoon-remote-link-stream-joins-lines-across-chunks ()
  "A line cut over several chunks arrives whole, once, in order."
  (let ((p (make-pipe-process :name "neomoon-remote-link-test" :noquery t)) got)
    (unwind-protect
        (progn
          (process-put p 'on-line (lambda (l) (push l got)))
          (dolist (s '("ab" "c" "d\nef" "" "g\n\nh"))
            (neomoon-remote-link--stream-lines p s))
          (should (equal (reverse got) '("abcd" "efg")))
          (neomoon-remote-link--stream-lines p "\n")
          (should (equal (car got) "h")))
      (delete-process p))))

(ert-deftest neomoon-remote-link-a-chunk-of-frames-flushes-once ()
  "Every document frame of one chunk is applied, then the replica flushes once."
  (let* ((p (make-pipe-process :name "neomoon-remote-link-test" :noquery t))
         (chan (neomoon-remote-link--chan-make :subs (make-hash-table :test #'equal)
                                          :acks (make-hash-table :test #'equal)))
         (conn (neomoon-shim--conn-make :role "m")) (fed 0) (flushes 0)
         (count-fed (lambda (&rest _) (cl-incf fed)))
         (count-flush (lambda () (cl-incf flushes))))
    (puthash "session/m" conn (neomoon-remote-link--chan-subs chan))
    (advice-add 'neomoon-shim-line :before count-fed)
    (advice-add 'neomoon-state-flush :before count-flush)
    (unwind-protect
        (progn
          (process-put p 'on-line (lambda (l) (neomoon-remote-link--mux-line chan l)))
          (neomoon-remote-link--stream-lines
           p (mapconcat (lambda (i) (format "{\"doc\":\"session/m\",\"epoch\":\"e\",\"seq\":%d,\"line\":{\"type\":\"notice\"}}\n" i))
                        '(1 2 3) ""))
          (should (= fed 3))
          (should (= flushes 1)))
      (advice-remove 'neomoon-shim-line count-fed)
      (advice-remove 'neomoon-state-flush count-flush)
      (delete-process p))))



;;;; Side links: a host paired beside home, followed over its own tunnel

(defvar neomoon-remote-side-test--queue nil "Requests not answered: (HOST METHOD PATH BODY CALLBACK), newest first.")
(defvar neomoon-remote-side-test--down nil "The links that cannot be reached: host names, `home' for home.")
(defvar neomoon-remote-side-test--links nil "What `neomoon-boot-sides' says.")

(defun neomoon-remote-side-test--request (method path body _secs callback)
  "Queue the request with the link it goes over; one that is down fails at once."
  (let ((host (neomoon-remote-peer-host (or neomoon-remote-link--current neomoon-remote-link--home))))
    (push (list host method path body callback) neomoon-remote-side-test--queue)
    (when (member (or host 'home) neomoon-remote-side-test--down)
      (funcall callback (cons nil "cannot connect to the gateway")))))

(defun neomoon-remote-side-test--answer (host prefix code text)
  "Answer the oldest request to HOST (nil: home) whose path starts with PREFIX."
  (let ((req (car (last (seq-filter (lambda (r) (and (equal (car r) host) (string-prefix-p prefix (nth 2 r))))
                                    neomoon-remote-side-test--queue)))))
    (unless req (error "No %s to %s among %S" prefix host (mapcar (lambda (r) (list (car r) (nth 2 r))) neomoon-remote-side-test--queue)))
    (setq neomoon-remote-side-test--queue (delq req neomoon-remote-side-test--queue))
    (funcall (nth 4 req) (if code (cons code (cons text "")) (cons nil text)))
    req))

(defun neomoon-remote-side-test--paths (host)
  "The paths of the requests not answered to HOST."
  (mapcar (lambda (r) (nth 2 r)) (seq-filter (lambda (r) (equal (car r) host)) neomoon-remote-side-test--queue)))

(defun neomoon-remote-side-test--conn (role)
  "The connection that follows ROLE."
  (gethash role neomoon-shim--conns))

(defmacro neomoon-remote-side-test--with (&rest body)
  "Run BODY on a device with a side link to the host laptop, a scripted gateway on each."
  (declare (indent 0))
  `(neomoon-remote-link-test--with
     (let* ((neomoon-remote-link--sides nil) (neomoon-remote--cached nil) (neomoon-roles nil)
            (neomoon-remote-dir (file-name-as-directory neomoon-root))
            (neomoon-remote-side-test--queue nil) (neomoon-remote-side-test--down nil)
            (neomoon-remote-side-test--links '(("laptop" :url "http://127.0.0.1:19443/" :key "kk")))
            (neomoon-remote-link-request-function #'neomoon-remote-side-test--request))
       (cl-letf (((symbol-function 'neomoon-boot-sides) (lambda () neomoon-remote-side-test--links))
                 ((symbol-function 'neomoon-defer) #'ignore)
                 ((symbol-function 'neomoon-idle) (lambda (fn &rest _) (funcall fn))))
         (unwind-protect (progn ,@body)
           (mapc #'neomoon-shim-disconnect (neomoon-shim-roles)))))))

(defun neomoon-remote-side-test--laptop-says (&rest keys)
  "Sync the side links and let laptop name KEYS as its roles."
  (neomoon-remote-sides-sync)
  (neomoon-remote-side-test--answer "laptop" "roles" 200 (json-serialize `((roles . ,(vconcat keys))))))

(defconst neomoon-remote-side-test--home-hosts
  '((self . "desktop") (hosts (laptop ((key . "old") (name . "Old"))) (vps ((key . "manager"))))
    (words "vps"))
  "Home's word of the other hosts, the side linked one among them.")

(ert-deftest neomoon-remote-side-a-role-opens-reads-and-sends-with-home-off ()
  (neomoon-remote-side-test--with
    (setq neomoon-remote-side-test--down '(home))
    (neomoon-remote-side-test--laptop-says "manager" "mechanic")
    (should (equal (neomoon-role-others) '("laptop:manager" "laptop:mechanic")))
    (should (neomoon-shim-words-p "laptop"))
    ;; opened as a plain role of laptop's gateway, applied to the device's own document
    (neomoon-remote-side-test--answer "laptop" "state/session/manager?" 200 neomoon-remote-link-test--snap)
    (should (eq (neomoon-get "ui/shim/laptop:manager" 'state) 'live))
    (should (equal (neomoon-get "session/laptop:manager" 'session 'v) 1))
    (neomoon-remote-link--get "laptop:manager" "result" "t1" #'ignore)
    (should (member "result?role=manager&id=t1" (neomoon-remote-side-test--paths "laptop")))
    (let* ((id (neomoon-op-say "laptop:manager" "hi there"))
           (req (neomoon-remote-side-test--answer "laptop" "act" 200 "{\"ok\":true}"))
           (body (json-parse-string (nth 3 req) :object-type 'alist)))
      (should (equal (alist-get 'id body) id))
      (should (equal (alist-get 'role (alist-get 'args body)) "manager"))
      (should (equal (alist-get 'text (alist-get 'args body)) "hi there")))
    (neomoon-shim-read "laptop:manager" "b1")
    (let ((body (json-parse-string (nth 3 (neomoon-remote-side-test--answer "laptop" "op" 200 "{\"type\":\"ack\",\"id\":\"x\",\"ok\":true}"))
                                   :object-type 'alist)))
      (should (equal (list (alist-get 'role body) (alist-get 'op body)) '("manager" "read"))))
    ;; home's own asks fail and take nothing of laptop away
    (neomoon-remote--roles-ask)
    (should (member "laptop:mechanic" (neomoon-role-others)))
    (should (neomoon-remote-side-test--conn "laptop:mechanic"))))

(ert-deftest neomoon-remote-side-home-works-with-the-side-host-off ()
  (neomoon-remote-side-test--with
    (neomoon-ui-set "hosts" '((self . "desktop") (hosts (laptop ((key . "manager") (name . "Kept")))) (words)))
    (setq neomoon-remote-side-test--down '("laptop"))
    (neomoon-remote-sides-sync)
    (neomoon-shim-connect "m")
    (neomoon-remote-side-test--answer nil "state/session/m?" 200 neomoon-remote-link-test--snap)
    (neomoon-op-say "m" "still here")
    (let ((body (json-parse-string (nth 3 (neomoon-remote-side-test--answer nil "act" 200 "{\"ok\":true}"))
                                   :object-type 'alist)))
      (should (equal (alist-get 'role (alist-get 'args body)) "m")))
    ;; laptop's roles stay as last known, and it is said where the user looks
    (should (equal (neomoon-role-others) '("laptop:manager")))
    (should (eq (neomoon-get "ui/shim/laptop:manager" 'state) 'down))
    (should (string-match-p "not connected" (nth 1 (car (neomoon-get "ui/links")))))
    ;; home's word of it, stale or new, is not used
    (neomoon-remote--hosts-sync neomoon-remote-side-test--home-hosts)
    (should (equal (neomoon-role-others) '("vps:manager" "laptop:manager")))
    (should (equal (alist-get 'name (neomoon-role-info "laptop:manager")) "Kept"))
    (should (equal (neomoon-get "ui/hosts" 'words) '("vps" "laptop")))
    (should (equal (neomoon-get "ui/hosts" 'self) "desktop"))))

(ert-deftest neomoon-remote-side-asks-a-silent-host-again-soon-then-less-often ()
  (neomoon-remote-side-test--with
    (let (waits)
      (cl-letf (((symbol-function 'neomoon-defer)
                 (lambda (_ &optional secs name) (when (equal name '(neomoon-remote-side-roles "laptop")) (push secs waits)))))
        (setq neomoon-remote-side-test--down '("laptop"))
        (neomoon-remote-sides-sync)
        (dotimes (_ 8) (neomoon-remote--side-ask "laptop"))
        (should (equal (reverse waits) '(1 2 4 8 16 32 60 60 60)))
        (setq neomoon-remote-side-test--down nil waits nil)
        (neomoon-remote--side-ask "laptop")
        (neomoon-remote-side-test--answer "laptop" "roles" 200 "{\"roles\":[]}")
        (should (equal waits '(60)))))))

(ert-deftest neomoon-remote-side-takes-over-a-role-that-went-through-home ()
  (neomoon-remote-side-test--with
    (let ((neomoon-remote-side-test--links nil))
      (neomoon-remote--hosts-sync neomoon-remote-side-test--home-hosts))
    (should (member "state/session/laptop:old?" (mapcar (lambda (p) (substring p 0 (1+ (string-search "?" p))))
                                                        (neomoon-remote-side-test--paths nil))))
    (setq neomoon-remote-side-test--queue nil)
    (neomoon-remote-sides-sync)
    (should (equal (car (neomoon-remote-side-test--paths "laptop")) "roles"))
    (should (seq-some (lambda (p) (string-prefix-p "state/session/old?" p)) (neomoon-remote-side-test--paths "laptop")))
    (should-not (neomoon-remote-side-test--paths nil))))

(ert-deftest neomoon-remote-side-remove-takes-its-roles-and-home-counts-again ()
  (neomoon-remote-side-test--with
    (neomoon-remote--hosts-sync neomoon-remote-side-test--home-hosts)
    (neomoon-remote-side-test--laptop-says "manager")
    (should (string-match-p "laptop.*connected.*Remove" (neomoon-remote-links-head)))
    (cl-letf (((symbol-function 'yes-or-no-p) #'always)
              ((symbol-function 'neomoon-boot-side-remove)
               (lambda (host) (should (equal host "laptop"))
                 (setq neomoon-remote-side-test--links nil) (neomoon-remote-sides-sync))))
      (neomoon-remote-link-remove "laptop"))
    (should-not (neomoon-remote-side-test--conn "laptop:manager"))
    (should-not neomoon-remote-link--sides)
    (should (equal (neomoon-role-others) '("vps:manager")))
    (should (equal (neomoon-get "ui/hosts" 'words) '("vps")))
    (should-not (neomoon-remote-links-head))
    (neomoon-remote--hosts-sync neomoon-remote-side-test--home-hosts)
    (should (equal (neomoon-role-others) '("laptop:old" "vps:manager")))))

(ert-deftest neomoon-remote-side-without-one-all-is-as-before ()
  (neomoon-remote-side-test--with
    (setq neomoon-remote-side-test--links nil)
    (neomoon-remote-sides-sync)
    (should-not (neomoon-get "ui/links"))
    (neomoon-remote--hosts-sync neomoon-remote-side-test--home-hosts)
    (should (equal (neomoon-get "ui/hosts") neomoon-remote-side-test--home-hosts))
    (should (eq (neomoon-remote-link--of-role "laptop:old") neomoon-remote-link--home))
    (should (seq-some (lambda (p) (string-prefix-p "state/session/laptop:old?" p))
                      (neomoon-remote-side-test--paths nil)))))

(ert-deftest neomoon-remote-side-channel-names-the-role-plainly-and-pushes-nothing-of-the-device ()
  (neomoon-remote-side-test--with
    (let* (pushed streams
           (neomoon-remote-link-mux t) (neomoon-remote-link-push-functions (list (lambda (&rest a) (push a pushed))))
           (neomoon-remote-link-stream-function
            (lambda (path on-line on-end)
              (push (list (neomoon-remote-peer-host neomoon-remote-link--current) path on-line on-end) streams)
              #'ignore)))
      (neomoon-remote-side-test--laptop-says "manager")
      (should (equal (mapcar #'car streams) '("laptop")))
      (let ((say (nth 2 (car streams))) (peer (alist-get "laptop" neomoon-remote-link--sides nil nil #'equal)))
        (funcall say "{\"type\":\"hello\",\"mux\":1,\"sid\":\"s1\"}")
        (neomoon-remote-link--mux-flush peer)
        (let* ((req (neomoon-remote-side-test--answer "laptop" "mux/up" 200 "{\"ok\":true}"))
               (frame (aref (alist-get 'frames (json-parse-string (nth 3 req) :object-type 'alist)) 0)))
          (should (equal (alist-get 'doc frame) "session/manager")))
        (funcall say (neomoon-remote-link-test--frame "session/manager" "e1" 3 neomoon-remote-link-test--snap))
        (should (eq (neomoon-get "ui/shim/laptop:manager" 'state) 'live))
        (funcall say "{\"type\":\"bundle\",\"version\":\"abc\"}")
        (funcall say "{\"type\":\"upgrade\"}")
        (should-not pushed)))))

(ert-deftest neomoon-remote-side-upload-goes-to-the-roles-host ()
  (neomoon-remote-side-test--with
    (neomoon-remote-sides-sync)
    (let ((file (make-temp-file "side-up" nil ".txt" "x")))
      (unwind-protect
          (progn (neomoon-remote-upload file #'ignore "laptop:manager")
                 (neomoon-remote-upload file #'ignore "manager")
                 (should (seq-some (lambda (p) (string-prefix-p "upload?" p)) (neomoon-remote-side-test--paths "laptop")))
                 (should (seq-some (lambda (p) (string-prefix-p "upload?" p)) (neomoon-remote-side-test--paths nil))))
        (delete-file file)))))

;;;; Telemetry: the device's signals go to the gateway

(defvar nm-boot-version)

(defmacro neomoon-remote-telemetry-test--with (&rest body)
  "Run BODY with a keyed link whose sends land in `sent', newest first."
  (declare (indent 0))
  `(let ((neomoon-remote-link-url "https://gw.example/") (neomoon-remote-link-key "k") sent)
     (cl-letf (((symbol-function 'neomoon-remote-link-act) (lambda (a) (push a sent))))
       ,@body)))

(defun neomoon-remote-telemetry-test--args (action)
  "The args of the telemetry ACTION."
  (should (equal (alist-get 'kind action) "telemetry"))
  (alist-get 'args action))

(ert-deftest neomoon-remote-telemetry-signal-is-one-entry ()
  (neomoon-remote-telemetry-test--with
    (neomoon-remote-telemetry--signal '(:kind slow-flush :source neomoon-view :message "120 ms" :id "s1"))
    (neomoon-remote-telemetry--signal '(:kind error :source neomoon-shim :message "boom" :id "s2"))
    (let ((hitch (neomoon-remote-telemetry-test--args (cadr sent)))
          (err (neomoon-remote-telemetry-test--args (car sent))))
      (should (equal (alist-get 'type hitch) "hitch"))
      (should (equal (alist-get 'sig hitch) "s1"))
      (should (equal (alist-get 'type err) "error"))
      (should (equal (neomoon-remote-telemetry--type 'resync) "messages"))
      (should (equal (alist-get 'text err) "neomoon-remote error at neomoon-shim: boom")))
    (should-not (equal (alist-get 'id (car sent)) (alist-get 'id (cadr sent))))
    ;; a failure with frames names them: the device's log is all the fixer has (#652)
    (neomoon-remote-telemetry--signal '(:kind warning :source neomoon-view :message "x failed" :id "s3" :frames (- neomoon-view-render)))
    (should (equal (alist-get 'text (neomoon-remote-telemetry-test--args (car sent)))
                   "neomoon-remote warning at neomoon-view: x failed [in - < neomoon-view-render]"))))

(ert-deftest neomoon-remote-telemetry-drops-the-noise ()
  (neomoon-remote-telemetry-test--with
    (dolist (m '("command-execute: Quit" "previous-line: Beginning of buffer"
                 "forward-char: End of line" "Non-character input-event"))
      (neomoon-remote-telemetry--signal `(:kind error :source x :message ,m :id "n")))
    (should-not sent)))

(ert-deftest neomoon-remote-telemetry-nothing-without-a-key ()
  (neomoon-remote-telemetry-test--with
    (let ((neomoon-remote-link-key nil))
      (neomoon-remote-telemetry-started)
      (should-not sent))
    (neomoon-remote-telemetry-started)
    (let ((args (neomoon-remote-telemetry-test--args (cadr sent))))
      (should (equal (alist-get 'type args) "startup"))
      (should-not (assq 'sig args)))))

;; the laptop's snapshot stayed at the old client's: the new one never sent one
(ert-deftest neomoon-remote-telemetry-status-at-start-and-on-check ()
  (neomoon-remote-telemetry-test--with
    (let ((nm-boot-version "v1") (neomoon-remote-link-push-functions nil))
      (neomoon-remote-telemetry-started)
      (let ((status (neomoon-remote-telemetry-test--args (car sent))))
        (should (equal (alist-get 'type status) "status"))
        (should (equal (alist-get 'live (json-parse-string (alist-get 'text status) :object-type 'alist))
                       "v1"))
        (let ((screen (alist-get 'screen (json-parse-string (alist-get 'text status) :object-type 'alist))))
          (should (equal (alist-get 'posture screen) "desktop"))
          (should (= (length (alist-get 'frame_chars screen)) 2))))
      (should (string-match-p "neomoon-remote v1 started"
                              (alist-get 'text (neomoon-remote-telemetry-test--args (cadr sent)))))
      (setq sent nil)
      (run-hook-with-args 'neomoon-remote-link-push-functions "bundle" "v2")
      (should-not sent)
      (run-hook-with-args 'neomoon-remote-link-push-functions "check" nil)
      (should (equal (alist-get 'type (neomoon-remote-telemetry-test--args (car sent))) "status")))))


;;;; Update: the version of a running client

;; The link's request function answers at once from the bundle the scripted
;; gateway of nm-boot-test-util serves, so a check and an update run to
;; their end inside the call.


(defvar neomoon-remote-update-test--down nil "A reason: the gateway cannot be reached.")

(defun neomoon-remote-update-test--request (method path _body _secs callback)
  "Answer the link's request METHOD PATH as the scripted gateway does."
  (should (equal method "GET"))
  (funcall callback
           (if neomoon-remote-update-test--down (cons nil neomoon-remote-update-test--down)
             (condition-case nil
                 (cons 200 (cons (decode-coding-string (nm-boot-test--gateway path) 'utf-8) ""))
               (error (cons 404 (cons "not found" "")))))))

(defmacro neomoon-remote-update-test--with (&rest body)
  "Run BODY on a device that runs version one, with a fresh replica."
  (declare (indent 0))
  `(let ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
         (neomoon-state--subs nil) (neomoon-transport 'remote) (neomoon-remote-update-test--down nil) (neomoon-remote-update-live nil)
         (nm-boot-test--upgrade nil) (nm-boot-test--live-ran nil)
         (neomoon-reload-functions (list (lambda (files) (push files nm-boot-test--live-ran))))
         (neomoon-remote-link-request-function #'neomoon-remote-update-test--request))
     (nm-boot-test--with
       (nm-boot)
       (setq nm-boot-test--asked nil)
       ,@body)))

(ert-deftest neomoon-remote-update-check-says-what-the-gateway-has ()
  (neomoon-remote-update-test--with
    (neomoon-remote-update-check)
    (should (equal (neomoon-get "ui/update" 'state) "current"))
    (setq nm-boot-test--serves (nm-boot-test--bundle 'two))
    (neomoon-remote-update-check)
    (should (equal (neomoon-get "ui/update" 'state) "available"))
    (should (equal (neomoon-get "ui/update" 'gateway) (nm-boot-test--version nm-boot-test--serves)))
    (should (equal (neomoon-get "ui/update" 'files) 1))
    (should (equal nm-boot-test--value '(one a b)))
    (should (string-match-p "is there (1 files differ)" (neomoon-remote-update-head)))))

(ert-deftest neomoon-remote-update-loads-the-whole-new-version ()
  (neomoon-remote-update-test--with
    (setq nm-boot-test--serves (nm-boot-test--bundle 'two))
    (let ((two (nm-boot-test--version nm-boot-test--serves)))
      (neomoon-remote-update)
      (should (equal (reverse nm-boot-test--asked)
                     '("client/bundle/manifest" "client/bundle?files=nm-t-a.el")))
      (should (equal nm-boot-test--value '(two a b)))
      ;; what the load reset is set again: without it a reply after an update had no Copy (the user, 01-01)
      (should (equal nm-boot-test--live-ran '(nil)))
      (should (equal (neomoon-get "ui/update" 'state) "updated"))
      (should (equal (list nm-boot-version (nm-boot-pointer "good")) (list two two)))
      (should (string-match-p (concat "Neomoon " two "  updated") (neomoon-remote-update-head))))))

(ert-deftest neomoon-remote-update-that-fails-keeps-the-version-and-says-so ()
  (neomoon-remote-update-test--with
    (let ((one nm-boot-version))
      (setq nm-boot-test--serves (nm-boot-test--bundle 'two t))
      (neomoon-remote-update)
      (should (equal nm-boot-test--value '(one a b)))
      (should (equal nm-boot-version one))
      (should (equal (neomoon-get "ui/update" 'state) "failed"))
      (should (string-match-p "failed (boom); version .* runs again" (neomoon-get "ui/update" 'failed)))
      (should (string-match-p "runs again\n.*Update" (neomoon-remote-update-head)))
      (should (equal (caar nm-boot-test--said) "error"))
      ;; at the next start the failure is still on the page and the version is not tried again
      (neomoon-ui-set "update" nil)
      (setq nm-boot-test--asked nil)
      (neomoon-remote-update-start)
      (should (equal (seq-remove (lambda (p) (member p (quote ("client/bundle/tree" "client/path")))) nm-boot-test--asked)
                     '("client/bundle/manifest")))
      (should (equal (neomoon-get "ui/update" 'state) "available"))
      (should (string-match-p "runs again" (neomoon-get "ui/update" 'failed)))
      ;; the button tries it again
      (neomoon-remote-update)
      (should (member "client/bundle?files=nm-t-a.el,nm-t-b.el" nm-boot-test--asked)))))

(ert-deftest neomoon-remote-update-at-start-installs-unless-told-not-to ()
  (neomoon-remote-update-test--with
    (setq nm-boot-test--serves (nm-boot-test--bundle 'two))
    (let ((neomoon-remote-update-auto nil)) (neomoon-remote-update-start))
    (should (equal (neomoon-get "ui/update" 'state) "available"))
    (neomoon-remote-update-start)
    (should (equal (neomoon-get "ui/update" 'state) "updated"))
    (should (equal nm-boot-test--value '(two a b)))))

(ert-deftest neomoon-remote-tree-buttons-set-the-tree-and-update ()
  (neomoon-remote-update-test--with
    (let* ((tree "stable") (posted nil)
           (neomoon-remote-link-request-function
            (lambda (method path body secs callback)
              (cond ((equal path "client/bundle/tree")
                     (when (equal method "POST")
                       (push body posted)
                       (setq tree (alist-get 'tree (json-parse-string body :object-type 'alist))))
                     (funcall callback (cons 200 (cons (format "{\"tree\":\"%s\"}" tree) ""))))
                    (t (neomoon-remote-update-test--request method path body secs callback))))))
      (neomoon-remote-tree-refresh)
      (should (equal (neomoon-get "ui/tree" 'tree) "stable"))
      (should (string-match-p "Stable" (neomoon-remote-tree-head)))
      (setq nm-boot-test--serves (nm-boot-test--bundle 'two))
      (neomoon-remote-tree-set "dev")
      (should (equal (neomoon-get "ui/tree" 'tree) "dev"))
      (should (equal (car posted) "{\"tree\":\"dev\"}"))
      (should (equal nm-boot-test--value '(two a b))))))

(ert-deftest neomoon-remote-update-while-busy-says-what-it-does ()
  (neomoon-remote-update-test--with
    (let (asked)
      (let ((neomoon-remote-link-request-function (lambda (&rest a) (push a asked))))
        (neomoon-remote-update))              ; the check waits for the gateway
      (should (equal (neomoon-get "ui/update" 'state) "checking"))
      (let (said)
        (cl-letf (((symbol-function 'message) (lambda (f &rest a) (setq said (apply #'format f a)))))
          (neomoon-remote-update))
        (should (string-match-p "already asking the gateway" said)))
      (should (= (length asked) 1)))))

(ert-deftest neomoon-remote-update-names-a-gateway-that-does-not-answer ()
  (neomoon-remote-update-test--with
    (setq neomoon-remote-update-test--down "cannot connect to the gateway")
    (neomoon-remote-update)
    (should (equal (neomoon-get "ui/update" 'state) "failed"))
    (should (string-match-p "cannot connect to the gateway" (neomoon-remote-update-head)))
    (should (equal nm-boot-test--value '(one a b)))))

(ert-deftest neomoon-remote-update-is-the-top-of-the-settings-page ()
  (neomoon-remote-update-test--with
    (neomoon-remote-update-check)
    (with-current-buffer (neomoon-view-open 'settings)
      (unwind-protect
          (progn
            (should (string-prefix-p (concat "Neomoon " nm-boot-version "  up to date\n")
                                     (buffer-string)))
            ;; the page follows the update's document
            (setq nm-boot-test--serves (nm-boot-test--bundle 'two))
            (neomoon-remote-update-check)
            (neomoon-view-render)
            (should (string-match-p "is there" (buffer-string)))
            ;; the button is a widget that runs the update
            (goto-char (point-min))
            (search-forward "Update")
            (funcall (neomoon-widget-at (1- (point))))
            (should (equal (neomoon-get "ui/update" 'state) "updated")))
        (kill-buffer)))))

(defvar nm-boot-test--live-ran nil "The files each `neomoon-redraw' after a load named, newest first.")

(defmacro neomoon-remote-update-test--live (&rest body)
  "Run BODY with live updates on and no timer."
  (declare (indent 0))
  `(let ((neomoon-remote-update-live t))
     (cl-letf (((symbol-function 'neomoon-defer) #'ignore)) ,@body)))

(ert-deftest neomoon-remote-update-live-loads-only-the-changed-file ()
  (neomoon-remote-update-test--with
    (neomoon-remote-update-test--live
      (neomoon-remote-update-live-poll)
      (should (equal nm-boot-test--value '(one a b)))
      (let ((one nm-boot-version))
        (setq nm-boot-test--serves (nm-boot-test--bundle 'two))
        (let ((two (nm-boot-test--version nm-boot-test--serves)))
          (neomoon-remote-update-live-poll)
          ;; nm-t-a changed and loads alone; nm-t-b stays as it ran
          (should (equal nm-boot-test--value '(two a)))
          (should (equal (nm-t-a) 'two))
          (should (equal (list nm-boot-version (nm-boot-pointer "current")) (list two two)))
          (should (equal nm-boot-test--live-ran '(("nm-t-a.el"))))
          (should (member (format "live update %s→%s: 1 files, no errors" one two)
                          (mapcar #'cdr nm-boot-test--said)))
          (should (equal (caar nm-boot-test--said) "upgrade")))))))

(ert-deftest neomoon-remote-update-live-error-reports-and-stays ()
  (neomoon-remote-update-test--with
    (neomoon-remote-update-test--live
      (neomoon-remote-update-live-poll)
      (let ((one nm-boot-version))
        (setq nm-boot-test--serves (nm-boot-test--bundle 'two t))
        (neomoon-remote-update-live-poll)
        (should (equal nm-boot-version one))
        (should (equal (nm-boot-pointer "current") one))
        (should (equal (nm-t-a) 'one))
        ;; the files that run again were loaded again
        (should (equal nm-boot-test--live-ran '(("nm-t-a.el" "nm-t-b.el"))))
        (should (equal (caar nm-boot-test--said) "error"))
        (should (string-match-p "live update .*error: .*boom.*stays on" (cdar nm-boot-test--said)))))))

(ert-deftest neomoon-remote-update-live-that-drops-a-file-restarts-instead ()
  (neomoon-remote-update-test--with
    (neomoon-remote-update-test--live
      (let* (restarted (neomoon-remote-update-restart-function (lambda () (setq restarted t))))
        (neomoon-remote-update-live-poll)
        (should-not restarted)
        ;; a version without nm-t-b.el: nothing is loaded, the client restarts
        (setq nm-boot-test--serves (butlast (nm-boot-test--bundle 'two)))
        (neomoon-remote-update-live-poll)
        (should restarted)
        (should (equal nm-boot-test--value '(one a b)))
        (should (equal (nm-t-a) 'one))
        (should (equal (caar nm-boot-test--said) "upgrade"))
        (should (string-match-p "needs a restart: nm-t-b.el dropped" (cdar nm-boot-test--said)))
        (should-not (member "client/bundle?files=nm-t-a.el" nm-boot-test--asked))))))

(ert-deftest neomoon-remote-update-live-upgrade-request-checks-at-once ()
  (neomoon-remote-update-test--with
    (neomoon-remote-update-test--live
      (setq nm-boot-test--upgrade t)
      (neomoon-remote-update-live-poll)
      ;; same version: the manifest is asked for, nothing loads
      (should (member "client/bundle/manifest" nm-boot-test--asked))
      (should (equal nm-boot-test--said nil)))))

(ert-deftest neomoon-remote-update-live-off-asks-nothing ()
  (neomoon-remote-update-test--with
    (let ((neomoon-remote-update-live nil))
      (neomoon-remote-update-live-poll)
      (should (equal nm-boot-test--asked nil)))))

(ert-deftest neomoon-remote-update-offers-a-newer-apk-and-opens-the-installer ()
  (neomoon-remote-update-test--with
    (let* ((apk (string-to-unibyte "PK\0\377 apk"))
           (sum (secure-hash 'sha256 apk)) (code 2634013) opened
           (user-emacs-directory dir)
           (neomoon-remote-link-request-function
            (lambda (_method path _body _secs callback &optional _progress)
              (push path nm-boot-test--asked)
              (funcall callback
                       (cons 200 (cons (decode-coding-string
                                        (if (string-prefix-p "client/apk/manifest?from=" path)
                                            (json-serialize `((version_code . ,code) (sha256 . ,sum)
                                                              (size . ,(length apk))
                                                              (url . "client/apk/neomoon.apk")))
                                          apk)
                                        'utf-8)
                                       ""))))))
      (cl-letf (((symbol-function 'android-browse-url) (lambda (url &rest _) (setq opened url))))
        (let ((nm-apk-version-code nil))
          (neomoon-remote-update-apk-check)
          (should-not nm-boot-test--asked))
        (let ((nm-apk-version-code code))
          (neomoon-remote-update-apk-check)
          (should (equal (neomoon-get "ui/apk" 'state) "current")))
        (let ((nm-apk-version-code (1- code)))
          (neomoon-remote-update-apk-check)
          (should (equal (neomoon-get "ui/apk" 'state) "available"))
          (should (string-match-p "runtime update available" (neomoon-remote-update--apk-head)))
          (neomoon-remote-update)           ; the one Update button installs it
          (should (equal (neomoon-get "ui/apk" 'state) "installing"))
          (should (equal opened (concat "file://" (expand-file-name "nm-remote/neomoon.apk" dir))))
          (should (equal (with-temp-buffer
                           (set-buffer-multibyte nil)
                           (insert-file-contents-literally (substring opened 7))
                           (buffer-string))
                         apk))
          (setq sum (make-string 64 ?0))
          (neomoon-remote-update)
          (should (equal (neomoon-get "ui/apk" 'state) "failed"))
          (should (string-match-p "runtime update failed: .*does not match"
                                  (neomoon-remote-update--apk-head)))
          (setq sum (secure-hash 'sha256 apk))
          (fset 'android-browse-url (lambda (&rest _) (error "no activity")))
          (neomoon-remote-update)
          (should (string-match-p "failed: .*no activity" (neomoon-remote-update--apk-head))))))))

(ert-deftest neomoon-remote-update-the-app-replaces-itself ()
  "An APK that says it can is told so, and Android's installer stays closed."
  (neomoon-remote-update-test--with
    (let* ((user-emacs-directory dir) (apk (string-to-unibyte "PK\0\377 apk"))
           (neomoon-remote-update-install-dir (file-name-as-directory (expand-file-name "install" dir)))
           (neomoon-remote-update--install-watch nil)
           (m `((version_code . 8) (sha256 . ,(secure-hash 'sha256 apk)))))
      (cl-flet ((says (json) (neomoon-file-write (expand-file-name "is" neomoon-remote-update-install-dir) json)
                  (neomoon-remote-update--apk-said m)))
        (make-directory neomoon-remote-update-install-dir)
        (neomoon-file-write (expand-file-name "ready" neomoon-remote-update-install-dir) "{}")
        (cl-letf (((symbol-function 'android-browse-url) (lambda (&rest _) (ert-fail "opened the installer"))))
          (unwind-protect
              (progn
                (neomoon-remote-update--apk-open m apk)
                (should (file-exists-p (expand-file-name "do" neomoon-remote-update-install-dir)))
                (should (file-exists-p (expand-file-name "nm-remote/neomoon.apk" dir)))
                (should (string-match-p "tap its notification" (neomoon-remote-update--apk-head)))
                (says "{\"is\":\"asking\"}")
                (should (string-match-p "Android asks" (neomoon-remote-update--apk-head)))
                (says "{\"is\":\"failed\",\"text\":\"no space\"}")
                (should (string-match-p "update failed: no space" (neomoon-remote-update--apk-head))))
            (file-notify-rm-watch neomoon-remote-update--install-watch)))))))

(ert-deftest neomoon-remote-update-refuses-another-apps-apk ()
  "Another host's app (the manifest's app_id) is never offered; no app_id, or an
APK that does not know its own id, keeps the old offer."
  (neomoon-remote-update-test--with
    (let* ((code 2634013) (id nil)
           (neomoon-remote-link-request-function
            (lambda (_method _path _body _secs callback &optional _progress)
              (funcall callback
                       (cons 200 (cons (json-serialize
                                        `((version_code . ,code) (sha256 . ,(make-string 64 ?a))
                                          (size . 3) (url . "client/apk/neomoon.apk")
                                          ,@(when id `((app_id . ,id)))))
                                       ""))))))
      (let ((nm-apk-version-code (1- code)) (nm-apk-app-id "net.dsktd.neomoon"))
        (setq id "net.example.neomoon.laptop")
        (neomoon-remote-update-apk-check)
        (should (equal (neomoon-get "ui/apk" 'state) "other-app"))
        (should (string-match-p "another app's (net.example.neomoon.laptop), not offered"
                                (neomoon-remote-update--apk-head)))
        (setq id "net.dsktd.neomoon")
        (neomoon-remote-update-apk-check)
        (should (equal (neomoon-get "ui/apk" 'state) "available"))
        (setq id nil)
        (neomoon-remote-update-apk-check)
        (should (equal (neomoon-get "ui/apk" 'state) "available")))
      (let ((nm-apk-version-code (1- code)) (nm-apk-app-id nil))
        (setq id "net.example.neomoon.laptop")
        (neomoon-remote-update-apk-check)
        (should (equal (neomoon-get "ui/apk" 'state) "available"))))))


;; A delta copies from the APK the app runs from (its path is in the maps file) and adds the
;; rest; one that does not give the manifest's hash is reported and the whole APK is fetched.
(ert-deftest neomoon-remote-update-rebuilds-the-apk-from-a-delta ()
  (neomoon-remote-update-test--with
    (let* ((old (string-to-unibyte "PK\0\377 one two")) (apk (string-to-unibyte "PK\0\377 six two"))
           (base (expand-file-name "app/net.example.app-x1==/base.apk" dir))
           (user-emacs-directory dir) (nm-apk-version-code 7) (nm-apk-app-id "net.example.app")
           (neomoon-remote-update--apk-maps (expand-file-name "maps" dir))
           (delta (concat (string-to-unibyte "{\"ops\":[[0,5],[3],[8,4]]}\n") "six"))
           (m `((version_code . 8) (sha256 . ,(secure-hash 'sha256 apk)) (size . 12)
                (url . "client/apk/neomoon.apk")
                (delta . ((url . "client/apk/delta?from=7") (size . 30)))))
           asked said opened
           (neomoon-remote-link-request-function
            (lambda (_method path _body _secs callback &optional _progress)
              (push path asked)
              (funcall callback
                       (cons 200 (cons (decode-coding-string
                                        (if (string-search "delta" path) delta apk) 'utf-8)
                                       ""))))))
      (make-directory (file-name-directory base) t)
      (let ((coding-system-for-write 'no-conversion))
        (write-region old nil base nil 'quiet)
        (write-region (format "7f00-7f01 r--p 0 fd:00 1  /x/com.other-y/base.apk\n7f02-7f03 r--p 0 fd:00 2  %s\n" base)
                      nil neomoon-remote-update--apk-maps nil 'quiet))
      (cl-letf (((symbol-function 'android-browse-url) (lambda (url &rest _) (setq opened url)))
                ((symbol-function 'neomoon-remote-telemetry-send)
                 (lambda (_type text &rest _) (push text said))))
        (neomoon-remote-update-apk-install m)
        (should (equal asked '("client/apk/delta?from=7")))
        (should-not said)
        (should (equal (neomoon-get "ui/apk" 'state) "installing"))
        (should (equal (with-temp-buffer
                         (set-buffer-multibyte nil)
                         (insert-file-contents-literally (substring opened 7))
                         (buffer-string))
                       apk))
        (dolist (bad (list (concat delta "x") "no delta" (string-replace "six" "sax" delta)))
          (setq delta bad asked nil said nil opened nil)
          (neomoon-remote-update-apk-install m)
          (should (equal (neomoon-get "ui/apk" 'state) "installing"))
          (should opened)
          (unless (string-suffix-p "sixx" bad) ; bytes past the last op change nothing
            (should (equal asked '("client/apk/neomoon.apk" "client/apk/delta?from=7")))
            (should (string-match-p "\\`APK delta: .*whole APK" (car said)))))))))

(ert-deftest neomoon-remote-roles-follow-the-ones-that-run ()
  "The gateway's list is followed; a role gone is dropped."
  (let ((neomoon-roles '("manager")) connected dropped)
    (cl-letf (((symbol-function 'neomoon-shim-connect) (lambda (r &rest _) (push r connected)))
              ((symbol-function 'neomoon-shim-disconnect) (lambda (r) (push r dropped))))
      (neomoon-remote--roles-sync '("scout" "manager"))
      (should (equal neomoon-roles '("manager" "scout")))
      (should (equal connected '("scout")))
      (neomoon-remote--roles-sync '("manager"))
      (should (equal neomoon-roles '("manager")))
      (should (equal dropped '("scout"))))))

(ert-deftest neomoon-remote-roles-ask-reads-the-reply-and-asks-again ()
  (let* ((neomoon-roles '("manager")) asked deferred
         (neomoon-remote-link-request-function
         (lambda (_m path _b _s cb)
           (push path asked) (funcall cb '(200 . ("{\"roles\":[\"scout\"]}" . ""))))))
    (cl-letf (((symbol-function 'neomoon-shim-connect) #'ignore)
              ((symbol-function 'neomoon-shim-disconnect) #'ignore)
              ((symbol-function 'neomoon-defer)
               (lambda (_f secs name) (push (cons secs name) deferred))))
      (neomoon-remote--roles-ask)
      (should (equal asked '("roles")))
      (should (equal neomoon-roles '("scout")))
      (should (equal deferred (list (cons neomoon-remote-roles-every 'neomoon-remote-roles)))))))


(ert-deftest neomoon-remote-the-roles-of-other-hosts-are-followed-and-written-to ()
  "They are tabs as on the desktop; what is written there is the gateway's to send on."
  (neomoon-remote-link-test--mux
    (let ((neomoon-remote-dir (file-name-as-directory neomoon-root)) (neomoon-remote--cached nil)
          (neomoon-shim-words-socket "/nonexistent") (neomoon-roles '("m"))
          (roles (lambda (more) (format "{\"type\":\"roles\",\"roles\":[\"m\"]%s}" more))))
      (unwind-protect
          (progn
            (neomoon-shim-connect "m")
            (neomoon-remote-link-test--down
             "{\"type\":\"hello\",\"mux\":1,\"sid\":\"s1\"}"
             (funcall roles ",\"hosts\":{\"self\":\"desktop\",\"hosts\":{\"laptop\":[{\"key\":\"mechanic\",\"name\":\"Walnut\",\"colour\":[255,0,0]}]},\"words\":[\"laptop\"]}"))
            (neomoon-remote-link-test--posted)
            (neomoon-remote--roles-ask)
            (should (equal neomoon-roles '("m")))
            (should (equal (neomoon-board-session-roles) '("m" "laptop:mechanic")))
            (should (equal (neomoon-role-name "laptop:mechanic") "Walnut"))
            (neomoon-remote-link--mux-flush)
            (should (member "session/laptop:mechanic" (mapcar (lambda (f) (alist-get 'doc f)) (neomoon-remote-link-test--posted))))
            ;; off: its own state, not the link's
            (neomoon-remote-link-test--down "{\"type\":\"lost\",\"doc\":\"session/laptop:mechanic\",\"why\":\"laptop does not answer\",\"absent\":true}")
            (should (eq (neomoon-get "ui/shim/laptop:mechanic" 'state) 'absent))
            (should-not (string-match-p "link" (neomoon-link-strip)))
            (neomoon-shim-retry "laptop:mechanic")
            (neomoon-remote-link-test--down
             (neomoon-remote-link-test--frame "session/laptop:mechanic" "" 0 "{\"ok\":true}")
             (neomoon-remote-link-test--frame "session/laptop:mechanic" "e1" 3 neomoon-remote-link-test--snap))
            (should (eq (neomoon-get "ui/shim/laptop:mechanic" 'state) 'live))
            ;; a resumed session is live by the unit's line alone
            (neomoon-shim-retry "laptop:mechanic")
            (should (eq (neomoon-get "ui/shim/laptop:mechanic" 'state) 'syncing))
            (neomoon-remote-link-test--down (neomoon-remote-link-test--frame "session/laptop:mechanic" "" 0 "{\"ok\":true}"))
            (should (eq (neomoon-get "ui/shim/laptop:mechanic" 'state) 'live))
            (neomoon-remote-link--mux-flush)
            (setq neomoon-remote-link-test--queue nil)
            (with-temp-buffer
              (setq-local neomoon-talk--compose-role "laptop:mechanic")
              (should (string-suffix-p " on laptop" (neomoon-talk-compose-target))))
            (let ((id (neomoon-op-say "laptop:mechanic" "hi")))
              (neomoon-remote-link--mux-flush)
              (let ((body (alist-get 'body (car (neomoon-remote-link-test--posted)))))
                (should (equal (alist-get 'kind body) "compose"))
                (should (equal (alist-get 'id body) id))
                (should (equal (alist-get 'role (alist-get 'args body)) "laptop:mechanic"))))
            ;; a kept state of a host that is off does not say that the phone is disconnected
            (neomoon-state-set-meta "session/laptop:mechanic" '(:stale t))
            (should-not (neomoon-remote--stale-strip))
            ;; the host no longer shows them, or the gateway is an older one
            (neomoon-remote-link-test--down (funcall roles ""))
            (neomoon-remote--roles-ask)
            (should (equal (neomoon-board-session-roles) '("m")))
            (should-not (neomoon-get "session/laptop:mechanic"))
            (should-not (member "laptop:mechanic" (neomoon-shim-roles))))
        (neomoon-sched-cancel 'neomoon-remote-roles)
        (neomoon-shim-disconnect "laptop:mechanic")))))

(defun neomoon-remote-test--host-press (command &rest args)
  "Run the host COMMAND with ARGS; the request it queued."
  (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
    (apply command args))
  (json-parse-string (nth 2 (car neomoon-remote-link-test--queue)) :object-type 'alist))

(ert-deftest neomoon-remote-host-commands-are-ops-with-a-place ()
  (neomoon-remote-link-test--with
    (let ((neomoon-roles '("m")))
      (neomoon-shim-connect "m")
      (neomoon-remote-link-test--answer 200 neomoon-remote-link-test--snap)
      ;; pending: the gateway action under the op's id
      (let ((body (neomoon-remote-test--host-press #'neomoon-remote-recreate)))
        (should (equal (alist-get 'kind body) "recreate"))
        (should (equal (alist-get 'id body) (alist-get 'id (neomoon-op-at "host recreate"))))
        (should (eq (alist-get 'state (neomoon-op-at "host recreate")) 'pending))
        ;; settled: its place is free again
        (neomoon-remote-link-test--answer 200 "{\"ok\":true}" "POST")
        (should-not (neomoon-op-at "host recreate")))
      ;; refused: the gateway's message stays in the op
      (should (equal (alist-get 'kind (neomoon-remote-test--host-press #'neomoon-remote-recreate)) "recreate"))
      (neomoon-remote-link-test--answer 200 "{\"ok\":false,\"error\":\"not allowed for this device\"}" "POST")
      (should (equal (alist-get 'error (neomoon-op-at "host recreate")) "not allowed for this device")))))

(ert-deftest neomoon-remote-host-ops-across-a-restart ()
  ;; A recreate is refused (the gateway dedupes in memory only and a
  ;; recreate restarts it).
  (neomoon-remote-link-test--with
    (let ((neomoon-roles '("m")))
      (neomoon-shim-connect "m")
      (neomoon-remote-link-test--answer 200 neomoon-remote-link-test--snap)
      (let ((recreate (progn (neomoon-remote-test--host-press #'neomoon-remote-recreate)
                             (alist-get 'id (neomoon-op-at "host recreate")))))
        (neomoon-shim--drop (gethash "m" neomoon-shim--conns))
        (neomoon-op-restore)
        (should (eq (alist-get 'state (neomoon-op-at "host recreate")) 'failed))
        (should (equal (alist-get 'id (neomoon-op-at "host recreate")) recreate))))))

;;;; Starting with the gateway down

;; The kept state of a document is loaded, marked stale, while every request
;; to the gateway fails; a message waits in ui/ops; when the gateway answers
;; the snapshot ends the stale mark, the message goes, and the cache follows.


(defvar neomoon-remote-offline-test--queue nil "Requests not answered, oldest last.")

(defun neomoon-remote-offline-test--down (_method _path _body _secs callback)
  "A gateway that cannot be reached: CALLBACK fails at once."
  (funcall callback (cons nil "cannot connect to the gateway")))

(defun neomoon-remote-offline-test--up (method path body _secs callback)
  "A gateway that answers when the test says: queue the request."
  (push (list method path body callback) neomoon-remote-offline-test--queue))

(ert-deftest neomoon-remote-offline-start-from-the-cache ()
  (let* ((neomoon-state--docs (make-hash-table :test #'equal))
         (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (neomoon-shim--conns (make-hash-table :test #'equal))
         (neomoon-remote-link--cells (make-hash-table :test #'eq))
         (neomoon-remote-link-mux nil) (neomoon-remote-link--home (neomoon-remote-peer--make))
         (neomoon-op--inflight (make-hash-table :test #'equal))
         (neomoon-op--resumed (make-hash-table :test #'equal))
         (neomoon-root (make-temp-file "nmoff" t))
         (neomoon-remote-dir (file-name-as-directory neomoon-root))
         (neomoon-remote--cached nil)
         (neomoon-remote-link-url "https://gw.invalid/neomoon-gateway/")
         (neomoon-remote-link-key "k") (neomoon-transport 'remote)
         (neomoon-remote-link-request-function #'neomoon-remote-offline-test--down)
         (neomoon-remote-offline-test--queue nil)
         (file (neomoon-remote--cache-file "session/m")))
    (cl-letf (((symbol-function 'neomoon-defer) #'ignore)
              ((symbol-function 'neomoon-idle) (lambda (fn &rest _) (funcall fn))))
      (unwind-protect
          (progn
            (make-directory (file-name-directory file) t)
            (with-temp-file file (prin1 '((blocks ((text . "kept")))) (current-buffer)))
            (neomoon-op-restore)
            (neomoon-remote--cache '("session/m"))
            (neomoon-shim-connect "m")
            ;; down: the kept state is drawn, stale, with the link down
            (should (equal (neomoon-get "session/m" 'blocks 0 'text) "kept"))
            (should (neomoon-remote-stale-p "session/m"))
            (should (eq (neomoon-get "ui/shim/m" 'state) 'down))
            (should (equal " disconnected " (substring-no-properties (neomoon-remote--stale-strip))))
            (should (string-match-p "link down" (neomoon-link-strip)))
            ;; a message waits for the link
            (let ((id (neomoon-op-say "m" "offline hello")))
              (should (eq (alist-get 'state (car (neomoon-op-list "m"))) 'pending))
              ;; the gateway comes back
              (setq neomoon-remote-link-request-function #'neomoon-remote-offline-test--up)
              (neomoon-shim-retry "m")
              (delete-directory (file-name-directory file) t)
              (let ((poll (car neomoon-remote-offline-test--queue)))
                (setq neomoon-remote-offline-test--queue nil)
                (funcall (nth 3 poll)
                         (cons 200 (cons "{\"type\":\"snapshot\",\"epoch\":\"e1\",\"seq\":1,\"v\":1,\"state\":{\"blocks\":[{\"text\":\"live\"}]}}\n" ""))))
              (should (eq (neomoon-get "ui/shim/m" 'state) 'live))
              (should-not (neomoon-remote-stale-p "session/m"))
              (should-not (neomoon-remote--stale-strip))
              (should (cl-find-if (lambda (r) (and (equal (car r) "POST")
                                                   (string-match-p (regexp-quote id) (nth 2 r))))
                                  neomoon-remote-offline-test--queue))
              ;; private: it holds transcripts
              (should (= (file-modes file) #o600))
              (should (= (file-modes (file-name-directory file)) #o700))
              ;; the cache holds the owner's state for the next start
              (should (string-match-p "live" (with-temp-buffer
                                               (insert-file-contents file)
                                               (buffer-string))))))
        (neomoon-shim-disconnect "m")
        (delete-directory neomoon-root t)))))


;;;; Pictures

(ert-deftest neomoon-remote-a-picture-in-a-reply-is-fetched-and-drawn ()
  "The chat says it loads, then draws it; a failure is the dim line, asked again after 60 s."
  (let* ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil) (neomoon-state--subs nil)
         (neomoon-view--live nil) (neomoon-transport 'remote)
         (neomoon-transcript--pictures (make-hash-table :test #'equal))
         (neomoon-remote-dir (file-name-as-directory (make-temp-file "nmpic" t)))
         (bytes (unibyte-string #x89 ?P ?N ?G ?\r ?\n 0 #xff #xc3)) (target "/home/u/claude/a.png")
         (now 1000.0) jobs asked
         (neomoon-remote-link-request-function (lambda (_method path _body _secs callback) (push (cons path callback) asked))))
    (cl-letf (((symbol-function 'neomoon-defer)
               (lambda (fn &optional _secs name) (when (eq (car-safe name) 'neomoon-remote-picture) (push fn jobs))))
              ((symbol-function 'image-type-available-p) (lambda (_) t))
              ((symbol-function 'float-time) (lambda (&rest _) now)))
      (neomoon-state-load "roles" '((m . "M")))
      (neomoon-state-load "session/m" `((turns ((id . "t3") (started . 1.0)))
                                        (blocks ((id . "a1") (turn . "t3") (type . "text") (state . "closed")
                                                 (text . ,(format "look\n![the login](%s)" target))))))
      (let ((buf (neomoon-transcript-open "m")))
        (cl-flet ((text () (with-current-buffer buf (buffer-substring-no-properties (point-min) (point-max))))
                  (answer (length)
                    (mapc #'funcall (prog1 jobs (setq jobs nil)))
                    (funcall (cdr (pop asked)) (cons 200 (cons (decode-coding-string bytes 'utf-8-unix)
                                                               (format "HTTP/1.0 200 OK\r\nContent-Length: %d\r\n\r\n" length)))))
                  (again () (with-current-buffer buf (neomoon-view-clear) (neomoon-view-render))))
          (unwind-protect
              (progn
                (should (string-search "the login (loading picture)" (text)))
                (mapc #'funcall (prog1 jobs (setq jobs nil)))
                (should (equal (car (car asked)) (format "picture?role=m&id=t3.%s" (secure-hash 'sha256 target))))
                (answer 99)           ; cut short
                (should (string-search (format "the login (image not reachable: %s)" target) (text)))
                (again)
                (should-not jobs)
                (setq now 1061.0)
                (again)
                (should (string-search "the login (loading picture)" (text)))
                (answer (length bytes))
                (should-not (string-search "(loading" (text)))
                (with-current-buffer buf
                  (goto-char (point-min))
                  (let ((file (get-text-property (prop-match-beginning (text-property-search-forward 'neomoon-image)) 'neomoon-image)))
                    (should (string-prefix-p neomoon-remote-dir file))
                    (should (equal bytes (with-temp-buffer (set-buffer-multibyte nil) (insert-file-contents-literally file) (buffer-string))))))
                ;; held: another start draws it at once
                (clrhash neomoon-transcript--pictures)
                (again)
                (should-not jobs)
                (should-not (string-search "(loading" (text))))
            (kill-buffer buf)
            (delete-directory neomoon-remote-dir t)))))))


;;;; Upload

(defun neomoon-remote-upload-test--run (reply &optional file)
  "What `neomoon-remote-upload' hands its callback when the gateway gives REPLY.
FILE holds the bytes; the request seen is the car of the result's cdr."
  (let* ((file (or file (make-temp-file "up-test" nil ".png" "\x89PNG\0\xff")))
         seen got
         (neomoon-remote-link-request-function
          (lambda (method path body _s cb) (setq seen (list method path (multibyte-string-p body) (length body)))
            (funcall cb reply))))
    (neomoon-remote-upload file (lambda (r) (setq got r)))
    (list got seen)))

(ert-deftest neomoon-remote-upload-sends-raw-bytes-and-returns-the-path ()
  (let* ((r (neomoon-remote-upload-test--run '(200 . "{\"ok\":true,\"path\":\"/up/1-a.png\"}"))))
    (should (equal (car r) '(t . "/up/1-a.png")))
    (should (equal (seq-take (cadr r) 1) '("POST")))
    (should (string-match-p "\\`upload\\?name=up-test.*\\.png\\'" (nth 1 (cadr r))))
    (should-not (nth 2 (cadr r)))
    (should (= (nth 3 (cadr r)) 6))))

(ert-deftest neomoon-remote-upload-names-413-and-unreachable ()
  (should (string-match-p "size cap" (cdr (car (neomoon-remote-upload-test--run '(413 . "over"))))))
  (let ((got (car (neomoon-remote-upload-test--run '(nil . "Network is unreachable")))))
    (should-not (car got))
    (should (string-match-p "cannot reach.*unreachable" (cdr got))))
  (should (string-match-p "answered 500" (cdr (car (neomoon-remote-upload-test--run '(500 "boom" . "head"))))))
  (should (string-match-p "no path" (cdr (car (neomoon-remote-upload-test--run '(200 . "{\"ok\":true}")))))))

(ert-deftest neomoon-remote-upload-missing-file-fails-the-callback ()
  (let ((got (car (neomoon-remote-upload-test--run '(200 . "{}") "/nonexistent/x.png"))))
    (should-not (car got))
    (should (stringp (cdr got)))))

(ert-deftest neomoon-remote-link-focus-nudges-after-a-long-absence-only ()
  (let ((neomoon-remote-link--away nil) (focused nil) (now 1000.0) (nudges 0))
    (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) focused))
              ((symbol-function 'float-time) (lambda (&rest _) now))
              ((symbol-function 'neomoon-remote-link-nudge) (lambda () (cl-incf nudges))))
      (neomoon-remote-link--focus)               ; away at 1000
      (setq now 1010.0) (neomoon-remote-link--focus) ; still away: the first time stays
      (setq focused t now 1020.0) (neomoon-remote-link--focus)
      (should (= nudges 0))                      ; 20 s away: the channel holds
      (setq focused nil) (neomoon-remote-link--focus)
      (setq focused t now 1100.0) (neomoon-remote-link--focus)
      (should (= nudges 1))
      (should-not neomoon-remote-link--away))))

;;;; The speed test

(ert-deftest neomoon-remote-speedtest-measures-and-files ()
  "Five pings, a download and an upload give the median latency and the Mbps, then are filed."
  (let ((clock 100.0) (filed nil) (pings 0)
        (neomoon-remote-link-url "https://gw.invalid:8443/neomoon-gateway/"))
    (cl-letf (((symbol-function 'float-time) (lambda (&rest _) clock))
              ((symbol-function 'neomoon-defer) (lambda (fn &rest _) (funcall fn)))
              ((symbol-function 'display-buffer) #'ignore)
              ((symbol-function 'message) #'ignore))
      (let ((neomoon-remote-link-request-function
             (lambda (method path body _secs callback &optional progress)
               (cond ((equal path "speed/log") (setq filed body) (funcall callback '(200 . "")))
                     ((string-suffix-p "bytes=0" path)
                      (setq clock (+ clock (* 0.01 (cl-incf pings)))) (funcall callback '(200 . "")))
                     ((equal method "GET")
                      (funcall progress 10) (setq clock (+ clock 1.0)) (funcall callback '(200 . "")))
                     (t (setq clock (+ clock 2.0)) (funcall callback '(200 . "")))))))
        (neomoon-remote-speedtest "iroh-5g" 10)))
    ;; the last line is on the settings page
    (should (string-match-p "iroh-5g: 30 ms, down 80.0 Mbps, up 40.0 Mbps" (neomoon-remote-speedtest--head)))
    (let ((rec (json-parse-string filed :object-type 'alist)))
      (should (equal (alist-get 'label rec) "iroh-5g"))
      (should (equal (alist-get 'link rec) "gw.invalid:8443"))
      (should (= (alist-get 'bytes rec) 10000000))
      (should (< (abs (- (alist-get 'latency_ms rec) 30)) 0.01))
      (should (< (abs (- (alist-get 'down_mbps rec) 80)) 0.01))
      (should (< (abs (- (alist-get 'up_mbps rec) 40)) 0.01))
      (should (equal (alist-get 'errors rec) [])))))

;;;; Device links (task 643)

(ert-deftest neomoon-remote-device-link-name-takes-only-the-exact-forms ()
  (let ((neomoon-boot-tunnel-link "https://dsktd.lol/d/"))
    (should (equal (neomoon-remote-device-link-name "https://dsktd.lol/d/graphs") "graphs"))
    (should (equal (neomoon-remote-device-link-name "https://dsktd.lol/d/graphs/") "graphs"))
    (should (equal (neomoon-remote-device-link-name "neomoon://d/my_svc-2") "my_svc-2"))
    (dolist (bad '("https://evil.example/d/graphs" "https://dsktd.lol:8443/d/graphs"
                   "https://u@dsktd.lol/d/graphs" "https://dsktd.lol/d/graphs?x=1"
                   "https://dsktd.lol/d/graphs#f" "https://dsktd.lol/d/graphs/extra"
                   "https://dsktd.lol/d/" "https://dsktd.lol/d/Graphs" "https://dsktd.lol/d/-a"
                   "https://dsktd.lol/d/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" "http://dsktd.lol/d/graphs"
                   "neomoon://d/graphs?x=1" "neomoon://d/a/b" "neomoon://x/graphs" nil))
      (should-not (neomoon-remote-device-link-name bad)))
    (let ((neomoon-boot-tunnel-link nil))
      (should-not (neomoon-remote-device-link-name "https://dsktd.lol/d/graphs"))
      (should (neomoon-remote-device-link-name "neomoon://d/graphs")))))

(ert-deftest neomoon-remote-device-link-open-goes-to-the-forward ()
  (let ((neomoon-boot-tunnel-link "https://dsktd.lol/d/") (opened nil) (syncs 0)
        (fwds '(("graphs" :port 18444 :url "http://graphs.localhost:18444/k")))
        (browse-url-handlers '(("x" . ignore))))
    (cl-letf (((symbol-function 'neomoon-boot-forwards) (lambda () fwds))
              ((symbol-function 'neomoon-boot-tunnel-forwards-sync) (lambda () (cl-incf syncs)))
              ((symbol-function 'browse-url) (lambda (&rest args) (push (cons browse-url-handlers args) opened))))
      (neomoon-remote-device-link-open "https://dsktd.lol/d/graphs/")
      (should (equal opened '((nil "http://graphs.localhost:18444/k"))))
      (should (= syncs 0))
      ;; not granted: one sync, then the fail text
      (let (failed)
        (cl-letf (((symbol-function 'nm-boot--fail) (lambda (_v text) (setq failed text))))
          (neomoon-remote-device-link-open "neomoon://d/design"))
        (should (= syncs 1))
        (should (string-match-p "design is not forwarded to this device; grant it on the desktop: neom device forward add <device> design" failed))
        (should (= (length opened) 1)))
      ;; granted by the sync
      (let ((n 0))
        (cl-letf (((symbol-function 'neomoon-boot-tunnel-forwards-sync)
                   (lambda () (setq fwds (cons '("design" :url "http://d/") fwds)))))
          (neomoon-remote-device-link-open "neomoon://d/design" n))
        (should (equal (cdar opened) '("http://d/")))))))

(ert-deftest neomoon-remote-local-link-opens-through-the-forward ()
  (let ((opened nil))
    (cl-letf (((symbol-function 'neomoon-boot-forwards)
               (lambda () '(("pages" :port 18445 :url "http://pages.localhost:18445/open?k=K"))))
              ((symbol-function 'browse-url) (lambda (url &rest _) (push url opened))))
      (dolist (url '("http://pages.localhost:6422/a/b.md?raw=1#x"
                     "http://pages.localhost:18445/open?k=K"
                     "http://graphs.localhost:6000/"))
        (neomoon-remote-local-link-open url)))
    (should (equal (nreverse opened)
                   '("http://pages.localhost:18445/open?k=K&to=/a/b.md?raw=1#x"
                     "http://pages.localhost:18445/open?k=K"
                     "http://graphs.localhost:6000/")))))

(ert-deftest neomoon-remote-device-link-handlers-follow-the-prefix ()
  (let ((browse-url-handlers '(("keep" . ignore))) (neomoon-boot-tunnel-link nil))
    (neomoon-remote-device-link-handlers)
    (should (equal browse-url-handlers '(("keep" . ignore))))
    (setq neomoon-boot-tunnel-link "https://dsktd.lol/d/")
    (neomoon-remote-device-link-handlers)
    (neomoon-remote-device-link-handlers)
    (should (= 3 (length browse-url-handlers)))
    (should (string-match-p (caar browse-url-handlers) "neomoon://d/x"))
    (should (seq-some (lambda (h) (string-match-p (car h) "https://dsktd.lol/d/x")) browse-url-handlers))
    (setq neomoon-boot-tunnel-link nil)
    (neomoon-remote-device-link-handlers)
    (should (equal browse-url-handlers '(("keep" . ignore))))))

;;; neomoon-remote-test.el ends here
