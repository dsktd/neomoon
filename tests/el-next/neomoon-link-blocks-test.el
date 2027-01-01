;;; neomoon-link-blocks-test.el --- the replica of a session document follows dev/spec/Shim/Blocks.lean -*- lexical-binding: t -*-

;; Replays every trace of tests/contract/shim-blocks-traces.json (written by
;; the model, dev/spec/Shim/BlockVectors.lean) through the real replica
;; functions, line by line, and compares the replica after each step.
;; The replica holds blocks from an absolute index (`:base' of its meta), so
;; the model's placeholders (null) are that many leading nulls here.

(require 'ert)
(require 'cl-lib)
(require 'neomoon)
(require 'neomoon-link)

(defconst neomoon-blocks-test--file
  (expand-file-name "../contract/shim-blocks-traces.json"
                    (file-name-directory (or load-file-name buffer-file-name))))

(defun neomoon-blocks-test--line (line)
  "The wire line of the trace LINE, as the owner sends it."
  (json-serialize
   (if (equal (alist-get 'type line) "snapshot")
       `((type . "snapshot") (v . 1) (epoch . ,(alist-get 'epoch line)) (seq . ,(alist-get 'seq line))
         (blocks_base . ,(alist-get 'blocks_base line))
         (state . ((session . ((v . 1))) (blocks . ,(vconcat (alist-get 'blocks line))))))
     `((type . "delta") (epoch . ,(alist-get 'epoch line)) (seq . ,(alist-get 'seq line))
       (op . "set") (path . ,(alist-get 'path line)) (value . ,(alist-get 'value line))))))

(defun neomoon-blocks-test--rep ()
  "The replica as the trace JSON names it."
  (let* ((meta (neomoon-state-meta "session/t")) (epoch (plist-get meta :epoch))
         (blocks (and meta (append (make-list (or (plist-get meta :base) 0) nil)
                                   (neomoon-get "session/t" 'blocks)))))
    (cond ((plist-get meta :seq)
           `((state . "live") (epoch . ,epoch) (seq . ,(plist-get meta :seq))
             (blocks . ,blocks)))
          (t `((state . "waiting") (held . ,(and meta `((epoch . ,epoch) (blocks . ,blocks)))))))))

(ert-deftest neomoon-link-blocks-replays-the-traces-of-the-model ()
  (let* ((file (with-temp-buffer (insert-file-contents neomoon-blocks-test--file)
                                 (neomoon-state-decode (buffer-string))))
         (traces (alist-get 'traces file)) (n 0))
    (should (>= (length traces) 3))
    (dolist (trace traces)
      (let* ((neomoon-state--docs (make-hash-table :test #'equal)) (neomoon-state--dirty nil)
             (writes nil) (asks (alist-get 'asks (alist-get 'start file)))
             (conn (neomoon-shim--conn-make
                    :role "t" :transport (cons nil (lambda (_c a) (push a writes))))))
        (should (equal (neomoon-blocks-test--rep) (alist-get 'replica (alist-get 'start file))))
        (dolist (step (alist-get 'steps trace))
          (setq writes nil n (1+ n))
          (dolist (line (alist-get 'sent step))
            (neomoon-shim-line conn (neomoon-blocks-test--line line)))
          (setq asks (if (cl-some (lambda (l) (equal (alist-get 'type l) "snapshot")) (alist-get 'sent step))
                         0
                       (+ asks (length writes))))
          (let ((want (alist-get 'replica step)) (got (neomoon-blocks-test--rep)))
            (setq want (assq-delete-all (quote base) (copy-tree want)))
            (ert-info ((format "%s: %s" (alist-get 'name trace) (alist-get 'do step)))
              (should (equal got want))
              (should (= asks (alist-get 'asks step))))))))
    (should (> n 20))))

(provide 'neomoon-link-blocks-test)
