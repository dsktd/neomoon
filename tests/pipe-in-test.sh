#!/bin/sh
# `neom in`: stdin lands whole in a private file and passes on to the terminal, and the role the user wrote to last is told where.
set -u
run=$(cd "$(dirname "$0")/.." && pwd)/run.nu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
# as an ordinary host user: run.nu refuses root outside a container
mkdir -p "$tmp/bin"
printf '#!/bin/sh\necho 1000\n' >"$tmp/bin/id"
chmod +x "$tmp/bin/id"
neom() { HOME=$tmp XDG_CONFIG_HOME=$tmp/.config PATH=$tmp/bin:$PATH NEOM_NESTED=1 NEOMOON_CONTAINERENV=$tmp/no nu "$run" "$@"; }
bus=$tmp/claude/.services/bus
last() { find "$bus/$1/user/host" -type f | sort | tail -n 1; }

# large, binary-safe, streamed; no word to anyone yet: the manager
head -c 60000000 /dev/urandom >"$tmp/big"
neom in <"$tmp/big" >"$tmp/out" || fail "big"
f=$(ls "$tmp"/claude/.build/in/*.txt)
cmp "$tmp/big" "$f" || fail "the file is not what was piped"
head -c 60000000 "$tmp/out" | cmp - "$tmp/big" || fail "the terminal did not get what was piped"
[ "$(stat -c %a "$f")" = 600 ] || fail "mode $(stat -c %a "$f")"
m=$(last manager)
basename "$m" | grep -qE '^[0-9]{19}$' || fail "message name $m"
[ "$(stat -c %a "$m")" = 600 ] || fail "message mode"
grep -qF "$f" "$m" || fail "the message lacks the path: $(cat "$m")"
[ "$(find "$bus" -name '.in-*' | wc -l)" = 0 ] || fail "a temp file stayed"

# --to and a note; through a pipe
out=$(seq 3 | neom in "why three?" --to manager) || fail "note: $out"
m=$(last manager)
[ "$(head -n 1 "$m")" = "why three?" ] || fail "note: $(cat "$m")"
grep -q '3 lines' "$m" || fail "count: $(cat "$m")"

grep -q '````' "$m" && fail "a command from nowhere: $(cat "$m")"
# the command as typed, when the shell's hook gives it
seq 3 | NEOM_IN_COMMAND='seq 3 | neom in "why `three`?"' neom in "why three?" --to manager >/dev/null || fail "command"
grep -qF 'seq 3 | neom in "why `three`?"' "$(last manager)" || fail "no command: $(cat "$(last manager)")"
rm "$(ls -t "$tmp"/claude/.build/in/* | head -n 1)"

# it shows while the command still runs, and the receipt has a line of its own
: >"$tmp/out"
{
	echo first
	i=0
	while ! grep -q first "$tmp/out" && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
	grep -q first "$tmp/out" && printf streamed
} | neom in --to manager >"$tmp/out" || fail "streamed"
grep -qx streamed "$tmp/out" || fail "not shown as it came: $(cat "$tmp/out")"
rm "$(ls -t "$tmp"/claude/.build/in/* | head -n 1)"

# without --to: the role the user wrote to last
mkdir -p "$tmp/.config/claude" "$bus/mechanic/user/neomoon-desktop"
echo '{"roles":["mechanic"]}' >"$tmp/.config/claude/config.json"
echo hi >"$bus/mechanic/user/neomoon-desktop/$(date +%s%N)"
echo x | neom in >/dev/null || fail "last role"
[ -n "$(last mechanic)" ] || fail "the last role did not get it"
rm "$(last mechanic)" "$(ls -t "$tmp"/claude/.build/in/* | head -n 1)"
# --to by name: any case, the start, one letter off; the host's names, not only the keys
mkdir -p "$tmp/claude/.services/identities"
echo '{"name":"Cedar"}' >"$tmp/claude/.services/identities/agent.json"
echo 'Your name is **Walnut** (she/her).' >"$tmp/claude/.services/identities/mechanic.md"
for w in walnut Walnut WAL mech Mechanic Operator oper walntu:no walnit manager:manager cedar:manager Cdr:no m:no '':no nobody:no; do
	to=${w%%:*} want=mechanic
	[ "$to" = "$w" ] || want=${w#*:}
	rm -f "$bus"/*/user/host/*
	out=$(echo x | neom in --to "$to" 2>&1)
	if [ "$want" = no ]; then
		[ -z "$(find "$bus" -path '*/user/host/*' -type f)" ] || fail "--to '$to' went somewhere: $out"
		case $out in *"Walnut / Operator"*) ;; *) fail "--to '$to' names no choices: $out" ;; esac
	else
		[ -n "$(last "$want")" ] || fail "--to $to: $out"
		rm "$(ls -t "$tmp"/claude/.build/in/* | head -n 1)"
	fi
done
case $(echo x | neom in --to walnut) in *"for Walnut, Operator: "*) ;; *) fail "the receipt does not name her" ;; esac
rm "$tmp/.config/claude/config.json" "$(ls -t "$tmp"/claude/.build/in/* | head -n 1)"

# a file older than a week goes, a newer one stays
touch -d '8 days ago' "$f"
echo x | neom in >/dev/null || fail "third"
[ ! -e "$f" ] || fail "the old file stayed"
[ "$(ls "$tmp"/claude/.build/in | wc -l)" = 2 ] || fail "files: $(ls "$tmp"/claude/.build/in)"

# nothing piped, an unknown role: an error, no message and no file left
n=$(find "$bus" -type f | wc -l)
neom in </dev/null 2>/dev/null && fail "empty input ran"
echo x | neom in --to nobody 2>/dev/null && fail "an unknown role ran"
[ "$(find "$bus" -type f | wc -l)" = "$n" ] || fail "an error sent a message"
[ "$(ls "$tmp"/claude/.build/in | wc -l)" = 2 ] || fail "an error left a file"
echo ok
