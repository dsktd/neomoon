#!/bin/sh
# bin/claude-supervise counts a role's starts since the machine started: reboots do not make it give up.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
mkdir -p "$tmp/bin" "$tmp/.config/claude" "$tmp/claude/.services/scheduler"
# every container is down; a start is logged
cat >"$tmp/bin/podman" <<'F'
#!/bin/sh
echo "$*" >>"$LOG"
case $1 in inspect) echo "exited 143 " ;; esac
F
printf '#!/bin/sh\nexit 1\n' >"$tmp/bin/pgrep"
chmod +x "$tmp/bin/podman" "$tmp/bin/pgrep"
now=$(date +%s)
sup() { # sup <when the machine started>
	: >"$tmp/log"
	printf '{"manager":{"actions":[%s,%s,%s],"alarmed":%s}}' $((now - 900)) $((now - 600)) $((now - 300)) "$now" >"$tmp/.config/claude/supervise.json"
	env HOME="$tmp" LOG="$tmp/log" XDG_CONFIG_HOME="$tmp/.config" PATH="$tmp/bin:$PATH" NEOMOON_BOOTED="$1" \
		nu "$here/bin/claude-supervise" >"$tmp/out" 2>&1 || fail "$(cat "$tmp/out")"
}
sup $((now - 5000))
grep -q '^start claude-manager$' "$tmp/log" && fail "three starts in this boot, and it went on"
sup $((now - 60))
grep -q '^start claude-manager$' "$tmp/log" || fail "the starts of earlier boots kept it down: $(cat "$tmp/log")"
grep '^start claude-[a-z]*$' "$tmp/log" | head -1 | grep -q '^start claude-emacs$' || fail "the editor is not started first: $(cat "$tmp/log")"
grep -q "$((now - 900))" "$tmp/.config/claude/supervise.json" && fail "the starts of earlier boots are still counted"
# an update marked as running holds it, but not one that a reboot cut off (2026-12-26: down for 10 minutes)
mkdir -p "$tmp/claude/.services/update"
echo "running $((now - 120))" >"$tmp/claude/.services/update/state"
sup $((now - 5000))
grep -q '^start ' "$tmp/log" && fail "it started containers during an update"
sup $((now - 60))
grep -q '^start claude-manager$' "$tmp/log" || fail "an update from before the boot kept everything down"
echo ok
