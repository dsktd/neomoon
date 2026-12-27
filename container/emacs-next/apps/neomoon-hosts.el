;;; neomoon-hosts.el --- the sessions of the user's other hosts, as tabs -*- lexical-binding: t -*-

;;; Commentary:
;; Asks each of the user's other hosts for its roles (docs/session-shim.md, "Following a session of another
;; host"), keeps the answer in ui/hosts and follows each as HOST:ROLE.  A host that is off keeps its roles from
;; the file.  Everything goes through the socket of this host's unit neomoon-run; without one there is nothing.
;; Asked at the start; again every `neomoon-hosts-every' seconds only while a host has not answered yet.

;;; Code:

(require 'neomoon)
(require 'neomoon-link)
(require 'neomoon-transcript)

(defgroup neomoon-hosts nil "The sessions of the user's other hosts."
  :group 'neomoon)

(defcustom neomoon-hosts-every 300 "Seconds until a host that did not answer is asked again."
  :type 'natnum)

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

(defun neomoon-hosts--follow ()
  "Follow every role of ui/hosts that is not followed yet."
  (pcase-dolist (`(,host . ,roles) (neomoon-get "ui/hosts" 'hosts))
    (dolist (r roles)
      (let ((role (format "%s:%s" host (alist-get 'key r))))
        (unless (member role (neomoon-shim-roles))
          (neomoon-transcript-catchup-follow role)
          (neomoon-shim-connect role))))))

(defun neomoon-hosts--take (host lines)
  "Keep what HOST answered in LINES; non-nil when it named its roles."
  (when-let* ((said (seq-find (lambda (l) (alist-get 'roles l)) lines)))
    (let ((hosts (assq-delete-all (intern host) (copy-sequence (neomoon-get "ui/hosts" 'hosts))))
          (roles (seq-filter (lambda (r) (string-match-p "\\`[a-z0-9_-]+\\'" (or (alist-get 'key r) ""))) (alist-get 'roles said))))
      (neomoon-ui-set "hosts" `((self . ,(alist-get 'you said)) (hosts . ((,(intern host) . ,roles) ,@hosts))))
      (neomoon-hosts--follow)
      t)))

(defun neomoon-hosts-refresh ()
  "Ask every other host for its roles, and again later those that are silent."
  (interactive)
  (neomoon-hosts--ask
   '((host . ""))
   (lambda (lines)
     (dolist (host (split-string (or (alist-get 'out (car lines)) "")))
       (neomoon-hosts--ask
        `((host . ,host) (session . ""))
        (lambda (lines)
          (unless (neomoon-hosts--take host lines)
            (neomoon-defer #'neomoon-hosts-refresh neomoon-hosts-every 'neomoon-hosts-refresh))))))))

(defun neomoon-hosts-start ()
  "Follow the roles known from last time, then ask what they are now."
  (neomoon-state-persist "ui/hosts" (neomoon-ui-file "hosts"))
  (neomoon-hosts--follow)
  (when (file-exists-p (neomoon-service-file "remote-run/sock")) (neomoon-hosts-refresh)))

(defun neomoon-hosts-stop ()
  "Let the other hosts' roles go."
  (neomoon-sched-cancel 'neomoon-hosts-refresh)
  (mapc #'neomoon-shim-disconnect (seq-filter #'neomoon-role-host (neomoon-shim-roles))))

(neomoon-app hosts
  :needs (files "asks the host's unit neomoon-run")
  :points ((neomoon-start-hook . neomoon-hosts-start) (neomoon-stop-hook . neomoon-hosts-stop)))

(provide 'neomoon-hosts)
;;; neomoon-hosts.el ends here
