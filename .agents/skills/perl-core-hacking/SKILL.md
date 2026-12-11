---
name: perl-core-hacking
description: "Use when changing Perl core internals in C or headers, assessing public/internal API boundaries, touching generated files, or preparing a safe Perl core patch."
---

# Perl Core Hacking

Treat core changes as compatibility-sensitive. Read existing code and tests first, then choose the smallest change consistent with established local patterns.

## Workflow

1. Locate the subsystem and nearby tests with `rg`.
2. Check whether public API, binary compatibility, or generated files are involved.
3. Prefer existing macros, allocation helpers, refcount patterns, and error paths.
   Check `handy.h` for shared helpers before adding one. `ASSERT_IS_LITERAL`
   checks literal strings, and `STR_WITH_LEN` supplies a literal and its length.
4. Update docs, `pod/perldelta.pod`, or generated sources when the behavior or API changes.
5. Run targeted tests before broad tests.

Read [references/core-change-workflow.md](references/core-change-workflow.md) for internals sources, risk checks, and validation patterns.

## Perl idioms and wrappers

Use idiomatic Perl internals. When Perl provides a macro or helper for an
operation, prefer that interface over its underlying C or library call.
For example, use `Copy`, `Move`, and `Zero` for memory operations, and
`Newx`, `Renew`, and `Safefree` for allocation. These wrappers can carry
portability, overflow, debugging, and ownership requirements.

If a wrapper exposes a declaration-order or interpreter-context problem,
fix the placement, declarations, or context. Do not bypass it merely to
silence the compiler. Inline definitions that depend on `proto.h` or
`embed.h` belong in `inline.h` rather than an earlier header. Use a lower-level
call only when the wrapper does not fit the operation, and explain the
concrete reason.

Write a character as a C literal such as `'A'` or `'\n'`, never as a
number, and do not test a byte against an ASCII bit pattern such as
`< 0x80`. Both are wrong on EBCDIC. `perl-core-portability` lists the
idioms that break and the macro to use for each.

## Boundaries

- When modifying a C source file, preserve the position of its opening poem or
  quotation. Only the file's include directives belong above it; keep
  declarations, functions, and other code below it.
- Use `perl-sv-magic-memory` for SV/AV/HV/CV, refcounts, mortals, magic, save stack, arenas, or ownership changes.
- Use `perl-parser-optree-ops` for parser, lexer, optree, pad, scope, opcode, check-function, or pp-function changes.
- Use `perl-regex-engine` for regex compiler/executor/optimizer changes.
- Use `perl-core-portability` for EBCDIC, locale, threads, multiplicity, platform, and C portability concerns.
- Use `perl-generated-files` for generated-file mapping, regeneration, and validation.
- Use `perl-configure-build-system` for Configure, config headers, makefile, hints, cross-build, and platform build changes.
- Use `perl-core-archaeology` when the task is to explain why, when, or how a behavior or implementation changed.
- Use `perl-embed-fnc` for `embed.fnc`, generated prototypes, API docs, and symbol visibility.
- Use `perl-xs-embedding` when the change affects XS authors or embedding API users.
