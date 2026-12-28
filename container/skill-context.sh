#!/bin/sh
# Claude Code SessionStart hook (managed-settings.json), every session in a Neomoon container, at
# start, resume, /clear and after a compaction: print the neomoon skill's index so it is in context
# without the model having to load it (it skipped it once for a whole day). The topic files of
# reference/ stay on demand. Claude Code adds what this prints to the context.
cat >/dev/null
dir=${NEOMOON_SKILL_DIR:-/opt/neomoon/channels/neomoon/skills/neomoon}
[ -r "$dir/SKILL.md" ] || exit 0
echo "The neomoon skill is loaded below (it is the rules for working in this container). Its reference files are in $dir/reference/: read the one for a topic before working on it."
echo
# drop the YAML front matter
awk 'NR == 1 && /^---$/ { fm = 1; next } fm && /^---$/ { fm = 0; next } !fm' "$dir/SKILL.md"
exit 0
