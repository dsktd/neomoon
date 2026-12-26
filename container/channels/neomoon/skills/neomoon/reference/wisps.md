# Wisps and GPU effects

All GPU drawing is `neomoon-fx` of `container/emacs-next/neomoon-frame.el`: marks (the stream caret, status
LEDs, pulses, spinners) and shader layers on the GPU clock, so an idle frame has no shader and no timer; on GNU
Emacs it draws nothing. A view's marks belong to its app (`neomoon-fx-bind`). An app adds a one-shot mark kind
of its own with `neomoon-fx-defkind` (the WGSL statements that light a pixel of the mark's rect, and a `:value`
the shader reads); the wisps' `read`, `ink`, `nibble` and `spill` are such kinds.

The presence file (`apps/neomoon-presence.el`) is five apps, each switched off alone in `neomoon-apps-disabled`:

- `neomoon-presence-wisp`: each session and running subagent is a wisp. A wisp has a form per mood (a ring
  asking, flat failed) and wobbles once when its mood changes; a right-click on it talks to that agent.
- `neomoon-presence-moments`: one short one-shot mark for a send, a subagent done, a landing, a green gate and a
  new error signature.
- `neomoon-presence-persona`: a resting wisp gets a recipe (data: a motion 0 to 2 and a place;
  `M-x neomoon-presence-behave`); at most `neomoon-presence-persona-per-hour` times, on a session change, Haiku
  picks one through the `wisp-chat` service, which is host-local and not shipped (`neomoon-presence-persona-enabled`).
- `neomoon-presence-edit`: flashes the lines a revert from disk changed and flies the wisp of whoever wrote the file to the spot.
- Work (in the same app): a subagent whose brief has a line `error: <sig>` (8 hex digits, as `errors list` gives) holds its wisp beside that entry of `*Warnings*` with a spinning mark in its colour; scrolled out, at the window's nearer edge; not shown, at its own row. `errors resolve sig <sig>` removes the entry with one pulse and lifts the wisp. Other apps add targets through `neomoon-presence-work-functions` (id, brief, signature; returns `(BUFFER . POS)` or `(BUFFER NODE-KEY)`).
- `neomoon-presence-behavior`: SPC t v, the behaviour menu (wisps, the behaviour agent and its rate, calm
  everyone, Vibe, whimsy, resting recipes, reduced motion), each switch a setting kept across a restart.

What a wisp does besides showing its mood, each with a switch (a boolean setting of the group
`neomoon-presence`, on by default; the GPU draws all of it, on its clock):

| Effect           | Setting                           | What it is                                                                                                                                         |
| ---------------- | --------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| Roam             | `neomoon-presence-roam`           | a wisp at home (the middle of the frame) wanders the frame from there                                                                              |
| Doze             | `neomoon-presence-wisp-doze`      | 60 s after the last change with every wisp at rest (or done), the wisp layer leaves the shader, so the frame is no longer redrawn at full rate; the next change fades them back in where they settled. Nil keeps them drawn |
| Pace             | `neomoon-presence-pace`           | While wisps are drawn, the editor counts the frames shown every 5 s. Under this share (0.6) of `neomoon-fx-fps` three times in a row, the wisps fade out and their layer leaves the shader; they come back after 60 s, and rest twice as long (at most 16 min) each time the frames are still slow. Under 3 frames a second counts as a frame nobody sees. nil: never hide. Needs Neomacs's diagnostics port |
| Edge excursion   | `neomoon-presence-edge-excursion` | a roaming wisp strays past an edge now and then and comes back; off, its path stays inside                                                         |
| Lantern          | `neomoon-presence-lantern`        | a wisp lights the text near it, as much as `neomoon-presence-lantern-strength` (0.55, 0 to 1.5)                                                    |
| Lens             | `neomoon-presence-lens`           | the text under a wisp bulges and ripples as under water                                                                                            |
| Reading band     | `neomoon-presence-reading-band`   | an agent's Read of a file a window shows: its wisp goes down the lines read that are in the window (about 6 lines a second, 1.5 to 8 s) under a band of light; a new Read replaces the old. A Read no window shows the file of, a Grep or a Glob plays over its row of the transcript instead: the light crosses the row twice (1.5 s), the wisp beside it |
| Ink              | `neomoon-presence-ink`            | the newest words of a reply being written fade in out of the wisp's light: the light follows the end of the reply while it streams (four looks a second at most) |
| Nibble and spill | `neomoon-presence-nibble-spill`   | at an edit of a shown file, motes stream from the changed lines into the wisp when text went, and out of it over the lines when text came (1 s). An Edit, Write, MultiEdit or NotebookEdit of a file no window shows plays at its row of the transcript: in for what it deletes, out for what it writes |
| Fishing line     | `neomoon-presence-fishing-line`   | a wisp held at its edit hangs a little off the place, tied to it by a fine thread; at an edit's row of the transcript too, for 1.5 s               |
| Messages         | `neomoon-presence-mail`           | a message between two agents runs as dots along the thread from the sender's wisp to the receiver's, in the sender's colour, and the receiver flickers as they arrive (1.2 s). The dots mean nothing else: a thread at rest or at work is faint and plain. Where no thread joins the two (two roles, or `tether` off in `neomoon-presence-wisp-family`) a passing one fades in and out with the message. Seen: a brief to a subagent, a SendMessage to a subagent or back to the session, a subagent that is done reporting to its parent, and a line one role writes to another on the bus (never its text; not a role's own alarms, nor host, editor or update; not on a remote client). A failed or stopped subagent sends none. At most three at a time, one for the same two within 2 s, none for a wisp that is not out. A message wakes dozing wisps |
| Make way         | `neomoon-presence-make-way`       | a wisp within 80 px of point backs off while the user types and comes back 2 s after the last keystroke                                            |
| Play             | `neomoon-presence-play`           | now and then a wisp that has rested five minutes slides through the white space of the main window, into the gaps between paragraphs and out again, never over the text (with whimsy on, at most one trip or game in 6 to 12 minutes, started by a session event). It ends after its path, or at once when that text changes or scrolls, the wisp is grabbed or its agent has work. `M-x neomoon-presence-play-now` (P in the panel) plays one now |

`neomoon-presence-flight-speed` (1.0: about 3 s a flight; 2 is twice as fast) is how fast a wisp flies to a new place.

**The wisps panel** (C-c n W, SPC t W, `M-x neomoon-presence-wisps`; the same key closes it) has every one of
these switches. It is the view `wisps`, pinned to the stage region (a window of its own where the shape has no
stage region), in the manner of a Magit buffer: sections (Motion, Light, Text, Edits, All) that TAB folds, one
line a switch with its letter and its state as a button. The letter flips the switch from anywhere in the
panel, RET or a click the one at point; `+` and `-` (or the buttons) move the number at point by its step, its
letter reads a value; `g` syncs the wisps and draws the panel again; `q` hides the region. Closing with the
key gives the stage region back what it showed. A change applies at once and is kept across a restart, as every
setting (`settings set`): tell a user who asks for less motion about the panel, or set the variable for them
with `settings set`. C-c n w was taken (the work region), so the panel is on W.

`neomoon-reduced-motion` (on with `$NEOMOON_REDUCED_MOTION`) is the one switch for motion: it stops every
one-shot mark and puts the wisps away.
