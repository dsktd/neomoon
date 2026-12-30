#!/bin/sh
# The safe worker default of a role key with no manifest (container/role-manifest.sh and the first
# prompt and working directory of container/start.sh), run alone with its paths in a temp dir:
# no services, no update rights, no wake channel or watcher, its own workspace, a prompt to wait.
# Run it alone: sh tests/role-default-test.sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d --suffix -role-default-test); trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok   $*"; }

role=scout
ROLES_FILE="$here/container/roles.json" NEOMOON_ROLES_DIR="$tmp/none" . "$here/container/role-manifest.sh"
[ "$m_services" = false ] && [ "$m_update" = false ] || fail "rights: services=$m_services update=$m_update"
[ -z "$m_chan_plugin$m_watch$m_workdir$m_prompt$m_settings" ] \
	|| fail "extras: chan=$m_chan_plugin watch=$m_watch workdir=$m_workdir prompt=$m_prompt"
ok "manifest defaults: no services, no update, no channel, watcher, workdir or prompt"
[ -z "$m_permission_mode" ] || fail "a role without session.permission_mode got: $m_permission_mode"
mkdir -p "$tmp/loc" && printf '{"session":{"permission_mode":"auto"}}\n' >"$tmp/loc/manager.json"
(role=manager ROLES_FILE="$here/container/roles.json" NEOMOON_ROLES_DIR="$tmp/loc" . "$here/container/role-manifest.sh"
	[ "$m_permission_mode" = auto ] && [ "$m_relay" = true ] || fail "host-local permission_mode: '$m_permission_mode' (relay $m_relay)") || exit 1
ok "session.permission_mode: none by default, a host-local file sets it and keeps the manifest's other fields"

# the block of start.sh from the first prompt to the end of the working directory
sed -n '/^prompt=\$m_prompt/,/^fi$/p;/^# The working directory/,/^fi$/p' "$here/container/start.sh" >"$tmp/block.sh"
printf 'echo "$PWD"; echo "$prompt"\n' >>"$tmp/block.sh"
grep -q 'cd "\$wd"' "$tmp/block.sh" || fail "block not found in start.sh"
mkdir -p "$tmp/home/claude" "$tmp/opt"
out=$(cd / && HOME="$tmp/home" here="$tmp/opt" role=$role m_prompt='' m_workdir='' m_seat=container sh "$tmp/block.sh")
[ "$(echo "$out" | head -n1)" = "$tmp/home/claude/scout" ] || fail "workdir: $out"
ok "workdir: its own workspace ~/claude/<key>"
echo "$out" | grep -q "no services, no update rights, no channel of the user's words" \
	&& echo "$out" | grep -q "wait for the user" || fail "prompt: $out"
ok "first prompt: says it is a worker without rights and to wait"

mkdir -p "$tmp/opt/scout" && : >"$tmp/opt/scout/CLAUDE.md"
out=$(cd / && HOME="$tmp/home" here="$tmp/opt" role=$role m_prompt='' m_workdir='' m_seat=container sh "$tmp/block.sh")
echo "$out" | grep -q "read your guide's wake protocol" || fail "guided prompt: $out"
ok "a role with a guide of its own is pointed at it"

# `session.v2`: the whole of start.sh, from a copy that looks for /opt/neomoon in the temp dir
for f in start.sh role-manifest.sh role-settings; do
	sed "s|/opt/neomoon|$tmp/opt|g" "$here/container/$f" >"$tmp/opt/$f"
done
mkdir -p "$tmp/bin"
printf '#!/bin/sh\necho "$@" >>"%s/claude.calls"\n' "$tmp" >"$tmp/bin/claude" && chmod +x "$tmp/bin/claude"
printf 'echo "$NEOMOON_V2" >"%s/watching"\nexec sleep 60\n' "$tmp" >"$tmp/opt/w.sh"
printf '%s\n' '{"session":{"v2":true},"access":{"update":true},"wake":{"channel":{"plugin":"neomoon"},"watch":[{"kind":"script","cmd":"w.sh","needs":"channel"}]}}' >"$tmp/loc/$role.json"
v2_start() { # start.sh in the background as $pid, once its watcher runs
	rm -f "$tmp/watching"
	HOME="$tmp/home" PATH="$tmp/bin:$PATH" CLAUDE_ROLE=$role ROLES_FILE="$here/container/roles.json" NEOMOON_ROLES_DIR="$tmp/loc" \
		sh "$tmp/opt/start.sh" >"$tmp/start.log" 2>&1 &
	pid=$!
	i=0
	while [ ! -s "$tmp/watching" ] && [ "$i" -lt 100 ]; do
		sleep 0.1
		i=$((i + 1))
	done
	[ "$(cat "$tmp/watching" 2>/dev/null)" = 1 ] || fail "v2: the watcher did not start: $(cat "$tmp/start.log")"
	sleep 1
	kill -0 "$pid" 2>/dev/null || fail "v2: start.sh ended: $(cat "$tmp/start.log")"
}
v2_start
kill -TERM "$pid"
wait "$pid" || fail "v2: exit $? on SIGTERM"
v2_start
kill -USR1 "$pid"
code=0
wait "$pid" || code=$?
[ "$code" = 75 ] || fail "v2: exit $code on SIGUSR1, a recreate asked for (want 75)"
[ ! -e "$tmp/claude.calls" ] || fail "v2: ran claude $(cat "$tmp/claude.calls")"
ok "session.v2: the watchers run, claude never does, SIGTERM ends it cleanly, a recreate exits 75"
