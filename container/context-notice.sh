#!/bin/sh
# Claude Code PostToolUse hook (managed-settings.json): tell a headless role's session once how full its context is.
# The session broker writes the size to <role>/stream/context-notice (NOTICE_AT in broker.rs); whoever moves the
# file away tells it. A subagent (its input has agent_id) and any other session get nothing. It never fails or blocks.
set -u
role=${CLAUDE_ROLE:-}
f=$HOME/claude/.services/$role/stream/context-notice
[ -n "$role" ] && [ -e "$f" ] || exit 0
ids=$(jq -r '[.session_id // "", .agent_id // ""] | @tsv' 2>/dev/null) || exit 0
[ "$ids" = "$(cat "$HOME/.claude/$role-session" 2>/dev/null)	" ] || exit 0
mv "$f" "$f.told" 2>/dev/null || exit 0
jq -nc --argjson n "$(cat "$f.told")" '{hookSpecificOutput:{hookEventName:"PostToolUse",additionalContext:
	"Neomoon: your context holds \($n / 1000 | floor)k tokens. Go on with the job you are at. Once it is finished, never in the middle of it, save your state and end your reply with the line <!-- compact: what to keep -->: you are compacted when the turn has ended."}}' 2>/dev/null
exit 0
