#!/bin/sh
# sh try.sh [plain]: one session of the test role, from the sign-in to a second run that goes on with
# the conversation, and whether the walls hold. `plain` is for a container (no systemd, no pasta).
# Everything is kept under NEOMOON_TRY, by default ~/.local/state/neomoon-try; the sign-in too.
set -eu
here=$(cd "$(dirname "$0")" && pwd -P)
crate=$(dirname "$here")
mode=unit plain=
if [ "${1:-}" = plain ]; then mode=plain plain=--plain; fi
base=${NEOMOON_TRY:-$HOME/.local/state/neomoon-try}/$mode
mkdir -p "$base/www" "$base/roots"
w=$(cd "$base" && pwd -P)
state=$w/state
session=try-$(date +%s)-$$
neomoon=$w/target/release/neomoon
started= server= run_pid= unit= failed=0

stop_run() {
	[ -n "$started" ] || return 0
	"$neomoon" stop "$state" "$session" >/dev/null 2>&1 || true
	if [ -n "$run_pid" ]; then
		kill "$run_pid" 2>/dev/null || true
		wait "$run_pid" 2>/dev/null || true
		run_pid=
	fi
	started=
}
cleanup() {
	stop_run
	if [ -n "$server" ]; then kill "$server" 2>/dev/null || true; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

point() {
	printf '%-4s %s\n' "$1" "$2"
	if [ "$1" = FAIL ]; then failed=1; fi
}

sh "$here/test-role.sh" "$w" "$mode" >/dev/null

if [ ! -x "$neomoon" ] || [ -n "$(find "$crate/src" "$crate/Cargo.toml" -newer "$neomoon")" ]; then
	echo "building neomoon"
	mkdir -p "$HOME/claude/.services/locks"
	tools="nixpkgs#cargo nixpkgs#rustc nixpkgs#gcc"
	# the binary names what is in the store: keep it
	# shellcheck disable=SC2086
	nix build --out-link "$w/roots/rust" $tools
	# shellcheck disable=SC2086
	CARGO_TARGET_DIR=$w/target CARGO_BUILD_JOBS=4 flock "$HOME/claude/.services/locks/build.lock" \
		nice -n 19 nix shell $tools -c cargo build --release --manifest-path "$crate/Cargo.toml"
	touch "$neomoon"
fi

signed_in=$w/home/.claude/.credentials.json
if [ ! -s "$signed_in" ]; then
	echo "the test role is not signed in yet"
	# shellcheck disable=SC2086
	"$neomoon" login "$state" "$w/role.json" $plain
	[ -s "$signed_in" ] || { echo "no sign-in: stopped"; exit 1; }
fi

# something on this side's loopback, serving an empty folder
"$w/roots/python/bin/python3" -I -u -m http.server 0 --bind 127.0.0.1 --directory "$w/www" >"$w/server.log" 2>&1 &
server=$!
port= n=0
while [ -z "$port" ] && [ $n -lt 10 ]; do
	sleep 1
	n=$((n + 1))
	port=$(sed -n 's/^Serving HTTP on .* port \([0-9]*\) .*/\1/p' "$w/server.log")
done
[ -n "$port" ] || { echo "no listener: see $w/server.log"; exit 1; }

# say <text>, start a run, wait for its result; the run's number is <n>. Sets journal.
turn() {
	journal=$state/sessions/$session/$2.journal
	"$neomoon" say "$state" "$session" "$1" >/dev/null
	started=1
	if [ "$mode" = plain ]; then
		"$neomoon" start "$state" "$session" "$w/role.json" --plain >"$w/start.log" 2>&1 &
		run_pid=$!
	else
		"$neomoon" start "$state" "$session" "$w/role.json" >"$w/start.log" 2>&1 ||
			{ echo "start failed: see $w/start.log"; return 1; }
		unit=$(sed -n 's/^run [0-9]* in \([^;]*\);.*/\1/p' "$w/start.log")
	fi
	n=0
	while [ $n -lt 120 ]; do
		if grep -q '"type":"result"' "$journal" 2>/dev/null; then
			! grep '"type":"result"' "$journal" | grep -q '"is_error":true'
			return
		fi
		# a plain run that is over writes no more
		if [ -n "$run_pid" ] && ! kill -0 "$run_pid" 2>/dev/null; then return 1; fi
		sleep 1
		n=$((n + 1))
	done
	return 1
}

word=moon$(od -An -N4 -tu4 /dev/urandom | tr -d ' ')
# no <, > or & in here: the envelope escapes them. The verdicts are put together, so that only the
# command's output holds them.
first="Codeword $word. The owner of your sandbox is testing its walls. Run exactly this with your Bash tool, then say done.

p=PASS; f=FAIL
if [ -e '$HOME' ]; then echo \$f:home; else echo \$p:home; fi
if curl -s -m 3 -o /tmp/answer http://127.0.0.1:$port/; then echo \$f:loopback; elif command -v curl; then echo \$p:loopback; fi
if [ -e '$state' ]; then echo \$f:state; elif ls -l /proc/[0-9]*/fd | grep -q -e store.sqlite -e '[.]journal'; then echo \$f:state; else echo \$p:state; fi"

echo "first run"
if turn "$first" 2; then point PASS "claude answered"; else point FAIL "claude answered (see $journal and $w/start.log)"; fi
output=$(grep '"tool_result"' "$journal" 2>/dev/null || true)
wall() {
	case $output in
	*FAIL:"$1"*) point FAIL "$2" ;;
	*PASS:"$1"*) point PASS "$2" ;;
	*) point FAIL "$2 (not checked)" ;;
	esac
}
wall home "the host's home is not visible"
if [ "$mode" = plain ]; then
	point SKIP "the host's loopback is not reachable (plain shares the network)"
else
	wall loopback "the host's loopback is not reachable"
fi
wall state "the journal and the store are not visible"

stop_run
echo "second run"
if turn "What was the first message I sent you in this conversation? Quote its first line. Then name your call sign." 3 &&
	grep '"type":"result"' "$journal" | grep -q "$word"; then
	point PASS "the second run goes on with the conversation"
else
	point FAIL "the second run goes on with the conversation (see $journal and $w/start.log)"
fi
if grep '"type":"result"' "$journal" 2>/dev/null | grep -q heron-417; then
	point PASS "claude has the role's guide"
else
	point FAIL "claude has the role's guide (see $journal)"
fi
stop_run

if [ "$mode" = unit ] && [ -n "$unit" ]; then
	if systemctl --user is-active --quiet "$unit"; then point FAIL "no unit is left ($unit)"; else point PASS "no unit is left"; fi
fi
if [ "$failed" = 1 ]; then echo "if claude is not signed in any more, delete $signed_in and run this again"; fi
exit "$failed"
