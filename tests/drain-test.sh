#!/bin/sh
# A restart lets the services finish first (lib/busy.nu, settle), against a fake podman.
# Run alone: sh tests/drain-test.sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d --suffix -neom-drain-test); trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
mkdir "$tmp/bin"
# claude-busy answers with the lines of `work`; a drain logs its limit, and work may begin meanwhile (`then`)
cat >"$tmp/bin/podman" <<'FAKE'
#!/bin/sh
cd "$(dirname "$0")/.." || exit
case "$*" in
inspect*) echo true ;;
*"claude-busy turns") cat work; [ ! -s work ] ;;
*"claude-services drain "*) echo "${*##* }" >>drains; [ ! -e then ] || mv then work ;;
esac
FAKE
chmod +x "$tmp/bin/podman"
check() { # <what> <expected: the work, then the drains>
	: >"$tmp/drains"
	out=$(HOME=$tmp PATH=$tmp/bin:$PATH nu -c "use $here/lib/busy.nu; busy settle claude-manager | str join ';'")
	[ "$out|$(tr '\n' ' ' <"$tmp/drains")" = "$2" ] || fail "$1: $out|$(tr '\n' ' ' <"$tmp/drains")"
	echo "ok   $1"
}

echo "agent x" >"$tmp/work"
check "a busy container is not drained" "manager: agent x|"
: >"$tmp/work"
check "an idle one is drained, then free" "|600 "
echo "agent y" >"$tmp/then"
check "work that began meanwhile: the services go on, the restart waits" "manager: agent y|600 off "
: >"$tmp/work"
mkdir -p "$tmp/claude/.services/manager"; : >"$tmp/claude/.services/manager/heartbeat"
check "a manager that answers says itself when it is ready" "manager: recreates itself when it is ready|"
touch -d '-11 minutes' "$tmp/claude/.services/manager/heartbeat"
check "one whose session is gone is taken when idle" "|600 "
echo "all passed"
