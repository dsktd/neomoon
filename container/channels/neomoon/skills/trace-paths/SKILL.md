---
name: trace-paths
description: How to find what a change breaks elsewhere, one part of the skill `testing`. Use before you move, replace, close or remove something that others use (a file, pipe, socket, folder, command, setting, service or role), and when you fix a bug that may have a second place.
---

# Follow every path to its end

Tests of the parts can all pass while what the user does fails. Work from what the user does, not from the parts.

## From the thing you change

1. Search for everything that writes to it, reads it, starts it or names it, in every language of the repository, and in the
   services and settings outside it. Do it before the change; each hit is handled or named in the report.
2. A bug fixed in one place: search for the same mistake in the others, in the same change.
3. Read the tests that cover it for what they claim.
4. Prefer one path for all over a second one for a special case: remove the special one.

## From what the user does

1. List it per device and way in. For a session: typed, dictated and clicked words, from the desktop, the phone and another
   host; `neom in`; stop, background and take back; rewind; approve and deny; restart; what the screens show; and the bus
   lines of other roles and services.
2. Follow each from the finger to the reader and back to the screen, with file and line at each step, or try it for real. For
   more than a few, give the list to a read-only agent and ask for works, broken and not settled.
3. Ask of each part on the way what starts it, and whether that has happened at that moment.

What you have not followed is not tested, and the report says so.
