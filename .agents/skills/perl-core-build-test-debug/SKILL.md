---
name: perl-core-build-test-debug
description: "Use when configuring, building, testing, smoke testing, profiling, debugging, or interpreting failures in the Perl core repository."
---

# Perl Core Build, Test, Debug

Choose the narrowest command that validates the risk. Broaden only after targeted tests pass or when the change crosses subsystem boundaries.

## Workflow

1. Check whether the tree is already configured and built.
2. Use targeted tests for the changed subsystem.
3. Use `t/porting` tests for generated files, metadata, docs, and API consistency.
4. Use debug builds, gdb, valgrind, ASan, or profiling only when the failure mode calls for them.
5. During sustained work, periodically regenerate, configure and build from
   clean build products, then run the complete core and Porting suites. Use
   broad checkpoints after substantial integration and before wrapping up a
   large series, alongside the focused development checks.
6. Record the date, revision, configuration and scope of broad validation in
   the project plan or work report. Label subsystem and complete-suite runs
   accurately.
7. A rebase or cherry-pick gives commits new IDs, so a recorded checkpoint
   no longer names the revision. Compare the trees with
   `git diff --stat VALIDATED LANDED`. Report a documentation-only difference
   explicitly, and rerun validation when the code differs.

Read [references/testing-debugging.md](references/testing-debugging.md) for
commands, debugger workflows, and inspecting scalar internals with
`Devel::Peek`.
