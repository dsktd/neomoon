#!/bin/sh
# bin/claude-emacs frame on a host with no emacsclient: a Neomacs slot is waited for and its client
# runs in the container.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
s=$tmp/home/claude/.services
mkdir -p "$tmp/bin" "$s/claude-neomacs-b"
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
# a slot that 2.0 runs: the client of its packages, and no container
echo 2.0 >"$s/claude-neomacs-b/only"
c=$tmp/home/.config/neomoon/editor/neomacs/bin
: >"$tmp/log"
frame NEOMOON_FRAME_SOCKET="$s/claude-neomacs-b/socket" && fail "a frame without packages"
grep -q "brings 2.0's editor" "$tmp/out" || fail "it does not say what is missing: $(cat "$tmp/out")"
mkdir -p "$c"
printf '#!/bin/sh\necho "client $*" >>"$LOG"\n[ -e "$LOG.v2" ] || { : >"$LOG.v2"; exit 1; }\n' >"$c/neomacsclient"
chmod +x "$c/neomacsclient"
frame NEOMOON_FRAME_SOCKET="$s/claude-neomacs-b/socket" || fail "no frame of 2.0: $(cat "$tmp/out")"
[ "$(grep -c "^client -s $s/claude-neomacs-b/socket -n -c" "$tmp/log")" = 2 ] || fail "it does not wait for a start: $(cat "$tmp/log")"
grep -qv "^client" "$tmp/log" && fail "a container was asked: $(cat "$tmp/log")"
echo ok
