#!/bin/sh
# Claude Code PostToolUse hook (Bash; managed-settings.json): a `git push` to GitHub gets its CI run
# as a row in Live (neom-ci-watch --hook). Nearly every command stops at the case below, without a
# second process. It never fails or blocks.
input=$(cat) || exit 0
case $input in
*push*github.com*' -> '*) ;;
*) exit 0 ;;
esac
printf '%s' "$input" | python3 -I "${0%/*}/neom-ci-watch" --hook >/dev/null 2>&1
exit 0
