#!/bin/sh
# Claude Code PostToolUse hook (managed-settings.json): hand the Manager the messages the user queued
# in Emacs. Every bus/<role>/user/<device>/<ns> file (that box is
# read-only here) without a marker in bus/<role>/user-state/<device>/{sending,claimed,failed}/ is
# claimed by creating its sending/ marker with noclobber (the user channel server claims the same
# way while idle), logged to user-state/log.jsonl, printed as <channel source="user" device="..."
# ts="..."> and marked claimed/, unless user-state/<device>/paused holds it (stale after 30
# minutes). A marker that cannot be made for any other reason than an existing one is reported in
# the output, never skipped in silence. A message written over 300 s ago (its name is the time) is
# not handed over: its claim becomes a failed/ marker that says "expired", logged, without a pause,
# so the later ones still go (#528; the channel server does the same). Only for the Manager's
# session (id in ~/.claude/manager-session).
# No message or another session: no output. It never fails or blocks: every error ends in exit 0.
# Each user message is also handed to the session daemon (`neomoond session op <role> heard <id> <device>`,
# record only) so the transcript gets its user block; a missing daemon or a refusal changes nothing.
# The socket is not touched (only the user's Emacs writes there); Emacs delivers what is left over the
# channel once the turn has ended.
set -u
want=$(cat "${MANAGER_SESSION_FILE:-$HOME/.claude/manager-session}" 2>/dev/null) || exit 0
[ -n "$want" ] || exit 0
# A subagent shares the Manager's session_id but its hook input carries agent_id: deliver only
# in the Manager's own main session, or the subagent would swallow the message.
ids=$(jq -r '[.session_id // "", .agent_id // ""] | @tsv' 2>/dev/null) || exit 0
id=${ids%%	*}
agent=${ids#*	}
[ -z "$agent" ] || exit 0
[ "$id" = "$want" ] || exit 0

out=
now=$(date +%s)
bus=${NEOMOON_BUS_DIR:-$HOME/claude/.services/bus}/${CLAUDE_ROLE:-manager}
for d in "$bus"/user/*/; do
	[ -d "$d" ] || continue
	d=${d%/}
	dev=${d##*/}
	case $dev in *[!a-z0-9-]* | -* | '') continue ;; esac
	s=$bus/user-state/$dev
	if [ -e "$s/paused" ]; then
		[ -z "$(find "$s/paused" -mmin +30 2>/dev/null)" ] && continue
		rm -f "$s/paused"
		jq -nc --arg d "$dev" '{time:(now|strftime("%Y-%m-%dT%H:%M:%SZ")),device:$d,note:"stale pause ignored"}' >>"$bus/user-state/log.jsonl" 2>/dev/null
	fi
	for f in "$d"/[0-9]*; do
		[ -f "$f" ] || continue
		name=${f##*/}
		case $name in *[!0-9]*) continue ;; esac # a .tmp being written, not a message
		[ -e "$s/claimed/$name" ] || [ -e "$s/failed/$name" ] || [ -e "$s/sending/$name" ] && continue
		if ! err=$(mkdir -p "$s/sending" "$s/claimed" "$s/failed" 2>&1 && (set -C && : >"$s/sending/$name") 2>&1); then
			[ -e "$s/sending/$name" ] && continue # another reader took it
			out="${out}neomoon queue hook error, not the user's words: cannot claim user message $dev/$name: $err
"
			continue
		fi
		# a reader that finished between the check above and the claim: drop our late marker
		if [ -e "$s/claimed/$name" ] || [ -e "$s/failed/$name" ]; then
			rm -f "$s/sending/$name"
			continue
		fi
		if [ $((now -$(printf '%.10s' "$name"))) -gt 300 ]; then
			mv "$s/sending/$name" "$s/failed/$name" 2>/dev/null && echo expired >"$s/failed/$name"
			jq -nc --arg d "$dev" --arg id "$name" '{device:$d,id:$id,error:"expired",time:(now|strftime("%Y-%m-%dT%H:%M:%SZ"))}' \
				>>"$bus/user-state/log.jsonl" 2>/dev/null
			continue
		fi
		# the user took it back between the check above and the claim
		text=$(cat "$f" 2>/dev/null) || {
			rm -f "$s/sending/$name"
			continue
		}
		jq -nc --arg first "$(printf '%s' "$text" | sed -n '1{s/^[[:space:]]*//;p;q}' | cut -c1-200)" \
			--argjson size "$(wc -c <"$f")" --arg sha "$(sha256sum <"$f" | cut -d' ' -f1)" --arg d "$dev" --arg id "$name" \
			'{first:$first,sha256:$sha,size:$size,device:$d,id:$id,time:(now|strftime("%Y-%m-%dT%H:%M:%SZ"))}' \
			>>"$bus/user-state/log.jsonl" 2>/dev/null
		# words with attributes, {"meta":{..},"text":..}: taken apart as the channel server does (calEvent in cal.go)
		attrs=
		case $text in '{"meta":'*)
			if words=$(printf '%s' "$text" | jq -er '.text | strings' 2>/dev/null); then
				attrs=$(printf '%s' "$text" | jq -r '[.meta | to_entries[] | select((.key | test("^[a-z_]{1,16}$")) and .key != "ts" and .key != "device")
					| " \(.key)=\"\(.value | tostring | gsub("[\"<>\n]"; "") | .[:200])\""] | add // ""' 2>/dev/null)
				text=$words
			fi
			;;
		esac
		out="$out<channel source=\"user\" device=\"$dev\" ts=\"$(printf '%s' "$name" | cut -c1-10)\"$attrs>$text</channel>
"
		mv "$s/sending/$name" "$s/claimed/$name" 2>/dev/null
		# claude keeps additionalContext in its session file only, so the stream shows no user turn: tell the
		# session daemon (record only; it reads the text from the bus box itself, id = the bus name, so it makes one block). Best effort, never blocks.
		timeout 3 neomoond session op "${CLAUDE_ROLE:-manager}" heard "$name" "$dev" </dev/null >/dev/null 2>&1 || :
	done
done

[ -n "$out" ] || exit 0
jq -nc --arg c "$out" '{hookSpecificOutput:{hookEventName:"PostToolUse",additionalContext:$c}}' 2>/dev/null
exit 0
