#!/bin/sh
# container/role-settings (the merge of a role's Claude settings at a container start), the
# manifest field that names the shipped file, and the mount of the user's file in the plan.
# Run it alone: sh tests/role-settings-test.sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d --suffix -role-settings-test); trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok   $*"; }
export HOME="$tmp/home"
live="$HOME/.claude/settings.json"
mkdir -p "$HOME/.claude"
run() { sh "$here/container/role-settings" "$live" "$@" 2>"$tmp/err"; }
q() { jq -c "$1" "$live"; }

echo '{"permissions":{"defaultMode":"acceptEdits","allow":["Read"],"deny":["Edit(@HOME@/x)"]},"model":"opus"}' >"$tmp/shipped"
echo '{"permissions":{"allow":["Bash"],"deny":["Edit(/old)"]},"model":"sonnet","theme":"dark","enabledPlugins":{"p":true}}' >"$live"
run "$tmp/shipped" "$tmp/none"
[ "$(q .permissions)" = "{\"defaultMode\":\"acceptEdits\",\"allow\":[\"Read\"],\"deny\":[\"Edit($HOME/x)\"]}" ] || fail "shipped: $(q .)"
ok "shipped permissions replace the live ones, @HOME@ filled in"
[ "$(q '[.model,.theme,.enabledPlugins.p]')" = '["sonnet","dark",true]' ] || fail "the rest: $(q .)"
ok "plugins, theme and a model picked inside stay"
grep -q /old "$live.prev" || fail "no .prev"
ok "the settings before are kept as .prev"

i=$(stat -c %i "$live"); run "$tmp/shipped" ""
[ "$(stat -c %i "$live")" = "$i" ] || fail "rewritten without a change"
ok "no change, no write"

echo '{"permissions":{"defaultMode":"auto","allow":["Read","WebSearch"],"deny":[]},"model":"haiku"}' >"$tmp/user"
run "$tmp/shipped" "$tmp/user"
[ "$(q '[.permissions.defaultMode,.permissions.allow,(.permissions.deny|length),.model]')" = '["auto",["Read","WebSearch"],1,"haiku"]' ] || fail "user: $(q .)"
ok "the user's fields win, lists add up, a shipped deny stays"
run "$tmp/shipped" ""
[ "$(q .permissions.allow)" = '["Read"]' ] || fail "user gone: $(q .)"
ok "a rule taken out of the user's file is gone at the next start"

echo '{ nope' >"$tmp/user"
run "$tmp/shipped" "$tmp/user"
grep -q "the user's file" "$tmp/err" && [ "$(q .permissions.defaultMode)" = '"acceptEdits"' ] || fail "bad user file: $(cat "$tmp/err")"
ok "a broken user file is left out with a message, the shipped rules hold"
echo '{ nope' >"$live"
run "$tmp/shipped" ""
[ "$(q '.permissions.deny|length')" = 1 ] || fail "bad live file"
ok "a broken live file is rebuilt with the shipped rules"

echo '{"permissions":{"allow":["Bash"]}}' >"$live"
run "" "$tmp/none"
[ "$(q .)" = '{"permissions":{"allow":["Bash"]}}' ] || fail "untouched: $(q .)"
echo '{"theme":"dark"}' >"$tmp/user"
run "" "$tmp/user"
[ "$(q .)" = '{"permissions":{"allow":["Bash"]},"theme":"dark"}' ] || fail "no permissions in the file: $(q .)"
ok "a role without shipped settings keeps its permissions until the user's file has some"
rm "$live"; run "$tmp/shipped" ""
[ "$(q .model)" = '"opus"' ] || fail "first start"
ok "no live file yet: the shipped one"

for r in manager: mechanic:mechanic/settings.json runner:runner/settings.json; do
	(role=${r%%:*} ROLES_FILE="$here/container/roles.json" NEOMOON_ROLES_DIR="$tmp/none" . "$here/container/role-manifest.sh"
		[ "$m_seed_settings" = "${r#*:}" ] || fail "$r: $m_seed_settings"
		[ -z "$m_seed_settings" ] || [ -r "$here/container/$m_seed_settings" ] || fail "$r: not in container/") || exit 1
done
ok "the manifest names the shipped settings of the mechanic and the runner, none for the manager"

mkdir -p "$HOME/.config/neomoon/claude/mechanic"
ln -s "$tmp/shipped" "$HOME/.config/neomoon/claude/mechanic/settings.json"
unset XDG_CONFIG_HOME
nu "$here/run.nu" container plan mechanic >"$tmp/plan" 2>&1 || fail "plan: $(cat "$tmp/plan")"
grep -q -- "--volume=$tmp/shipped:/run/claude-settings.json:ro" "$tmp/plan" || fail "no mount: $(cat "$tmp/plan")"
nu "$here/run.nu" container plan manager >"$tmp/plan" 2>&1 || fail "plan: $(cat "$tmp/plan")"
! grep -q claude-settings.json "$tmp/plan" || fail "the mechanic's file is in the manager's plan"
ok "the plan mounts the role's own file read-only, its link resolved, and no other role's"
