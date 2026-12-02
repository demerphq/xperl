# Claude Instructions for Perl Core

Use `AGENTS.md` as required context for all tasks in this repository.
Claude Code reads `CLAUDE.md` rather than `AGENTS.md`, so this file imports
it:

@AGENTS.md

Repository-specific skill files are located in `.agents/skills/`. Read the
relevant `SKILL.md` file before working on the matching subsystem, and follow
its referenced files as needed.

The `.agents/skills` tree is canonical. Its legacy mirror is in
`../perl_core_skillz/perl_agents/skills`; there is no separate
`.claude/skills` mirror in this repository.

## Companion instructions

This file is a concise pointer and should not contain new guidance; see
`AGENTS.md` for the full repository guidance and make changes there instead.
