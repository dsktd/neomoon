;;; neomoon-commit.el --- A ```commit fence: a commit's files and their diffs -*- lexical-binding: t -*-

;; Package-Requires: ((emacs "29.1"))
;; Version: 0.1.0
;; Keywords: tools, vc
;; SPDX-License-Identifier: Unlicense

;;; Commentary:

;; A reply shows a change with a fence whose body is `<absolute repo path>
;; <rev>' or `<absolute repo path> <rev>..<rev>': the subject, then a row per
;; file with its added and removed lines, which opens that file's diff, drawn
;; as an Edit row's is (neomoon-fences, neomoon-difft).  Git runs in the
;; background and what it gave is kept.
;;
;; An agent writes the body, so it is data.  Git gets an argument list, never a
;; shell; a rev matches a strict pattern and never starts with "-"; the
;; repository and its git directory are under `neomoon-root' by their true
;; names; and only plumbing runs, with every way a repository's config can name
;; a program turned off.  A body that is refused is shown as code with why.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'neomoon)
(require 'neomoon-core)
(require 'neomoon-view)
(require 'neomoon-difft)
(require 'neomoon-fences)
(require 'neomoon-transcript)

(defconst neomoon-commit-files 50 "Files listed; more are counted.")
(defconst neomoon-commit-blob-max 200000 "A larger file's diff is not shown.")
(defconst neomoon-commit-lines 600 "Lines of one file's diff that are shown.")
(defconst neomoon-commit-jobs 2 "Git jobs that may run at once.")
(defconst neomoon-commit-cache-max 100 "Results kept before the tables are emptied.")
(defconst neomoon-commit--rev-re "\\`[A-Za-z0-9_][A-Za-z0-9_./^~-]\\{0,99\\}\\'" "What a rev may look like.")
(defconst neomoon-commit--empty-tree "4b825dc642cb6eb9a060e54bf8d69288fbee4904" "Git's tree of nothing.")

(defvar neomoon-commit--state (make-hash-table :test #'equal)
  "By fence body: `run', a string (why it failed), or a plist of the commit.")
(defvar neomoon-commit--files (make-hash-table :test #'equal)
  "By (BODY . PATH): `run', a string (why there is no diff), or a plist of it.")
(defvar neomoon-commit--running 0 "Git jobs in progress.")


;;;; Git

(defun neomoon-commit--git (repo args callback)
  "Run git ARGS in REPO and call CALLBACK with (CODE OUTPUT).
Nothing the repository's config names may run: no external diff or textconv
\(plumbing and the flags), no monitor, hook, pager, signature check or fetch."
  (let ((default-directory "/")
        (process-environment
         (append '("GIT_OPTIONAL_LOCKS=0" "GIT_NO_LAZY_FETCH=1" "GIT_ALLOW_PROTOCOL=" "GIT_TERMINAL_PROMPT=0"
                   "GIT_NO_REPLACE_OBJECTS=1" "GIT_PAGER=cat" "GIT_DIR" "GIT_WORK_TREE" "GIT_COMMON_DIR"
                   "GIT_EXTERNAL_DIFF" "GIT_CONFIG_PARAMETERS")
                 process-environment)))
    (neomoon-proc-run (append (list "git" "--no-pager" "--literal-pathspecs"
                                    "-c" "core.fsmonitor=false" "-c" "core.hooksPath=/dev/null"
                                    "-c" "core.pager=cat" "-c" "log.showSignature=false" "-c" "protocol.allow=never"
                                    "-C" repo)
                              args)
                      callback 10)))

(defun neomoon-commit--chain (repo commands callback &optional outs)
  "Run the git COMMANDS in REPO in turn, then CALLBACK with their outputs.
A nil command gives an empty output.  A failing one ends the chain: CALLBACK
gets nil."
  (cond ((null commands) (funcall callback (nreverse outs)))
        ((null (car commands)) (neomoon-commit--chain repo (cdr commands) callback (cons "" outs)))
        (t (neomoon-commit--git repo (car commands)
                                (lambda (code out)
                                  (if (eq code 0)
                                      (neomoon-commit--chain repo (cdr commands) callback (cons out outs))
                                    (funcall callback nil)))))))

(defun neomoon-commit--under-p (path)
  "The true name of the directory PATH when it is under `neomoon-root'."
  (let ((file-name-handler-alist nil))   ; a remote-looking name connects nowhere
    (when (and (file-name-absolute-p path) (not (string-prefix-p "~" path)) (file-directory-p path))
      (let ((true (file-truename path)))
        (and (file-in-directory-p true (file-truename neomoon-root)) true)))))

(defun neomoon-commit--parse (body)
  "BODY as (REPO FROM TO), FROM nil for one commit, or a string: why not."
  (let ((line (string-trim body)))
    (cond
     ((or (string-search "\n" line) (string-search "\0" line)
          (not (string-match "\\`\\(/.*?\\)[ \t]+\\([^ \t]+\\)\\'" line)))
      "want one line: <absolute repo path> <rev> or <rev>..<rev>")
     (t (let* ((path (match-string 1 line)) (revs (split-string (match-string 2 line) "\\.\\."))
               (repo (neomoon-commit--under-p path)))
          (cond ((not repo) "not a directory under the workspace root")
                ((not (and (<= (length revs) 2)
                           (seq-every-p (lambda (r) (string-match-p neomoon-commit--rev-re r)) revs)))
                 "not a rev")
                ((cdr revs) (list repo (car revs) (cadr revs)))
                (t (list repo nil (car revs)))))))))


;;;; Jobs

(defun neomoon-commit--redraw ()
  "Mark every open view dirty and draw it when idle."
  (mapc #'neomoon-view-mark-dirty (neomoon-view-buffers))
  (neomoon-idle #'neomoon-view-flush 'neomoon-commit))

(defun neomoon-commit--put (table key value)
  "Keep VALUE under KEY in TABLE, ending a job, and draw again."
  (cl-decf neomoon-commit--running)
  (puthash key value table)
  (neomoon-commit--redraw))

(defun neomoon-commit--claim (table key)
  "Take a job slot for KEY of TABLE; nil when it is taken or none is free."
  (when (and (not (gethash key table)) (< neomoon-commit--running neomoon-commit-jobs))
    (when (>= (hash-table-count table) neomoon-commit-cache-max) (clrhash table))
    (cl-incf neomoon-commit--running)
    (puthash key 'run table)))

(defun neomoon-commit--records (out)
  "The files of `diff-tree --raw --numstat -z' OUT.
Each is (PATH OLD-PATH OLD-OID NEW-OID ADDED REMOVED),
ADDED nil for binary."
  (let ((parts (split-string out "\0")) (raws (make-hash-table :test #'equal)) files)
    (while parts
      (let ((part (pop parts)))
        (cond ((string-match "\\`:[0-7]+ [0-7]+ \\([0-9a-f]+\\) \\([0-9a-f]+\\) \\([A-Z]\\)" part)
               (let* ((old (match-string 1 part)) (new (match-string 2 part))
                      (moved (member (match-string 3 part) '("R" "C")))
                      (from (pop parts)) (to (if moved (pop parts) from)))
                 (puthash to (list to from old new) raws)))
              ((string-match "\\`\\([0-9-]+\\)\t\\([0-9-]+\\)\t\\(\\(?:.\\|\n\\)*\\)\\'" part)
               (let ((add (match-string 1 part)) (del (match-string 2 part)) (path (match-string 3 part)))
                 (when (string-empty-p path) (pop parts) (setq path (pop parts)))
                 (when-let* ((raw (gethash path raws)))
                   (push (append raw (if (equal add "-") (list nil nil)
                                       (list (string-to-number add) (string-to-number del))))
                         files)))))))
    (nreverse files)))

(defun neomoon-commit--subject (object)
  "The subject of the commit OBJECT, as `cat-file commit' gives it."
  (if (string-match "\n\n\\([^\n]*\\)" object) (match-string 1 object) ""))

(defun neomoon-commit--start (body repo from to)
  "Read the commit or range of the fence BODY: FROM (or nil) to TO in REPO."
  (when (neomoon-commit--claim neomoon-commit--state body)
    (let ((fail (lambda (why) (neomoon-commit--put neomoon-commit--state body why)))
          (commit (lambda (rev) (list "rev-parse" "--verify" "-q" "--end-of-options" (concat rev "^{commit}"))))
          (oid (lambda (out) (and (string-match "^[0-9a-f]\\{40,64\\}$" out) (match-string 0 out)))))
      (neomoon-commit--chain
       repo (list '("rev-parse" "--path-format=absolute" "--git-common-dir"))
       (lambda (outs)
         (if (not (and outs (neomoon-commit--under-p (car (last (split-string (car outs) "\n" t))))))
             (funcall fail "not a repository under the workspace root")
           (neomoon-commit--chain
            repo (list (funcall commit to) (and from (funcall commit from)))
            (lambda (outs)
              (if (not outs) (funcall fail "no such commit")
                (let ((b (funcall oid (car outs))) (a (and from (funcall oid (cadr outs)))))
                  (neomoon-commit--git
                   repo (list "cat-file" "commit" b)
                   (lambda (_ object)
                     (let* ((header (car (split-string object "\n\n")))
                            (a (or a (and (string-match "^parent \\([0-9a-f]+\\)$" header) (match-string 1 header))
                                   neomoon-commit--empty-tree)))
                       (neomoon-commit--chain
                        repo (list (list "diff-tree" "-r" "-M" "-z" "--raw" "--numstat" "--no-abbrev"
                                         "--no-ext-diff" "--no-textconv" a b "--"))
                        (lambda (outs)
                          (if (not outs) (funcall fail "git could not compare them")
                            (let ((files (neomoon-commit--records (car outs))))
                              (neomoon-commit--put
                               neomoon-commit--state body
                               (list :repo repo :from a :to b :range (and from t)
                                     :subject (neomoon-commit--subject object)
                                     :files (take neomoon-commit-files files)
                                     :more (length (nthcdr neomoon-commit-files files)))))))))))))))))))))

(defun neomoon-commit--hunks (patch)
  "The hunks of the unified PATCH, at most `neomoon-commit-lines' rows.
Each is (START OLD-START . ROWS),
ROWS as `neomoon-fences--diff-text' takes them."
  (let ((n 0) hunks rows head (i 0) (j 0))
    (cl-flet ((close () (when head (push (append head (nreverse rows)) hunks) (setq head nil rows nil))))
      (dolist (l (split-string patch "\n"))
        (cond ((string-match "\\`@@ -\\([0-9]+\\)\\(?:,[0-9]+\\)? \\+\\([0-9]+\\)" l)
               (close)
               (setq i (string-to-number (match-string 1 l)) j (string-to-number (match-string 2 l))
                     head (list j i)))
              ((and head (< n neomoon-commit-lines) (> (length l) 0) (memq (aref l 0) '(?\s ?+ ?-)))
               (cl-incf n)
               (let ((mark (substring l 0 1)) (text (substring l 1)))
                 (push (list mark text j (pcase mark ("-" (1- i)) ("+" (1- j)))) rows)
                 (unless (equal mark "+") (cl-incf i))
                 (unless (equal mark "-") (cl-incf j))))))
      (close))
    (nreverse hunks)))

(defun neomoon-commit--file-start (body commit file)
  "Read the diff of FILE, a record of COMMIT, the fence BODY's."
  (pcase-let* ((`(,path ,old-path ,old ,new . ,_) file)
               (key (cons body path)) (repo (plist-get commit :repo))
               (blob (lambda (verb oid) (and (not (string-match-p "\\`0+\\'" oid)) (list "cat-file" verb oid))))
               (fail (lambda (why) (neomoon-commit--put neomoon-commit--files key why))))
    (when (neomoon-commit--claim neomoon-commit--files key)
      (neomoon-commit--chain
       repo (list (funcall blob "-s" old) (funcall blob "-s" new))
       (lambda (sizes)
         (cond
          ((not sizes) (funcall fail "git could not read the file"))
          ((seq-some (lambda (s) (> (string-to-number s) neomoon-commit-blob-max)) sizes)
           (funcall fail "too large to show"))
          (t (neomoon-commit--chain
              repo (list (append (list "diff-tree" "-r" "-p" "-M" "-U3" "--no-ext-diff" "--no-textconv" "--no-color"
                                       (plist-get commit :from) (plist-get commit :to) "--")
                                 (delete-dups (list old-path path)))
                         (funcall blob "blob" old) (funcall blob "blob" new))
              (lambda (outs)
                (if (not outs) (funcall fail "git could not read the file")
                  (neomoon-commit--put neomoon-commit--files key
                                       (list :hunks (neomoon-commit--hunks (car outs))
                                             :old (cadr outs) :new (caddr outs)))))))))))))


;;;; Drawing

(defun neomoon-commit--diff (body commit file)
  "The diff of FILE of COMMIT, the fence BODY's: nothing was opened before this."
  (let* ((path (car file)) (state (gethash (cons body path) neomoon-commit--files)))
    (cond
     ((null (nth 4 file)) (propertize "binary file\n" 'face 'neomoon-time))
     ((stringp state) (propertize (concat "⚠ " state "\n") 'face 'neomoon-error))
     ((consp state)
      (let ((key (list 'neomoon-commit body path))
            (name (expand-file-name path (plist-get commit :repo))))
        (neomoon-difft-want
         key (lambda ()
               (let ((old (plist-get state :old)) (new (plist-get state :new)))
                 (list (list :name path :old old :new new :line 0 :column 0
                             :old-lines (split-string old "\n") :new-lines (split-string new "\n"))))))
        (neomoon-difft-painted
         (if (not (plist-get state :hunks)) (propertize "no changed lines\n" 'face 'neomoon-time)
           (mapconcat (pcase-lambda (`(,start ,old-start . ,rows))
                        (neomoon-fences--diff-text name (cons start rows) key 0 old-start))
                      (plist-get state :hunks) "")))))
     (t (when (null state)
          (neomoon-defer (lambda () (neomoon-commit--file-start body commit file)) 0 (list 'neomoon-commit body path)))
        (propertize "reading the diff…\n" 'face 'neomoon-time)))))

(defun neomoon-commit--key (body path)
  "The fold of the file PATH of the fence BODY in the message being drawn."
  (when-let* ((uuid (cdr neomoon-widget-context)))
    (intern (format "%s/commit-%s" uuid (substring (md5 (concat body "\0" path)) 0 10)))))

(defun neomoon-commit--file-row (body commit file)
  "The row of FILE of COMMIT, the fence BODY's, with its diff when open."
  (pcase-let* ((`(,path ,old-path ,_ ,_ ,add ,del) file)
               (key (neomoon-commit--key body path))
               (open (and key (alist-get key (neomoon-get "ui/folds"))))
               (name (replace-regexp-in-string
                      "[\n\t]" " " (if (equal path old-path) path (format "%s → %s" old-path path))))
               (label (format "%s %s" (if open "⌄" "›") name))
               (row (concat (if key (neomoon-widget-button label 'chip
                                                           (lambda () (neomoon-transcript-inline-fold-toggle key))
                                                           :help "Show or hide this file's diff")
                              label)
                            " "
                            (if add (concat (propertize (format "+%d" add) 'face 'diff-indicator-added) " "
                                            (propertize (format "−%d" del) 'face 'diff-indicator-removed))
                              (propertize "binary" 'face 'neomoon-time))
                            (and open (concat "\n" (string-remove-suffix "\n" (neomoon-commit--diff body commit file)))))))
    (when key (put-text-property 0 (length row) 'neomoon-fold key row))
    row))

(defun neomoon-commit--magit (commit)
  "The button that opens COMMIT in magit, or nil: by its ids, not the body."
  (let ((to (plist-get commit :to)))
    (neomoon-fences-magit-button (plist-get commit :repo)
                                 (if (plist-get commit :range) (concat (plist-get commit :from) ".." to) to))))

(defun neomoon-commit--refused (body why)
  "The fence BODY as code, with WHY it is not drawn."
  (concat (propertize body 'face 'neomoon-code) "\n" (propertize (format "⚠ commit not drawn: %s" why) 'face 'neomoon-error)))

(defun neomoon-commit--draw (body)
  "What the commit fence BODY shows now."
  (pcase (neomoon-commit--parse body)
    ((and why (pred stringp)) (neomoon-commit--refused body why))
    (`(,repo ,from ,to)
     (let ((state (gethash body neomoon-commit--state)))
       (cond
        ((stringp state) (neomoon-commit--refused body state))
        ((consp state)
         (let ((files (plist-get state :files)) (more (plist-get state :more)))
           (mapconcat
            #'identity
            (append
             (list (concat (propertize (substring (plist-get state :to) 0 8) 'face 'neomoon-time) " "
                           (and (plist-get state :range) (propertize "range, ending in " 'face 'neomoon-time))
                           (propertize (plist-get state :subject) 'face 'neomoon-bold)
                           (if-let* ((button (neomoon-commit--magit state))) (concat " " button) "")))
             (mapcar (lambda (f) (neomoon-commit--file-row body state f)) files)
             (cond ((null files) (list (propertize "no files changed" 'face 'neomoon-time)))
                   ((> more 0) (list (propertize (format "%d more files" more) 'face 'neomoon-time)))))
            "\n")))
        (t (when (null state)
             (neomoon-defer (lambda () (neomoon-commit--start body repo from to)) 0.2 (list 'neomoon-commit body)))
           (concat (propertize body 'face 'neomoon-code) "\n" (propertize "reading the commit…" 'face 'neomoon-time))))))))

(defun neomoon-commit--fence (draw lang body)
  "The commit fence BODY drawn, else what DRAW gives LANG and BODY."
  (cond ((equal lang "commit") (neomoon-commit--draw body))
        (draw (funcall draw lang body))))

(defun neomoon-commit--state-of (block)
  "What the commit fences in the text of BLOCK show, to draw it again."
  (let ((text (or (alist-get 'text block) "")) (pos 0) states)
    (while (string-match "^[ \t]*```commit[ \t]*\n\\(\\(?:.*\n\\)*?\\)[ \t]*```" text pos)
      (setq pos (match-end 0))
      (let* ((body (string-remove-suffix "\n" (match-string 1 text)))
             (state (gethash body neomoon-commit--state)))
        (push (cons state (and (consp state)
                               (mapcar (lambda (f) (gethash (cons body (car f)) neomoon-commit--files))
                                       (plist-get state :files))))
              states)))
    states))

(defun neomoon-commit--state-advice (orig role block)
  "ORIG's state of BLOCK in ROLE's transcript, plus that of its commits."
  (let ((base (funcall orig role block)) (mine (neomoon-commit--state-of block)))
    (if mine (cons mine base) base)))

(defun neomoon-commit--hook (&rest _)
  "Put the drawing around the fence function and the state, once."
  (remove-function neomoon-md-fence-function #'neomoon-commit--fence)
  (add-function :around neomoon-md-fence-function #'neomoon-commit--fence '((depth . -45)))
  (advice-add 'neomoon-transcript-inline-state :around #'neomoon-commit--state-advice))

(neomoon-app neomoon-commit
  :needs (files "runs git in the repository")
  :points ((neomoon-setup-hook . neomoon-commit--hook)))

(provide 'neomoon-commit)
;;; neomoon-commit.el ends here
