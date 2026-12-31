;;; neomoon-card.el --- The profile of an agent: who it is and what to go to it for -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: convenience
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; The view `profile' of a role, a quick reference and what the stage region shows
;; by default: its emblem, name, what it does now, what it looks after, its
;; character, what to go to it for and what stays the user's.  One buffer a role;
;; the region follows the focus as the transcript does.
;;
;; The document "profiles" is {ROLE: fields}.  A role's fields come from its
;; `profile' in the registry (shipped, or a host's own role) and, field by field
;; over that, from identities/ROLE.profile.json under the services; the symbol of
;; its emblem is identities/ROLE.svg.  That directory is watched, so a change shows
;; at once.  A remote client has no such files: it finds the same in the document
;; "look", which the desktop writes.  docs/custom-roles.md has the format.
;;
;; (`neomoon-profile-' is the CPU profiler, so the names here are `neomoon-card-'.)

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'xml)
(require 'neomoon)
(require 'neomoon-board)
(require 'neomoon-widget)

(declare-function neomoon-devices-look-publish "neomoon-devices" ())

(neomoon-theme--defaces
 (neomoon-card-name "The name on a profile." :inherit bold :height 1.7)
 (neomoon-card-label "The label of a profile's section, in its role's colour." :inherit bold :height 0.85))

(defconst neomoon-card-fields '(pronouns title looks_after personality go_to stays_yours)
  "The fields of a profile that data gives.")

(defconst neomoon-card--margin "  " "The space left of a profile.")

(defconst neomoon-card--beside 24
  "Columns the name needs beside the emblem; with fewer it goes below.")


;;;; The document

(defun neomoon-card--place ()
  "The host's own profiles, or the registry where it has none."
  (let ((own (neomoon-service-file "identities/")))
    (if (file-directory-p own) own (neomoon-source--roles-file))))

(defun neomoon-card--json (file)
  "The JSON FILE, nil without one; a bad one is reported and left out."
  (and (file-readable-p file)
       (condition-case err (neomoon-source-json file)
         (error (display-warning 'neomoon-card (format "%s: %s" file (error-message-string err))) nil))))

(defun neomoon-card--symbol (file)
  "The svg element of FILE, without what an XML file has around it."
  (when (file-readable-p file)
    (let* ((text (neomoon-source-cached file 'text #'identity)) (from (string-search "<svg" text)) (to (string-search "</svg>" text)))
      (if (and from to) (substring text from (+ to 6))
        (display-warning 'neomoon-card (format "%s: no svg element" file)) nil))))

(defun neomoon-card--moved-p (role)
  "Whether 2.0 runs ROLE.
The user's words to such a role lie on the host, and its `user-state' is mounted
here read-only (`v2-words-mounts' of run.nu); any other role's can be written."
  (let ((dir (neomoon-service-file (format "bus/%s/user-state" role))))
    (and (file-directory-p dir) (not (file-writable-p dir)))))

(defun neomoon-card--profiles (_)
  "The document \"profiles\"."
  (let* ((shipped (neomoon-card--json (neomoon-launcher-file "container/roles.json")))
         (agent (neomoon-card--json (neomoon-service-file "identities/agent.json")))
         (called (alist-get 'pronouns agent)))
    (cl-loop
     for (key . role) in (neomoon-card--json (neomoon-source--roles-file))
     for file = (lambda (end) (neomoon-service-file (format "identities/%s%s" key end)))
     ;; the first that has a field gives it; the merged registry of an older image has no `profile'
     for layers = (list (neomoon-card--json (funcall file ".profile.json"))
                        (and (eq key 'manager) called `((pronouns . ,(format "%s/%s" (alist-get 'subj called) (alist-get 'obj called)))))
                        (or (alist-get 'profile role) (alist-get 'profile (alist-get key shipped)))
                        `((pronouns . ,(alist-get 'pronouns role))
                          (looks_after . ,(car (split-string (or (alist-get 'job role) "") "[.:;(]" t " +")))))
     collect (cons key (cl-loop for (field . value) in
                                `(,@(mapcar (lambda (f) (cons f (seq-some (lambda (l) (alist-get f l)) layers))) neomoon-card-fields)
                                  (emoji . ,(alist-get 'emoji role)) (host . ,(alist-get 'host agent))
                                  (emblem . ,(neomoon-card--symbol (funcall file ".svg")))
                                  (v2 . ,(neomoon-card--moved-p key)))
                                when value collect (cons field value))))))

(defun neomoon-card-profile (role)
  "The profile of ROLE; of a role of another host, only what that host says."
  (if-let* ((host (neomoon-role-host role))) `((host . ,host))
    (or (neomoon-get "profiles" (intern role)) (neomoon-get "look" 'profiles (intern role)))))


;;;; What it does now

(defun neomoon-card--work (role)
  "What runs for ROLE, in words, or nil.
The newest of its running task records, one for a tracker item first; without
records, as a role that 2.0 runs may be, the newest job its session lists."
  (let* ((records (seq-filter (lambda (r) (and (equal (alist-get 'where r) role) (equal (alist-get 'state r) "running")
                                               (not (equal (alist-get 'kind r) "service"))))
                              (reverse (neomoon-board-detail-tasks))))
         (record (or (seq-find (lambda (r) (alist-get 'item r)) records) (car records)))
         (item (alist-get 'item record))
         (title (and item (neomoon-get "tracker" 'tracker (intern (format "%s" item)) 'title))))
    (cond (title (format "%s (#%s)" title item))
          (record (neomoon-board--task-title record))
          (t (alist-get 'text (seq-find (lambda (job) (equal (alist-get 'state job) "running"))
                                        (reverse (neomoon-get (concat "session/" role) 'todos))))))))

(defun neomoon-card--status (role)
  "(COLOUR . TEXT), what ROLE does now; COLOUR is a role of the palette."
  (let* ((key (concat "session/" role)) (session (neomoon-get key 'session)) (state (alist-get 'state session)) work)
    (cond ((or (member state '(nil "ended")) (memq (neomoon-get (concat "ui/shim/" role) 'state) '(down absent))) '(dim . "Not running"))
          ((or (equal state "waiting") (seq-some (lambda (p) (equal (alist-get 'state p) "asked")) (neomoon-get key 'permissions)))
           '(wait . "Waiting for you"))
          ((alist-get 'trouble session) '(wait . "Waiting for the API"))
          ((> (or (alist-get 'compacting session) 0) 0) '(done . "Compacting"))
          ((neomoon-board--text (setq work (neomoon-card--work role))) (cons 'done work))
          ((equal state "running") '(done . "Working"))
          (t '(dim . "Idle")))))

(defun neomoon-card--model (role)
  "The family of the model ROLE's session runs on, as \"Opus\", or nil."
  (let ((model (or (neomoon-get (concat "session/" role) 'session 'model) "")))
    (and (string-match "\\`claude-\\(?:[0-9-]+-\\)?\\([a-z]+\\)" model) (capitalize (match-string 1 model)))))


;;;; Drawing

(defun neomoon-card--emblem (px colour symbol initial)
  "An image PX pixels square: a glow in COLOUR behind SYMBOL, an svg element.
Without one it has the letter INITIAL."
  (create-image
   (format "<svg xmlns='http://www.w3.org/2000/svg' width='%d' height='%d' viewBox='0 0 140 140'><defs>\
<radialGradient id='glow'><stop offset='0' stop-color='%s'/><stop offset='.25' stop-color='%s'/><stop offset='.6' stop-color='%s' stop-opacity='.35'/><stop offset='1' stop-color='%s' stop-opacity='0'/></radialGradient>\
<radialGradient id='heart'><stop offset='0' stop-color='#fff' stop-opacity='.9'/><stop offset='.25' stop-color='#fff' stop-opacity='.25'/><stop offset='.6' stop-color='#fff' stop-opacity='0'/></radialGradient></defs>\
<rect width='140' height='140' rx='16' fill='%s'/><circle cx='70' cy='70' r='66' fill='url(#glow)'/><circle cx='70' cy='70' r='66' fill='url(#heart)'/>%s</svg>"
           px px colour colour colour colour (neomoon-theme-color 'surf)
           (if symbol (format "<svg width='140' height='140' viewBox='0 0 140 140'>%s</svg>" symbol)
             (format "<text x='70' y='93' font-size='64' font-weight='700' font-family='sans-serif' text-anchor='middle' fill='%s'>%s</text>"
                     (neomoon-theme-color 'bg) (xml-escape-string initial))))
   'svg t :scale 1))

(defun neomoon-card--beside (image px line texts)
  "IMAGE, PX pixels high, as rows with TEXTS right of it.
Each of TEXTS is (ROWS SCALE TEXT): the row is ROWS times LINE pixels high and
its text SCALE times a line, which never makes it higher than its slice."
  (let ((up (or (ignore-errors (aref (font-info (face-font 'default)) 8)) (* 0.8 line))) (y 0))
    (mapconcat
     (pcase-lambda (`(,rows ,scale ,text))
       (let* ((h (min (- px y) (round (* px (/ rows 6.0)))))
              (ascent (round (* 100 (+ (/ (- h (* scale line)) 2.0) (* scale up))) h)))
         (prog1 (concat (propertize "\u00a0" 'display `((slice 0 ,y ,px ,h) (image ,@(cdr image) :ascent ,ascent)))
                        (and text (concat "  " text)) (propertize "\n" 'line-height t))
           (cl-incf y h))))
     texts "")))

(defun neomoon-card--head (head)
  "The emblem, the name, the role and the status of HEAD, a plist."
  (let* ((room (plist-get head :room)) (line (plist-get head :line)) (px (* 6 (+ line 3)))
         (image (and (plist-get head :svg) (neomoon-card--emblem px (plist-get head :colour) (plist-get head :emblem) (plist-get head :initial))))
         (left (- room (if image (+ 2 (ceiling px (frame-char-width))) 0)))
         (beside (and image (>= left neomoon-card--beside)))
         (cut (lambda (text width) (if beside (truncate-string-to-width text width nil nil "…") text)))
         (name (propertize (funcall cut (plist-get head :name) (floor left 1.7)) 'face 'neomoon-card-name))
         (who (propertize (funcall cut (plist-get head :who) left) 'face 'shadow))
         (status (plist-get head :status))
         (now (concat (propertize "●" 'face `(:foreground ,(neomoon-theme-color (car status)))) " "
                      (funcall cut (string-replace "\n" " " (cdr status)) (- left 2)))))
    (cond (beside (neomoon-card--beside image px line `((1 1 nil) (2 1.7 ,name) (1 1 ,who) (1 1 ,now) (1 1 nil))))
          (t (concat (if image (neomoon-card--beside image px line (make-list 6 '(1 1 nil)))
                       (concat (plist-get head :sign) " "))
                     name "\n" who "\n" now "\n")))))

(defun neomoon-card--draw (node _role)
  "The text of NODE, (KIND . DATA) of `neomoon-card--nodes'."
  (let ((text (pcase node
                (`(bar . ,colour) (concat (neomoon-widget-cap 'top 4 `(:background ,colour)) (propertize "\n" 'face '(:height 8)) "\n"))
                (`(head . ,head) (neomoon-card--head head))
                (`(foot ,rule . ,foot)
                 (concat (and rule (propertize "\u00a0" 'display '(space :align-to (- right 2)) 'face `(:underline ,(neomoon-theme-color 'line))))
                         "\n" (propertize foot 'face 'neomoon-time) "\n"))
                (`(,(and kind (or 'lines 'chips)) ,label ,colour . ,texts)
                 (concat "\n" (propertize (upcase label) 'face `(:inherit neomoon-card-label :foreground ,colour)) "\n"
                         (if (eq kind 'lines) (string-join texts "\n")
                           (mapconcat (lambda (c) (neomoon-widget-chip c :trait 0.06)) texts " "))
                         "\n")))))
    (if (eq (car node) 'bar) text
      (propertize text 'line-prefix neomoon-card--margin 'wrap-prefix neomoon-card--margin))))

(defun neomoon-card--nodes (role)
  "The nodes of ROLE's profile; a section without data is left out."
  ;; the bar says whose it is, in its colour; a window under 50 columns wraps too
  (setq header-line-format nil word-wrap t cursor-in-non-selected-windows nil)
  (setq-local truncate-partial-width-windows nil fringe-indicator-alist '((continuation nil nil)))
  (let* ((profile (neomoon-card-profile role)) (colour (neomoon-role-colour role)) (name (neomoon-role-name role))
         (svg (and (neomoon-widget-svg-p) t)) (initial (upcase (substring name 0 1)))
         (pronouns (alist-get 'pronouns profile)) (host (alist-get 'host profile))
         (title (or (alist-get 'title profile) (capitalize (neomoon-role-key role))))
         (go-to (format "Go to %s for" (or (cadr (split-string (or pronouns "") "/")) "them")))
         (foot (string-join (delq nil (list (and (alist-get 'v2 profile) "Runs on 2.0") (neomoon-card--model role))) " · ")))
    `(,@(and svg `((bar bar . ,colour)))
      (head head :name ,name :initial ,initial :sign ,(or (alist-get 'emoji profile) initial)
            :who ,(string-join (delq nil (list pronouns (if host (format "%s of %s" title host) title))) " · ")
            :status ,(neomoon-card--status role) :colour ,colour :emblem ,(alist-get 'emblem profile)
            :svg ,svg :line ,(frame-char-height) :room ,(- (neomoon-widget-room) (* 2 (length neomoon-card--margin))))
      ,@(cl-loop for (field kind label most) in `((looks_after lines "Looks after" 1) (personality chips "Personality" 3)
                                                  (go_to lines ,go-to 2) (stays_yours lines "Stays yours" 1))
                 for texts = (take most (ensure-list (alist-get field profile)))
                 when texts collect `(,field ,kind ,label ,colour ,@texts))
      ,@(and (not (string-empty-p foot)) `((foot foot ,svg . ,foot))))))

(neomoon-defview profile
  :reads (lambda (role)
           (let ((key (concat "session/" role)))
             `((,key session) (,key permissions) (,key todos) (,(concat "ui/shim/" role)) ("tasks") ("tracker")
               ("profiles") ("look" profiles) ("roles") ("role-colours") ("ui/hosts"))))
  :nodes #'neomoon-card--nodes :draw #'neomoon-card--draw
  :args (lambda () neomoon-roles))


;;;; App

(defun neomoon-card--relay (&rest _)
  "Have the desktop's look, which carries the profiles to the remotes, written."
  (when (fboundp 'neomoon-devices-look-publish)
    (neomoon-defer #'neomoon-devices-look-publish 0.5 'neomoon-devices-look-publish)))

(defun neomoon-card-start ()
  "Show the profile of the role in focus in the stage region by default."
  (neomoon-region-default 'stage (lambda () (neomoon-view-open 'profile (neomoon-focus-role))))
  (when (neomoon-can 'files)
    (neomoon-subscribe '("profiles") #'neomoon-card--relay)
    (neomoon-card--relay)))

(neomoon-app neomoon-card
  :sources (("profiles" neomoon-card--place neomoon-card--profiles))
  :points ((neomoon-start-hook . neomoon-card-start)))

(provide 'neomoon-card)
;;; neomoon-card.el ends here
