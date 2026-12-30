---
name: trace-paths
description: How to find what a change breaks elsewhere, and how to say honestly what was tested. Use before you tell the user that something works or is ready, before you move, replace, close or remove a path that others use (a file, pipe, socket, folder, command, setting, service or role), and when you fix a bug that may have a second place.
---

# Follow every path to its end

Tests of the parts can all pass while what the user does fails. Work from what the user does, not from the parts.

## When you change or close a path

1. Search for everything that writes to it, reads it or names it, in every language of the repository, and in the
   services and settings outside it. Do it before the change; each hit is handled or named in the report.
2. A bug fixed in one place: search for the same mistake in the others, in the same change.
3. Read the tests that cover it for what they claim. One that asserts the old behaviour passes and protects the bug.
4. Prefer one path for all over a second one for a special case: remove the special one.

## Before you say that it works

1. List what the user does with it, per device and way in. For a session these are: typed, dictated and clicked words,
   from the desktop, the phone and another host; `neom in`; stop, background and take back; approve and deny; restart;
   and the bus lines of other roles and services.
2. Follow each from the finger to the reader, with file and line at each step, or try it for real. For more than a few,
   give the list to a read-only agent.
3. Compare what you tested on with the real thing: settings, mode files, versions, data, container or host. Each
   difference is something the test cannot show. Give a stand-in the settings of what it stands in for.
4. Try the way back too, under the conditions the user will have (over SSH, away from the machine, cut off halfway).

## What you report

- Three lists: tried for real, tested in parts or with stand-ins, not tested. What you have not followed is not tested.
- Name what a test covers, not what you hope it shows: "the desktop's words arrive", not "your messages arrive".
- An empty output or an exit code of 0 is no result until you know that the check looked at something.

## Bugs that got through

One line each: what was said to work, what failed, which step above finds it. The weekly skills review adds to it, and
changes a step that did not help.

- 2026-12-30: "your messages reach the new session". Those from the phone went into a pipe that nobody read any more; the
  same mistake had been fixed for the desktop the day before, the trial role lacked the setting that led there, and a test
  asserted the old way. Steps 1 to 3 of the first list, 1 and 3 of the second.
