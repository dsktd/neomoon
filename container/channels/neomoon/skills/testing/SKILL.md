---
name: testing
description: The strategy for testing a change here, from choosing what to test to saying honestly what was. Use when you plan, write or judge tests, before you tell the user that something works or is ready, before a migration, switch or other step that is hard to take back, and when a bug got through that a test should have caught.
---

# Testing

The question is never "do the tests pass" but "what could still be wrong for the user, and how would I know". Few tests with a
purpose beat many: spend them where a failure would hurt.

## 1. Before you build: what can go wrong

Write down, in a few lines, what the user will do with it and what would hurt most if it failed (lost words or data, no way
back, a session or screen that is gone, something false shown as true). Those get a test or a real try. The rest may do without.

## 2. Choose the cheapest test that can show the failure

| What could be wrong                               | What shows it                                                                      |
| ------------------------------------------------- | ---------------------------------------------------------------------------------- |
| the logic of one function                         | a small test beside it                                                             |
| two programs that share a file, socket or format  | one test with both real ends; a fake on one side only repeats your own assumption  |
| something else that used what you changed         | the skill `trace-paths`                                                            |
| settings, packages, permissions, paths            | the same thing on the real machine or in a copy with its settings                  |
| units as a whole, the install, an update, the way back | the test machine, once per batch: `nix build .#checks.x86_64-linux.home` (about 4 minutes without KVM); one service or script runs directly |
| what the user sees                                | look at it: the live editor, a picture, the phone                                  |
| whether a new version of a view beats today's     | both in one Emacs: skill `neomoon`, `reference/emacs.md`, "Two versions"           |
| a switch, migration or script that runs only once | stand-ins for its commands, for each step that can fail, then the real run watched |

## 3. Make the test able to fail

- See it fail once: before the fix, or with the fix taken out. A test that never failed has shown nothing.
- Check that it looked at something: how many tests ran, on which files. Empty output and exit code 0 are not a result.
- Test what is promised, not how it is done now. A test that asserts a wrong behaviour protects the bug.

## 4. Try what is not the good case

Go through this list and take what applies:

- **First and second time:** a fresh install with nothing there; the same step again; old state left by the version before.
- **Cut off:** killed or disconnected halfway, then run again. Nothing may stay locked.
- **Two at once:** both editors, two sessions, a restart while something writes.
- **Missing or late:** no network, a service that starts later, a full disk, a program that is absent, an answer that never comes.
- **Real input:** long, empty, dictated, with quotes and line breaks, slightly wrong as a model writes it.
- **Old beside new:** a running program with new code, a container on the old image, another host that has not updated.
- **The way back:** under the conditions the user will have, over SSH or away from the machine.

## 5. Compare the test with the real thing

List what differs: settings, mode files, user, permissions, version, release build, data, container or host. Each difference is
something the test cannot show. Give a stand-in the settings of what it stands in for; name the differences that stay.

## 6. After it is live

Look at it where it runs, with the check that failed before: the version that runs, the error list, the log, the screen. Until
then it is "merged", not "works". For a step that is hard to take back, say beforehand what you will look at and what makes
you go back.

## 7. What you report

- Three lists: **tried for real**, **tested in parts or with stand-ins**, **not tested**.
- Name what a test covers, not what you hope it shows: "the desktop's words arrive", not "your messages arrive".

## When a bug got through

1. Fix it, and look for the same mistake elsewhere (`trace-paths`).
2. Ask which step above should have found it, and why it did not. If none would have, change a step; do not only add a test.
3. Add one line below: what was said to work, what failed, the step. The weekly skills review keeps the list at ten lines.

- 2026-12-30: "your messages reach the new session" was tested for the desktop alone. The phone's went into a pipe that nobody read;
  the trial role lacked the setting that led there, and a test asserted the old way. Steps 2, 3, 5, 7.
- 2026-12-30: the script for the same move passed against stand-ins, but nothing started the service that shows the session, and the
  way back would have been blocked by it. The trial had been saved by a restart that happened in between. Steps 4 (first time), 5.
- 2026-12-28: the phone app stopped at the first spoken words: only the release build drops code that nothing seems to call. Step 5.
- 2026-12-28: a landing that a restart had killed blocked every later one. Step 4 (cut off).
- 2026-12-27: a fresh install of the phone app had no fonts until its second start. Step 4 (first time).
- 2026-12-26: both editors wrote the same temporary file at a start, and one save was lost. Step 4 (two at once).
