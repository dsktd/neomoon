;;; neomoon-command-test.el --- Tests of neomoon-command.el: a command and the code in it, to read -*- lexical-binding: t -*-

(require 'ert)
(require 'neomoon-command)
(require 'neomoon-test-util)
(require 'treesit)
(require 'nushell-ts-mode nil t)

(defun neomoon-command-test--plain (command)
  "COMMAND as shown, without its colours, by no formatter."
  (clrhash neomoon-command--shown)
  (let (exec-path) (substring-no-properties (neomoon-command-text command))))

(defun neomoon-command-test--faced-p (word text)
  "Whether the first WORD of TEXT has a face."
  (get-text-property (string-search word text) 'face text))

(ert-deftest neomoon-command-is-laid-out-coloured-and-never-lost ()
  (clrhash neomoon-command--shown)
  (let ((text (neomoon-command-text "if true; then echo \"a b\"; fi")))
    (should (string-match-p "echo \"a b\"" text))
    (should (neomoon-command-test--faced-p "\"a b" text)))
  (when (executable-find "shfmt")
    (should (equal (substring-no-properties (neomoon-command-text "cd /x; ls   -l; pwd")) "cd /x\nls -l\npwd")))
  ;; what shfmt cannot read, or no shfmt (the phone), is shown as it is
  (should (equal (substring-no-properties (neomoon-command-text "echo 'open")) "echo 'open"))
  (should (equal (neomoon-command-test--plain "a;   b") "a;   b")))

(ert-deftest neomoon-command-a-shell-in-a-shell-is-the-command-itself ()
  (should (equal (neomoon-command-test--plain "bash -c 'ls -l | wc'") "ls -l | wc"))
  (should (equal (neomoon-command-test--plain "/usr/bin/bash -lc \"echo \\\"a b\\\" \\$HOME\"") "echo \"a b\" $HOME"))
  (should (equal (neomoon-command-test--plain "bash -c 'echo '\\''hi'\\'''") "echo 'hi'"))
  (should (equal (neomoon-command-test--plain "bash -c \"bash -c 'ls'\"") "ls"))
  ;; one that says more than its string stays, and so does what is no shell's
  (should (equal (neomoon-command-test--plain "bash -c 'ls' && pwd") "bash -c 'ls' && pwd"))
  (should (equal (neomoon-command-test--plain "bash -c 'echo $1' _ x") "bash -c 'echo $1' _ x")))

(ert-deftest neomoon-command-a-timeout-around-it-all-is-its-limit ()
  (pcase-dolist (`(,command ,shown ,limit)
                 '(("timeout 5 bash -c 'ls | wc'" "ls | wc" 5) ("timeout -k 5 2m cargo test 2>&1" "cargo test 2>&1" 120)
                   ("timeout --foreground 1.5h make" "make" 5400.0) ("bash -c 'timeout 9 ls'" "ls" 9)
                   ("timeout 30 bash -c 'timeout 9 ls'" "ls" 9) ("timeout 50 cat <<'E'\na; b\nE\n" "cat <<'E'\na; b\nE\n" 50)
                   ;; not all of it, or no time limit
                   ("timeout 5 ls | head" "timeout 5 ls | head" nil) ("timeout 5 ls; pwd" "timeout 5 ls; pwd" nil)
                   ("timeout 5 cat <<E\nE\nls" "timeout 5 cat <<E\nE\nls" nil) ("timeout 0 ls" "timeout 0 ls" nil)
                   ("timeout --help" "timeout --help" nil) ("ls" "ls" nil)))
    (should (equal (neomoon-command-test--plain command) shown))
    (should (equal (neomoon-command-limit command) limit))))

(ert-deftest neomoon-command-a-timeout-inside-it-shows-its-time-over-the-text ()
  (cl-flet ((shown (command) (neomoon-command-test--plain command)
                   (let ((text (neomoon-command-text command)))
                     (get-text-property (string-search "timeout" text) 'display text))))
    (should (equal (shown "cd /x && timeout 60 make") "≤60s "))
    (should (equal (shown "ls; X=1 timeout -k 5 2m make | head") "≤2m "))
    (should-not (shown "echo timeout 5 x"))
    (should-not (shown "echo 'a\ntimeout 5 x'"))))

(ert-deftest neomoon-command-on-another-host-starts-with-its-name ()
  "`on desktop CMD' has the host's name before the command, over the real text."
  (let* ((command "on desktop journalctl --user -n 5 | grep err") (text (neomoon-command-text command)))
    (should (equal (substring-no-properties text) command))
    (should (equal (substring-no-properties (get-text-property 0 'display text)) "desktop ▸ "))
    (should-not (get-text-property (string-search "journalctl" text) 'display text)))
  (should (eq (neomoon-command-kind "on desktop podman ps") 'container))
  (dolist (not-one '("echo 'on desktop ls'" "turn on desktop ls" "on"))
    (let ((text (neomoon-command-text not-one)))
      (should-not (text-property-not-all 0 (length text) 'display nil text)))))

(ert-deftest neomoon-command-a-cd-before-it-is-its-folder ()
  "`cd DIR && CMD' has the folder before the command, over the real text."
  (pcase-dolist (`(,command ,shown)
                 '(("cd /x/y && ls -l" "/x/y ▸ ") ("cd \"/a b\" && ls" "/a b ▸ ")
                   ;; no plain folder, or not for what comes after it
                   ("cd $D && ls" nil) ("cd - && ls" nil) ("cd /x" nil) ("cd /x || ls" nil) ("echo 'cd /x && ls'" nil)))
    (dolist (text (list (neomoon-command-text command) (neomoon-command-title command)))
      (should (equal (substring-no-properties text) command))
      (should (equal (get-text-property 0 'display text) shown))
      (when shown (should-not (get-text-property (string-search "ls" text) 'display text))))))

(ert-deftest neomoon-command-its-language-is-what-it-only-runs ()
  (pcase-dolist (`(,command . ,language)
                 '(("python3 - <<'E'\na; b\nE" . python) ("X=1 timeout 5 /usr/bin/python3 a.py | head" . python) ("env A=b nu -c 'ls; pwd'" . nu)
                   ("nu check.nu 2>&1" . nu) ("cd x && python3 a.py" . sh) ("python3 a.py; ls" . sh) ("python3 a.py || ls" . sh)
                   ("nucleus x" . sh) ("ls" . sh) ("" . sh)))
    (should (equal (cons command (neomoon-command-language command)) (cons command language)))))

(ert-deftest neomoon-command-its-kind-is-what-its-first-program-does ()
  (pcase-dolist (`(,command . ,kind)
                 '(("git -C /x log" . git) ("cd /x && git status | head" . git) ("cd \"/a b\"\nX=1 timeout 60 git push" . git)
                   ("grep -rn x ." . search) ("set -e; find . -name x" . search) ("ls -l | wc" . read) ("/usr/bin/tail -n 3 x" . read)
                   ("sed -n 1,5p x" . read) ("sed -i s/a/b/ x" . edit) ("sed -E -i.bak s/a/b/ x" . edit) ("rm x" . delete) ("sleep 5" . wait)
                   ("mkdir -p a && cp x a" . files) ("mkdir -p a" . files) ("nice -n 19 cargo build" . rust) ("cargo -q test" . test)
                   ("/opt/x/neomoon-track -- nix build .#x" . nix) ("curl -s x" . web)
                   ;; a language of its own, or nothing known
                   ("python3 a.py" . python) ("nu -c 'git log'" . nu) ("for i in a; do git log; done" . sh) ("tracker list" . sh)
                   ("gitk" . sh) ("cd /x" . sh) ("X=1" . sh) ("" . sh)))
    (should (equal (cons command (neomoon-command-kind command)) (cons command kind)))))

(defun neomoon-command-test--with (face command)
  "The texts of COMMAND that are shown in FACE."
  (clrhash neomoon-command--shown)
  (let* (exec-path (text (neomoon-command-text command)) (pos 0) found)
    (while (< pos (length text))
      (let ((next (next-single-property-change pos 'face text (length text))))
        (when (memq face (ensure-list (get-text-property pos 'face text))) (push (substring-no-properties text pos next) found))
        (setq pos next)))
    (nreverse found)))

(ert-deftest neomoon-command-its-words-are-told-apart ()
  "The parse says what is a command and what an option."
  (should (treesit-language-available-p 'bash))
  (pcase-dolist (`(,command ,names ,options)
                 '(("git log --oneline -n 5 \"$X\" file | grep -v 'a -b'" ("git" "grep") ("--oneline" "-n" "-v"))
                   ;; no word that only starts like `do' or `env', no value
                   ("cd /x/_tools/dotfiles environment && X=abc\nenv A=b make -j4 --x=y" ("cd" "env" "make") ("-j4" "--x"))
                   ("for f in do then; do ./run.sh $f - -- -5 --a=\"$f\"; done" ("./run.sh") ("--a"))
                   ;; one that another runs
                   ("sudo -u me nohup ls -l; setsid; env -i" ("sudo" "nohup" "ls" "setsid" "env") ("-u" "-l" "-i"))
                   ("until grep x; do timeout -k 5 2m make -B; done" ("grep" "make") ("-B"))
                   ("echo sudo ls; \"/a b/c\" -x; $c -y" ("echo") ("-x" "-y"))
                   ("[ -f x ] && export -n A" nil ("-f" "-n"))
                   ;; what is in a string or a document is no command
                   ("cat <<'E' > x\nls -l\nE" ("cat") nil)))
    (should (equal (list command (neomoon-command-test--with 'font-lock-function-call-face command))
                   (list command names)))
    (should (equal (list command (neomoon-command-test--with 'font-lock-constant-face command)) (list command options)))))

(ert-deftest neomoon-command-the-flags-of-nushell-are-told-apart ()
  (skip-unless (and (fboundp 'nushell-ts-mode) (treesit-language-available-p 'nu)))
  (let ((command "nu -c 'ls -l --all | where size > 3 | each {|r| ^git -C $r.name log }'"))
    (should (equal (neomoon-command-test--with 'font-lock-function-call-face command) '("ls" "where" "each" "git")))
    (should (equal (neomoon-command-test--with 'font-lock-constant-face command) '("-l" "--all" "-C")))))

(ert-deftest neomoon-command-without-a-grammar-has-the-colours-of-its-mode ()
  "As on the phone."
  (let ((buffer (get-buffer " *neomoon-command sh*"))) (when buffer (kill-buffer buffer)))
  (cl-letf (((symbol-function 'treesit-language-available-p) #'ignore))
    (let ((command "timeout 5 make && echo 'a b'"))
      (should (equal (neomoon-command-test--plain command) command))
      (should (equal (neomoon-command-test--with 'font-lock-string-face command) '("'a b'")))))
  (kill-buffer " *neomoon-command sh*"))

(ert-deftest neomoon-command-code-alone-is-shown-without-its-program ()
  (pcase-dolist (`(,command . ,shown)
                 '(("nu -c 'ls | get name'" . "ls | get name") ("/bin/nu --login -c \"ls\" 2>&1" . "ls") ("timeout 9 nu -c 'ls'" . "ls")
                   ("python3 -I -c '\nimport os\nos.sep\n'" . "import os\nos.sep") ("python3 - <<'EOF'\nimport os\nEOF\n" . "import os")
                   ("nu -c 'ls' | wc" . "nu -c 'ls' | wc") ("X=1 nu -c 'ls'" . "X=1 nu -c 'ls'") ("nu -c 'ls'; pwd" . "nu -c 'ls'; pwd")
                   ("python3 -c 'x' a b" . "python3 -c 'x' a b") ("python3 - a <<'E'\nx\nE" . "python3 - a <<'E'\nx\nE")
                   ("bash -euo pipefail -c 'ls'" . "bash -euo pipefail -c 'ls'") ("cat > a.py <<'E'\nx\nE" . "cat > a.py <<'E'\nx\nE")))
    (should (equal (cons command (neomoon-command-test--plain command)) (cons command shown)))))

(ert-deftest neomoon-command-nushell-has-a-line-for-each-statement ()
  (pcase-dolist (`(,code . ,shown)
                 '(("let f = 1; print $f;ls" . "let f = 1\nprint $f\nls") ("ls;" . "ls;") ("ls; # a; b\npwd" . "ls\n# a; b\npwd")
                   ("ls | each {|r| a; b }; [1; 2]" . "ls | each {|r| a; b }\n[1; 2]")
                   ("print \"a; \\\"b\"; print $\"(x \"; \"); y\"; r#'it's; '#; `a; b`" . "print \"a; \\\"b\"\nprint $\"(x \"; \"); y\"\nr#'it's; '#\n`a; b`")
                   ("print 'open; " . "print 'open; ")))
    (should (equal (neomoon-command--format-nu code) shown)))
  (let ((step (concat "where x == " (make-string 40 ?1))))
    (should (equal (neomoon-command--format-nu (format "ls; a | %s | %s | b" step step)) (format "ls\na\n| %s\n| %s\n| b" step step))))
  (should (equal (neomoon-command-test--plain "nu -c 'ls; pwd'") "ls\npwd")))

(ert-deftest neomoon-command-code-in-a-string-is-read-as-its-language ()
  (let ((text (neomoon-command-test--plain "cat x | python3 -I -c \"\nimport sys\nprint(\\\"a\\\")\n\" | head")))
    (should (equal text "cat x | python3 -I -c \"\nimport sys\nprint(\"a\")\n\" | head")))
  (let ((text (progn (neomoon-command-test--plain "") (neomoon-command-text "cd / && python3 -c 'import os; print(os.sep)'"))))
    (should (neomoon-command-test--faced-p "import" text))
    (should-not (equal (neomoon-command-test--faced-p "import" text) (neomoon-command-test--faced-p "'" text)))
    (when (executable-find "ruff")
      (should (equal (substring-no-properties text) "cd / && python3 -c '\nimport os\n\nprint(os.sep)\n'"))))
  ;; one line stays on its line, a name in the text of another command is no program
  (should (equal (neomoon-command-test--plain "nu -c 'ls | get name' | wc") "nu -c 'ls | get name' | wc"))
  (should (equal (neomoon-command-test--plain "echo \"python3 -c 'x'\"  # it's\nls") "echo \"python3 -c 'x'\"  # it's\nls")))

(ert-deftest neomoon-command-a-here-document-is-read-as-its-language ()
  (cl-flet ((languages (command) (with-temp-buffer (insert command) (mapcar #'car (neomoon-command--take)))))
    (should (equal (languages "python3 - <<'EOF'\nimport os\nEOF") '(python)))
    (should (equal (languages "cd /x && python3 -I <<EOF\nimport os\nEOF\nls") '(python)))
    (should (equal (languages "cat > /x/a.nu <<'E' && nu /x/a.nu\nls\nE\nbash -c 'pwd'") '(nu sh)))
    (should (equal (languages "cat > /x/a.py <<'A'; cat > /x/b.sh <<'B'\n1\nA\n2\nB") '(python sh)))
    ;; what a script reads, plain text, or no document at all
    (should-not (languages "python3 a.py <<'EOF'\nimport os\nEOF"))
    (should-not (languages "python3 -m json.tool <<'EOF'\n{}\nEOF"))
    (should-not (languages "cat <<'EOF'\npython3 -c 'x'\nEOF"))
    (should-not (languages "python3 <<< 'x'"))
    (should-not (languages "python3 <<'EOF'\nnever ended")))
  (dolist (command '("python3 - <<'EOF'\nimport os\nx = {'a': \"it's\"}\nEOF\nls 'a b'" "cat > a.py <<'A'; cat > b.sh <<'B'\n1\nA\n2\nB"
                     "python3 <<'EOF'\nnever ended" "cat <<EOF\nit's\nEOF\nls" "bash -c $'a\\nb'" "python3 -c \"open" "python3 -c ''"))
    (should (equal (neomoon-command-test--plain command) command))))

(ert-deftest neomoon-command-an-edit-by-sed-is-a-diff-below-its-line ()
  (pcase-dolist (`(,command . ,shown)
                 '(("sed -i 's/a b/c/' x.el" . "sed -i … x.el\n-a b\n+c")
                   ("sed -i '505s/(let (/(let* (/' x.el && ls" . "sed -i … x.el && ls\n@@ 505 @@\n-(let (\n+(let* (")
                   ("cd /x; sed -i -E -e 's|^a\\.b$|&\\n\\tc|g' -e '/x y/d' *.py\nls" . "cd /x; sed -i -E -e … -e … *.py\n@@ ^ $ g @@\n-a.b\n+a.b\n+\tc\n-x y\nls")
                   ("sed -i.bak \"s/it's/\\$X/; 3,5d\" f" . "sed -i.bak … f\n-it's\n+$X\n@@ 3,5 @@\n-…")
                   ("sed -i 's/a\\(.*\\)b/\\1 \\/ &/' f" . "sed -i … f\n-a\\(.*\\)b\n+\\1 / &")
                   ("sed -i 's/x//' f" . "sed -i … f\n-x") ("sed -i 's/$/;/' f" . "sed -i … f\n-$\n+;")
                   ("sed -i '19a - one; `two`\\n  three' f" . "sed -i … f\n@@ after 19 @@\n+- one; `two`\n+  three")
                   ("sed -i '/^a/,/^b/s/[/;]/-/' f" . "sed -i … f\n@@ /^a/,/^b/ @@\n-[/;]\n+-") ("sed -i 5d f" . "sed -i … f\n@@ 5 @@\n-…")
                   ;; what only prints, or cannot be read
                   ("sed 's/a/b/' f" . "sed 's/a/b/' f") ("sed -n 1,5p f" . "sed -n 1,5p f") ("ls | sed -E 's/a/b/'" . "ls | sed -E 's/a/b/'")
                   ("sed -i '/a/{s/b/c/}' f" . "sed -i '/a/{s/b/c/}' f") ("sed -i 's/a/b' f" . "sed -i 's/a/b' f") ("echo \"sed -i 's/a/b/'\"" . "echo \"sed -i 's/a/b/'\"")
                   ("sed -i 's/a/b/e' f" . "sed -i 's/a/b/e' f") ("sed -i -f a.sed f" . "sed -i -f a.sed f")))
    (should (equal (cons command (neomoon-command-test--plain command)) (cons command shown)))))

(ert-deftest neomoon-command-the-changed-tokens-of-a-sed-are-marked ()
  (skip-unless (executable-find "difft"))
  (require 'neomoon-difft)
  (clrhash neomoon-command--shown)
  (let* ((text (neomoon-command-text "sed -i 's/(process-live-p proc)/(buffer-live-p proc)/' a.el"))
         (marked (lambda (word) (let ((f (get-text-property (string-search word text) 'face text))) (and (memq 'neomoon-difft-added (ensure-list f)) t)))))
    (should (funcall marked "buffer-live-p"))
    (should-not (get-text-property 0 'neomoon-command-below text))
    (should-not (memq 'neomoon-difft-removed (ensure-list (get-text-property (string-search "proc)" text) 'face text))))))

(ert-deftest neomoon-command-half-written-has-its-colours-and-every-letter-in-place ()
  (clrhash neomoon-command--shown)
  (let ((full "cd /x;   grep -n \"a b\" f | head\nfor f in *; do echo '$f"))
    (cl-loop for n from 0 to (length full)
             do (should (equal (substring-no-properties (neomoon-command-draft (substring full 0 n))) (substring full 0 n)))))
  (should (neomoon-command-test--faced-p "\"a" (neomoon-command-draft "grep -n \"a")))
  (should (= (hash-table-count neomoon-command--shown) 0)))   ; no table full of halves

(ert-deftest neomoon-command-what-was-shown-lately-is-kept ()
  (let ((neomoon-command--shown (make-hash-table :test #'equal)) (neomoon-command--shown-before (make-hash-table :test #'equal)) (made 0))
    (cl-flet ((show (n) (neomoon-command--keep n (lambda () (cl-incf made) "x"))))
      (dotimes (n 600) (show n))
      (show 0)   ; looked at again: it stays
      (dotimes (n 450) (show (+ 600 n)))
      (should (= made 1050))
      (show 0) (show 1049)
      (should (= made 1050))
      (show 1)
      (should (= made 1051)))))

(ert-deftest neomoon-command-a-program-of-the-nix-store-is-its-name ()
  (skip-unless (treesit-language-available-p 'bash))
  (clrhash neomoon-command--shown)
  (let* ((path "/nix/store/6ip1chaifya7i5r3v8jb66hhy83hv9vn-emacs-pgtk-with-packages-31.1/bin/emacs")
         (command (concat path " -Q --batch; timeout 5 " path " " path))
         (text (neomoon-command-text command)) (at (lambda (pos) (get-text-property pos 'display text))) (from 0) shown)
    (should (string-search path text))   ; what is copied is the path
    (while (setq from (string-search path text from)) (push (funcall at from) shown) (cl-incf from))
    ;; the program each time, also behind a runner; a path given to it stays
    (should (equal shown '(nil "emacs" "emacs")))
    (should (equal (get-text-property 0 'help-echo text) path))))

;;; neomoon-command-test.el ends here
