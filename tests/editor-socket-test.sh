#!/bin/sh
# container/editor-socket: the slots by name and by their older words, a third slot, gnu, the default.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp/home
mkdir -p "$HOME/claude/.services/editor"
fail() { echo "FAIL: $*" >&2; exit 1; }
sock() { python3 -I "$here/container/editor-socket" 2>/dev/null; }
use() { python3 -I "$here/container/editor-socket" use "$1" >/dev/null 2>&1; }
[ "$(sock)" = "$HOME/claude/.services/claude-neomacs/socket" ] || fail "default is slot a"
use b
[ "$(cat "$HOME/claude/.services/editor/use")" = dev ] || fail "use b writes dev"
[ "$(sock)" = "$HOME/claude/.services/claude-neomacs-b/socket" ] || fail "b socket"
use a
[ "$(cat "$HOME/claude/.services/editor/use")" = stable ] || fail "use a writes stable"
[ "$(sock)" = "$HOME/claude/.services/claude-neomacs/socket" ] || fail "a socket"
use gnu
[ "$(sock)" = "$HOME/claude/.services/emacs/socket" ] || fail "gnu socket"
links() { echo "$(readlink "$HOME/claude/.services/editor/active") $(readlink "$HOME/claude/.services/editor/dev")"; }
[ "$(links)" = "../emacs ../claude-neomacs-b" ] || fail "gnu links: $(links)"
use b
[ "$(links)" = "../claude-neomacs-b ../claude-neomacs" ] || fail "b links: $(links)"
use a
[ "$(links)" = "../claude-neomacs ../claude-neomacs-b" ] || fail "a links: $(links)"
rm "$HOME/claude/.services/editor/dev"
sock >/dev/null
[ "$(links)" = "../claude-neomacs ../claude-neomacs-b" ] || fail "a read restores links"
if use c; then fail "use c accepted"; fi
# the old words in the file are still read
echo b > "$HOME/claude/.services/editor/use"
[ "$(sock)" = "$HOME/claude/.services/claude-neomacs-b/socket" ] || fail "old word b"
echo neomacs > "$HOME/claude/.services/editor/use"
[ "$(sock)" = "$HOME/claude/.services/claude-neomacs/socket" ] || fail "old word neomacs"
# a declared third slot: chosen by name, and dev while it has the only other live code
export NEOMOON_SCREEN_JSON=$tmp/screen.json
python3 -I - "$here/container/screen.json" "$NEOMOON_SCREEN_JSON" <<'END'
import json, sys
screen = json.load(open(sys.argv[1]))
screen["slots"].append({"name": "scratch", "id": "scratch", "service": "claude-neomacs-scratch", "bus": "scratch",
                        "container": "claude-emacs-scratch", "code": "live", "roles": ["manager"]})
json.dump(screen, open(sys.argv[2], "w"))
END
use scratch
[ "$(sock)" = "$HOME/claude/.services/claude-neomacs-scratch/socket" ] || fail "scratch socket"
[ "$(links)" = "../claude-neomacs-scratch ../claude-neomacs-b" ] || fail "scratch links: $(links)"
use dev
[ "$(links)" = "../claude-neomacs-b ../claude-neomacs-scratch" ] || fail "dev links with scratch: $(links)"
echo ok
