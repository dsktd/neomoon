;; Snapshots of neomoon-transcript-kinds-test.el; NEOMOON_SNAPSHOT_ACCEPT=1 rewrites them.
(("user"
  ("Fix run.nu\n"
   (line-prefix
    ((" 23:10" (face (neomoon-time)))
     (" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#d77ae8"))))
     (" " (face nil display (space :align-to (9 . width))))
     ("You" (face ((:inherit neomoon-name :foreground "#d77ae8"))))
     (" " (face nil display (space :align-to (19 . width)))))
    wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))))
  ("please\n"
   (line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width))))))))
 ("user, after a reply"
  ("\n"
   (line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))))
  ("And then?\n"
   (line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#d77ae8"))))
     (" " (face nil display (space :align-to (9 . width))))
     ("You" (face ((:inherit neomoon-name :foreground "#d77ae8"))))
     (" " (face nil display (space :align-to (19 . width)))))
    wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width))))))))
 ("text, first of its turn"
  ("Done.\n"
   (line-prefix
    ((" 23:10" (face (neomoon-time)))
     (" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#4f8dff"))))
     (" " (face nil display (space :align-to (9 . width))))
     ("Manager" (face ((:inherit neomoon-name :foreground "#4f8dff"))))
     (" " (face nil display (space :align-to (19 . width)))))
    wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))))
  ("\nSecond "
   (line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))))
  ("para"
   (face neomoon-bold line-prefix
	 ((" " (face nil display (space :align-to (7 . width))))
	  ("│" (face ((:foreground "#2c3038"))))
	  (" " (face nil display (space :align-to (9 . width))))
	  (" " (face nil display (space :align-to (19 . width)))))
	 wrap-prefix
	 ((" " (face nil display (space :align-to (7 . width))))
	  ("│" (face ((:foreground "#2c3038"))))
	  (" " (face nil display (space :align-to (9 . width))))
	  (" " (face nil display (space :align-to (19 . width)))))))
  ("\n"
   (line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width))))))))
 ("text, continued"
  ("More.\n"
   (line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width))))))))
 ("text, last read"
  ("Read.\n"
   (line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("○" (face ((:foreground "#4f8dff"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width))))))))
 ("text, new"
  ("New one.\n"
   (neomoon-unread "m4" line-prefix
		   ((" "
		     (face nil display (space :align-to (7 . width))))
		    ("┃" (face ((:foreground "#d9c56a"))))
		    (" "
		     (face nil display (space :align-to (9 . width))))
		    (" "
		     (face nil display (space :align-to (19 . width)))))
		   wrap-prefix
		   ((" "
		     (face nil display (space :align-to (7 . width))))
		    ("┃" (face ((:foreground "#d9c56a"))))
		    (" "
		     (face nil display (space :align-to (9 . width))))
		    (" "
		     (face nil display (space :align-to (19 . width)))))))
  ("Two lines.\n"
   (neomoon-unread "m4" line-prefix
		   ((" "
		     (face nil display (space :align-to (7 . width))))
		    ("┃" (face ((:foreground "#d9c56a"))))
		    (" "
		     (face nil display (space :align-to (9 . width))))
		    (" "
		     (face nil display (space :align-to (19 . width)))))
		   wrap-prefix
		   ((" "
		     (face nil display (space :align-to (7 . width))))
		    ("┃" (face ((:foreground "#d9c56a"))))
		    (" "
		     (face nil display (space :align-to (9 . width))))
		    (" "
		     (face nil display (space :align-to (19 . width))))))))
 ("unread marker"
  ("3 new" (neomoon-unread marker face (bold (:foreground "#d9c56a"))))
  (" "
   (neomoon-unread marker face nil display
		   (space :align-to (7 . width))))
  ("┏" (neomoon-unread marker face ((:foreground "#d9c56a"))))
  (" "
   (neomoon-unread marker face nil display
		   (space :align-to (9 . width))))
  ("seen to here · ]u jumps · gU clears\n"
   (neomoon-unread marker face (neomoon-time))))
 ("tool, folded"
  ("▸"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    display nil neomoon-fold-head t1))
  (" "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))))
  ("$"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face ((:foreground "#d9c56a"))))
  (" "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))))
  ("List the temp files"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face neomoon-tool))
  (" ✓"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face neomoon-status-ok))
  (" "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    display (space :align-to (- right (5 . width)))))
  ("1:05"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face neomoon-time))
  ("\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))))
  ("    command: ls /tmp\n    description: List the temp files\n    "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    invisible neomoon-transcript-fold neomoon-fold-body t1))
  ("Result:\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face neomoon-tool invisible neomoon-transcript-fold
    neomoon-fold-body t1))
  ("    a\n    b\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    invisible neomoon-transcript-fold neomoon-fold-body t1)))
 ("tool, failed"
  ("▸"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#f4877f"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    display nil neomoon-fold-head t1))
  (" "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#f4877f"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))))
  ("$"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#f4877f"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face ((:foreground "#d9c56a"))))
  (" "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#f4877f"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))))
  ("List the temp files"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#f4877f"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face neomoon-tool))
  (" ✗ 2"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#f4877f"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face neomoon-error))
  ("\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#f4877f"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))))
  ("    command: ls /tmp\n    description: List the temp files\n    "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    invisible neomoon-transcript-fold neomoon-fold-body t1))
  ("Result:\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face neomoon-error invisible neomoon-transcript-fold
    neomoon-fold-body t1))
  ("    Exit code 2\n    no\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    invisible neomoon-transcript-fold neomoon-fold-body t1)))
 ("tool, running"
  ("▸"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#b9a2f2"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    display nil neomoon-fold-head t1))
  (" "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#b9a2f2"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))))
  ("$"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#b9a2f2"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face ((:foreground "#d9c56a"))))
  (" "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#b9a2f2"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))))
  ("List the temp files"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#b9a2f2"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face neomoon-tool))
  ("\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#b9a2f2"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))))
  ("    command: ls /tmp\n    description: List the temp files\n    "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    invisible neomoon-transcript-fold neomoon-fold-body t1))
  ("(no result yet)\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face neomoon-time invisible neomoon-transcript-fold
    neomoon-fold-body t1)))
 ("tool, open"
  ("▸"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    display "▾" neomoon-fold-head t1))
  (" "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))))
  ("$"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face ((:foreground "#d9c56a"))))
  (" "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))))
  ("List the temp files"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face neomoon-tool))
  (" ✓"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face neomoon-status-ok))
  ("\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("●" (face ((:foreground "#8bd49c"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))))
  ("    command: ls /tmp\n    description: List the temp files\n    "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    invisible nil neomoon-fold-body t1))
  ("Result:\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face neomoon-tool invisible nil neomoon-fold-body t1))
  ("    a\n    b\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    invisible nil neomoon-fold-body t1)))
 ("note"
  ("Note: Hand-off: x"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face neomoon-note))
  ("\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width))))))))
 ("op, sending"
  ("typed"
   (neomoon-op "o1" neomoon-prefix-hot
	       #(" x You " 0 1
		 (face nil display (space :align-to (7 . width))) 1 2
		 (face ((:foreground "#f4877f")) neomoon-cancel "o1"
		       keymap
		       (keymap
			(mouse-1 . neomoon-transcript-cancel-click))
		       mouse-face neomoon-hover pointer hand help-echo
		       "Cancel this message")
		 2 3 (face nil display (space :align-to (9 . width)))
		 3 6
		 (face ((:inherit neomoon-name :foreground "#d77ae8")))
		 6 7 (face nil display (space :align-to (19 . width))))
	       neomoon-prefix-cold
	       #(" ◌ You " 0 1
		 (face nil display (space :align-to (7 . width))) 1 2
		 (help-echo "Cancel this message" pointer hand
			    mouse-face neomoon-hover keymap
			    (keymap
			     (mouse-1
			      . neomoon-transcript-cancel-click))
			    neomoon-cancel "o1" face
			    ((:foreground "#d77ae8")))
		 2 3 (face nil display (space :align-to (9 . width)))
		 3 6
		 (face ((:inherit neomoon-name :foreground "#d77ae8")))
		 6 7 (face nil display (space :align-to (19 . width))))
	       wrap-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))
	       line-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("◌"
		 (help-echo "Cancel this message" pointer hand
			    mouse-face neomoon-hover keymap
			    (keymap
			     (mouse-1
			      . neomoon-transcript-cancel-click))
			    neomoon-cancel "o1" face
			    ((:foreground "#d77ae8"))))
		(" " (face nil display (space :align-to (9 . width))))
		("You"
		 (face ((:inherit neomoon-name :foreground "#d77ae8"))))
		(" " (face nil display (space :align-to (19 . width)))))
	       face (neomoon-time (:slant italic))))
  ("  "
   (neomoon-op "o1" neomoon-prefix-hot
	       #(" x You " 0 1
		 (face nil display (space :align-to (7 . width))) 1 2
		 (face ((:foreground "#f4877f")) neomoon-cancel "o1"
		       keymap
		       (keymap
			(mouse-1 . neomoon-transcript-cancel-click))
		       mouse-face neomoon-hover pointer hand help-echo
		       "Cancel this message")
		 2 3 (face nil display (space :align-to (9 . width)))
		 3 6
		 (face ((:inherit neomoon-name :foreground "#d77ae8")))
		 6 7 (face nil display (space :align-to (19 . width))))
	       neomoon-prefix-cold
	       #(" ◌ You " 0 1
		 (face nil display (space :align-to (7 . width))) 1 2
		 (help-echo "Cancel this message" pointer hand
			    mouse-face neomoon-hover keymap
			    (keymap
			     (mouse-1
			      . neomoon-transcript-cancel-click))
			    neomoon-cancel "o1" face
			    ((:foreground "#d77ae8")))
		 2 3 (face nil display (space :align-to (9 . width)))
		 3 6
		 (face ((:inherit neomoon-name :foreground "#d77ae8")))
		 6 7 (face nil display (space :align-to (19 . width))))
	       wrap-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))
	       line-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("◌"
		 (help-echo "Cancel this message" pointer hand
			    mouse-face neomoon-hover keymap
			    (keymap
			     (mouse-1
			      . neomoon-transcript-cancel-click))
			    neomoon-cancel "o1" face
			    ((:foreground "#d77ae8"))))
		(" " (face nil display (space :align-to (9 . width))))
		("You"
		 (face ((:inherit neomoon-name :foreground "#d77ae8"))))
		(" " (face nil display (space :align-to (19 . width)))))))
  (" Edit "
   (neomoon-op "o1" neomoon-prefix-hot
	       #(" x You " 0 1
		 (face nil display (space :align-to (7 . width))) 1 2
		 (face ((:foreground "#f4877f")) neomoon-cancel "o1"
		       keymap
		       (keymap
			(mouse-1 . neomoon-transcript-cancel-click))
		       mouse-face neomoon-hover pointer hand help-echo
		       "Cancel this message")
		 2 3 (face nil display (space :align-to (9 . width)))
		 3 6
		 (face ((:inherit neomoon-name :foreground "#d77ae8")))
		 6 7 (face nil display (space :align-to (19 . width))))
	       neomoon-prefix-cold
	       #(" ◌ You " 0 1
		 (face nil display (space :align-to (7 . width))) 1 2
		 (help-echo "Cancel this message" pointer hand
			    mouse-face neomoon-hover keymap
			    (keymap
			     (mouse-1
			      . neomoon-transcript-cancel-click))
			    neomoon-cancel "o1" face
			    ((:foreground "#d77ae8")))
		 2 3 (face nil display (space :align-to (9 . width)))
		 3 6
		 (face ((:inherit neomoon-name :foreground "#d77ae8")))
		 6 7 (face nil display (space :align-to (19 . width))))
	       wrap-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))
	       line-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("◌"
		 (help-echo "Cancel this message" pointer hand
			    mouse-face neomoon-hover keymap
			    (keymap
			     (mouse-1
			      . neomoon-transcript-cancel-click))
			    neomoon-cancel "o1" face
			    ((:foreground "#d77ae8"))))
		(" " (face nil display (space :align-to (9 . width))))
		("You"
		 (face ((:inherit neomoon-name :foreground "#d77ae8"))))
		(" " (face nil display (space :align-to (19 . width)))))
	       face neomoon-button neomoon-widget <fn>
	       neomoon-widget-act <fn> neomoon-widget-confirm nil
	       keymap
	       (keymap (13 . neomoon-widget-press)
		       (mouse-1 . neomoon-widget-press))
	       mouse-face neomoon-hover pointer hand))
  ("\n"
   (neomoon-op "o1" neomoon-prefix-hot
	       #(" x You " 0 1
		 (face nil display (space :align-to (7 . width))) 1 2
		 (face ((:foreground "#f4877f")) neomoon-cancel "o1"
		       keymap
		       (keymap
			(mouse-1 . neomoon-transcript-cancel-click))
		       mouse-face neomoon-hover pointer hand help-echo
		       "Cancel this message")
		 2 3 (face nil display (space :align-to (9 . width)))
		 3 6
		 (face ((:inherit neomoon-name :foreground "#d77ae8")))
		 6 7 (face nil display (space :align-to (19 . width))))
	       neomoon-prefix-cold
	       #(" ◌ You " 0 1
		 (face nil display (space :align-to (7 . width))) 1 2
		 (help-echo "Cancel this message" pointer hand
			    mouse-face neomoon-hover keymap
			    (keymap
			     (mouse-1
			      . neomoon-transcript-cancel-click))
			    neomoon-cancel "o1" face
			    ((:foreground "#d77ae8")))
		 2 3 (face nil display (space :align-to (9 . width)))
		 3 6
		 (face ((:inherit neomoon-name :foreground "#d77ae8")))
		 6 7 (face nil display (space :align-to (19 . width))))
	       wrap-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))
	       line-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("◌"
		 (help-echo "Cancel this message" pointer hand
			    mouse-face neomoon-hover keymap
			    (keymap
			     (mouse-1
			      . neomoon-transcript-cancel-click))
			    neomoon-cancel "o1" face
			    ((:foreground "#d77ae8"))))
		(" " (face nil display (space :align-to (9 . width))))
		("You"
		 (face ((:inherit neomoon-name :foreground "#d77ae8"))))
		(" " (face nil display (space :align-to (19 . width))))))))
 ("op, failed"
  ("typed"
   (neomoon-op "o2" neomoon-prefix-hot
	       #(" x You " 0 1
		 (face nil display (space :align-to (7 . width))) 1 2
		 (face ((:foreground "#f4877f")) neomoon-cancel "o2"
		       keymap
		       (keymap
			(mouse-1 . neomoon-transcript-cancel-click))
		       mouse-face neomoon-hover pointer hand help-echo
		       "Cancel this message")
		 2 3 (face nil display (space :align-to (9 . width)))
		 3 6
		 (face ((:inherit neomoon-name :foreground "#d77ae8")))
		 6 7 (face nil display (space :align-to (19 . width))))
	       neomoon-prefix-cold
	       #(" ◌ You " 0 1
		 (face nil display (space :align-to (7 . width))) 1 2
		 (help-echo "Cancel this message" pointer hand
			    mouse-face neomoon-hover keymap
			    (keymap
			     (mouse-1
			      . neomoon-transcript-cancel-click))
			    neomoon-cancel "o2" face
			    ((:foreground "#d77ae8")))
		 2 3 (face nil display (space :align-to (9 . width)))
		 3 6
		 (face ((:inherit neomoon-name :foreground "#d77ae8")))
		 6 7 (face nil display (space :align-to (19 . width))))
	       wrap-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))
	       line-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("◌"
		 (help-echo "Cancel this message" pointer hand
			    mouse-face neomoon-hover keymap
			    (keymap
			     (mouse-1
			      . neomoon-transcript-cancel-click))
			    neomoon-cancel "o2" face
			    ((:foreground "#d77ae8"))))
		(" " (face nil display (space :align-to (9 . width))))
		("You"
		 (face ((:inherit neomoon-name :foreground "#d77ae8"))))
		(" " (face nil display (space :align-to (19 . width)))))
	       face nil))
  ("\n"
   (neomoon-op "o2" neomoon-prefix-hot
	       #(" x You " 0 1
		 (face nil display (space :align-to (7 . width))) 1 2
		 (face ((:foreground "#f4877f")) neomoon-cancel "o2"
		       keymap
		       (keymap
			(mouse-1 . neomoon-transcript-cancel-click))
		       mouse-face neomoon-hover pointer hand help-echo
		       "Cancel this message")
		 2 3 (face nil display (space :align-to (9 . width)))
		 3 6
		 (face ((:inherit neomoon-name :foreground "#d77ae8")))
		 6 7 (face nil display (space :align-to (19 . width))))
	       neomoon-prefix-cold
	       #(" ◌ You " 0 1
		 (face nil display (space :align-to (7 . width))) 1 2
		 (help-echo "Cancel this message" pointer hand
			    mouse-face neomoon-hover keymap
			    (keymap
			     (mouse-1
			      . neomoon-transcript-cancel-click))
			    neomoon-cancel "o2" face
			    ((:foreground "#d77ae8")))
		 2 3 (face nil display (space :align-to (9 . width)))
		 3 6
		 (face ((:inherit neomoon-name :foreground "#d77ae8")))
		 6 7 (face nil display (space :align-to (19 . width))))
	       wrap-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))
	       line-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("◌"
		 (help-echo "Cancel this message" pointer hand
			    mouse-face neomoon-hover keymap
			    (keymap
			     (mouse-1
			      . neomoon-transcript-cancel-click))
			    neomoon-cancel "o2" face
			    ((:foreground "#d77ae8"))))
		(" " (face nil display (space :align-to (9 . width))))
		("You"
		 (face ((:inherit neomoon-name :foreground "#d77ae8"))))
		(" " (face nil display (space :align-to (19 . width)))))))
  ("✗ not sent: input disabled"
   (neomoon-op "o2" wrap-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))
	       line-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))
	       face neomoon-error))
  ("  "
   (neomoon-op "o2" wrap-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))
	       line-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))))
  (" Retry "
   (neomoon-op "o2" wrap-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))
	       line-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))
	       pointer hand mouse-face neomoon-hover keymap
	       (keymap (13 . neomoon-widget-press)
		       (mouse-1 . neomoon-widget-press))
	       neomoon-widget-confirm nil neomoon-widget-act <fn>
	       neomoon-widget <fn> face neomoon-button-primary))
  (" "
   (neomoon-op "o2" wrap-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))
	       line-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))))
  (" Edit "
   (neomoon-op "o2" wrap-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))
	       line-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))
	       face neomoon-button neomoon-widget <fn>
	       neomoon-widget-act <fn> neomoon-widget-confirm nil
	       keymap
	       (keymap (13 . neomoon-widget-press)
		       (mouse-1 . neomoon-widget-press))
	       mouse-face neomoon-hover pointer hand))
  ("\n"
   (neomoon-op "o2" wrap-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width)))))
	       line-prefix
	       ((" " (face nil display (space :align-to (7 . width))))
		("│" (face ((:foreground "#2c3038"))))
		(" " (face nil display (space :align-to (9 . width))))
		(" " (face nil display (space :align-to (19 . width))))))))
 ("blocked, a young call"
  (" tool "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    face
    (:foreground "#d9c56a" :background "#444335" :box
		 (:line-width -1 :color "#444335"))))
  (" Run the tests  4s\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width))))))))
 ("blocked, a long call"
  (" tool "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    face
    (:foreground "#d9c56a" :background "#444335" :box
		 (:line-width -1 :color "#444335"))))
  (" Run the tests  1m05s"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))))
  (" · +1 more"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    face (neomoon-time)))
  (" · limit 10m "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    face (neomoon-time)))
  ("▰"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    face neomoon-status-run))
  ("▱▱▱▱▱▱▱▱▱"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    face neomoon-time))
  ("\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width))))))))
 ("blocked, an agent"
  (" agent "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    face
    (:foreground "#b9a2f2" :background "#3e3c50" :box
		 (:line-width -1 :color "#3e3c50"))))
  (" Fix the board └ Read board.el  3m20s\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width))))))))
 ("blocked, compacting"
  (" compacting "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    face
    (:foreground "#d9c56a" :background "#444335" :box
		 (:line-width -1 :color "#444335"))))
  (" the context  30s\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width))))))))
 ("blocked, offline, retrying"
  (" offline "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    face
    (:foreground "#d9c56a" :background "#444335" :box
		 (:line-width -1 :color "#444335"))))
  (" no DNS, retry 4 of 10  1m05s\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width))))))))
 ("blocked, API down, ended"
  (" API down "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    face
    (:foreground "#d9c56a" :background "#444335" :box
		 (:line-width -1 :color "#444335"))))
  (" the API answers 529, sends again in a whi… "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))))
  (" Retry "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    face neomoon-button-primary neomoon-widget <fn> neomoon-widget-act
    <fn> neomoon-widget-confirm nil keymap
    (keymap (13 . neomoon-widget-press)
	    (mouse-1 . neomoon-widget-press))
    mouse-face neomoon-hover pointer hand))
  ("\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width))))))))
 ("blocked, signed out, ended"
  (" signed out "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    face
    (:foreground "#f4877f" :background "#4a3639" :box
		 (:line-width -1 :color "#4a3639"))))
  (" sign in again\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width))))))))
 ("send now"
  (" Interrupt turn, send now "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    face neomoon-button-primary neomoon-widget <fn> neomoon-widget-act
    <fn> neomoon-widget-confirm nil keymap
    (keymap (13 . neomoon-widget-press)
	    (mouse-1 . neomoon-widget-press))
    mouse-face neomoon-hover pointer hand))
  ("\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (19 . width))))))))
 ("more, chat"
  ("⋯ 3 earlier nodes\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face (neomoon-time))))
 ("more, commands"
  ("⋯ 3 earlier nodes\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face (neomoon-time))))
 ("earlier turns"
  (" ⋯ earlier turns "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face neomoon-button-primary neomoon-widget
    neomoon-transcript-earlier neomoon-widget-act
    neomoon-transcript-earlier neomoon-widget-confirm nil keymap
    (keymap (13 . neomoon-widget-press)
	    (mouse-1 . neomoon-widget-press))
    mouse-face neomoon-hover pointer hand))
  (" \n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face (neomoon-time))))
 ("earlier turns, loading"
  (" ⋯ earlier turns "
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face neomoon-button-primary neomoon-widget
    neomoon-transcript-earlier neomoon-widget-act
    neomoon-transcript-earlier neomoon-widget-confirm nil keymap
    (keymap (13 . neomoon-widget-press)
	    (mouse-1 . neomoon-widget-press))
    mouse-face neomoon-hover pointer hand))
  (" loading\n"
   (wrap-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    line-prefix
    ((" " (face nil display (space :align-to (7 . width))))
     ("│" (face ((:foreground "#2c3038"))))
     (" " (face nil display (space :align-to (9 . width))))
     (" " (face nil display (space :align-to (9 . width)))))
    face (neomoon-time))))
 ("rule"
  ("\n"
   (face neomoon-time line-prefix
	 ((" " (face neomoon-time display (space :align-to 7)))
	  ("│" (face (:foreground "#2c3038")))))))
 ("rule, chat"
  ("\n"
   (face neomoon-time line-prefix
	 ((" " (face neomoon-time display (space :align-to 7)))
	  ("│" (face (:foreground "#2c3038")))))))
 ("rule, Live empty"
  ("\n"
   (face neomoon-time line-prefix
	 ((" " (face neomoon-time display (space :align-to 7)))
	  ("│" (face (:foreground "#2c3038")))))))
 ("divider"
  (" "
   (face ((:inherit neomoon-time :strike-through t)) display
	 (space :align-to (9 . width))))
  ("earlier session " (face (neomoon-time)))
  (" "
   (face ((:inherit neomoon-time :strike-through t)) display
	 (space :align-to (- right (1)))))
  ("\n" nil))
 ("live, summary"
  ("◆ 2 agents · $ 1 cmd"
   (line-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    wrap-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    face (neomoon-time (:extend t :background "#1e2127"))))
  (" "
   (face (:extend t :background "#1e2127") line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 display (space :align-to (- right (16 . width)))))
  ("▰▰▰▰▰▰"
   (line-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    wrap-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    face (neomoon-status-run (:extend t :background "#1e2127"))))
  ("▱▱▱▱"
   (line-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    wrap-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    face (neomoon-time (:extend t :background "#1e2127"))))
  (" 7/12"
   (line-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    wrap-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    face (neomoon-time (:extend t :background "#1e2127"))))
  ("\n"
   (face (:extend t :background "#1e2127") line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9)))))))
 ("live, agent"
  (" implementer "
   (face
    ((:foreground "#b9a2f2" :background "#3e3c50" :box
		  (:line-width -1 :color "#3e3c50"))
     (:extend t :background "#1e2127"))
    wrap-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    line-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("○"
      (face
       ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("fix history"
   (face (nil (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") display
	 (space :align-to 48) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") display
	 (space :align-to 66) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("12m"
   (face (neomoon-time (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("\n"
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("  └ "
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("Run the tests"
   (face (nil (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("\n"
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9)))))))
 ("live, agent with five fields"
  ("Draw Live"
   (face (bold (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("\n"
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" implementer "
   (face
    ((:foreground "#b9a2f2" :background "#3e3c50" :box
		  (:line-width -1 :color "#3e3c50"))
     (:extend t :background "#1e2127"))
    wrap-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    line-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("○"
      (face
       ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("Live as a live window"
   (face (nil (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") display
	 (space :align-to 48) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("▰▰▰▰"
   (face (neomoon-status-run (:extend t :background "#1e2127"))
	 wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("▱▱▱▱▱▱"
   (face (neomoon-time (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" 3/7"
   (face (neomoon-time (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" ~4m"
   (face (neomoon-time (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") display
	 (space :align-to 66) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("12m"
   (face (neomoon-time (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("\n"
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("  └ "
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("Read the guide"
   (face (nil (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("\n  ⏸ "
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" build "
   (face
    ((:foreground "#d9c56a" :background "#444335" :box
		  (:line-width -1 :color "#444335"))
     (:extend t :background "#1e2127"))
    wrap-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    line-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("exr 16/43 · then: write tests"
   (face (neomoon-time (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("\n"
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9)))))))
 ("live, agent waiting on you, stale"
  (" implementer "
   (face
    ((:foreground "#b9a2f2" :background "#3e3c50" :box
		  (:line-width -1 :color "#3e3c50"))
     (:extend t :background "#1e2127"))
    wrap-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    line-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("●"
      (face
       ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("●"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("fix history"
   (face (neomoon-pending (:extend t :background "#1e2127"))
	 wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("●"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") display
	 (space :align-to 48) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("●"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") display
	 (space :align-to 66) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("●"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("3m"
   (face (neomoon-time (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("●"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("\n"
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("●"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("  └ "
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("rm -rf target"
   (face (shadow (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("\n  ⏸ "
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" you "
   (face
    ((:foreground "#d9c56a" :background "#444335" :box
		  (:line-width -1 :color "#444335"))
     (:extend t :background "#1e2127"))
    wrap-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    line-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))))
  (" \n"
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9)))))))
 ("live, agent with agents"
  (" workflow "
   (face
    ((:foreground "#b9a2f2" :background "#3e3c50" :box
		  (:line-width -1 :color "#3e3c50"))
     (:extend t :background "#1e2127"))
    wrap-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    line-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("○"
      (face
       ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("redesign · 2 agents"
   (face (nil (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") display
	 (space :align-to 48) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") display
	 (space :align-to 66) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("18m"
   (face (neomoon-time (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("\n"
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#b9a2f2") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9)))))))
 ("live, command with progress"
  (" cmd "
   (face
    ((:foreground "#d9c56a" :background "#444335" :box
		  (:line-width -1 :color "#444335"))
     (:extend t :background "#1e2127"))
    wrap-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    line-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("○"
      (face
       ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("nix build .#x"
   (face (nil (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") display
	 (space :align-to 48) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("▰▰▰▰▰"
   (face (neomoon-status-run (:extend t :background "#1e2127"))
	 wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("▱▱▱▱▱"
   (face (neomoon-time (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" 3/6"
   (face (neomoon-time (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") display
	 (space :align-to 66) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("1m"
   (face (neomoon-time (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("\n"
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("  └ "
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("compiling"
   (face (nil (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("\n"
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9)))))))
 ("live, command"
  (" cmd "
   (face
    ((:foreground "#d9c56a" :background "#444335" :box
		  (:line-width -1 :color "#444335"))
     (:extend t :background "#1e2127"))
    wrap-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))
    line-prefix
    ((" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 7)))
     ("○"
      (face
       ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 8)))
     (" "
      (face (:extend t :background "#1e2127") display
	    (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("cargo test"
   (face (nil (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") display
	 (space :align-to 48) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  (" "
   (face (:extend t :background "#1e2127") display
	 (space :align-to 66) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("8s"
   (face (neomoon-time (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("\n"
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("○"
	   (face
	    ((:foreground "#d9c56a") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("  └ "
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("test a ... ok"
   (face (nil (:extend t :background "#1e2127")) wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))))
  ("\n"
   (face (:extend t :background "#1e2127") wrap-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9))))
	 line-prefix
	 ((" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 7)))
	  ("│"
	   (face
	    ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 8)))
	  (" "
	   (face (:extend t :background "#1e2127") display
		 (space :align-to 9)))))))
 ("permission"
  ("? Bash wants to run"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("●"
      (face
       ((:foreground "#f4877f") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (bold neomoon-error (:extend t :background "#332628")
	  (:extend t :background "#1e2127"))))
  (" "
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("●"
      (face
       ((:foreground "#f4877f") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    ((:extend t :background "#332628")
     (:extend t :background "#1e2127"))
    display (space :align-to (- right (7 . width)))))
  ("1 line"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("●"
      (face
       ((:foreground "#f4877f") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-time (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  ("\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("●"
      (face
       ((:foreground "#f4877f") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    ((:extend t :background "#332628")
     (:extend t :background "#1e2127"))))
  ("Clean up\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    ((:extend t :background "#332628")
     (:extend t :background "#1e2127"))))
  (" rm -rf x\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" Deny "
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    pointer hand mouse-face neomoon-hover keymap
    (keymap (13 . neomoon-widget-press)
	    (mouse-1 . neomoon-widget-press))
    neomoon-widget-confirm nil neomoon-widget-act <fn> neomoon-widget
    <fn> face
    (neomoon-button-danger (:extend t :background "#332628")
			   (:extend t :background "#1e2127"))))
  (" "
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    ((:extend t :background "#332628")
     (:extend t :background "#1e2127"))))
  ("allow in the terminal"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-time (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  ("\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    ((:extend t :background "#332628")
     (:extend t :background "#1e2127")))))
 ("permission, long"
  ("? Bash wants to run"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("●"
      (face
       ((:foreground "#f4877f") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (bold neomoon-error (:extend t :background "#332628")
	  (:extend t :background "#1e2127"))))
  (" "
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("●"
      (face
       ((:foreground "#f4877f") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    ((:extend t :background "#332628")
     (:extend t :background "#1e2127"))
    display (space :align-to (- right (19 . width)))))
  ("14 lines · za fold"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("●"
      (face
       ((:foreground "#f4877f") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-time (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  ("\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("●"
      (face
       ((:foreground "#f4877f") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    ((:extend t :background "#332628")
     (:extend t :background "#1e2127"))))
  (" step 0\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 1\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 2\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 3\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 4\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 5\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 6\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 7\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 8\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 9\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 10\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 11\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 12\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 13\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" Deny "
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    pointer hand mouse-face neomoon-hover keymap
    (keymap (13 . neomoon-widget-press)
	    (mouse-1 . neomoon-widget-press))
    neomoon-widget-confirm nil neomoon-widget-act <fn> neomoon-widget
    <fn> face
    (neomoon-button-danger (:extend t :background "#332628")
			   (:extend t :background "#1e2127"))))
  (" "
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    ((:extend t :background "#332628")
     (:extend t :background "#1e2127"))))
  ("allow in the terminal"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-time (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  ("\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    ((:extend t :background "#332628")
     (:extend t :background "#1e2127")))))
 ("permission, long, folded"
  ("? Bash wants to run"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("●"
      (face
       ((:foreground "#f4877f") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (bold neomoon-error (:extend t :background "#332628")
	  (:extend t :background "#1e2127"))))
  (" "
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("●"
      (face
       ((:foreground "#f4877f") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    ((:extend t :background "#332628")
     (:extend t :background "#1e2127"))
    display (space :align-to (- right (19 . width)))))
  ("14 lines · za open"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("●"
      (face
       ((:foreground "#f4877f") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-time (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  ("\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("●"
      (face
       ((:foreground "#f4877f") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    ((:extend t :background "#332628")
     (:extend t :background "#1e2127"))))
  (" step 0\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 1\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 2\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 3\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" step 4\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-code (:extend t) (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" … 9 more lines\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-time (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  (" Deny "
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    pointer hand mouse-face neomoon-hover keymap
    (keymap (13 . neomoon-widget-press)
	    (mouse-1 . neomoon-widget-press))
    neomoon-widget-confirm nil neomoon-widget-act <fn> neomoon-widget
    <fn> face
    (neomoon-button-danger (:extend t :background "#332628")
			   (:extend t :background "#1e2127"))))
  (" "
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    ((:extend t :background "#332628")
     (:extend t :background "#1e2127"))))
  ("allow in the terminal"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    (neomoon-time (:extend t :background "#332628")
		  (:extend t :background "#1e2127"))))
  ("\n"
   (wrap-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    line-prefix
    ((" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (7 . width))))
     ("│"
      (face
       ((:foreground "#2c3038") (:extend t :background "#1e2127"))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width))))
     (" "
      (face ((:extend t :background "#1e2127")) display
	    (space :align-to (9 . width)))))
    face
    ((:extend t :background "#332628")
     (:extend t :background "#1e2127"))))))
