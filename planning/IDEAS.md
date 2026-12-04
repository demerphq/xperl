# Perl language and runtime ideas

This file collects possible future work that is not part of an active
implementation plan. Open work that is planned belongs in
[TODO.md](TODO.md).

## Benchmark comparison tables for AI-assisted work

XBench already measures and compares implementations. What is missing is
output made for review: compact text and Markdown tables of rates, relative
speedups and variability, recording the Perl revision, compiler, build mode,
machine and relevant environment. They should make it easy to compare
generated code, optree variants, XS and pure-Perl implementations, and
alternative runtime strategies without each experiment inventing its own
reporting format, and must not hide warm-up, compilation or setup costs.

## Split dynamic evaluation into compilation and execution

Investigate experimental builtins that split `eval STRING` into two stages:

```perl
my $code = eval_compile $source;
my $result = eval_execute $code;
```

The first stage parses and compiles source text and returns a compiled
representation; the second runs it, with the caller choosing when and
possibly where. Research prior art in Zefram's modules first: how the
compiled form is represented, which lexical and package context it keeps,
and how errors are reported.

Questions to answer before implementation:

* Does compilation capture the current hints, features, pad, stash and
  source location, or does execution supply some of them?
* What representation is safe to retain across calls, threads, forks and
  interpreter destruction?
* How are `BEGIN` blocks, checks and warnings handled when compilation is
  separate from execution?
* Which `$@`, `$!`, context and exception-boundary rules apply to each
  stage?
* Can the compiled form run more than once, and what state is shared or
  cloned between runs?
* How do taint, debugging, source filters, `require` and pragmata work?
* Can it be built on `eval_sv`, `call_sv` and the existing optree ownership
  rather than exposing an unstable raw optree API?

Existing `eval STRING` behaviour must not change outside an opted-in API.

## Type syntax

A full specification for type annotations and named type declarations is
in [types.md](types.md). Nothing is implemented.

## Fork substrate and cooperative process supervision

Track child processes in the core, underneath any fork manager, so that
managers can cooperate instead of keeping isolated PID tables. The design
is in [fork-substrate.md](fork-substrate.md). It now also has to fit
`XPerl::Async::IO::Process`, which owns reaping for its own children, and
may belong partly in the Fork-Manager repository.

## Tooling for AI agents

An earlier vision document proposed a set of language and library features
aimed at AI agents writing and maintaining Perl. Structured diagnostics,
signatures, classes, generators, dispatch/on, RNG providers and XBench have
since shipped. The parts not started are:

* a unified toolchain front end;
* an AST/CST API over Perl source;
* a path API and diff/patch primitives;
* a process API beyond `XPerl::Async::IO::Process`;
* an MCP server for the interpreter;
* capability-based execution;
* machine-readable project metadata.

The original document is in git history as
`planning/xperl-ai-agent-design.md`.

## Release documentation for XPerl

Decide whether XPerl releases need their own companion to `perldelta`, and
which of Perl 5's release documents and processes apply to XPerl.
