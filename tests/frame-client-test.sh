#!/bin/sh
# bin/claude-emacs frame on a host with no emacsclient: a Neomacs slot is waited for and its client
# runs in the container; only GNU Emacs needs the host's.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
s=$tmp/home/claude/.services
mkdir -p "$tmp/bin" "$s/editor" "$s/claude-neomacs-b"
echo editor >"$s/claude-neomacs-b/only"
for c in nu python3 sh cat dirname id; do ln -s "$(command -v $c)" "$tmp/bin/$c"; done
# the first look finds the container not up yet
cat >"$tmp/bin/podman" <<'F'
#!/bin/sh
echo $* >>"$LOG"
[ -e "$LOG.up" ] || { : >"$LOG.up"; exit 125; }
F
chmod +x "$tmp/bin/podman"
frame() { env -i HOME="$tmp/home" LOG="$tmp/log" PATH="$tmp/bin" "$@" nu "$here/bin/claude-emacs" frame </dev/null >"$tmp/out" 2>&1; }
frame NEOMOON_FRAME_SOCKET="$s/claude-neomacs-b/socket" || fail "no frame: $(cat "$tmp/out")"
grep -q "waiting for the editor: claude-emacs-b is not running yet" "$tmp/out" || fail "it does not say what it waits for: $(cat "$tmp/out")"
grep -q "neomacsclient.*-s $s/claude-neomacs-b/socket -n -c" "$tmp/log" || fail "no client in the container: $(cat "$tmp/log")"
# a window the daemon cannot make: its own error is shown, not only the client's guess
cat >"$tmp/bin/podman" <<'F'
#!/bin/sh
case "$*" in
*"-n -c"*) echo "could not get terminal name" >&2; exit 1 ;;
*condition-case*) echo '"no usable initial GUI font was found"' ;;
esac
F
if frame NEOMOON_FRAME_SOCKET="$s/claude-neomacs-b/socket"; then fail "a failed window counts as a frame"; fi
grep -q "own window error.*no usable initial GUI font" "$tmp/out" || fail "the daemon's error is hidden: $(cat "$tmp/out")"
echo gnu >"$s/editor/use"
if frame; then fail "GNU Emacs without a client opened a frame"; fi
grep -q "neom editor use stable" "$tmp/out" || fail "gnu: $(cat "$tmp/out")"
echo ok
