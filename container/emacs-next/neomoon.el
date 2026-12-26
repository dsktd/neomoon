;;; neomoon.el --- A toolbox for a workspace with AI: the package entry, apps, commands and settings -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1") (transient "0.4"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; Neomoon is parts (regions, views, widgets, commands, backends) and a live
;; environment where you, or an agent working for you, put them together into
;; workflows and visuals while you work (container/emacs-next/MISSION.md).  The
;; default preset (`neomoon-preset') is one example of what can be built, not
;; the product.  This is the package file: the entry (`neomoon-start',
;; `neomoon-stop'), the apps that can be switched off (`neomoon-app'), the one
;; table of commands, and the settings page drawn from the customization
;; groups.  The code is five files and the apps around them:
;;
;;   core <- link <- view <- frame <- live <- neomoon     apps/ around, remote/ and phone/ outside
;;
;; Core never requires an app (P10).  Every name starts with neomoon-; public
;; `neomoon-AREA-x', private `neomoon-AREA--x'.


;;;; Terminology:

;;   Owner      The process that holds a role's documents: its session daemon's shim.
;;   Role       A named session the editor follows (`manager', ...); see `neomoon-roles'.
;;   Document   A keyed value in the REPLICA: session/ROLE, tasks, inbox, ui/NAME.
;;   Replica    The editor's one copy of every document, changed only by snapshots and deltas.
;;   Link       A connection to one OWNER over a TRANSPORT.
;;   Transport  How links are made: local (shim sockets) or remote (the gateway); it gives
;;              capabilities: files, cli, relay.
;;   Source     A host file read into a DOCUMENT (one file watch, no timer).
;;   Op         Input to an OWNER with an id; pending until acked, kept across a restart.
;;   View       A function from documents to keyed NODEs, redrawn when its paths change.
;;   Node       One keyed piece of a view's text.
;;   Region     A named place in the frame: work, main, foot, stage.
;;   Shape      The arrangement of regions for the frame's size: wide, tall, slim, narrow.
;;   Strip      The one line of what needs attention: links not live, items for you.
;;   Widget     Anything pressable; a press is an op or a command.
;;   Effect     GPU drawing (a mark or a layer) set from state, timed by the shader clock.
;;   App        A feature that can be switched off, declared by `neomoon-app'.
;;   Point      A hook core or a module offers to apps.
;;   Entry      A typed call in the API registry, e.g. "stage show".
;;   Signal     One detected failure, deduplicated by its signature.
;;   Preset     A composition of apps into a workspace; the default is `neomoon-preset'.
;;   Slot       One of the two editor daemons: stable or dev.


;;;; Structure:

;; Customization, Modules (`neomoon-app', the points core offers, what an app
;; needs of the transport, the load of the apps/ directory), Commands (the
;; table, the leader map, the `?' menu), Settings (the page generated from the
;; defcustom groups), then the User functions: `neomoon-start' and
;; `neomoon-stop'.  The points core offers are `neomoon-start-hook',
;; `neomoon-stop-hook', `neomoon-setup-hook' (start and every reload),
;; `neomoon-state-flush-hook', `neomoon-report-functions',
;; `neomoon-reload-functions', `neomoon-heal-signal-functions',
;; `neomoon-heal-patch-check-functions', `neomoon-region-strip-functions',
;; `neomoon-region-buffer-functions' and `neomoon-settings-heads'; a module adds
;; its own with `:offers'.


;;;; Configuration:

;; `neomoon-roles' (from $NM_ROLES): the roles whose session the editor
;; follows.  `neomoon-apps': apps loaded besides the shipped index
;; `neomoon-apps-index'.  `neomoon-apps-disabled': apps that are not loaded.
;; `neomoon-keys-leader' ("C-c n"): the key under which the commands live.  A
;; choice kept under an older `nm-' name of a setting moves to its `neomoon-'
;; variable once.


;;;; Usage:

;; (neomoon-start) follows the session of every role, lays the frame out and
;; starts the apps; (neomoon-start 'remote) does so over the gateway.
;; `neomoon-stop' ends following.  `neomoon-keys-menu' (leader ?) chooses any
;; command; `neomoon-settings' shows the settings.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'cus-edit)
(require 'transient)
(require 'neomoon-core)
(require 'neomoon-link)
(require 'neomoon-view)
(require 'neomoon-frame)
(require 'neomoon-live)


;;;; Customization


(defcustom neomoon-apps nil "Apps loaded at start besides those of apps/apps.el."
  :type '(repeat symbol) :group 'neomoon)

(defcustom neomoon-apps-disabled nil "Apps that are not loaded."
  :type '(repeat symbol) :group 'neomoon)

(defcustom neomoon-roles (split-string (or (getenv "NM_ROLES") "") "," t)
  "The roles whose session this editor follows through their shim sockets.
Starts from $NM_ROLES, a comma-separated list."
  :type '(repeat string) :group 'neomoon)

(defcustom neomoon-keys-leader "C-c n" "The key under which the commands live."
  :type 'string :group 'neomoon)


;;;; Modules

;; An app is one file under apps/ that ends in a `neomoon-app' form; its commands become rows of the table, its sources
;; are `neomoon-source' sources and its points are handlers on the hooks core offers.

(defconst neomoon-apps-index
  '(neomoon-presence neomoon-board neomoon-fences neomoon-commit neomoon-transcript neomoon-services neomoon-health neomoon-stage neomoon-inbox neomoon-devices neomoon-talk neomoon-embed neomoon-preset neomoon-edit neomoon-preload)
  "The apps shipped in apps/, each the feature of its file.")

(defvar neomoon-start-hook nil "Run at the end of `neomoon-start': the point where an app begins.")
(defvar neomoon-stop-hook nil
  "Run at the end of `neomoon-stop': where an app lets go.")
(defvar neomoon-setup-hook nil
  "Run at `neomoon-start' and after every reload: what is safe to repeat.")
(defvar neomoon--started nil "Non-nil once `neomoon-start' has run its hook, until `neomoon-stop'.")

(defvar neomoon-apps-points nil
  "The hooks core and the apps offer; a handler on any other is refused.
An app form `:offers' the hooks it adds: the transcript's package the fold of
a tool row, the board a key on a row and its rows.  A reload of this file
adds core's hooks again (a name that changed is there at once).")

(dolist (point '(neomoon-start-hook neomoon-stop-hook neomoon-setup-hook neomoon-reload-functions neomoon-heal-signal-functions neomoon-report-functions
                               neomoon-state-flush-hook))
  (add-to-list 'neomoon-apps-points point))

(defvar neomoon-apps--table nil "The registered apps, each (NAME . PLIST), newest first; wired only when wanted.")

(defvar neomoon-apps-unavailable nil "The apps left out for want of a capability, each (APP . REASON).")

(defun neomoon-apps--wanted (feature)
  "Non-nil when the app file FEATURE is listed and not disabled."
  (and feature (not (memq feature neomoon-apps-disabled)) (or (memq feature neomoon-apps-index) (memq feature neomoon-apps))))

(defun neomoon-apps--wire (name props)
  "Wire the app NAME of PROPS: its commands, sources and points.
Not an app disabled under NAME or its :was (the id before a rename), nor one
whose :needs, (CAPABILITY WHY), the transport cannot give: that one is listed
in `neomoon-apps-unavailable'."
  (let* ((need (plist-get props :needs))
         (lack (and need (neomoon-transport-lacks (list (car need)))))
         (why (and lack (format "not available %s: %s (%s)" (neomoon-transport-where) lack (cadr need)))))
    (cond ((or (memq name neomoon-apps-disabled) (memq (plist-get props :was) neomoon-apps-disabled)))
          (why (push (cons name why) neomoon-apps-unavailable))
          (t (pcase-dolist (`(,old . ,new) (plist-get props :aliases)) (defvaralias old new))
             (dolist (point (plist-get props :offers)) (add-to-list 'neomoon-apps-points point))
             (pcase-dolist (`(,source ,path ,reader) (plist-get props :sources)) ; first: a late start point reads them
               (neomoon-source-define source path reader))
             (pcase-dolist (`(,hook . ,fn) (plist-get props :points))
               (if (not (memq hook neomoon-apps-points))
                   (display-warning 'neomoon-apps (format "%s: no point %s" name hook) :error)
                 ;; a start point new after start (a reload): run it now, and say so (12-13, the board never began)
                 (when (and neomoon--started (eq hook 'neomoon-start-hook) (not (memq fn neomoon-start-hook)))
                   (display-warning 'neomoon-apps (format "%s: start point %s ran late, at a reload" name fn))
                   (funcall fn) (unless noninteractive (neomoon-region-update)))
                 (add-hook hook fn)))
             (pcase-dolist (`(,cmd ,key ,group . ,region) (plist-get props :commands))
               (neomoon-keys-add cmd key group (car region)))))))

(defun neomoon-apps-register (name props)
  "Record the app NAME with PROPS and the feature of its file; wire nothing.
`neomoon-apps-load' wires the wanted apps once the transport is known; a file
loaded after the start (a reload) wires its wanted apps at once."
  (let ((feature (or (plist-get props :feature) (and load-file-name (intern (file-name-base load-file-name))))))
    (setf (alist-get name neomoon-apps--table) (plist-put (copy-sequence props) :feature feature))
    (when (and neomoon--started (neomoon-apps--wanted feature)) (neomoon-apps--wire name props))))

(defmacro neomoon-app (name &rest props)
  "Declare the app NAME; PROPS are :views, :fx, :commands, :sources, :points,
:offers (the hooks it adds to `neomoon-apps-points'), :needs (CAPABILITY WHY),
:was (the id before a rename), :aliases ((OLD . NEW)...) its renamed variables."
  (declare (indent 1))
  (let ((keys (cl-loop for k in props by #'cddr collect k)))
    ;; a second :points would be dropped unseen: plist-get reads the first (12-13, the board never started)
    (unless (equal keys (delete-dups (copy-sequence keys))) (error "neomoon-app %s: a key given twice: %S" name keys)))
  `(neomoon-apps-register ',name (list ,@(cl-loop for (k v) on props by #'cddr
                                             append (list k (list 'quote v))))))

(defun neomoon-apps-load ()
  "Require the app files of the index and `neomoon-apps', then wire their apps.
`neomoon-apps-unavailable' goes to the document ui/apps, which Settings shows."
  (add-to-list 'load-path (expand-file-name "apps" neomoon-dir) t) ; required by feature; at the end: behind a compiled copy
  (setq neomoon-apps-unavailable nil)
  (dolist (app (delete-dups (append neomoon-apps-index neomoon-apps)))
    (when (neomoon-apps--wanted app)
      (condition-case err (require app)
        (error (display-warning 'neomoon-apps (format "%s: %s" app (error-message-string err)) :error)))))
  ;; in the order the apps registered: a file's own requires come first, so the points it uses are offered
  (pcase-dolist (`(,name . ,props) (reverse neomoon-apps--table))
    (when (neomoon-apps--wanted (plist-get props :feature)) (neomoon-apps--wire name props)))
  (neomoon-ui-set "apps" (reverse neomoon-apps-unavailable)))


;;;; Commands

;; Every command a user can reach is a row (COMMAND KEY GROUP REGION): the leader map, the `?' menu and the tools
;; menu are generated from it (P11).

(defvar neomoon-keys--rows nil "The table: each (COMMAND KEY GROUP REGION), in order added.")

(defvar neomoon-keys-map (make-sparse-keymap) "The leader map, built from the table.")

(defun neomoon-keys-add (command key group &optional region)
  "Put COMMAND in the table under KEY in GROUP, replacing an earlier row of it."
  (setq neomoon-keys--rows (append (assq-delete-all command neomoon-keys--rows)
                              (list (list command key group region))))
  (neomoon-keys-bind))

(defun neomoon-keys-rows (&optional group)
  "The rows of the table, only those of GROUP when given."
  (seq-filter (lambda (r) (or (null group) (equal (nth 2 r) group))) neomoon-keys--rows))

(defun neomoon-keys-bind ()
  "Build the leader map from the table and bind the leader."
  (setq neomoon-keys-map (make-sparse-keymap))
  (pcase-dolist (`(,cmd ,key . ,_) neomoon-keys--rows)
    (keymap-set neomoon-keys-map key cmd))
  (keymap-global-set neomoon-keys-leader neomoon-keys-map))

(defun neomoon-keys--candidates (rows)
  "ROWS as (LABEL . COMMAND) for a menu."
  (mapcar (lambda (r) (cons (format "%-8s %-6s %s  %s" (nth 2 r) (nth 1 r) (nth 0 r)
                                    (or (car (split-string (or (documentation (nth 0 r)) "") "\n")) ""))
                            (nth 0 r)))
          rows))

(defun neomoon-keys--pick (prompt rows)
  "Ask for one of ROWS with PROMPT and run it."
  (let* ((cands (neomoon-keys--candidates rows))
         (pick (completing-read prompt cands nil t)))
    (call-interactively (cdr (assoc pick cands)))))

(defun neomoon-keys-menu ()
  "Choose any command of the table."
  (interactive)
  (neomoon-keys--pick "Neomoon: " neomoon-keys--rows))

(defun neomoon-keys--tool-suffixes (_)
  "The tools menu: a suffix per row of the tools and dev groups."
  (transient-parse-suffixes
   'neomoon-keys-tools
   (cl-loop for (cmd key) in (append (neomoon-keys-rows "tools") (neomoon-keys-rows "dev"))
            unless (eq cmd 'neomoon-keys-tools)
            collect (list key (car (split-string (or (documentation cmd) (symbol-name cmd)) "\n"))
                          cmd))))

(transient-define-prefix neomoon-keys-tools ()
  "The tools menu (SPC T): the tools and dev rows of the table, by their keys."
  [:class transient-column :description "Tools" :setup-children neomoon-keys--tool-suffixes])

(defun neomoon-keys-init ()
  "Fill the table with the commands of core."
  (dolist (row '((neomoon-state-inspect "i" "view" stage) (neomoon-live-reload "r" "dev")
                 (neomoon-settings "s" "view" main) (neomoon-region-next "o" "view")
                 (neomoon-region-focus-toggle "z" "view") (neomoon-region-work "w" "view") (neomoon-region-reset "L" "view")
                 (neomoon-keys-menu "?" "view")
                 (neomoon-keys-tools "T" "tools")))
    (apply #'neomoon-keys-add row)))


;;;; Settings

;; Every `defcustom' of the group `neomoon' and of the groups under it is a row; choices are kept in the document
;; ui/settings and applied again at start, so nothing is lost by a restart.  Both go through the option's `:set'.

(defun neomoon-settings--members (group)
  "The customizable variables of GROUP and of the groups under it."
  (cl-loop for (sym type) in (custom-group-members group nil)
           if (eq type 'custom-variable) collect sym
           else if (eq type 'custom-group) append (neomoon-settings--members sym)))

(defun neomoon-settings-vars ()
  "The customizable variables of the group neomoon and its groups, sorted."
  (sort (delete-dups (neomoon-settings--members 'neomoon))
        (lambda (a b) (string< (symbol-name a) (symbol-name b)))))

(defun neomoon-settings-rows ()
  "The settings as alists: var, value, default, type, doc."
  (mapcar (lambda (v)
            `((var . ,(symbol-name v)) (value . ,(symbol-value v))
              (default . ,(eval (car (get v 'standard-value)) t))
              (type . ,(format "%S" (get v 'custom-type)))
              (doc . ,(car (split-string (or (documentation-property v 'variable-documentation) "")
                                         "\n")))))
          (neomoon-settings-vars)))

(defun neomoon-settings-set (var value &optional reset)
  "Set VAR, a setting, to VALUE, or to its default with RESET; keep the choice."
  (unless (memq var (neomoon-settings-vars)) (user-error "%s is not a setting" var))
  (let ((new (if reset (eval (car (get var 'standard-value)) t) value)))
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
  (let* ((kept (neomoon-get "ui/settings"))
         (now (mapcar (lambda (c) (cons (neomoon-settings--renamed (car c)) (cdr c))) kept)))
    (unless (equal now kept) (neomoon-ui-set "settings" now))
    (pcase-dolist (`(,var . ,value) now)
      (when (memq var (neomoon-settings-vars))
        (funcall (or (get var 'custom-set) #'set-default) var value)))))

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

(defun neomoon-settings--all-button ()
  "The phone's button that lists the settings, or puts them away again."
  (let ((all (neomoon-get "ui/settings-all" 'open)))
    (concat "\n" (neomoon-widget-button (if all "Hide settings" "All settings") 'secondary
                                        (lambda () (neomoon-ui-set "settings-all" `((open . ,(not all)))))))))

(defun neomoon-settings--short (r)
  "The setting R as one line of a phone: its name and as much of its value as fits."
  (let ((print-escape-newlines t))
    (concat (truncate-string-to-width
             (format "%s  %S" (string-remove-prefix "neomoon-" (alist-get 'var r)) (alist-get 'value r)) (1- (frame-width)) nil nil "…")
            "\n")))

;; On a phone a hundred names with their values and texts are a wall: what the page is for there
;; (the version, the path, the services) stays, the settings wait behind a button.
(neomoon-defview settings
  :reads (lambda (_) (append '(("ui/settings") ("ui/settings-all"))
                           (mapcar (lambda (h) (list (concat "ui/" (car h)))) neomoon-settings-heads)))
  :nodes (lambda (_)
           (append (cl-loop for (doc . fn) in neomoon-settings-heads for text = (funcall fn)
                            when text collect (cons (concat "head/" doc) text))
                   (and (eq neomoon-region-shape 'narrow) (list (cons "all" (neomoon-settings--all-button))))
                   (and (or (not (eq neomoon-region-shape 'narrow)) (neomoon-get "ui/settings-all" 'open))
                        (mapcar (lambda (r) (cons (alist-get 'var r) r)) (neomoon-settings-rows)))))
  :draw (lambda (r _)
          (cond ((stringp r) (concat r "\n"))
                ((eq neomoon-region-shape 'narrow) (neomoon-settings--short r))
                (t (format "%-32s %-12S %s\n" (alist-get 'var r) (alist-get 'value r) (alist-get 'doc r)))))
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


;;;; User functions

;; The stable user interface: start following, and stop.

;;;; Setup that a live reload repeats

(defun neomoon-setup (&rest _)
  "What the start sets in the running editor and a reload sets again.
Each is safe to repeat, so a promoted fix takes effect without a restart."
  ;; a collection costs the live heap, not the threshold: the stock 800 kB ran 28 a second (12-12)
  ;; and the window scrolls a line at a time, never recentres on point (the user, 12-13)
  (setq gc-cons-threshold (* 64 1024 1024) scroll-conservatively 101)
  (add-hook 'post-command-hook #'neomoon-scroll-margin-keep)   ; `neomoon-scroll-margin'
  ;; the palette is drawn for the dark ground of neomoon-desk: without it the colours land on white
  (unless noninteractive (or (memq 'neomoon-desk custom-enabled-themes) (enable-theme 'neomoon-desk))
    (neomoon-frame-border)
    ;; no bars on any frame, now or a client's later: the desktop had scroll bars (12-14)
    (menu-bar-mode -1)
    (when (fboundp 'tool-bar-mode) (tool-bar-mode -1))
    (when (fboundp 'scroll-bar-mode) (scroll-bar-mode -1))
    ;; Neomacs enables this in a hook of its first GUI frame, which a daemon never has (12-17)
    (unless pixel-scroll-precision-mode   ; it clears make-cursor-line-fully-visible: keep it, as Neomacs does
      (let ((saved (default-value 'make-cursor-line-fully-visible)))
        (pixel-scroll-precision-mode 1)
        (setq-default make-cursor-line-fully-visible saved))))
  (run-hooks 'neomoon-setup-hook))

(add-hook 'neomoon-reload-functions #'neomoon-setup)

(defun neomoon-start (&optional transport)
  "Follow the session of every role of `neomoon-roles' and lay the frame out.
TRANSPORT, `local' or `remote' (default: the one in use, `local'), is how
the editor reaches the owners (`neomoon-transport'): the desktop and a remote
client are this one function.
The work region shows the board, the main region follows its focus (a
role's transcript at first) and the compose box of that role is in the foot
region once `neomoon-talk' is loaded, at the start hook;
the inspector is pinned to the stage region unless something
else is; the narrow shape shows the regions as tabs.  The links are the
shim's sockets, or the gateway's channel in a remote client.
Pending messages and drafts come back from their files first, so a
restart loses no text, and are sent again once the link is live.  Input
is off at the owner unless its role sets `session.shim_input': a refusal
is drawn where the message was (P4)."
  (when transport (neomoon-transport-use transport))
  (neomoon-keys-init)
  (neomoon-apps-load)
  ;; once, after the apps: a choice kept under the name of an app's variable finds it
  (neomoon-settings-restore)
  (neomoon-op-restore)
  (dolist (role neomoon-roles) (neomoon-shim-connect role))
  (neomoon-source-start)
  (neomoon-region-strip-add #'neomoon-link-strip)
  (neomoon-setup)
  (neomoon-region-follow-size)
  (unless noninteractive (neomoon-region-update))
  (neomoon-browse-install)
  (neomoon-reload-snapshot)
  (neomoon-heal-start)
  (when (and (neomoon-can 'cli) (not noninteractive)) (neomoon-api-serve))
  (run-hooks 'neomoon-start-hook)
  (setq neomoon--started t)
  ;; the apps set the defaults of their regions at the hook
  (unless noninteractive (neomoon-region-update)))

(defun neomoon-region-unset ()
  "The regions with no default and no pin: each shows an empty placeholder.
The doctor's regions row (12-13: the board's start point never ran)."
  (seq-remove (lambda (r) (or (assq r neomoon-region--defaults) (neomoon-get "ui/regions" r)))
              (delete-dups (cons 'main (mapcan (lambda (s) (mapcar #'car (cadr s))) neomoon-region--shapes)))))

(defun neomoon-link-down (name)
  "Why the link of NAME, a role or a document, is not live, else nil (P4).
A live link, an absent owner, a terminal role or no link says nothing."
  (let* ((link (neomoon-get (concat "ui/shim/" name))) (why (or (alist-get 'text link) "")))
    (and link (not (memq (alist-get 'state link) '(live absent terminal)))
         (format "%s: link %s%s" name (alist-get 'state link) (if (string-empty-p why) "" (concat ": " why))))))

(defun neomoon-link-strip ()
  "The strip's piece for each session link not live: why, and Retry now (P4).
A document's link (doctor, tasks) is said in its own view only (12-14)."
  (cl-loop for key in (neomoon-state-keys)
           for name = (and (string-prefix-p "ui/shim/" key) (substring key 8))
           for why = (and name (neomoon-get (concat "session/" name)) (neomoon-link-down name))
           when why
           concat (concat (propertize (format " %s " why) 'face 'neomoon-pending)
                          (neomoon-region-tap " Retry now " (let ((n name)) (lambda () (neomoon-shim-retry n)))
                                              'neomoon-button-primary))))

(defun neomoon-stop ()
  "Stop following: the links, the sources, the watch and the frame's size.
The views stay as they are; `neomoon-start' starts again."
  (interactive)
  (setq neomoon--started nil)
  (mapc #'neomoon-shim-disconnect neomoon-roles)
  (neomoon-source-stop)
  (neomoon-heal-stop)
  (when (neomoon-can 'cli) (neomoon-api-stop))
  (remove-hook 'window-size-change-functions #'neomoon-region-resized)
  (remove-hook 'server-after-make-frame-hook #'neomoon-region-new-frame)
  (run-hooks 'neomoon-stop-hook))

(provide 'neomoon)
;;; neomoon.el ends here
