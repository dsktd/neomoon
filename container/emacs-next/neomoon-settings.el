;;; neomoon-settings.el --- The look-and-feel settings and their page -*- lexical-binding: t -*-

;;; Commentary:

;; The settings are the defcustoms of the group neomoon and its groups that
;; screen.json declares overridable.  The page is generated from them.  Nix
;; gives their defaults; a choice made here is kept per slot and applied over
;; them at the next start.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'cus-edit)
(require 'neomoon-core)
(require 'neomoon-view)
(require 'neomoon-frame)


;;;; Settings

;; Every `defcustom' of the group `neomoon' and of the groups under it is a row; choices are kept in the document
;; ui/settings and applied again at start, so nothing is lost by a restart.  Both go through the option's `:set'.

(defun neomoon-settings--members (group)
  "The customizable variables of GROUP and of the groups under it."
  (cl-loop for (sym type) in (custom-group-members group nil)
           if (eq type 'custom-variable) collect sym
           else if (eq type 'custom-group) append (neomoon-settings--members sym)))

(defun neomoon-settings-vars ()
  "The settings, sorted: the look-and-feel variables of the group neomoon.
Those screen.json declares overridable; all of them where there is none."
  (let ((screen (neomoon-screen)))
    (sort (seq-filter (lambda (v) (or (null screen)
                                      (member (string-remove-prefix "neomoon-" (symbol-name v))
                                              (alist-get 'overridable screen))))
                      (delete-dups (neomoon-settings--members 'neomoon)))
          (lambda (a b) (string< (symbol-name a) (symbol-name b))))))

(defvar neomoon-settings-defaults nil
  "(VARIABLE . VALUE) for every setting screen.json gives a default.")

(defun neomoon-settings--default (var)
  "The default of VAR: the declared one, else the code's."
  (if-let* ((declared (assq var neomoon-settings-defaults)))
      (cdr declared)
    (eval (car (get var 'standard-value)) t)))

(defun neomoon-settings--declared (var value)
  "VALUE, from JSON, as VAR's type takes it.
A string names a choice's symbol, and a list of strings a list of symbols."
  (require 'wid-edit)
  (let* ((type (widget-convert (get var 'custom-type)))
         ;; a list of the matches, as false is a value too
         (fits (seq-filter (lambda (v) (widget-apply type :match v))
                           (list value
                                 (cond ((stringp value) (intern value))
                                       ((consp value) (mapcar #'intern value)))))))
    (if fits
        (car fits)
      (display-warning 'neomoon (format "screen.json: %S is no value of %s" value var))
      (eval (car (get var 'standard-value)) t))))

(defun neomoon-settings-declare ()
  "Set the settings screen.json gives a default to it."
  (setq neomoon-settings-defaults
        (cl-loop for (name . value) in (alist-get 'settings (neomoon-screen))
                 for var = (intern (format "neomoon-%s" name))
                 if (get var 'custom-type) collect (cons var (neomoon-settings--declared var value))))
  (pcase-dolist (`(,var . ,value) neomoon-settings-defaults)
    (funcall (or (get var 'custom-set) #'set-default) var value)))

(defun neomoon-settings-rows ()
  "The settings as alists: var, value, default, type, doc."
  (mapcar (lambda (v)
            `((var . ,(symbol-name v)) (value . ,(symbol-value v))
              (default . ,(neomoon-settings--default v))
              (type . ,(format "%S" (get v 'custom-type)))
              (doc . ,(car (split-string (or (documentation-property v 'variable-documentation) "")
                                         "\n")))))
          (neomoon-settings-vars)))

(defun neomoon-settings-set (var value &optional reset)
  "Set VAR, a setting, to VALUE, or to its default with RESET; keep the choice."
  (unless (memq var (neomoon-settings-vars)) (user-error "%s is not a setting" var))
  (let ((new (if reset (neomoon-settings--default var) value)))
    (funcall (or (get var 'custom-set) #'set-default) var new)
    (neomoon-ui-set "settings" (if reset (assq-delete-all var (copy-sequence (neomoon-get "ui/settings")))
                            (cons (cons var new) (assq-delete-all var (copy-sequence (neomoon-get "ui/settings"))))))
    new))

(defun neomoon-settings--renamed (var)
  "The variable now holding the choice kept as VAR.
What VAR is an alias of, else its neomoon- name if any."
  (let ((new (and (string-prefix-p "nm-" (symbol-name var))
                  (intern (concat "neomoon-" (substring (symbol-name var) 3))))))
    (cond ((not (eq (indirect-variable var) var)) (indirect-variable var))
          ((and new (boundp new)) new)
          (t var))))

(defun neomoon-settings-restore ()
  "Apply the choices kept from an earlier run and keep them from now on.
A choice kept under an nm- name moves, once, to its neomoon- variable."
  (neomoon-state-persist "ui/settings" (neomoon-ui-file "settings"))
  (neomoon-region-default 'settings (lambda () (neomoon-view-open 'settings)))
  (neomoon-settings-declare)
  (let* ((kept (neomoon-get "ui/settings"))
         (now (mapcar (lambda (c) (cons (neomoon-settings--renamed (car c)) (cdr c))) kept)))
    (unless (equal now kept) (neomoon-ui-set "settings" now))
    (pcase-dolist (`(,var . ,value) now)
      (when (memq var (neomoon-settings-vars))
        (funcall (or (get var 'custom-set) #'set-default) var value)))))

(defun neomoon-settings-decided-p (var)
  "Non-nil when VAR has a declared default or a kept choice in force."
  (or (assq var neomoon-settings-defaults)
      (and (assq var (neomoon-get "ui/settings")) (memq var (neomoon-settings-vars)))))

(defvar neomoon-settings-heads nil
  "What stands above the rows of the settings page: (DOCUMENT . FUNCTION)...
FUNCTION returns the text, buttons included, or nil; it is called again
when the UI document DOCUMENT changes (a remote client's update).")

(defun neomoon-settings--apps-head ()
  "The apps this transport cannot run, each with its reason; nil when none."
  (when-let* ((off (neomoon-get "ui/apps")))
    (concat (propertize "Not started" 'face 'neomoon-title) "\n"
            (mapconcat (lambda (c) (format "  %s: %s" (car c) (cdr c))) off "\n") "\n")))

(setf (alist-get "apps" neomoon-settings-heads nil nil #'equal) #'neomoon-settings--apps-head)

(defvar neomoon-settings-list t
  "Non-nil shows a row for every setting under the heads; not on a phone.")

(defun neomoon-settings--short (r)
  "The setting R as one line: its name and as much of its value as fits."
  (let ((print-escape-newlines t))
    (concat (truncate-string-to-width
             (format "%s  %S" (string-remove-prefix "neomoon-" (alist-get 'var r)) (alist-get 'value r)) (1- (frame-width)) nil nil "…")
            "\n")))

(defun neomoon-settings--nix (r)
  "The line of the host's Nix config that declares the value of the setting row R."
  (let ((value (alist-get 'value r)))
    (format "programs.neomoon.screen.settings.%s = %s;"
            (string-remove-prefix "neomoon-" (alist-get 'var r))
            (cond ((memq value '(nil t)) (if value "true" "false"))
                  ((numberp value) (number-to-string value))
                  ((consp value) (format "[ %s ]" (mapconcat (lambda (v) (format "\"%s\"" v)) value " ")))
                  (t (format "\"%s\"" value))))))

(defun neomoon-settings--overridden (r)
  "The note under the setting row R where it differs from the Nix default."
  (let ((var (intern (alist-get 'var r))))
    (when (and (assq var (neomoon-get "ui/settings"))
               (not (equal (alist-get 'value r) (alist-get 'default r))))
      (concat (format "  overridden here (Nix default: %S) " (alist-get 'default r))
              (neomoon-widget-button "Reset" 'secondary (lambda () (neomoon-settings-set var nil t)))
              (neomoon-widget-button "Copy Nix" 'secondary (lambda () (kill-new (neomoon-settings--nix r))))
              "\n"))))

(neomoon-defview settings
  :reads (lambda (_) (cons '("ui/settings") (mapcar (lambda (h) (list (concat "ui/" (car h)))) neomoon-settings-heads)))
  :nodes (lambda (_)
           (append (cl-loop for (doc . fn) in neomoon-settings-heads for text = (funcall fn)
                            when text collect (cons (concat "head/" doc) text))
                   (and neomoon-settings-list
                        (mapcar (lambda (r) (cons (alist-get 'var r) r)) (neomoon-settings-rows)))))
  :draw (lambda (r _)
          (cond ((stringp r) (concat r "\n"))
                ((eq neomoon-region-shape 'narrow) (neomoon-settings--short r))
                (t (concat (format "%-32s %-12S %s\n" (alist-get 'var r) (alist-get 'value r) (alist-get 'doc r))
                           (neomoon-settings--overridden r)))))
  :keys (define-keymap "e" #'neomoon-settings-edit))

(defun neomoon-settings-edit ()
  "Read a new value for the setting on this line."
  (interactive)
  (let* ((var (intern (or (neomoon-view-key-at) (user-error "No setting here"))))
         (new (read-from-minibuffer (format "%s: " var) (format "%S" (symbol-value var)) nil t)))
    (neomoon-settings-set var new)))

;;;###autoload
(defun neomoon-settings ()
  "Show the settings page: its tab where the shape has one, else a window."
  (interactive)
  (or (neomoon-region-show 'settings) (pop-to-buffer (neomoon-view-open 'settings))))

(neomoon-api-define "settings get" "The rows of the settings page: var, value, default, type, doc."
    ()
  (json-serialize (vconcat (mapcar (lambda (r) (mapcar (lambda (c) (cons (car c) (format "%S" (cdr c)))) r))
                                   (neomoon-settings-rows)))))

(neomoon-api-define "settings set" "Set one setting to VALUE (Lisp data) and keep it, or RESET it."
    ((var symbol :required t) (value data) (reset bool))
  (condition-case err (neomoon-settings-set var value reset)
    (user-error (neomoon-api-fail 'refused "%s" (cadr err)))))

(provide 'neomoon-settings)
;;; neomoon-settings.el ends here
