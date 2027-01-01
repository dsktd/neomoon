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
    (should (equal (substring-no-properties (let ((neomoon-command-wait t)) (neomoon-command-text "cd /x; ls   -l; pwd"))) "cd /x\nls -l\npwd")))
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

(ert-deftest neomoon-command-code-alone-is-shown-without-its-program ()
  (pcase-dolist (`(,command . ,shown)
                 '(("nu -c 'ls | get name'" . "ls | get name") ("/bin/nu --login -c \"ls\" 2>&1" . "ls") ("timeout 9 nu -c 'ls'" . "ls")
                   ("python3 -I -c '\nimport os\nos.sep\n'" . "import os\nos.sep") ("python3 - <<'EOF'\nimport os\nEOF\n" . "import os")
                   ("nu -c 'ls' | wc" . "nu -c 'ls' | wc") ("X=1 nu -c 'ls'" . "X=1 nu -c 'ls'") ("nu -c 'ls'; pwd" . "nu -c 'ls'; pwd")
                   ("python3 -c 'x' a b" . "python3 -c 'x' a b") ("python3 - a <<'E'\nx\nE" . "python3 - a <<'E'\nx\nE")
                   ("bash -euo pipefail -c 'ls'" . "bash -euo pipefail -c 'ls'") ("cat > a.py <<'E'\nx\nE" . "cat > a.py <<'E'\nx\nE")))
    (should (equal (cons command (neomoon-command-test--plain command)) (cons command shown)))))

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

(defvar neomoon-command-test--drawn nil "The commands drawn, the last first.")

(neomoon-defview command-test
  :nodes (lambda (_) '(("a" . "x;  y") ("b" . "z")))
  :draw (lambda (command _) (push command neomoon-command-test--drawn) (concat (neomoon-command-text command) "\n")))

(ert-deftest neomoon-command-a-draw-does-not-wait-for-the-formatter ()
  "It shows the text as written; the answer draws the rows it changes, once."
  (let* ((dir (make-temp-file "neomoon-command-test" t)) (go (expand-file-name "go" dir)) (program (expand-file-name "fmt" dir))
         (neomoon-command--shown (make-hash-table :test #'equal)) (neomoon-command--shown-before (make-hash-table :test #'equal))
         (neomoon-command--formatters `((sh ,program))) neomoon-command-test--drawn
         (wait (lambda (pred) (let ((end (+ (float-time) 10)))
                                (while (and (not (funcall pred)) (< (float-time) end)) (accept-process-output nil 0.02) (sit-for 0.02))
                                (should (funcall pred))))))
    (write-region (format "#!/bin/sh\nwhile [ ! -e '%s' ]; do sleep 0.01; done\nsed 's/;  /\\n/'\n" go) nil program nil 'silent)
    (set-file-modes program #o755)
    (save-window-excursion
      (unwind-protect
          (with-current-buffer (neomoon-view-open 'command-test)
            (switch-to-buffer (current-buffer))
            (should (equal (buffer-substring-no-properties (point-min) (point-max)) "x;  y\nz\n"))
            (write-region "" nil go nil 'silent)
            (funcall wait (lambda () (string-prefix-p "x\ny\n" (buffer-string))))
            (funcall wait (lambda () (null neomoon-command--jobs)))
            (neomoon-view-flush)
            (let ((n (length neomoon-command-test--drawn)))   ; what is known is not drawn or asked again
              (neomoon-view-mark-dirty) (neomoon-view-flush)
              (should (= n (length neomoon-command-test--drawn))))
            (should-not (text-property-not-all (point-min) (point-max) 'neomoon-command-waits nil)))
        (delete-directory dir t)))))

;;; neomoon-command-test.el ends here
