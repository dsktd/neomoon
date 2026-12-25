---
name: transcript-widgets
description: How to put buttons, checklists, sliders, toggles, choices, a secret field and drawn blocks into a reply that the user reads in Neomoon. Use when you offer the user a choice, ask them to pick one or several things, set a value, or enter a secret, and when a [clicked ...] or [set ...] message comes back.
---

# Widgets in a reply

A widget is Markdown in your reply: a link with a `neomoon:` address, or a form in a fenced `widgetry` block.
Only a reply in the chat draws them: never put one into a bus line, a file or a notification.

## Which one

| The user should | Use |
| --- | --- |
| pick exactly one of a few | buttons in one row: one click settles the row, the others stop working |
| pick any number, or all | `checklist` (rows with an explanation), or `checks` for a few plain words |
| confirm something risky | one button with `confirm=hold` (recoverable) or `confirm=drag` (the worst) |
| set a value | `toggle`, `slider`, `selector` |
| type a password or token | `secret`: its text never reaches the chat |

**Do not offer things that go together as buttons.** If the user could want two of them, it is a checklist.
Say in the text what each choice does; a label alone is not enough. No answer grants a permission.

## Buttons

`[Yes](neomoon:click/ID)`, `[Delete it](neomoon:click/ID?confirm=hold)`. An id is letters, digits, `_`, `.`, `-`,
64 at most, and new in every message. In a block:

```widgetry
(buttons (now "Now") (later "Later") (wipe "Wipe it" :confirm drag))
```

## Checklist

One row for each thing: `(ID "Title" "what it does" :on t)`; the explanation and `:on t` (ticked at first) may be
left out. It has Tick all and one Send, and none ticked can be sent too.

```widgetry
(checklist tuning "What should I set up?"
  (power "Power mode" "balanced on the charger, power-saver on battery" :on t)
  (charge "Charge limit" "stops at 80 %")
  (kernel "Newest kernel" "needs a reboot"))
```

The answer is `[set tuning=power,kernel on UUID]`, or `[set tuning=none on UUID]`.

## Values

Each has its own Send. As links, or as forms with the same names (`:on`, `:value`, `:min`, `:max`, choices as strings):

- `[Mute](neomoon:toggle?id=mute&on=0)`
- `[Volume](neomoon:slider?id=vol&value=4&min=0&max=10)`; `meter` is the same, only shown
- `[Theme](neomoon:selector?id=theme&choice=dark&choices=dark,light)`
- `[Days](neomoon:checks?id=days&choices=mon,tue,wed&value=mon)`: any number of plain words
- `(countdown ID "Label" :until EPOCH)`, only in a block
- `[Docs](neomoon:link?url=https://...)` opens a web page
- `(secret ID "Label")` or `[Token](neomoon:secret/ID)`: hidden input, saved for the manager alone; the answer says only
  `ID=saved`

## Answers

They come as the user's own message: `[clicked ID on UUID]` or `[set ID=VALUE on UUID]`; UUID is the message with the
widget, spaces in a value are `_`. Act on it at once, without asking again. A `neomoon:` link after it is the new state,
for the screen only.

## Drawn blocks

Fences `status`, `result`, `choice`, `steps`, `compare`, `progress`, `commit` and `more` are drawn as components: see
`reference/ui.md` of the `neomoon` skill, "In a reply: fences, widgets, links".
