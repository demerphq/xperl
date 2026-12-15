# Exception model: structure, `trap`, and API extensions

A design proposal for XPerl's exception and diagnostic model. It replaces
D14 in [conceptual-integrity-plan.md](conceptual-integrity-plan.md), the
`Diagnostic('CODE')` dispatch predicate that landed in `f4ea1c2d88`.
Nothing here is implemented. Code, pod and catalog claims refer to
`xperl/main` at `9e398b8e72`; experiments ran on a build of `a7eca9b923`,
which has the same exception code. Diagrams are Graphviz sources in
[exception-model/](exception-model/) with rendered SVGs beside them.

## Summary

The catch side of the exception system has not kept up with the throw
side. Core code now records rich, structured diagnostics, but a handler
can only catch everything and then ask `has_diagnostic('CODE')`. D14
moved that question into `dispatch`, which put error matching into a
pattern language built for data shapes. This proposal does the opposite:
it gives `catch` its own selective clause, and it fixes the object model
so that the clause has something sound to select on.

The main recommendations:

1. Add `trap ($d OP NAME) BLOCK`, valid only as a statement of a `catch`
   block. `OP` is `is` (exact code or exact class), `isa` (class or
   subclass) or `does` (role). The first trap that matches handles the
   exception. If the catch has traps and none matches, the original
   exception is rethrown unchanged when control falls off the end.
2. Declare in the catalog what each container means: `condition`,
   `wrapper`, `context` or `annotation`. The audit found that today most
   context and hints are recorded as fatal sibling errors, so a class
   test cannot tell "BEGIN failed" or "rethrown here" from a real failure.
3. Add `$exception->conditions`, the ordered list of things a handler can
   select on. Thrown objects and wrapped payloads come first, annotations
   never appear. `trap`, a new `find_condition`/`has_condition` pair and a
   later `split` all use it. `diagnostics` stays the raw walk.
4. Add diagnostic roles (`XPerl::Diagnostic::Role::Timeout`, `Transient`,
   `Cancelled`, `NotFound`, ...) declared per code in the catalog, so
   `does` can answer cross-cutting questions that the subject-based class
   tree cannot. `does` does not work on diagnostics today.
5. Fix the producers that lose or misfile information: `require` flattens
   its cause to text, load and rethrow hints are FATAL errors, and a
   rethrow mutates an exception that other awaiters share.
6. Make construction public (`XPerl::Diagnostic->new` and
   `XPerl::Exception->throw`), add exception-level `derive`, `add_note`
   and anyhow-style `context`, and drop the `_from_code` allow-list,
   which already broke `XPerl::Fork`.
7. Revert D14. Dispatch keeps working on thrown objects through class
   shapes and guards. It gets no special exception predicate.

The order of work is data model first, then the syntax, then the wider
API. Section 10 lists one branch per item.

## Contents

1. [Why `catch` needs a selective clause](#1-why-catch-needs-a-selective-clause)
2. [Current state](#2-current-state)
3. [Problems, with evidence](#3-problems-with-evidence)
4. [What other languages do](#4-what-other-languages-do)
5. [Proposed model changes](#5-proposed-model-changes)
6. [`trap`: syntax and semantics](#6-trap-syntax-and-semantics)
7. [API extensions](#7-api-extensions)
8. [Interplay with the rest of the language](#8-interplay-with-the-rest-of-the-language)
9. [Open decisions](#9-open-decisions)
10. [Plan of attack](#10-plan-of-attack)

## 1. Why `catch` needs a selective clause

Today a handler that wants one kind of failure writes this:

```perl
try { await $task }
catch ($cause, $exception) {
    die $exception unless
        $exception->has_diagnostic('ERROR_ASYNC_TASK_CANCELLED');
}
```

That is the documented idiom in `perlasync`. It has three faults that
are easy to miss:

- `has_diagnostic` walks every diagnostic, including hints and the
  rethrow notes that propagation adds. It answers "is this code anywhere
  in the tree", not "is this the failure".
- `die $exception` is not a neutral rethrow. It appends an
  `ERROR_PROPAGATION_RETHROW_CONTEXT` root to the caught object. For a
  task failure that object is shared by every awaiter, so one awaiter's
  rethrow shows up in another awaiter's exception (section 3.8).
- The test is by code only. Codes are exact, which is good, but there is
  no way to say "any timeout" or "anything from this library" without
  listing codes.

D14 kept the first and third faults and moved the test into `dispatch`.
`dispatch` matches data shapes and is the wrong place for a question
about a failure's meaning. A `catch` clause that selects by code, class
and role, and that rethrows unchanged when nothing matches, removes all
three faults. It also gives the language one obvious way to write the
most common handler.

## 2. Current state

### 2.1 Objects

![Object model](exception-model/object-model.svg)

- `XPerl::Exception` and `XPerl::Diagnostic` both inherit from
  `XPerl::DiagGroup`, which supplies `contents`, `append`, `contains`,
  `diagnostics`, `find_diagnostic`, `has_diagnostic` and `has_errors`.
  Neither inherits from the other.
- An exception holds ordered roots in `contents`, a captured
  `stack_trace`, a reserved `origin`, and private accounting
  (`error_count`, `thrown`, `_delivery`). Its `kind` and `severity` are
  derived from the tree: the first fatal or internal diagnostic in
  depth-first order wins, then the first warning.
- A diagnostic holds `code`, `number`, `kind`, `severity`, typed `params`,
  `location` and optional `contents`. It keeps no rendered text.
  Containment is an ordered DAG: `append` rejects cycles but allows
  sharing, and there is no parent pointer.
- `die REF` creates an `ERROR_USER_REFERENCE` diagnostic whose `object`
  parameter holds the thrown reference. `$@` and the first `catch`
  variable are the *compatibility projection*: the first top-level
  `ERROR_USER_REFERENCE` payload if there is one
  (`Perl_diag_exception_compat_value` in `pp_ctl.c`), otherwise the
  exception itself. `${^ERROR_OBJ}` and the second `catch` variable are
  always the exception.
- `derive($contents)` exists on diagnostics only. It returns a new
  diagnostic of the same class with replacement contents.

Live method sets, taken from the running interpreter rather than the docs:

| Class | Methods |
| --- | --- |
| `XPerl::DiagGroup` | `append contains contents contents_count diagnostics find_diagnostic has_diagnostic has_errors` |
| `XPerl::Exception` | overloads `""` and `bool`; `PROPAGATE _from_code _new _record_throw _with_context as_json extend_stack kind origin render render_as_annotated render_as_legacy render_as_modern severity stack_trace` |
| `XPerl::Diagnostic` | `_multisub_no_match _new as_json code context_follows_index derive kind light location number params render render_as_dumper render_as_json render_as_legacy selector_key severity text warning_categories` |
| `XPerl::Diagnostic::Catalog` (experimental) | `define diagnostic exception emit` |

### 2.2 Classes

![Class hierarchy, top levels](exception-model/class-hierarchy.svg)

The diagram is generated from `diag_conf.pl`. The catalog has 1753
entries, 70 of them render-only formats. 1445 entries name a class
explicitly, using 383 distinct classes out of 460 in the registry. The
307 ordinary entries without a class get one from
`regen/diag_classes.pm`: a warning-category class, `Error::Internal`, a
`Note::Hint`, or the bare `XPerl::Diagnostic::Error` base. 104 classes
hold exactly one code.

The tree is organised by subject: what part of the interpreter reported
the condition. That is a good axis for browsing and documentation. It is
a poor axis for handling, because a handler usually cares about the
nature of the failure:

- `Error::Async` holds 69 codes directly. It mixes programmer errors
  (`ERROR_ASYNC_CEDE_OUTSIDE_TASK`), configuration errors
  (`ERROR_ASYNC_IO_REQUEST_TIMEOUT_REQUIRED`) and environment failures
  (`ERROR_ASYNC_LIBUV_UNAVAILABLE`).
- Timeouts sit in two unrelated branches, `Error::Async::Timeout` and
  `Error::IO::Async::Timeout`. No class answers "is this a timeout".
- `Error::Numeric::Domain` holds division by zero, modulus by zero, and
  an invalid `log`/`sqrt` argument.

The catalog already knows more than the classes say. 1372 entries carry
provisional `condition:*` tags (17 kinds such as `missing_absent`,
`mutation_access_restriction`, `type_mismatch`), and 79 carry `role:*`
tags (`context_hint`, `opaque_payload`, `compilation_summary`,
`composition_summary`, `summary_omission`). The catalog POD says tags
"do not select a diagnostic class", so none of this is visible at run
time.

### 2.3 Containment as it really is

The earlier discussion assumed that containment carries meaning: a
wrapper around a payload, a context around its cause, notes under their
primary. I checked each producer. Only some of them work that way.

![Containment by contents](exception-model/containment-today.svg)

![Relations recorded as sibling roots](exception-model/siblings-today.svg)

| Case | What the exception holds | Relation |
| --- | --- | --- |
| `die "text"` | `ERROR_USER_TEXT` | condition |
| `die $obj` | `ERROR_USER_REFERENCE`, object in the `object` parameter | carrier by parameter |
| fatalized warning | `ERROR_FATALIZED_WARNING_WRAPPER` containing the warning | wrapper by contents |
| `require` of a broken file | `ERROR_LOAD_REQUIRE_COMPILATION_FAILED` with the inner exception rendered into its `error` text parameter | context, cause lost |
| `BEGIN { die }` in a string eval | roots `ERROR_USER_TEXT`, `ERROR_PHASE_BEGIN_FAILED`, `ERROR_PROPAGATION_RETHROW_CONTEXT`, all FATAL | context as following siblings |
| `require Missing::Module` | roots `ERROR_LOAD_NOT_FOUND_IN_INC`, then two `Error::Load::Context` hints, both FATAL | annotations as fatal siblings |
| `die $exception` | same object, plus an appended `ERROR_PROPAGATION_RETHROW_CONTEXT` root | annotation as a fatal sibling, by mutation |
| string-eval syntax error | roots `ERROR_SYNTAX_INVALID`, `ERROR_COMPILATION_EXECUTION_ABORTED` | summary as a following sibling |
| two strict errors | two roots with the same code | batch siblings |
| warning in a failed compile | `WARNING_SYNTAX_OPERATOR_EXPECTED` (containing a `Note::Hint`) beside the errors | free-standing warning; note by contents |
| role composition conflict | `ERROR_OBJECT_COMPOSITION_FAILED` containing the conflict | summary by contents |
| two unknown named arguments | the second `..._UNKNOWN_NAME` nested inside the first | peers by contents |
| async IO failure | `_with_context` copies the roots and appends a `NOTE_ASYNC_IO_OPERATION` root | annotation as a trailing root on a copy |
| `die` inside a `catch` body | only the new error | no record of the caught one |

So four different relations (wrapper, context, annotation, peer) are
spelled with the same two tools, contents and sibling order, and the
choice between them depends on which producer was converted when. The
full audit, with the probe scripts, is kept with the research notes for
this proposal in the workspace `tmp/exception-proposal/` directory.

### 2.4 Delivery and catching

![Delivery to a catch block](exception-model/delivery-catch.svg)

Delivery runs `__EXCEPT__` once and the legacy hooks per group, then
unwinds to the innermost `eval` or `try`. There `$@` gets the
compatibility value and `${^ERROR_OBJ}` the exception. `catch` has one
clause, which catches everything. `await` on a failed task raises the
task's stored exception: the same object for every awaiter. A rethrow
with `die $exception` calls `PROPAGATE`, which appends a rethrow-context
root to that object.

## 3. Problems, with evidence

### 3.1 Classes are too broad to select on, and there is no second axis

Section 2.2 has the numbers. Narrowing classes would help in places, but
a subject tree cannot also be a tree of failure kinds. "Timeout",
"transient", "permission denied" and "not found" cut across subjects.
Perl's answer to cross-cutting membership is roles, and XPerl has `role`
and an infix `does`. But `does` only answers for `class` and `role`
stashes: `sv_does_role_sv` in `universal.c` returns false unless the
object's stash is a class or role. Diagnostic classes are plain packages
with `@ISA` set by the registry, so `$diagnostic does SomeRole` is
always false, even after pushing the role onto `@ISA`.

### 3.2 Containment is untyped

Nothing in the data says whether a contained diagnostic is a payload, a
cause, a note or a peer (section 2.3). `grouping_role` from
`get_diagnostic_data` is a free-text review comment ("ordinary
diagnostic; container-capable"), not something code can use.

### 3.3 Annotations are recorded as fatal errors

Load hints (`Error::Load::Context`), `ERROR_PHASE_BEGIN_FAILED`,
`ERROR_PHASE_CALL_QUEUE_ABORTED` and `ERROR_PROPAGATION_RETHROW_CONTEXT`
are FATAL_ERROR diagnostics in `Error::*` classes, recorded as sibling
roots. All of them carry the provisional `role:context_hint` tag. They
match `isa XPerl::Diagnostic::Error`, they are found by `has_diagnostic`,
and they take part in `kind` and `severity` derivation. A broad handler
cannot tell "BEGIN failed" or "rethrown at line 23" from the failure
itself. `perl-core-structured-errors.md` already lists the reclassification
of subordinate hints as open work; selective catching makes it urgent.

### 3.4 `require` loses its cause

`S_pop_eval_context_maybe_croak` in `pp_ctl.c` passes the inner exception
to `PERL_THROW_ERROR_LOAD_REQUIRE_COMPILATION_FAILED`, whose only
parameter is the text `%{error}`. The comment there says the conversion
"loses the exception object"; only the stack is carried over. A handler
that wants the syntax error inside a required file has nothing to select.

### 3.5 Matching is by code only, over the raw walk

`find_diagnostic` and `has_diagnostic` take a code and optional parameter
values, and search the raw depth-first walk. They cannot test a class or
a role, and they cannot skip annotations. D14's predicate inherited both
limits. Its documentation example uses a one-variable `catch ($error)`,
where a thrown reference arrives as the reference itself, so the
predicate silently never matches for user-thrown objects.

### 3.6 No split or subgroup

`perlexcept` says filtering and splitting are not provided, and
`perl-core-structured-errors.md` names `subgroup`/`split` as the next
graph task. Without a notion of which nodes are conditions, there is no
sound definition for them yet.

### 3.7 Construction and mutation are private, and the private path is brittle

- `XPerl::Exception->_from_code` is used by `XPerl::JSON`, `XPerl::Fork`,
  `XPerl::Task`, its group and cleanup scope, and `XPerl::Async::IO`. It
  accepts only codes on a hard-coded allow-list in `pp_ctl.c`.
- `lib/XPerl/Fork.pm` calls `_from_code('ERROR_FORK_SUB_RESULT_IO', ...)`.
  That code is not on the list, so the child croaks with the
  `_from_code` usage message instead of the intended diagnostic. This is
  a live bug.
- `derive` exists only on diagnostics. `_with_context` is the only way to
  derive an exception, and it can only append a Note root.
- `XPerl::Diagnostic::Catalog` gives modules a working construction path
  with their own namespace, but it is experimental and cannot be used
  for core codes.

### 3.8 Rethrow mutates shared exceptions

`die $exception` appends `ERROR_PROPAGATION_RETHROW_CONTEXT` to the
object being thrown. `await` gives every awaiter the same object. In a
probe, one awaiter caught and rethrew the failure, and a second awaiter
then saw `ERROR_USER_TEXT, ERROR_PROPAGATION_RETHROW_CONTEXT` for a
failure it had never rethrown. `XPerl::Async::IO` already works around
this for its own per-operation context with `_with_context`; nothing
protects ordinary rethrows.

### 3.9 A failure while handling a failure loses the first one

A `die` inside a `catch` body produces an exception with only the new
error. Python, Java and C# all keep the first failure somewhere for
debugging. XPerl keeps nothing.

### 3.10 Documentation and implementation disagree

1. `XPerl::Diagnostic::text` is undocumented. It is an alias for `render`.
   The docs correctly say diagnostics store no rendered text, but the
   method name suggests they do.
2. `light` and `context_follows_index` look like public accessors but
   are documented only in `perlexceptguts`, as legacy tail links.
3. `perlexcept` describes context as contained notes; most core context
   is sibling roots (section 2.3).
4. `NOTE_OMISSION_NAMED_PARAMETER_DIAGNOSTICS` is catalogued FATAL_ERROR in
   class `Note::Omission`; its producer overrides the severity to NOTE.
5. Neither `perlexcept` nor `XPerl::Exception` says that a rethrow adds a
   root to the rethrown object.
6. `perlexcept` says the graph queries "are implemented in Perl". They are
   XS registered at boot; `XPerl::DiagGroup`'s POD has it right.
7. The D14 example noted in 3.5.

## 4. What other languages do

The full survey, with a source URL for every claim, is in the research
notes kept with this proposal (`tmp/exception-proposal/lang-survey.md` in
the workspace). This section keeps what bears on the design. Python
comes first because XPerl already parallels it most closely, but each
borrowing below is argued on its merits.

### 4.1 Python, point by point

| Python | What it does | XPerl today | Proposal |
| --- | --- | --- | --- |
| [PEP 3134](https://peps.python.org/pep-3134/) `__cause__` | explicit chaining with `raise X from Y` | none; `derive` only replaces contents | `context` (7.4) for a transparent cause; an annotated cause for an opaque one (E15) |
| PEP 3134 `__context__` | implicit: the exception being handled when a new one is raised | lost (3.9) | kept as an annotation, not shown in legacy output (7.7) |
| [PEP 409](https://peps.python.org/pep-0409/) / [PEP 415](https://peps.python.org/pep-0415/) | `from None` to suppress noisy context; then a separate `__suppress_context__` because `__cause__` must not double as a display flag | n/a | keep "is it kept" and "is it shown" apart: relation decides matching, render style decides display |
| [PEP 3151](https://peps.python.org/pep-3151/) | merged OS errors into `OSError`, subclass chosen from `errno` at construction; maps only a useful subset | codes give the precision PEP 3151 approximated with classes; classes stay broad | match by code with `is`; cross-cutting roles instead of more classes; errno-derived roles later (E9) |
| [PEP 654](https://peps.python.org/pep-0654/) `ExceptionGroup` | groups are trees; `split`, `subgroup`, `derive` | an exception is always a group; `derive` on diagnostics | `split`/`subgroup` and exception `derive` (7.2, 7.5) |
| PEP 654 `except*` | per-clause subgroup handling, remainder re-raised, special control-flow rules | none | not copied now; `split` first (6.9, E5) |
| PEP 654 matching | matches group leaves only, never `__cause__` or `__context__` | `has_diagnostic` walks everything | `conditions`: searches wrappers and contexts (Go-like), never annotations |
| [PEP 678](https://peps.python.org/pep-0678/) notes | `add_note` adds text without changing the type a handler sees | Note diagnostics, catalogued only | `add_note` for free text (7.3) |
| [PEP 657](https://peps.python.org/pep-0657/) / [PEP 626](https://peps.python.org/pep-0626/) | column ranges per instruction (about 22% larger `.pyc`, opt-out), exact line events | file and line; parser keeps nearby text | column ranges later, with a measured cost and an opt-out (phase 4) |
| [PEP 785](https://peps.python.org/pep-0785/) (draft) | real code keeps writing leaf-flattening helpers that lose tracebacks; re-raising a leaf overwrites its context | n/a | `conditions` is that helper, built in, and it does not mutate |
| Trio / asyncio `TaskGroup` | Trio's "one exception or a group" mode "would work well in testing, and then crash under heavier load"; strict groups became the default ([Trio](https://trio.readthedocs.io/en/stable/reference-core.html)) | always a group | keep it that way; groups report the first failure with suppressed annotations (8.3) |

Where XPerl deliberately differs from Python:

- **Matching sees through wrappers and contexts.** Python's `except` tests
  only the outermost type. Go and anyhow test the whole chain. For XPerl
  the outermost diagnostic is often a carrier or a core context that the
  program never chose (`require`, `BEGIN`, fatalized warnings), so
  outermost-only matching would be useless. The risk Python avoids, that
  a handler for one layer's error fires on a different error that was
  merely caused by it, is handled by making transparency a declared
  relation: core contexts are transparent, and a library that wants to
  hide its cause records it as an annotation (E15).
- **Notes are diagnostics.** PEP 678 says notes are "not intended to carry
  structured data". XPerl's notes are catalogued, typed and translatable;
  `add_note` adds the free-text case Python covers.
- **Codes are first class.** Python never got code-level catching and
  people still write `if e.errno == ...` inside handlers.

### 4.2 Comparison

The full table is in the survey. This one keeps the columns that bear on
the design and adds XPerl today and as proposed.

| Language | Chaining | Groups | Selective syntax | Type | Code / identity | Trait | Guards | Notes | Trace | Resume | Codes / i18n |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Python | `__cause__`, `__context__` | `ExceptionGroup` | `except`, `except*` | yes | by hand (`errno`) | ABCs | none in syntax | `add_note` | traceback, columns | - | errno; none |
| Go | `Unwrap`, `%w` opt-in | `Join` | none | `As` | `Is` with sentinels | interfaces | code | wrap text | - | - | sentinels |
| Rust | `source`, anyhow `context` | - | `match` | downcast | enum variants | traits | match guards | context | opt-in backtrace | - | `E0xxx` + `--explain`; Fluent unused |
| Java | one cause | suppressed | `catch (A \| B e)` | yes | - | interfaces | - | - | eager | - | - |
| JavaScript | `cause` | `AggregateError`, `SuppressedError` | none | in body | - | - | in body | - | `stack` | - | - |
| C# | `InnerException` | `AggregateException` | `catch (T e) when` | yes | - | interfaces | pre-unwind `when` | `Data` | `throw;` keeps it | - | `HResult` |
| Ruby | automatic `cause` | - | `rescue A, B` | `===` | custom `===` | modules | custom `===` | - | backtrace | `retry` | - |
| Raku | - | - | `CATCH { when }` | smartmatch | smartmatch | roles | smartmatch | - | backtrace | `.resume` | `X::` |
| Swift | - | - | `catch P where` | `as T` | enum cases | protocols | `where` | - | none | - | - |
| Common Lisp | manual | - | `handler-case`, `handler-bind` | yes | - | mixins | handler declines | - | debugger | restarts | - |
| Erlang/Elixir | - | exit reasons | `catch C:R:S` | structs | patterns | protocols | guards | `error_info` | stack | supervisors | atoms; lazy format |
| Zig | - | merged sets | `catch \|e\| switch` | - | global ints | - | switch | - | return traces | - | global ints |
| ZIO | `Then` | `Both` | combinators | typed `E` | - | - | partial functions | - | fiber traces | schedules | - |
| Haskell | `WhileHandling` | - | `catches` | `fromException` | - | wrappers | handler | `ExceptionContext` | selectable | - | - |
| Perl `try` | - | - | `catch ($e)` | in body | in body | `DOES` in body | in body | - | `caller` | - | perldiag text |
| Syntax::Keyword::Try | - | - | `catch ($e isa C)`, `=~` | `isa` | - | - | regex | - | - | - | - |
| **XPerl today** | rethrow appends a root; require flattens | exception is always a group | `catch ($v, $e)` | in body | `has_diagnostic` (raw walk) | none (`does` fails on diagnostics) | in body | Note diagnostics | stack at first delivery, `extend_stack` | - | 1753 codes, 21 language packs |
| **XPerl proposed** | `context` (transparent), annotated cause (opaque), handling note | `split`, `subgroup`, suppressed annotations | `trap ($d is\|isa\|does X)` in `catch` | `isa` | `is CODE` | `does Role`, catalog roles | later, post-unwind | `add_note` | unchanged; per-awaiter copies | - | relations and roles in the catalog |

### 4.3 What we take, and what we leave

Taken:

- **First-match clauses inside the handler, unmatched rethrow.** Raku
  `CATCH`/`when` ([Raku](https://docs.raku.org/language/exceptions)) for
  the shape; Python `except*` and C# `throw;` for "rethrow unchanged, with
  the original trace".
- **One documented traversal through wrappers.** Go's `errors.Is` and
  `errors.As` walk "pre-order, depth-first", thrown error first
  ([errors](https://pkg.go.dev/errors),
  [#53435](https://github.com/golang/go/issues/53435)). `conditions`
  follows that, with payloads before their wrappers.
- **Code matching separate from type matching.** Go's `Is` versus `As`;
  PEP 3151's motivation. `is CODE` versus `isa Class`.
- **Context that does not hide the cause.** anyhow's `context` and
  `downcast_ref` ([anyhow](https://docs.rs/anyhow/latest/anyhow/struct.Error.html)),
  thiserror's `transparent`.
- **Opt-in exposure.** Go made `%w` opt-in so that wrapped types do not
  become a library's API by accident
  ([design](https://go.googlesource.com/proposal/+/master/design/29934-error-values.md)).
  Haskell's `WhileHandling` raised the same worry about leaking internals
  ([GHC proposal 330](https://github.com/ghc-proposals/ghc-proposals/blob/master/proposals/0330-exception-backtraces.rst)).
  Hence opaque causes as annotations (E15).
- **Typed relations between nested items.** JavaScript ended up with
  cause, aggregate and suppressed; ZIO's `Cause` separates `Then`
  (sequential, such as a finalizer failing after the main failure) from
  `Both` (parallel) ([ZIO](https://zio.dev/reference/core/cause/)). That is
  the argument for the `relation` field.
- **Suppressed failures.** Java's `addSuppressed` for try-with-resources;
  used for task-group cleanup failures.
- **Roles for cross-cutting kinds.** Ruby rescues by module, Raku matches
  roles. gRPC status codes supply a tested vocabulary.
- **Expected failure versus defect versus cancellation.** ZIO, Kotlin
  coroutines and asyncio all keep cancellation apart from failure. The
  `Cancelled` and `Internal` roles make that easy to say.
- **Derived copies keep metadata.** Python's `split` copies traceback,
  cause, context and notes so `derive` overrides need not.
- **Matching never uses text.** Erlang's EEP 54 and RFC 9457's "detail is
  not for parsing". `trap` has no regex form, unlike
  Syntax::Keyword::Try's `catch ($e =~ /re/)`.

Left out, with reasons:

- **Resumption** (Common Lisp restarts, Raku `.resume`, OCaml effects).
  It needs handlers that run before unwinding, and `catch` runs after.
  A pre-unwind mechanism would have to decide what `local`, `defer` and
  `finally` mean while it runs. It is a separate feature if ever wanted.
- **Pre-unwind filters** (C# `when`). They run before inner `finally`
  blocks, which caused real security bugs in .NET, and an exception in a
  filter counts as false, which hides bugs. When `trap` gets guards they
  run after unwinding and an exception in a guard propagates.
- **`except*` as separate syntax**, for now (6.9).
- **Checked exceptions and typed `throws`.** Java's experience, and Swift's
  own guidance when it added typed throws
  ([SE-0413](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0413-typed-throws.md)),
  say errors evolve and a typed list becomes a compatibility promise.
- **Flattening that loses structure** (`AggregateException.Flatten`).
  `conditions` returns the original objects, and `split` keeps shape.
- **Deferred errors that fire at garbage collection** (Raku `Failure`).
  XPerl's unobserved-task warning already reports at a deterministic
  point.
- **Translation infrastructure ahead of translations** (rustc's Fluent
  work shipped none). Not relevant to this proposal, but a reminder that
  XPerl's packs are already the expensive part.

## 5. Proposed model changes

### 5.1 Declare relations in the catalog

Each catalog entry gets a `relation` field. It describes what a diagnostic
with that code means when it sits in an exception, and so how traversal
treats it and its contents. Four values cover every producer in the audit:

| Relation | Meaning | Examples | Candidate? |
| --- | --- | --- | --- |
| `condition` (default) | A failure or warning in its own right | most codes | yes, if fatal or under a wrapper |
| `wrapper` | Adds no meaning of its own; the payload is the real condition. The payload is either the contents or, with `payload => 'NAME'`, a parameter | `ERROR_FATALIZED_WARNING_WRAPPER`; `ERROR_USER_REFERENCE` with `payload => 'object'` | the payload first, then the wrapper |
| `context` | A higher-level failure that explains how its contents propagated | `ERROR_LOAD_REQUIRE_COMPILATION_FAILED`, `ERROR_PHASE_BEGIN_FAILED`, `ERROR_OBJECT_COMPOSITION_FAILED`, `ERROR_COMPILATION_EXECUTION_ABORTED` | itself first, then its contents |
| `annotation` | Explains or locates something else. Never selected on | `Note::*`, load hints, `ERROR_PROPAGATION_RETHROW_CONTEXT`, `NOTE_ASYNC_IO_OPERATION` | never |

Why per code and not per edge: in every case found, the relation is a
property of the container's condition, not of the particular pair. The
fatalized-warning wrapper is always a wrapper, a rethrow note is always
an annotation. A per-code field costs one byte in the generated metadata
and can be reviewed with the rest of the entry. The named-parameter
producer, which nests peers inside the first peer, is the one exception;
section 5.5 changes the producer instead of adding a fifth relation.

Every `Note::*` class implies `annotation`, so most notes need no field.
The provisional `role:*` tags are the starting list for review:
`context_hint` mostly becomes `annotation`, `compilation_summary` and
`composition_summary` become `context`. `opaque_payload` does not map
directly, because `ERROR_USER_TEXT` is a condition and only
`ERROR_USER_REFERENCE` is a carrier. `get_diagnostic_data` reports the
relation and the payload parameter.

`regen/diag.pl` validates the field: `wrapper` with a `payload` names an
`sv` parameter; `annotation` is not allowed on a code whose emit API
throws on its own (an annotation cannot be the only root); a Note class
cannot be anything but an annotation.

### 5.2 The conditions view

`$exception->conditions` returns the ordered list of things a handler can
select on. It is computed, not stored, from the current contents:

```text
visit(node, under_wrapper):
    relation = relation of node's code
    annotation       -> skip node and its contents
    wrapper          -> if payload parameter: emit payload object
                        visit contents with under_wrapper = true
                        emit node
    context          -> emit node; visit contents
    condition        -> emit node if it is fatal or under_wrapper;
                        visit contents
for each root of the exception: visit(root, false)
deduplicate by identity, keeping the first occurrence
```

![Relations and the conditions view](exception-model/relations-proposed.svg)

The order rules, and the reasons for them:

- **Thrown references and wrapped payloads first.** The payload is what
  the program threw. `trap ($e isa My::App::Error)` must bind the
  `My::App::Error` object, not the carrier diagnostic. Go's `errors.As`
  tests the outer error first; here a wrapper yields to its payload
  because it adds no meaning of its own.
- **Context before its contents.** This is Go's pre-order: the outer,
  higher-level failure first. anyhow likewise lets `downcast_ref` see
  both the context and the error beneath it. A specific clause still
  finds the inner condition because every clause searches the whole
  list; order only decides which object a broad clause binds.
- **Encounter order among roots.** Roots are independent conditions in
  the order they happened.
- **Free-standing warnings are skipped.** A warning beside an error in a
  failed compile did not cause the failure. A warning under a wrapper did,
  because it was fatalized.

`diagnostics`, `find_diagnostic` and `has_diagnostic` keep their current
meaning: the raw walk over every diagnostic. Tools that render, serialize
or redact need that walk. Handlers need `conditions`.

### 5.3 `find_condition` and `has_condition`

The D14 commit noted that one string argument cannot be both a code and
a class. Named selectors solve that without guessing:

```perl
my $d = $exception->find_condition(is   => 'ERROR_ASYNC_TASK_TIMEOUT');
my $d = $exception->find_condition(isa  => 'XPerl::Diagnostic::Error::IO');
my $d = $exception->find_condition(does => 'XPerl::Diagnostic::Role::Timeout');
my $d = $exception->find_condition(
    is     => 'ERROR_CALL_BINDING_NAMED_PARAMETER_UNKNOWN_NAME',
    params => { parameter => 'colour' },
);
say 'gone' if $exception->has_condition(does => 'XPerl::Diagnostic::Role::NotFound');
```

`is` takes a code or a class name and means exactly that code or exactly
that class, as in `trap`. `params` keeps the existing exact-value
parameter test. The methods search `conditions` and return the first
match. They live on `XPerl::Exception`; on a diagnostic they search that
diagnostic's own subtree with the same rules. `find_diagnostic` and
`has_diagnostic` are unchanged.

### 5.4 Diagnostic roles

Roles give the catalog a second classification axis that `does` can
answer. The proposal:

- Role packages are real `role` declarations under
  `XPerl::Diagnostic::Role::`, with no methods. They exist so that `does`
  has a role stash to test against and so users can name them.
- The catalog declares roles per code: `roles => ['Timeout']`. A
  diagnostic class can also declare roles in `diagnostic_classes`;
  codes inherit their class's roles.
- Module catalogs (`XPerl::Diagnostic::Catalog->define`) accept `roles`
  per condition, naming core roles or the module's own `role`
  declarations.
- `sv_does_role_sv` learns one more case: if the object is an
  `XPerl::Diagnostic`, consult its code's generated role set, then its
  class's. That makes role membership a property of the condition, not
  only of the class. Two diagnostics of class `Error::Async` can
  differ in `does Timeout`. That is the point, and it is documented as
  such.

A starting vocabulary, kept small and factual. It borrows from the gRPC
status codes, which were designed as a cross-language "what kind of
failure" axis for retry and reporting policy, and from PEP 3151's
`OSError` subclasses:

| Role | Meaning | Seed codes |
| --- | --- | --- |
| `Timeout` | A deadline passed | `ERROR_ASYNC_TASK_TIMEOUT`, `ERROR_ASYNC_IO_TIMEOUT` |
| `Cancelled` | The operation was cancelled by request | `ERROR_ASYNC_TASK_CANCELLED` |
| `Transient` | Repeating the same operation later may succeed | timeouts, resolver temporary failures |
| `NotFound` | A named thing does not exist | `ERROR_LOAD_NOT_FOUND_IN_INC`, method lookup failures |
| `PermissionDenied` | Refused by a policy or the OS | taint and security codes, `EACCES` |
| `InvalidArgument` | The caller passed something unusable | call binding, type and value errors |
| `Unsupported` | Not available on this build or platform | `ERROR_ASYNC_LIBUV_UNAVAILABLE`, the `unavailable_unsupported` tag |
| `Internal` | An interpreter bug; nothing a program should handle | everything in `Error::Internal` |

The user's example used `Retryable`. I recommend `Transient` instead.
Whether to retry is a policy of the caller (how many times, whether the
operation is idempotent). Whether the condition is transient is a fact
about the condition. gRPC draws the same line between `UNAVAILABLE`, which
is safe to retry, and `ABORTED` or `FAILED_PRECONDITION`, which are not.
A program that wants `Retryable` can declare its own role and attach it
to its own module codes (E8).

The `condition:*` tags are the evidence for a first pass. They are
provisional and code-name driven, so each seed assignment needs the same
producer review as a class change.

Roles that depend on a parameter, such as `Transient` for `EAGAIN` but not
`ENOENT` from the same system-call code, are the PEP 3151 problem. Python
solved it by choosing the `OSError` subclass from `errno` at construction.
The equivalent here is a catalog rule that adds roles at capture time from
a parameter value. It is useful but not needed for the first branch; see
E9.

### 5.5 Producer fixes the model needs

1. **`require` keeps its cause.** `ERROR_LOAD_REQUIRE_COMPILATION_FAILED`
   becomes a `context` that contains the inner exception's roots instead
   of rendering them into `error`. Legacy rendering must produce the same
   text, which it can do by rendering its contents where `%{error}` was.
2. **Hints become annotations.** The `Error::Load::Context` hints and
   `ERROR_PROPAGATION_RETHROW_CONTEXT` become `annotation` codes. Whether
   they also move into `Note::*` classes and NOTE severity is the open
   item already in `perl-core-structured-errors.md`; the relation field
   lets matching be correct before that migration finishes.
   `ERROR_PHASE_BEGIN_FAILED` and `ERROR_PHASE_CALL_QUEUE_ABORTED` are
   real higher-level failures and become `context`.
3. **Context contains its cause.** Producers that record context as a
   following sibling (BEGIN failure, compile summaries) move the cause
   into the context's contents, so that "outer first" is true of the
   data and not only of the traversal. Until then, `conditions` returns
   them in encounter order, which puts the cause first.
4. **Named-parameter peers become siblings** under the existing
   `ERROR_CALL_BINDING_NAMED_PARAMETER_SUMMARY` shape or as plain roots,
   rather than nesting the second error inside the first.

Each of these changes what `diagnostics` returns and so needs its own
branch, with legacy-render tests that pin the current text.

## 6. `trap`: syntax and semantics

### 6.1 Syntax

```perl
use feature 'trap';    # also in the xperl bundle

try { fetch($url) }
catch ($e) {
    log_failure($e);
    trap ($d does XPerl::Diagnostic::Role::Transient) { retry_later($d) }
    trap ($d is ERROR_NUMERIC_DOMAIN_DIVISION_BY_ZERO) { 0 }
    trap ($d is XPerl::Diagnostic::Error::Numeric::Domain) { undef }
    trap ($d isa My::App::Error) { report($d) }
}
# no trap matched: the original exception is rethrown unchanged
```

```text
trap ( $NAME OP TARGET ) BLOCK
trap BLOCK                       # default: matches anything
OP     := is | isa | does
TARGET := bareword code or package name
```

`$NAME` declares a new lexical scoped to the block, like a `foreach`
variable. `is` and `does` are recognised only in this position, so
Test::More's `is` and other functions of that name are unaffected.

### 6.2 Placement

A `trap` is only valid as a direct statement of a `catch` block. Anywhere
else, including a nested block inside the catch, it is a compile error,
with the same shape as `ERROR_SYNTAX_DISPATCH_ON_OUTSIDE_DISPATCH` for an
`on` outside `dispatch`. Keeping traps direct means the subject is never
ambiguous (a trap inside an inner `try` block cannot be mistaken for one
of the outer catch), the compiler sees the whole clause list for its
reachability checks, and the rethrow rule in 6.6 has one place to apply.
Allowing traps inside an `if` is a possible later relaxation (E3).

### 6.3 Subject

The subject is the canonical exception of the catch that contains the
trap. On entry to a catch whose body has a trap, the exception is saved
in a hidden pad slot, whether or not the catch declared a second
variable. Nested `eval`s in the catch body cannot change it, and
reassigning the catch variables does not either. A one-variable
`catch ($e)` works: `$e` is still the compatibility value, and the traps
still see the full exception.

### 6.4 Matching

Each trap tests the candidates from `conditions` in order and binds the
first one that matches:

| Form | A diagnostic matches when | A thrown object matches when |
| --- | --- | --- |
| `is CODE` | its code is `CODE` | never |
| `is Class` | `ref($d) eq 'Class'` | `ref($obj) eq 'Class'` |
| `isa Class` | `$d isa Class` | `$obj isa Class` |
| `does Role` | its code or class declares the role | `$obj does Role` (ordinary class roles) |

Within one trap, any candidate can match. Across traps, the first trap in
source order that finds a match wins, as with `if`/`elsif`. This is
Raku's `when` sequence and Python's `except` sequence, not a best-match
search.

Matching inside summaries and wrappers is deliberate. It is Go's
`errors.Is` and `errors.As` model: a handler for "division by zero" should
not need to know whether the division happened inside a `require`, a
`BEGIN` block or a fatalized warning. The cost is that a trap that matches
one condition of a batch handles the whole exception. Section 6.9 explains
why that is acceptable for a first version.

### 6.5 Name resolution and compile-time checks

`TARGET` is resolved at compile time:

1. An all-caps bareword without `::` is a core code. It must exist in the
   catalog, or compilation fails with an unknown-code error. The trap
   stores the code's number and compares integers at run time.
2. A name whose last `::` component is all caps (`Example::EMPTY`) is a
   module catalog code. Module catalogs register at `use` time, so the
   code must be known when the trap is compiled.
3. Anything else is a package name, resolved at run time like `isa`. A
   name under `XPerl::Diagnostic::` that is not in the class registry is a
   compile error, since the registry is complete at build time.
4. `does` targets under `XPerl::Diagnostic::Role::` must be known roles.

`is` with a code from an `annotation` is a compile error, because it can
never match. `is` with a warning code is allowed, since fatalized warnings
are candidates; it draws no warning. `isa XPerl::Exception` and
`isa XPerl::DiagGroup` are compile errors: exceptions are never
candidates, and Python found the equivalent `except* ExceptionGroup`
ambiguous enough to make it an error.

Reachability uses the same default-on `syntax` warning that D5 added for
multisub clauses and `dispatch`: a trap is reported when an earlier trap
always wins. The cases the compiler can see are a default `trap BLOCK`
before others, `isa X` before `isa X::Y` or `is X::Y`, and a repeated
target.

### 6.6 End of the catch, and the rethrow rule

![How a catch body with traps runs](exception-model/trap-flow.svg)

- A matched trap runs its block, and the catch ends. The catch's value is
  the block's value, so `my $r = do { try {...} catch ($e) { trap ...
  { 0 } } }` works as `try`/`catch` values already do. `return`, `next`,
  `last` and `die` inside the block behave as they do in a catch.
- An unmatched trap does nothing, and execution continues with the next
  statement.
- If control falls off the end of a catch body that contains at least one
  conditional trap, and none matched, the original exception is
  rethrown. A catch with no traps keeps today's meaning. A catch whose
  only traps are defaults never rethrows.
- `finally` runs in every case, after the catch and before a rethrow
  leaves the construct.

The rethrow is not `die $e`. It is the same object with no added
diagnostic, the same compatibility value in the next `$@`, and the
captured stack unchanged. Nothing handled it, so nothing should appear to
have touched it. This is C#'s `throw;` as opposed to `throw e;`, and the
unmatched remainder in Python's `except*`. Statements outside traps run
before the rethrow, which is how `log_failure` in the example sees every
failure, matched or not.

An exception thrown inside a trap block leaves the catch like any other
exception from a catch body. Later traps in the same catch do not see it,
which is also Python's rule for sibling `except*` clauses. Because a trap
handles the whole exception, there is no reason for Python's ban on
`return`, `break` and `continue` in `except*`; that ban exists because
other clauses may still be pending for other parts of the group.

### 6.7 Examples

The `perlasync` idiom becomes:

```perl
try { await $task }
catch ($e) {
    trap ($d is ERROR_ASYNC_TASK_CANCELLED) { return }
}
```

A user exception hierarchy, with codes and roles mixed:

```perl
try { $client->call(@args) }
catch ($e) {
    trap ($err isa My::Client::Error::Auth) {
        reauthenticate();
        return $client->call(@args);
    }
    trap ($d does XPerl::Diagnostic::Role::Timeout) {
        warn "timed out after ", $d->params_by_name->{seconds}, "s\n";
        undef;
    }
}
```

Matching through a wrapper:

```perl
use warnings FATAL => 'uninitialized';
try { my $s = "a" . $maybe_undef }
catch ($e) {
    trap ($w isa XPerl::Diagnostic::Warning::Uninitialized) { '' }
}
```

Matching through a context, once `require` keeps its cause:

```perl
try { require Plugin::Broken }
catch ($e) {
    trap ($d isa XPerl::Diagnostic::Error::Syntax) {
        disable_plugin('Plugin::Broken', $d->location);
    }
}
```

`params_by_name` in the second example is the hash-shaped parameter
accessor proposed in 7.6.

### 6.8 What `trap` deliberately leaves out of the first version

- **Guards.** `trap ($d isa X if $d->...)` reusing the dispatch guard
  syntax. C# exception filters and Swift's `catch ... where` show that
  guards are valuable, mainly for codes that share a class. They are
  deferred because the first version should settle the matching rules,
  and because `find_condition(params => ...)` covers the commonest case
  in the meantime (E4). When they come, a guard runs after unwinding,
  and an exception thrown by a guard propagates. C# counts it as a false
  filter, which hides bugs.
- **Alternation.** `trap ($d is ERROR_A | ERROR_B)`, as in Java's
  multi-catch and Python's `except (A, B)`. Cheap, but not needed to
  prove the design (E4).
- **Partial handling.** See 6.9.
- **Resumption.** `trap` runs after unwinding, like every `catch`.
  Handlers that run before unwinding (Common Lisp's `handler-bind`, Raku's
  `.resume`) are a different feature with different costs; see section 4.

### 6.9 Partial handling and `except*`

An XPerl exception can hold several conditions: a compile batch, a
summary with several causes, and in future perhaps an aggregate task
failure. With the rules above, a trap that matches any one of them
handles all of them. Python met the same problem with `ExceptionGroup`
and answered it with `except*`: each clause handles the matching
subgroup, and the unmatched remainder is re-raised as a new group. It
works, but it needed its own syntax, its own rules (no mixing with
`except`, no `return`, `break` or `continue` in the clause, each clause
runs at most once), and the PEP spends much of its length on them.

I recommend not copying `except*` now:

- In today's core, multi-condition exceptions come almost entirely from
  compilation, which programs rarely handle selectively, and from
  summaries whose conditions belong together.
- XPerl task groups report their first failure, not an aggregate (8.3).
- A library-level `split` (7.5) gives the precise operation to the rare
  handler that needs it, and its semantics can be proven before any
  syntax is built on it.

If aggregate failures become common, for example from a `collect` that
reports every failed input, the design can grow a `trap*`-style clause
whose semantics are "handle the subgroup that `split` selects, rethrow
the rest". That is E5.

### 6.10 Against the nearest precedents

- **Raku `CATCH`/`when`.** The model for `trap`: smartmatch clauses
  inside the handler, a default, and rethrow when nothing matched. The
  differences are that `trap` is inside `catch` rather than being a
  block-level phaser, it has explicit `is`/`isa`/`does` instead of
  smartmatch (Perl's smartmatch was removed after years of surprises),
  and it cannot resume.
- **Syntax::Keyword::Try typed catch.** `catch ($e isa Class)` and
  `catch ($e =~ /re/)` as separate catch blocks. `trap` keeps one `catch`
  with one entry point, which lets common code (logging, cleanup) run
  before the selection, and it adds codes and roles.
- **Python `except`.** Same sequential first-match semantics. Python
  matches only the outermost exception's type; `trap` searches the
  conditions, which is closer to Go.

## 7. API extensions

### 7.1 Public construction and throwing

```perl
my $d = XPerl::Diagnostic->new('ERROR_ASYNC_TASK_TIMEOUT', seconds => 5);
my $e = XPerl::Exception->new($d, @more);
XPerl::Exception->throw('ERROR_ASYNC_TASK_TIMEOUT', seconds => 5);
```

- Any catalog code that describes a condition (not `RENDER`) can be
  constructed, core or module. Parameters are validated against the
  catalog types, and the location is the caller's, with an optional
  explicit `location` for wrappers (XStats and XBench need this today
  and call the private `_capture`).
- Severity, kind, class and roles come from the catalog. Callers cannot
  set them, which keeps `does` and `isa` trustworthy.
- The `_from_code` allow-list goes. It protected nothing that parameter
  validation does not, and it already broke `XPerl::Fork`.
- Python lets user code raise `TimeoutError` or any built-in exception
  directly. I recommend the same for core codes, so that libraries can
  report the conditions the core would (E10).

The C side needs the same thing for XS: a documented function that builds
and throws a catalog diagnostic with named parameters. That item is
already in `perl-core-structured-errors.md`.

### 7.2 Exception-level `derive`

`$exception->derive(\@roots)` returns a new exception with the given
roots, the same stack and origin, fresh delivery state and `thrown`
cleared. It is the primitive under `split`, `context` and per-awaiter
copies, and it replaces `_with_context`.

### 7.3 Notes

PEP 678's `add_note` was added because libraries kept wrapping exceptions
just to attach text. XPerl already has Note diagnostics; it lacks a way
for user code to add one without a catalog entry.

```perl
$exception->add_note("while loading $config_file");
```

This appends a `NOTE_USER_TEXT` annotation, which renders in both styles
and serializes like any note. It mutates, like `append`, because notes
are usually added by the code that is about to rethrow. Code that holds a
shared exception should `derive` first (E7).

### 7.4 Context wrapping

anyhow's `.context()` is the most-liked part of Rust error handling:
wrap an error in a higher-level message without losing the source.

```perl
die $e->context('ERROR_MYAPP_CONFIG_LOAD', file => $path);
```

`context` returns a new exception whose single root is a new diagnostic
of the given code, containing the original roots. The code must be a
`context` relation. Because `conditions` sees through contexts, an outer
`trap` can still select the original failure. Unlike `add_note`, this
does not mutate the original.

Sometimes a library must not expose its cause. Go made `%w` wrapping
opt-in so that wrapped error types do not become part of a package's API
by accident, and Haskell's `WhileHandling` proposal stalled partly over
leaking internal data through chains. The opaque form is a new exception
that records the old one as an annotation:

```perl
XPerl::Exception->throw('ERROR_MYAPP_STORAGE_UNAVAILABLE', cause => $e);
```

The cause is rendered in annotated output and JSON, so nothing is lost
for debugging, but it is not a candidate, so callers cannot come to
depend on it (E15).

### 7.5 `split` and `subgroup`

```perl
my ($timeouts, $rest) = $e->split(does => 'XPerl::Diagnostic::Role::Timeout');
my $only = $e->subgroup(isa => 'My::App::Error');
```

Semantics follow PEP 654's `split`, adapted to relations:

- The selector uses the `find_condition` arguments, or a code reference
  called with each candidate.
- A selected condition keeps its annotations. A selected payload keeps
  its wrapper. A context is kept in a result if any of its contents are,
  and is re-derived with only those contents, as `ExceptionGroup.derive`
  does.
- Shared subtrees appear in each result where they occur. Nothing is
  deep-copied.
- Either result can be undef when it would be empty.

This is the operation the existing TODO asks for, with the "selected item
beneath an unmatched Error ancestor" question answered by the relation
of that ancestor.

### 7.6 Smaller accessors

- `params_by_name` on a diagnostic: a hash of name to value, since nearly
  every handler wants one parameter by name and `params` returns the
  typed list.
- `payload` on a diagnostic: the thrown object for a carrier, undef
  otherwise. Today code must know that `ERROR_USER_REFERENCE` keeps it in
  parameter 0.
- Document `text` as an alias of `render`, or remove it, and document or
  privatise `light` and `context_follows_index` (3.10).

### 7.7 Chaining when a handler fails

When a catch body dies with a new exception, the caught one is lost
(3.9). Python records it implicitly as `__context__` and prints "During
handling of the above exception, another exception occurred". The
output was widely found noisy enough that PEP 409 added `raise ... from
None` to suppress it.

I recommend recording it, but as an annotation: a
`NOTE_RAISED_DURING_HANDLING` note on the new exception carrying the
caught exception as its payload. It is not a candidate, so handlers are
unaffected. Annotated rendering and JSON show it; legacy rendering does
not, so existing output stays the same. An explicit cause is what
`context` (7.4) is for (E11).

## 8. Interplay with the rest of the language

### 8.1 `dispatch`/`on` and D14

Revert D14. Dispatch is for the shape of data, and a thrown object is
data: `on (My::Error { code => 404 })` already works on the
compatibility value, and guards can call `has_condition`. A special
predicate for exceptions duplicates `trap`, and its name (`Diagnostic`)
reads as a class. If dispatch later wants exception shapes, they should be
built on `conditions`, not on `has_diagnostic`.

Two rules are shared on purpose: the default-on `syntax` warning for
unreachable clauses (6.5), and, when guards arrive, the dispatch guard
syntax (6.8).

### 8.2 Multisubs

A multisub that finds no candidate throws `ERROR_RUNTIME_MULTISUB_NO_MATCH`
(class `Error::Dispatch::NoMatch`), which `trap` selects like any code.
`XPerl::Diagnostic::_multisub_no_match` should move behind the public
constructor once 7.1 exists. Nothing else changes.

### 8.3 Async

- **Await.** `await` raises the task's stored exception, the same object
  for every awaiter. With `trap`, the common "handle this, rethrow the
  rest" case no longer calls `die $e`, so it no longer mutates the shared
  object. Explicit `die $e` still does. Two fixes are possible: make the
  rethrow note a per-recipient copy (each `await` of a failed task hands
  out `$stored->derive`), or stop recording rethrows as diagnostics and
  keep them as a propagation trace beside the stack. I recommend the
  first, because it matches what `_with_context` already does for
  IO and keeps identity stable within one awaiter (E6).
- **Task groups.** A group fails with its first failure; sibling
  failures during cancellation go to `cleanup_failures`, which only the
  group object can see. This is Java's "suppressed" exception, kept
  outside the exception. I recommend attaching them as
  `NOTE_SUPPRESSED_FAILURE` annotations as well, so they appear in
  annotated output and JSON wherever the exception travels. They are
  not candidates: the group failed because of the first failure. Python's
  `TaskGroup` aggregates every failure into an `ExceptionGroup`, and
  Trio's experience with strict groups is that everyone then has to
  handle groups everywhere. First-failure semantics with suppressed
  annotations keep `trap` simple.
- **Cancellation and timeouts.** `ERROR_ASYNC_TASK_CANCELLED` gets the
  `Cancelled` role and the two timeout codes the `Timeout` role.
  `Task::Group::_shutdown` can then use `has_condition(does => ...)` or a
  `trap` instead of a code test.
- **Unobserved failures** are reported from the stored exception; no
  change.

### 8.4 `$@` compatibility

`trap` does not touch `$@`, `${^ERROR_OBJ}` or the catch variables. A
rethrow from an unmatched catch leaves the same compatibility value for
the next handler: a thrown reference arrives as the same reference.
`eval` has no traps; `eval` users keep `$@` and the new methods.

### 8.5 User-thrown objects

A thrown object is the first candidate. `is Class`, `isa` and `does` work
on it as ordinary Perl operators. Codes never match it. Many CPAN
exception classes keep their own cause: Throwable's
`previous_exception`, Mojo::Exception's chained errors, and others.
`conditions` does not follow them. Calling arbitrary methods during
matching would run user code in the middle of exception handling, and
the conventions differ. If there is demand, the Go way is a declared
protocol, a role such as `XPerl::Exception::Role::Wraps` with a `wrapped`
method that `conditions` calls (E12).

Exception::Class users have `caught('Class')`; Throwable users have
`$e->isa(...)`. Both keep working, and `trap ($e isa Class)` is the
native spelling of the same test.

### 8.6 Hooks and warnings

`__EXCEPT__`, `__WARN__` and `__DIE__` are unchanged. `conditions` is
available inside them. A warning-only exception never reaches a catch,
so `trap` never sees one unless it was fatalized.

### 8.7 Cost

`conditions` is computed on demand. A trap with an `is CODE` test on a
single-root exception compares one integer. The relation and role tables
are generated constant data, a byte per code for the relation and a small
bitset or index list for roles.

## 9. Open decisions

E1. **Keyword and feature.**
Options: `trap`; `when` (Raku, but Perl's `given`/`when` history makes it
a poor choice); `on` (already dispatch's); `except` or `rescue` (other
languages' top-level clause, not a nested one). Feature name: `trap` on
its own, or part of `try`.
*Recommendation:* `trap`, feature `trap`, in the `xperl` bundle. A
separate feature keeps Test::Trap's exported `trap` working for code that
does not enable it.

E2. **Code versus class names after `is`.**
Options: (a) casing rule as in 6.5; (b) quoted strings for codes,
`is 'ERROR_X'`; (c) a separate keyword, `trap ($d code ERROR_X)`.
*Recommendation:* (a). Codes are all caps by catalog rule, package names
almost never are, and the compile-time catalog check turns a typo into
an error. Report a name that is both a registered code and a loaded
package as ambiguous.

E3. **Where `trap` may appear.**
Options: (a) direct statements of `catch` only; (b) anywhere lexically
inside the catch body except nested subs and nested `try`.
*Recommendation:* (a) first. It is what `on` does in `dispatch`, and (b)
can be added without breaking anything.

E4. **Guards and alternation.**
Options: in the first version, later, or never.
*Recommendation:* later, as one branch after `trap` lands, reusing the
dispatch guard syntax.

E5. **Partial handling.**
Options: (a) none, `split` only; (b) a `trap*`-style clause now.
*Recommendation:* (a) until aggregates are common in practice.

E6. **Rethrow and shared exceptions.**
Options: (a) per-awaiter derived copies; (b) a propagation trace outside
contents, like Zig's error return traces; (c) leave as is and document.
*Recommendation:* (a), plus making the rethrow note an annotation.

E7. **Mutating or deriving notes.**
Options: `add_note` mutates (Python), or returns a new exception.
*Recommendation:* mutate, matching `append` and Python, with `derive` for
shared exceptions.

E8. **Role vocabulary.**
The table in 5.4, and in particular `Transient` instead of `Retryable`.
*Recommendation:* start with `Timeout`, `Cancelled` and `Internal`, which
have unambiguous seed codes, and add the rest with producer review.

E9. **Parameter-dependent roles** such as errno-derived `Transient`.
*Recommendation:* later; per-code roles first.

E10. **May user code construct core codes?**
*Recommendation:* yes, with parameter validation, as Python allows
raising built-in exceptions.

E11. **Recording the exception a handler was handling.**
Options: (a) annotation as in 7.7; (b) nothing; (c) a candidate cause.
*Recommendation:* (a).

E12. **Following causes inside user exception objects.**
*Recommendation:* not now; a declared role later if asked for.

E13. **Candidate order.**
Options: (a) payloads first, contexts before contents, roots in
encounter order (5.2); (b) innermost first everywhere.
*Recommendation:* (a). It is Go's order, except that wrappers yield to
their payload because they carry no meaning of their own.

E14. **What happens to D14.**
*Recommendation:* revert `f4ea1c2d88` with its docs and perldelta entry,
and point D14 in the conceptual-integrity plan here.

E15. **Transparent and opaque causes.**
Options: (a) `context` is transparent and `throw(..., cause => $e)`
records an opaque annotation; (b) every cause is a candidate, as in Go
with `%w` everywhere; (c) no cause is a candidate, as in Python and Java.
*Recommendation:* (a). Core contexts such as `require` and `BEGIN` must be
transparent or `trap` is useless for them, and library authors need a
way to cut the chain.

## 10. Plan of attack

Each item is one branch from `xperl/main`. Every branch starts with a
commit that adds its tests as TODO, and the fix commit removes the TODO
markers. Items in the same phase are independent unless noted.

### Phase 0: bugs and cleanup

| Branch | Item | Notes |
| --- | --- | --- |
| `xperl/revert-diagnostic-predicate` | E14 | reverts D14 |
| `xperl/fork-result-io-code` | `_from_code` rejects `ERROR_FORK_SUB_RESULT_IO` | one-line allow-list fix now; 7.1 removes the list later |
| `xperl/except-doc-fixes` | 3.10 items 1, 2, 5, 6 | docs only |

### Phase 1: data model

| Branch | Item | Depends on |
| --- | --- | --- |
| `xperl/diag-relations` | catalog `relation` and `payload`, generated table, `get_diagnostic_data` | none |
| `xperl/exception-conditions` | `conditions`, `find_condition`, `has_condition`, `payload`, `params_by_name` | relations |
| `xperl/require-keeps-cause` | 5.5 item 1, legacy text unchanged | relations |
| `xperl/diag-annotations` | 5.5 items 2 and 3, one producer family per commit | relations |
| `xperl/named-parameter-peers` | 5.5 item 4 | none |
| `xperl/diag-roles` | role packages, catalog `roles`, `does` on diagnostics, seed `Timeout`, `Cancelled`, `Internal` | none |

### Phase 2: syntax

| Branch | Item | Depends on |
| --- | --- | --- |
| `xperl/trap` | `trap` with `is`, `isa`, `does`, default trap, compile-time checks, rethrow rule, reachability warning, perlsyn and perlexcept docs | conditions, roles |

TODO tests to write first: each operator against a core code, a class, a
thrown object and a fatalized warning; a trap outside a catch; an unknown
code; unmatched rethrow keeps identity, `$@` and stack; `finally`
ordering; the catch value; one-variable `catch`; a shadowed trap warning.

### Phase 3: API

| Branch | Item | Depends on |
| --- | --- | --- |
| `xperl/diag-construct` | 7.1, removing `_from_code` and `_multisub_no_match` from callers | none |
| `xperl/exception-derive` | 7.2, 7.3, 7.4 | conditions |
| `xperl/async-shared-failures` | 8.3: per-awaiter copies, suppressed annotations, role-based shutdown | derive, roles |
| `xperl/exception-split` | 7.5 | derive |
| `xperl/handling-context` | 7.7 | derive |

### Phase 4: later

Guards and alternation (E4), parameter-dependent roles (E9), user cause
protocol (E12), partial handling (E5), and column ranges in locations
(section 4.1, PEP 657).
