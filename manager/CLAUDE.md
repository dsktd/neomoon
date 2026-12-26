# ~/claude

The workspace root of Neomoon: `.bare/` holds the bare clones, `<workspace>/<repo>` the worktrees (one workspace per task), `_tools/` the permanent worktrees, `.services/` services and shared state.

How things work here is in the `neomoon` skill, which every session starts with; how to work, and each role's own duties, are in the session's prompt (`container/playbook.md` and `container/<role>/CLAUDE.md` of the launcher). Do not repeat them here: this file is loaded into every session under `~/claude`, whatever its role. It is this host's own and holds only what is true for all of them on this host.
