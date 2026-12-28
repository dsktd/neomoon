---
name: homun
description: The old name of the neomoon skill. Use when you are in a Neomoon container or on a Neomoon host; it points to the full skill, which is the same text.
---

# Moved: the skill is `neomoon`

This plugin is the old name of the `neomoon` plugin and ships the same channels and tools.
The skill text lives in the `neomoon` plugin. Read it from the launcher's checkout, which
every container mounts at `/opt/neomoon`:

- `/opt/neomoon/channels/neomoon/skills/neomoon/SKILL.md`, an index
- the topic files of its `reference/` directory, beside it

Where the `neomoon:neomoon` skill is available, load that instead.
