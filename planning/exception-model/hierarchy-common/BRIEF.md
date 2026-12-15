# Brief: redesign XPerl's diagnostic class hierarchy

Two agents, from different vendors, get this same brief and work
independently. A reconciliation pass then compares their designs. The
merged result goes into the exception model proposal. Your output is
one of those two inputs.

## Independence rules

- Write only inside your own output directory, `OUT`:
  `/home/demerphq/git_tree/perldev/tmp/hierarchy-redesign/<you>/`, where
  `<you>` is `fable` or `codex`.
- Do not read the other agent's directory, or anything under
  `/home/demerphq/git_tree/perldev/tmp/exception-hierarchy/` other than
  what has been copied into `common/`.
- Do not edit any repository file and do not commit. This is design
  work. The reconciliation pass will fold the result into the proposal.
- No build slots are needed. If you run anything heavier than a quick
  probe, read the workspace rules on build slots and resource limits in
  `/home/demerphq/git_tree/perldev/AGENTS.md` and follow them.

## Context

XPerl is a fork of Perl5. Its exceptions are structured. An
`XPerl::Exception` contains `XPerl::Diagnostic` objects. Each diagnostic
has a catalog code (for example `ERROR_NUMERIC_DOMAIN_DIVISION_BY_ZERO`),
a stable number, parameters, a location, and a class in a tree under
`XPerl::Diagnostic`. A design proposal is under way for selecting errors
in `catch` with a new statement:

```perl
catch ($e) {
    trap ($d is  ERROR_ASYNC_TASK_TIMEOUT)   { ... }   # a catalog code
    trap ($d isa XPerl::Diagnostic::Error::IO) { ... } # class or subclass
    trap ($d does Some::Role)                { ... }   # role membership
    trap { ... }                                        # default
}
```

Today's class tree was grown by migration, and it is not set in stone.
Yves, XPerl's lead developer, said: "the proposal is totally entitled to
contemplate a new class hierarchy, which is not in any way set in stone",
and "is totally entitled to contemplate converting aspects of the class
hierarchy to roles if that makes sense".

Read these first. They are the shared starting point.

- The proposal, especially sections 2.2, 3.1, 5.1–5.4, 6.4, 9 (E8, E9,
  E15, E17, E20) and 11:
  `/home/demerphq/git_tree/perldev/topic/exception-proposal/planning/exception-model-proposal.md`,
  with diagrams in `planning/exception-model/` beside it.
- The workspace and repository guidance:
  `/home/demerphq/git_tree/perldev/AGENTS.md` and
  `/home/demerphq/git_tree/perldev/xperl/AGENTS.md`.
- The facts about today's tree, generated from the catalog:
  `common/tree-summary.txt`, `common/tree-dump.txt` and
  `common/tree-dump-codes.txt`. The scripts that produced them are
  beside them. In summary: 1753 codes, 544 registered classes (85 of
  them derived from `warnings::` categories), and 307 codes that get
  their class implicitly. Classes are mostly by subject and up to six
  levels deep. 241 classes hold zero or one code.
- The sources:
  - in the XPerl checkout at `/home/demerphq/git_tree/perldev/xperl`:
    `regen/diag_classes.pm`, `regen/diag.pl`, `regen/diag_mapping.pl`,
    `diag_conf.pl`, `lib/XPerl/Diagnostic.pm`, `pod/perlexcept.pod`,
    `pod/perlexceptguts.pod`, and `Porting/diag-review/` (the
    classification review workflow);
  - for roles, `class.h` and `class.c` (Stevan Little's role algebra:
    `does` is nominal, `DOES` is structural) and `pod/perlclass.pod`.
    `does` currently answers only for `class` and `role` packages, through
    `sv_does_role_sv`.
- A built interpreter for probes, code-equivalent to the base:
  `/home/demerphq/git_tree/perldev/topic/multi-unreachable-clause/perl`.
  Run `./perl -Ilib` from that directory, under
  `ulimit -Sv 1572864; ulimit -St 900`.

## The task

Design what XPerl's diagnostic classification should be. Start from the
needs, not from today's tree, then work out how to get there from today.

Answer each of these questions explicitly, with options and a
recommendation:

1. **Top-level families.** Error, Warning and Note, or something else?
   Should there be a family, like Python's `BaseException`, for control
   flow and interruption (cancellation, timeout, exit, signals) that
   broad handlers must not swallow? Where do internal errors and panics
   go?
2. **Axes.** The candidates are subject (IO, Async, Regexp...), cause
   (user mistake, environment, bug in the program, bug in the
   interpreter), recoverability and transience. Which axis is expressed
   by classes, and which by roles?
3. **Classes or roles.** Which parts of today's tree should stay classes
   and which should become roles? Weigh:
   - what roles gain: several axes at once, no diamond inheritance,
     `does` working directly in `trap`;
   - what they cost: how `isa`, `does` and `DOES` interact, existing
     `isa` users, generated stashes, the speed of `does` checks, and how
     module authors extend the scheme.
4. **Granularity.** One class per code, mid-level classes in the style
   of PEP 3151, or broad families plus codes? What should a typical
   `trap` target look like?
5. **Warnings.** Should warning classes keep mirroring the `warnings::`
   category tree? How do fatalized warnings fit?
6. **Notes, hints and context.** How do they relate to the proposal's
   `relation` field (condition, wrapper, context, annotation)? Should
   the class imply the relation, or should the relation stay a separate
   field?
7. **User and module exceptions.** How does a CPAN module define its own
   diagnostics? How do thrown plain blessed objects fit in?
8. **Naming.** Should names stay under `XPerl::Diagnostic::Error::...`,
   or be shorter? Can the hierarchy itself solve the name-length problem
   in E20?
9. **Migration.** How do we get from today's tree to the new one, given
   the following?
   - codes and numbers stay stable;
   - core code and tests already use `isa`;
   - the classification review workflow exists.

   What can be staged, and what breaks?

Use other languages' experience: steal the best ideas where they're
justified, and say what their designers later regretted. At least cover
these, citing primary sources:
- Python's built-in tree, including PEP 3151 and `BaseException`, and
  asyncio's `CancelledError` moving there in 3.8;
- Java's Throwable/Error/Exception split and checked exceptions;
- .NET's `ApplicationException`, which its designers came to regret;
- Ruby's `StandardError`;
- Raku's `X::` classes and roles (`X::Comp`, `X::OS`);
- Rust's `io::ErrorKind`, and traits;
- Go's sentinel errors with `errors.Is`, and interfaces;
- Swift protocols;
- POSIX errno;
- Common Lisp's `serious-condition`;
- clang and rustc diagnostic groups;
- Perl's own `warnings::` categories.

Be open-minded and Perlish. Python is a strong influence and the first
place to look, but it isn't an automatic default, and an idea of our
own is welcome where no precedent fits.

## Output, in `OUT`

- **`design.md`**, the redesign, in plain developer-to-developer prose.
  - Start with a one-page summary.
  - Then answer the nine questions, each with options, a recommendation
    and reasons.
  - Include a comparison table. Put the XPerl rows first ("XPerl today",
    then "XPerl proposed"), then Python, then the other languages. Where
    languages are columns instead, the same order runs left to right.
  - Show worked `trap` examples under the new design.
  - Give a migration plan in stages.
  - List open decisions, numbered H1, H2 and onward, each with options
    and a recommendation.
  - End with a section saying what you could not verify.
- **Diagrams** as Graphviz `.dot` sources with rendered `.svg`: the
  proposed top levels, and today and proposed side by side. `dot` is at
  `/usr/bin/dot`. Render PNGs, look at them, and fix anything unreadable.
- **`sources.md`**, with every citation as a URL.
- **`mapping.txt`** (optional but valuable): a mechanical mapping from
  each of today's classes to its place in the proposed design, produced
  by a Perl script that you keep in `OUT`.

Finish with a short report: where the files are, the design in about 15
lines, the H-decisions, and what you couldn't verify.
