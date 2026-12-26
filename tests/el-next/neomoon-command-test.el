;;; neomoon-command-test.el --- Tests of neomoon-command.el: a command and the code in it, to read -*- lexical-binding: t -*-

(require 'ert)
(require 'neomoon-command)

(defun neomoon-command-test--plain (command)
  "COMMAND as shown, without its colours, by no formatter."
  (clrhash neomoon-command--cache)
  (let (exec-path) (substring-no-properties (neomoon-command-text command))))

(defun neomoon-command-test--faced-p (word text)
  "Whether the first WORD of TEXT has a face."
  (get-text-property (string-search word text) 'face text))

(ert-deftest neomoon-command-is-laid-out-coloured-and-never-lost ()
  (clrhash neomoon-command--cache)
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

(ert-deftest neomoon-command-its-language-is-what-it-only-runs ()
  (pcase-dolist (`(,command . ,language)
                 '(("python3 - <<'E'\na; b\nE" . python) ("X=1 timeout 5 /usr/bin/python3 a.py | head" . python) ("env A=b nu -c 'ls; pwd'" . nu)
                   ("nu check.nu 2>&1" . nu) ("cd x && python3 a.py" . sh) ("python3 a.py; ls" . sh) ("python3 a.py || ls" . sh)
                   ("nucleus x" . sh) ("ls" . sh) ("" . sh)))
    (should (equal (cons command (neomoon-command-language command)) (cons command language)))))

(ert-deftest neomoon-command-its-words-are-told-apart ()
  "The command, its options, its text and what joins them each have a face, by any mode."
  (dolist (neomoon-command--modes (list neomoon-command--modes '((sh (sh-mode)))))
    (let ((kill (get-buffer " *neomoon-command sh*"))) (when kill (kill-buffer kill)))
    (clrhash neomoon-command--cache)
    (let ((text (neomoon-command-text "git log --oneline -n 5 \"$X\" file | grep -v 'a -b'")))
      (cl-flet ((face (word) (let ((f (neomoon-command-test--faced-p word text))) (if (consp f) (car f) f))))
        (should (eq (face "git") 'font-lock-function-call-face))
        (should (eq (face "grep") 'font-lock-function-call-face))
        (should (eq (face "--oneline") 'font-lock-constant-face))
        (should (eq (face "-v") 'font-lock-constant-face))
        (should (eq (face "a -b") 'font-lock-string-face))
        (should (eq (face "-b") 'font-lock-string-face))
        (should-not (face "file"))))))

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

;;; neomoon-command-test.el ends here
