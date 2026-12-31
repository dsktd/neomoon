# shellcheck shell=sh
# Sourced by entrypoint.sh, and by the start of an editor that 2.0 runs (core/neomoon/sandbox/editor.sh).
#
# Local-only role identities (names, emoji, colours; ~/claude/.services/identities/roles.json, never in
# the repo) and the host-local role files (/run/homun-roles/<key>.json, lib/roles.nu) laid over the
# image's neutral roles.json, which the channel server and Emacs read. An identity only renames a
# shipped role; a host-local file renames one too, and a key with no shipped role is a new role,
# added whole (`"container": true` is its seat, as lib/roles.nu reads it). /opt/neomoon is read-only,
# so the merge goes to /dev/shm/neomoon/roles.json (RAM, never published); readers prefer it and fall
# back to /opt/neomoon/roles.json.
ids="$HOME/claude/.services/identities/roles.json"
[ -s "$ids" ] || ids=/dev/null
locs=$(ls "${NEOMOON_ROLES_DIR:-/run/homun-roles}"/*.json 2>/dev/null)
# Only roles/roles.toml names the primary role (exactly one): a host file's `primary` is dropped
for f in $locs; do
	! jq -e 'type == "object" and has("primary")' "$f" >/dev/null 2>&1 ||
		echo "entrypoint: $f: refused its \`primary\`: only roles/roles.toml names the primary role" >&2
done
if { [ "$ids" != /dev/null ] || [ -n "$locs" ]; } && {
	{ [ -n "$locs" ] && jq -n 'reduce inputs as $x ({}; . + {(input_filename | split("/") | last | rtrimstr(".json")): $x})' $locs || echo '{}'; } >/tmp/roles.local
} && jq -n --slurpfile r /opt/neomoon/roles.json --slurpfile i "$ids" --slurpfile l /tmp/roles.local '
	def look: {name, emoji, colour, subagents} | with_entries(select(.value != null));
	($i[0] // {}) as $ids | ($l[0] // {}) as $loc
	| reduce ($ids | to_entries[]) as $e ($r[0]; if has($e.key) then .[$e.key] += ($e.value | look) else . end)
	| reduce ($loc | to_entries[] | select(.value | type == "object")) as $e (.;
		if has($e.key) then .[$e.key] += ($e.value | look)
		else .[$e.key] = ($e.value | del(.primary)
			| if .seat == null and .container == true then .seat = {kind: "container", name: "homun-\($e.key)"} else . end
			| .name //= $e.key)
		end)' >/tmp/roles.merged 2>/dev/null; then
	mkdir -p /dev/shm/neomoon && cat /tmp/roles.merged >/dev/shm/neomoon/roles.json && chmod 644 /dev/shm/neomoon/roles.json
fi
rm -f /tmp/roles.merged /tmp/roles.local
[ -s /dev/shm/neomoon/roles.json ] && export ROLES_FILE=/dev/shm/neomoon/roles.json
