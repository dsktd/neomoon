;;; neomoon-hosts.el --- the sessions of the user's other hosts, as tabs -*- lexical-binding: t -*-

;;; Commentary:
;; Asks each of the user's other hosts for its roles (docs/session-shim.md, "Following a session of another
;; host"), keeps the answer in ui/hosts and follows each as HOST:ROLE.  A host that is off keeps its roles from
;; the file.  Everything goes through the socket of this host's unit neomoon-run; without one there is nothing.
;; What the user writes there comes to this host's editor the same way (`neomoon-hosts-listen') and goes into the
;; role's box as what they write here does, from a device named after the host.
;; A phone has no such socket: its gateway asks the hosts and `neomoon-remote' takes the answer.
;; Asked at the start; again every `neomoon-hosts-every' seconds only while a host has not answered yet.

;;; Code:

(require 'neomoon)
(require 'neomoon-link)
(require 'neomoon-transcript)

(defgroup neomoon-hosts nil "The sessions of the user's other hosts."
  :group 'neomoon)

(defconst neomoon-hosts-every 300 "Seconds until a host that did not answer is asked again.")

(defvar neomoon-hosts--ear nil "The connection that waits for the user's words.")

(defun neomoon-hosts--ask (request callback)
  "Send REQUEST to the unit; CALLBACK gets the lines it answers, decoded.
None when there is no unit, or no end within 30 seconds."
  (let* (parts (name (list 'neomoon-hosts request))
         (done (lambda (proc)
                 (when callback
                   (neomoon-sched-cancel name)
                   (funcall (prog1 callback (setq callback nil))
                            (delq nil (mapcar (lambda (l) (ignore-errors (neomoon-state-decode l)))
                                              (split-string (apply #'concat (reverse parts)) "\n" t))))
                   (when proc (delete-process proc))))))
    (condition-case nil
        (let ((proc (make-network-process
                     :name "neomoon-hosts" :family 'local :service (neomoon-service-file "remote-run/sock")
                     :coding 'utf-8 :noquery t
                     :filter (lambda (_ s) (push s parts))
                     :sentinel (lambda (p _) (unless (process-live-p p) (funcall done p))))))
          (neomoon-defer (lambda () (funcall done proc)) 30 name)
          (process-send-string proc (concat (json-serialize request) "\n")))
      (error (funcall done nil)))))

(defun neomoon-hosts-follow ()
  "Follow every role of ui/hosts that is not followed yet."
  (dolist (role (neomoon-role-others))
    (unless (member role (neomoon-shim-roles))
      (neomoon-transcript-catchup-follow role)
      (neomoon-shim-connect role))))

(defun neomoon-hosts--take (host lines)
  "Keep what HOST answered in LINES; non-nil when it named its roles."
  (when-let* ((said (seq-find (lambda (l) (alist-get 'roles l)) lines)))
    (let ((hosts (assq-delete-all (intern host) (copy-sequence (neomoon-get "ui/hosts" 'hosts))))
          (roles (seq-filter (lambda (r) (string-match-p "\\`[a-z0-9_-]+\\'" (or (alist-get 'key r) ""))) (alist-get 'roles said))))
      (neomoon-ui-set "hosts" `((self . ,(alist-get 'you said)) (words . ,(neomoon-get "ui/hosts" 'words))
                                (hosts . ((,(intern host) . ,roles) ,@hosts))))
      (neomoon-hosts-follow)
      t)))

(defun neomoon-hosts--named (names words)
  "Keep of the hosts those in NAMES, the config's; the user can write to WORDS.
One that is off is still named; one that got another name is not, and its
roles go."
  (let ((was (neomoon-role-others)))
    (neomoon-ui-set "hosts" `((self . ,(neomoon-get "ui/hosts" 'self)) (words . ,words)
                              (hosts . ,(seq-filter (lambda (h) (member (symbol-name (car h)) names)) (neomoon-get "ui/hosts" 'hosts)))))
    (dolist (role (seq-difference was (neomoon-role-others)))
      (when (equal (neomoon-get "ui/focus" 'role) role) (neomoon-ui-set "focus" nil))
      (neomoon-shim-forget role))))

(defun neomoon-hosts-refresh ()
  "Ask every other host for its roles, and again later those that are silent."
  (interactive)
  (neomoon-hosts--ask
   '((host . ""))
   (lambda (lines)
     (when-let* ((names (alist-get 'out (car lines))))
       (neomoon-hosts--named (split-string names) (alist-get 'words (car lines))))
     (dolist (host (split-string (or (alist-get 'out (car lines)) "")))
       (neomoon-hosts--ask
        `((host . ,host) (session . ""))
        (lambda (lines)
          (unless (neomoon-hosts--take host lines)
            (neomoon-defer #'neomoon-hosts-refresh neomoon-hosts-every 'neomoon-hosts-refresh))))))))

(defun neomoon-hosts--heard (said)
  "Put SAID, the user's words from another host, in its role's box; the answer."
  (let ((from (alist-get 'from said)) (to (alist-get 'to said)))
    (if (not (and (stringp from) (string-match-p "\\`[a-z0-9][a-z0-9-]\\{0,31\\}\\'" from)
                  (stringp to) (string-match-p "\\`[a-z0-9_-]+\\'" to)
                  (file-directory-p (neomoon-service-file (format "bus/%s/user" to)))))
        `((refused . ,(format "no role %s there" to)))
      (let ((err (neomoon-shim--bus-say to `((op . "say") (id . ,(format "%s-%s" from (alist-get 'id said))) (device . ,from)
                                             (text . ,(neomoon-op--clean (alist-get 'text said)))))))
        (if (stringp err) `((refused . ,err)) '((ok . "delivered")))))))

(defun neomoon-hosts-listen ()
  "Wait at the unit for the user's words from another host, and again after each."
  (when (file-exists-p neomoon-shim-words-socket)
    (condition-case nil
        (let* (parts (proc (make-network-process
                            :name "neomoon-hosts-words" :family 'local :service neomoon-shim-words-socket :coding 'utf-8 :noquery t
                            :filter (lambda (p s) (push s parts)
                                      (when (string-search "\n" s)
                                        (let ((said (ignore-errors (neomoon-state-decode (apply #'concat (reverse parts))))))
                                          (when (alist-get 'text said)
                                            (process-send-string p (concat (json-serialize (neomoon-hosts--heard said)) "\n"))
                                            (neomoon-defer #'neomoon-hosts-listen 0 'neomoon-hosts-listen)))))
                            :sentinel (lambda (p _) (when (and (not (process-live-p p)) (eq p neomoon-hosts--ear))
                                                      (neomoon-defer #'neomoon-hosts--back 15 'neomoon-hosts-listen))))))
          (setq neomoon-hosts--ear proc)
          (process-send-string proc "{\"words\":true,\"serve\":true}\n"))
      (error (neomoon-defer #'neomoon-hosts--back 15 'neomoon-hosts-listen)))))

(defun neomoon-hosts--back ()
  "Wait at the unit again after it went, and ask what its hosts are now."
  (neomoon-hosts-listen)
  (neomoon-hosts-refresh))

(defun neomoon-hosts-start ()
  "Follow the roles known from last time, then ask what they are now."
  (neomoon-state-persist "ui/hosts" (neomoon-ui-file "hosts"))
  (neomoon-hosts-follow)
  (neomoon-hosts-listen)
  (when (file-exists-p (neomoon-service-file "remote-run/sock")) (neomoon-hosts-refresh)))

(defun neomoon-hosts-stop ()
  "Let the other hosts' roles go."
  (neomoon-sched-cancel 'neomoon-hosts-refresh)
  (neomoon-sched-cancel 'neomoon-hosts-listen)
  (when neomoon-hosts--ear (delete-process (prog1 neomoon-hosts--ear (setq neomoon-hosts--ear nil))))
  (mapc #'neomoon-shim-disconnect (seq-filter #'neomoon-role-host (neomoon-shim-roles))))

(neomoon-app hosts
  :needs (files "asks the host's unit neomoon-run")
  :points ((neomoon-start-hook . neomoon-hosts-start) (neomoon-stop-hook . neomoon-hosts-stop)))

(provide 'neomoon-hosts)
;;; neomoon-hosts.el ends here
