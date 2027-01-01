# Emacs UI guidelines

Rules for every Emacs view Neomoon ships (`container/emacs-next/`) and for new ones. A reviewer can run
the check under each rule; a view that fails one is a bug.

1. **Still a buffer.** Text you can search, copy and navigate with normal motion; point means
   something. Widgets sit on top of text and do not replace it (the Magit model).
   Example: the transcript is a buffer of keyed nodes (`neomoon-view`); widgets are overlays on Markdown text.
   Check: `C-s` finds a word inside a widget's label, `M-w` copies it, and `M-x describe-mode` names a real mode.
2. **Keyboard first, mouse and touch as equals.** Every action has a key, the common ones a single
   key (g refresh, q quit, RET act at point, ? menu). Buttons call the same commands.
   Check: `C-h k` on each button's action text shows a key; mouse-click and key give the same result.
3. **Discoverable.** A `?` menu lists the keys and `describe-mode` is accurate. The views themselves show no key hints: header lines, mode lines, buttons and buffer text stay clear of key names. Tooltips (`help-echo`) may name keys.
   Check: press `?` in the view; every key of the mode map is listed, and its docstring matches; no header or mode line names a key.
4. **Stable layout.** No window jumping, no focus stealing, point kept on refresh; append rather than re-render.
   Example: a window resting on the transcript's middle stays there however much arrives above or below it.
   Check: put point on a row, refresh (`g`), point stays; run a refresh from another window and focus does not move.
5. **Fast and incremental.** No redraw over 16 ms, updates batched, never blocking on the network; a spinner while busy.
   Example: a transcript draws only its `neomoon-transcript-viewport` nodes nearest the middle, with a row for the older ones.
   Check: `neomoond rpc call profile start` / `report` while the view updates: no redraw above 16 ms; `C-g` stays responsive during a fetch.
6. **Honest state.** Show live, stale and failed. No silent drops; errors appear where they happen, not only in `*Messages*`.
   Example: a failed send stays in the compose queue with retry and drop beside it.
   Check: cut the network or the daemon; the view says stale or failed in place within one refresh.
7. **Emacs furniture.** Header, mode and tab lines, faces, `:box`, display properties; SVG only where it pays. Inherit the theme; no hard-coded colours.
   Example: the transcript's look is the tokens of `apps/neomoon-transcript-tokens.el`, and `dev/neomoon-next-check` refuses a literal colour in its code.
   Check: `git grep -nE '"#[0-9a-fA-F]{6}"' container/emacs-next` shows only the palette and documented fallbacks; load a light and a dark theme and read both.
8. **Composes.** Plain interactive commands, normal major and minor modes, friendly to evil, imenu, outline, embark and consult.
   Check: every action is a `commandp`; `M-x imenu` and `consult-outline` list sections; evil normal state works.
9. **Degrades gracefully.** Works in a tty, a narrow phone frame and 4K, with a text fallback for every graphic.
   Example: the board checks `display-graphic-p` before drawing graphics.
   Check: `emacsclient -t` in the editor container shows everything readable; resize to 40 columns and to 4K; no unreadable box drawing or missing image.
10. **One label per window.** Every view names itself and gives its state in one place: its header line, in its role's colour (`neomoon-frame`'s regions). Besides that a header line holds only a row of controls that must stay in view; no key hints. The phone has no room for labels: the strip names the role in focus and its state, and its header lines are rows of pills under the same rule.
    The tab bar tells what holds for the whole host (the slot's name, what is left of the plan's usage), the transcript's header line below it only what holds for its agent (the context meter).
    Check: by hand, `neomoond rpc call window get` shows each view's header line naming it, and no window shows two labels.

## Timers and viewport

No bare timers: every deferred or idle job goes through `neomoon-defer` or `neomoon-idle` of neomoon-core,
and `dev/neomoon-next-check` refuses a timer anywhere else. A long view renders only the nodes in or near
its windows (`neomoon-transcript-viewport`) and leaves a row for the rest; never render a whole transcript
to show one screen.

## Faces inherit standard faces

Every face inherits what themes already style (`shadow`, `success`, `warning`, `error`, `font-lock-*`, `link`, `highlight`, `region`, `secondary-selection`, `header-line`, `fringe`, ...), so it follows any theme. A distinct colour (role accents, fills, SVG) is computed at draw time from those faces and the default colours, and recomputed through `enable-theme-functions`.
Check: `git grep -nE '"#[0-9a-fA-F]{6}"' container/emacs-next` lists only the palette and bare-frame fallbacks; load `modus-vivendi`, `modus-operandi` and a Doom theme and every face reads; `neomoond rpc call face get` shows no fixed colour on a `neomoon-*` face.
