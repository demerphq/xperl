# Exception model: structure, `trap`, and API extensions

A design proposal for XPerl's exception and diagnostic model. It replaces
D14 in [conceptual-integrity-plan.md](conceptual-integrity-plan.md), the
`Diagnostic('CODE')` dispatch predicate that landed in `f4ea1c2d88`.
Nothing here is implemented. Code, pod and catalog claims refer to
`xperl/main` at `9e398b8e72`; experiments ran on a build of `a7eca9b923`,
which has the same exception code. Diagrams are Graphviz sources in
[exception-model/](exception-model/) with rendered SVGs beside them.
An independent review has been folded in. Section 11 lists what it
changed and what it leaves for a decision.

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
   block. `OP` is `is` (a diagnostic code), `isa` (class or subclass) or
   `does` (role). The first trap that matches handles the exception. If
   the catch has traps and none matches, the original exception is
   rethrown unchanged when control falls off the end. E21 weighs making
   that rethrow explicit instead. Implied `TRY` and `CATCH` labels let
   `last CATCH` finish a catch early (E22).
2. Declare in the catalog what each container means: `condition`,
   `wrapper`, `context` or `annotation`. The audit found that today most
   context and hints are recorded as fatal sibling errors, so a class
   test cannot tell "BEGIN failed" or "rethrown here" from a real failure.
3. Add `$exception->conditions`, the ordered list of things a handler can
   select on. Thrown objects and wrapped payloads come first, annotations
   never appear, and a diagnostic's contents are searched only when its
   code declares that. `trap`, a new `find_condition`/`has_condition`
   pair and a later `split` all use it. `diagnostics` stays the raw walk.
4. Add diagnostic roles (`XPerl::Diagnostic::Role::Timeout`, `Transient`,
   `Cancelled`, `NotFound`, ...) declared on diagnostic classes in the
   registry, so `does` can answer cross-cutting questions that the
   subject-based class tree cannot. `does` does not work on diagnostics
   today.
5. Fix the producers that lose or misfile information: `require` and
   `BEGIN` flatten their cause to text, load and rethrow hints are FATAL
   errors, and a rethrow mutates an exception that other holders share.
6. Make construction public (`XPerl::Diagnostic->new` and
   `XPerl::Exception->throw`), add exception-level `derive`, `add_note`,
   anyhow-style `context` and a neutral `rethrow`, and drop the
   `_from_code` allow-list, which already broke `XPerl::Fork`.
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
11. [Review notes](#11-review-notes)
12. [The class hierarchy: two independent redesigns](#12-the-class-hierarchy-two-independent-redesigns)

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
  `ERROR_PROPAGATION_RETHROW_CONTEXT` root to the caught object and runs
  `$SIG{__DIE__}` again. For a task failure that object is shared by
  every awaiter, so one awaiter's rethrow shows up in another awaiter's
  exception (section 3.8).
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
| `die $diagnostic` | `ERROR_USER_REFERENCE` with the diagnostic as its `object`; `$@` is the diagnostic | a diagnostic treated as a foreign object |
| `BEGIN { die "text" }` in a string eval | roots `ERROR_USER_TEXT`, `ERROR_PHASE_BEGIN_FAILED`, both FATAL | context as a following sibling |
| `BEGIN { die $obj }` in a string eval | the same two roots; the object is rendered into `ERROR_USER_TEXT` | context as a following sibling, thrown object lost |
| `require Missing::Module` | roots `ERROR_LOAD_NOT_FOUND_IN_INC`, then two `Error::Load::Context` hints, both FATAL | annotations as fatal siblings |
| `die $exception` | same object, plus an appended `ERROR_PROPAGATION_RETHROW_CONTEXT` root | annotation as a fatal sibling, by mutation |
| `die $e` in `catch ($e)` after `die $obj` | a new exception with a new `ERROR_USER_REFERENCE` | the original stack is lost |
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
task's stored exception: the same object for every awaiter. Awaiting a
task that has already failed appends nothing and runs no hook. A rethrow
with `die $exception` calls `PROPAGATE`, which appends a rethrow-context
root to that object, and then runs `$SIG{__DIE__}` again. `pp_die` throws
whatever `PROPAGATE` returns, as the Perl 5 protocol allows. Today that
is always the same object.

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
failure it had never rethrown. A third awaiter that arrives later sees
the note too. `XPerl::Async::IO` already works around this for its own
per-operation context with `_with_context`; nothing protects ordinary
rethrows.

There is also no way to rethrow without a trace of having done so. Every
`die $exception` adds a root and runs `$SIG{__DIE__}` again. A
one-variable `catch ($e)` that holds a thrown object cannot rethrow the
exception at all: `die $e` builds a new exception around the object, and
the stack captured at the original throw is gone.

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
| [PEP 3134](https://peps.python.org/pep-3134/) `__cause__` | explicit chaining with `raise X from Y` | none; `derive` only replaces contents | `context` (7.4); the wrapping code's relation decides whether traps see the cause (E15) |
| PEP 3134 `__context__` | implicit: the exception being handled when a new one is raised | lost (3.9) | kept as an annotation, not shown in legacy output (7.7) |
| [PEP 409](https://peps.python.org/pep-0409/) / [PEP 415](https://peps.python.org/pep-0415/) | `from None` to suppress noisy context; then a separate `__suppress_context__` because `__cause__` must not double as a display flag | n/a | keep "is it kept" and "is it shown" apart: relation decides matching, render style decides display |
| [PEP 3151](https://peps.python.org/pep-3151/) | merged OS errors into `OSError`, subclass chosen from `errno` at construction; maps only a useful subset | codes give the precision PEP 3151 approximated with classes; classes stay broad | match by code with `is`; cross-cutting roles instead of more classes; errno-derived roles later (E9) |
| [PEP 654](https://peps.python.org/pep-0654/) `ExceptionGroup` | groups are trees; `split`, `subgroup`, `derive` | an exception is always a group; `derive` on diagnostics | `split` and exception `derive` (7.2, 7.5) |
| PEP 654 `except*` | per-clause subgroup handling, remainder re-raised, special control-flow rules | none | not copied now; `split` first (6.9, E5) |
| PEP 654 matching | matches group leaves only, never `__cause__` or `__context__` | `has_diagnostic` walks everything | `conditions`: searches wrappers and contexts (Go-like), never annotations |
| [PEP 678](https://peps.python.org/pep-0678/) notes | `add_note` adds text without changing the type a handler sees | Note diagnostics, catalogued only | `add_note` for free text (7.3) |
| [PEP 657](https://peps.python.org/pep-0657/) / [PEP 626](https://peps.python.org/pep-0626/) | column ranges per instruction (about 22% larger `.pyc`, opt-out), exact line events | file and line; parser keeps nearby text | column ranges later, with a measured cost and an opt-out (phase 4) |
| [PEP 785](https://peps.python.org/pep-0785/) (draft) | real code keeps writing leaf-flattening helpers that lose tracebacks; re-raising a leaf overwrites its context | n/a | `conditions` is that helper, built in, and it does not mutate |
| bare `raise` | re-raises the exception being handled with its traceback intact | `die $exception` appends a root and reruns `__DIE__` | `$exception->rethrow`, and the implicit rethrow of an unmatched catch (7.8) |
| asyncio `CancelledError` | "Changed in version 3.8: `CancelledError` is now a subclass of `BaseException` rather than `Exception`", because broad handlers swallowed cancellation ([asyncio](https://docs.python.org/3/library/asyncio-exceptions.html)) | cancellation is an ordinary `Error` class | decide its place before broad traps become idiom (E17) |
| Trio / asyncio `TaskGroup` | Trio's "one exception or a group" mode "would work well in testing, and then crash under heavier load"; strict groups became the default ([Trio](https://trio.readthedocs.io/en/stable/reference-core.html)) | always a group | keep it that way; groups report the first failure with suppressed annotations (8.3) |

Where XPerl deliberately differs from Python:

- **Matching sees through wrappers and contexts.** Python's `except` tests
  only the outermost type. Go and anyhow test the whole chain. For XPerl
  the outermost diagnostic is often a carrier or a core context that the
  program never chose (`require`, `BEGIN`, fatalized warnings), so
  outermost-only matching would be useless. The risk Python avoids, that
  a handler for one layer's error fires on a different error that was
  merely caused by it, is handled by making transparency a declared
  relation. Core contexts are declared transparent. Everything else is
  closed unless its catalog entry says otherwise (E15).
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
| Python | `__cause__`, `__context__` | `ExceptionGroup` | `except`, `except*` | yes | by hand (`errno`) | mixin bases only; `except` ignores ABC registration | none in syntax | `add_note` | traceback, columns | - | errno; none |
| Go | `Unwrap`, `%w` opt-in | `Join` | none | `As` | `Is` with sentinels | interfaces | code | wrap text | - | - | sentinels |
| Rust | `source`, anyhow `context` | - | `match` | downcast | enum variants | traits | match guards | context | opt-in backtrace | - | `E0xxx` + `--explain`; Fluent unused |
| Java | one cause | suppressed | `catch (A \| B e)` | yes | - | interfaces | - | - | eager | - | - |
| JavaScript | `cause` | `AggregateError`, `SuppressedError` | none | in body | - | - | in body | - | `stack` | - | - |
| C# | `InnerException` | `AggregateException` | `catch (T e) when` | yes | - | interfaces | pre-unwind `when` | `Data` | `throw;` keeps it | - | `HResult` |
| Ruby | automatic `cause` | - | `rescue A, B` | `===` | custom `===` | modules | custom `===` | - | backtrace | - (`retry` reruns the block) | - |
| Kotlin | JVM cause | first failure wins, others suppressed | `catch (e: T)` | yes | - | interfaces | - | - | JVM; coroutines copy per receiver | - | - |
| Raku | - | - | `CATCH { when }` | smartmatch | smartmatch | roles | smartmatch | - | backtrace | `.resume` | `X::` |
| Swift | - | - | `catch P where` | `as T` | enum cases | protocols | `where` | - | none | - | - |
| Common Lisp | manual | - | `handler-case`, `handler-bind` | yes | - | mixins | handler declines | - | debugger | restarts | - |
| Erlang/Elixir | - | exit reasons | `catch C:R:S` | structs | patterns | protocols | guards | `error_info` | stack | supervisors | atoms; lazy format |
| Zig | - | merged sets | `catch \|e\| switch` | - | global ints | - | switch | - | return traces | - | global ints |
| ZIO | `Then` | `Both` | combinators | typed `E` | - | - | partial functions | - | fiber traces | schedules | - |
| Haskell | `WhileHandling` | - | `catches` | `fromException` | - | wrappers | handler | `ExceptionContext` | selectable | - | - |
| Perl `try` | - | - | `catch ($e)` | in body | in body | `DOES` in body | in body | - | none (Carp by hand) | - | perldiag text |
| Syntax::Keyword::Try | - | - | `catch ($e isa C)`, `=~` | `isa` | - | - | regex | - | - | - | - |
| **XPerl today** | rethrow appends a root; require flattens | exception is always a group | `catch ($v, $e)` | in body | `has_diagnostic` (raw walk) | none (`does` fails on diagnostics) | in body | Note diagnostics | stack at first delivery, `extend_stack` | - | 1753 codes, 21 language packs |
| **XPerl proposed** | `context`, transparent or opaque by the code's relation; handling note | `split`, suppressed annotations | `trap ($d is\|isa\|does X)` in `catch` | `isa` | `is CODE` | `does Role`, roles on diagnostic classes | later, post-unwind | `add_note` | unchanged; `rethrow` keeps it; copy on `die $e` | - | relations and roles in the catalog |

Two columns the table lacks matter to this design: how a handler
declines an exception without changing it, and whether a broad handler
swallows cancellation. Cells marked (u) are from memory and were not
checked against a source during the review.

| Language | Neutral rethrow | Does a broad handler catch cancellation? |
| --- | --- | --- |
| Python | bare `raise` | no since 3.8: `CancelledError` moved under `BaseException` ([asyncio](https://docs.python.org/3/library/asyncio-exceptions.html)) |
| C# | `throw;` (`throw e;` resets the trace) | yes: `OperationCanceledException` is an `Exception` (u) |
| Kotlin | `throw e` (trace is fixed at construction) | yes: `CancellationException` is caught by `catch (e: Exception)` (u) |
| Go | return the same `err` | cancellation is the sentinel `context.Canceled`, tested with `errors.Is` |
| Raku | `.rethrow`, which "preserves the original backtrace" ([Exception](https://docs.raku.org/type/Exception)) | n/a |
| Ruby | bare `raise` re-raises `$!` (u) | n/a |
| XPerl today | none: `die $exception` appends a root | yes: `Error::Async::Cancelled` is under `Error` |
| XPerl proposed | `$exception->rethrow`; implicit at the end of an unmatched catch | open, E17 |

### 4.3 What we take, and what we leave

Taken:

- **First-match clauses inside the handler, unmatched rethrow.** Raku
  `CATCH`/`when` ([Raku](https://docs.raku.org/language/exceptions)) for
  the shape; Python `except*` and C# `throw;` for "rethrow unchanged, with
  the original trace".
- **A spelling for the neutral rethrow.** Python's bare `raise`, C#'s
  `throw;` and Raku's `.rethrow`. The first draft took the behaviour and
  left out the spelling; 7.8 adds it.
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
  Hence a closed default: a diagnostic's contents are candidates only
  when its code is declared a `wrapper` or a `context` (5.2, E15).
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
  `Cancelled` and `Internal` roles make that easy to say. A role does
  not stop a broad class test from matching, which is the lesson of
  Python 3.8; see E17.
- **Derived copies keep metadata.** Python's `split` copies traceback,
  cause, context and notes so `derive` overrides need not.
- **Matching never uses text.** Erlang's EEP 54 and RFC 9457's "detail is
  not for parsing". `trap` has no regex form, unlike
  Syntax::Keyword::Try's `catch ($e =~ /re/)`.

Left out, with reasons:

- **Resumption** (Common Lisp restarts, Raku `.resume`, OCaml effects).
  It needs handlers that run before unwinding, and `catch` runs after.
  XPerl does have pre-unwind handlers: `__WARN__`, `__DIE__` and
  `__EXCEPT__`. A warning is already a resumable condition in the Lisp
  sense, since execution continues when its handler returns. Restarts
  for errors would be built there, not in `trap`, and would have to
  decide what `local`, `defer` and `finally` mean while a handler runs.
  It is a separate feature if ever wanted.
- **Pre-unwind filters** (C# `when`). They run before inner `finally`
  blocks, which caused real security bugs in .NET, and an exception in a
  filter counts as false, which hides bugs. When `trap` gets guards they
  run after unwinding and an exception in a guard propagates.
- **`except*` as separate syntax**, for now (6.9).
- **A copy of the exception for each awaiter** (Kotlin's coroutine stack
  trace recovery, which "creates a copy of the exception with additional
  stack frames" and needs an opt-out interface and a switch to turn it
  off, [Kotlin](https://kotlinlang.org/docs/coroutines-debugging.html)).
  Copies change identity for every receiver. XPerl needs a copy only
  when something is about to modify a shared exception (E6).
- **Exact-class matching.** No surveyed language offers it in a catch
  clause, because it fails for every subclass.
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
| `condition` (default) | A failure or warning in its own right | most codes | yes, if fatal or under a wrapper. Its contents are not searched |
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

The class registry already carries one structural property, `leaf_only`,
and the relation could live there instead. Per code is safer while 104
classes hold one code and others hold dozens.

The default is closed on purpose. A code that says nothing is a
`condition`, and nothing beneath a condition is a candidate. Exposing
contents to handlers is a promise about a code's behaviour, so it is
made in the catalog, by declaring `wrapper` or `context`. If a
declaration is missing, a trap fails to match and the exception is
rethrown, which is noticed. The opposite default would let a handler
fire on a diagnostic that some producer nested only for display.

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
cannot be anything but an annotation. Module catalogs accept `relation`
too. Their parameters cannot hold references, so a module code can be a
`wrapper` by contents but not by parameter.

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
    condition        -> emit node if it is fatal or under_wrapper
                        (its contents are not visited)
for each root of the exception: visit(root, false)
deduplicate by identity, keeping the first occurrence
```

"Fatal" and "annotation" are tested on the instance, not only on the
code. A producer can lower a diagnostic's severity when it emits it, and
an instance with NOTE severity is an annotation whatever its code's
relation is.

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

Two consequences should be stated plainly.

The list is mixed. Most candidates are diagnostics, but a thrown
reference is whatever the program threw, including an unblessed hash.
Code that walks `conditions` by hand must check what it has. `trap` and
`find_condition` do that check themselves.

The order of a context and its cause depends on the producer storing the
cause inside the context. While a producer still records them as
siblings, encounter order puts the cause first, and a broad clause such
as `isa XPerl::Diagnostic::Error` binds the cause. After the producer is
converted (5.5) it binds the context. So the context producers must be
converted before `trap` ships. Otherwise the first release of `trap`
would bind one object and the next release another.

`diagnostics`, `find_diagnostic` and `has_diagnostic` keep their current
meaning: the raw walk over every diagnostic. Tools that render, serialize
or redact need that walk. Handlers need `conditions`.

### 5.3 `find_condition` and `has_condition`

The D14 commit noted that one string argument cannot be both a code and
a class. Named selectors solve that without guessing:

```perl
my $d = $exception->find_condition(is   => 'ERROR_ASYNC_TASK_TIMEOUT');
my $d = $exception->find_condition(is   => 'Example::EMPTY');
my $d = $exception->find_condition(isa  => 'XPerl::Diagnostic::Error::IO');
my $d = $exception->find_condition(does => 'XPerl::Diagnostic::Role::Timeout');
my $d = $exception->find_condition(
    is     => 'ERROR_CALL_BINDING_NAMED_PARAMETER_UNKNOWN_NAME',
    params => { parameter => 'colour' },
);
say 'gone' if $exception->has_condition(does => 'XPerl::Diagnostic::Role::NotFound');
```

`is` takes a diagnostic code, core or module, as in `trap`. `isa` takes a
class and `does` a role. `params` keeps the existing exact-value
parameter test. The methods search `conditions` and return the first
match. They live on `XPerl::Exception`; on a diagnostic they search that
diagnostic's own subtree with the same rules. `find_diagnostic` and
`has_diagnostic` are unchanged.

`has_condition` is not redundant. `find_condition` can return a thrown
object, and an object may overload `bool` to false, as `XPerl::Exception`
itself overloads `bool`.

### 5.4 Diagnostic roles

Roles give the catalog a second classification axis that `does` can
answer. The proposal:

- Role packages are real `role` declarations under
  `XPerl::Diagnostic::Role::`, with no methods. They exist so that `does`
  has a role stash to test against and so users can name them.
- A diagnostic class declares its roles in `diagnostic_classes`:
  `roles => ['Timeout']`. Subclasses inherit them.
- Module catalogs (`XPerl::Diagnostic::Catalog->define`) accept `roles`
  per condition. Each module condition names its own class, so this is
  the same rule. The roles are core roles or the module's own `role`
  declarations.
- `sv_does_role_sv` learns one more case: if the object's class is a
  registered diagnostic class, consult the generated role set of that
  class and its ancestors. `XPerl::Diagnostic` gets a `DOES` method that
  gives the same answer, so `does`, `builtin::does`, class shapes in
  `dispatch` and `->DOES` all agree.

The first draft of this proposal attached roles to codes, so that two
diagnostics of one class could differ in `does`. The review changed that
(E8). Everywhere else in Perl, `isa`, `can`, `DOES` and `does` depend
only on an object's class, and a `does` that depends on a field of the
instance would be the one exception. It is also not needed. The three
seed codes already sit in classes of their own:
`Error::Async::Cancelled`, `Error::Async::Timeout` and
`Error::IO::Async::Timeout`. Where two codes of one class need different
roles, the class is too broad for handlers in any case (3.1), and
splitting it helps `isa` as well as `does`.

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
The equivalent here is a catalog rule that chooses a subclass of the
code's class at capture time from a parameter value. The roles follow
from the class, so `does` stays a property of the class. It is useful but
not needed for the first branch; see E9.

The role names are long. `trap ($d does XPerl::Diagnostic::Role::Timeout)`
spends 34 characters on a namespace in what should be the most common
handler line. E20 lists the options.

### 5.5 Producer fixes the model needs

1. **`require` keeps its cause.** `ERROR_LOAD_REQUIRE_COMPILATION_FAILED`
   becomes a `context` that contains the inner exception's roots instead
   of rendering them into `error`. Legacy rendering must produce the same
   text, which it can do by rendering its contents where `%{error}` was.
   The `error` parameter then goes away or duplicates the contents.
   Either is visible to code that reads `params`, so the branch must
   choose and document it.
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
   rather than nesting the second error inside the first. With the closed
   default the nested peer is not a candidate until this is done.
5. **`BEGIN` keeps a thrown object.** `BEGIN { die $obj }` renders the
   object into `ERROR_USER_TEXT`. Once `ERROR_PHASE_BEGIN_FAILED` is a
   context it should contain the `ERROR_USER_REFERENCE` carrier, so that
   `trap ($e isa My::Error)` works through a failed `use`.

These changes interact with the compatibility projection, which looks
only at top-level roots. For the producers above `$@` does not change:
none of them has a top-level thrown reference today, because `BEGIN`
flattens it. Item 5 keeps that true, since the carrier sits under the
context and `$@` stays the exception, which stringifies as before. The
projection rule itself should stay top-level only. A thrown object
inside a context was wrapped by someone, and `$@` should show the
wrapping.

Each of these changes what `diagnostics` returns and so needs its own
branch, with tests that pin the current legacy text and the current
value of `$@`.

## 6. `trap`: syntax and semantics

### 6.1 Syntax

```perl
use feature 'trap';    # also in the xperl bundle

try { fetch($url) }
catch ($e) {
    log_failure($e);
    trap ($d does XPerl::Diagnostic::Role::Transient) { retry_later($d) }
    trap ($d is ERROR_NUMERIC_DOMAIN_DIVISION_BY_ZERO) { 0 }
    trap ($d isa XPerl::Diagnostic::Error::Numeric) { undef }
    trap ($d isa My::App::Error) { report($d) }
}
# no trap matched: the original exception is rethrown unchanged
```

```text
trap ( $NAME OP TARGET ) BLOCK
trap BLOCK                       # default: matches anything
OP     := is | isa | does
TARGET := bareword: a code after is, a class after isa, a role after does
```

`$NAME` declares a new lexical scoped to the block, like a `foreach`
variable. `is` is recognised only in this position, so Test::More's `is`
and other functions of that name are unaffected. `isa` and `does` are
the existing infix operators, applied to each candidate.

The head `($NAME OP TARGET)` is specified on its own so that it can be
reused. If Perl 5 adopts typed catch clauses in the style of
Syntax::Keyword::Try, `catch ($d OP TARGET) BLOCK` can be defined as a
catch that holds that one trap (E16).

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
| `isa Class` | `$d isa Class` | `$obj isa Class` |
| `does Role` | its class declares the role (5.4) | `$obj does Role` (ordinary class roles) |

There is no exact-class test. The first draft let `is` take a class name
as well and mean `ref($d) eq 'Class'`. That test fails for every
subclass, no surveyed language has it in a catch clause, and it forced a
rule to tell codes from classes by their spelling (E2).

Within one trap, any candidate can match. Across traps, the first trap in
source order that finds a match wins, as with `if`/`elsif`. This is
Raku's `when` sequence and Python's `except` sequence, not a best-match
search.

Matching inside contexts and wrappers is deliberate. It is Go's
`errors.Is` and `errors.As` model: a handler for "division by zero" should
not need to know whether the division happened inside a `require`, a
`BEGIN` block or a fatalized warning. The cost is that a trap that matches
one condition of a batch handles the whole exception. Section 6.9 explains
why that is acceptable for a first version.

### 6.5 Name resolution and compile-time checks

The operator decides what kind of name `TARGET` is, so nothing depends on
how the name is spelled:

1. After `is`, a name without `::` is a core code. It must exist in the
   catalog, or compilation fails with an unknown-code error. The trap
   stores the code's number and compares integers at run time.
2. After `is`, a name with `::` is a module catalog code such as
   `Example::EMPTY`. A catalog registers when its `define` call runs.
   For a caller that is before the caller's code compiles, because the
   module was loaded by `use`, and an unknown code is then a compile
   error. Inside the defining module's own file `define` has not run yet
   when the traps below it compile, unless it sits in a `BEGIN` block.
   So a module code that is unknown at compile time is resolved the
   first time the trap runs, and is an error then if still unknown.
3. After `isa`, the name is a package, resolved at run time like any
   `isa`. A name under `XPerl::Diagnostic::` that is not in the class
   registry is a compile error, since the registry is complete at build
   time.
4. After `does`, the name is a role. Targets under
   `XPerl::Diagnostic::Role::` must be known roles.

`is` with a code from an `annotation` is a compile error, because it can
never match. `is` with a warning code is allowed, since fatalized warnings
are candidates; it draws no warning. `isa XPerl::Exception` and
`isa XPerl::DiagGroup` are compile errors: exceptions are never
candidates, and Python found the equivalent `except* ExceptionGroup`
ambiguous enough to make it an error.

Reachability uses the same default-on `syntax` warning that D5 added for
multisub clauses and `dispatch`: a trap is reported when an earlier trap
always wins. The cases the compiler can see are a default `trap BLOCK`
before others, `isa X` before `isa X::Y`, `isa` on a diagnostic class
before `is` on a code of that class or a subclass, and a repeated target.

### 6.6 End of the catch, and the rethrow rule

![How a catch body with traps runs](exception-model/trap-flow.svg)

- A matched trap runs its block, and the catch ends. The catch's value is
  the block's value, so `my $r = do { try {...} catch ($e) { trap ...
  { 0 } } }` works as `try`/`catch` values already do. `return`, `next`,
  `last` and `die` inside the block behave as they do in a catch.
- An unmatched trap does nothing, and execution continues with the next
  statement.
- Leaving by a control transfer counts as handling the exception, but
  each transfer keeps its ordinary meaning. `return` leaves the
  enclosing sub, and `next` and `last` act on the enclosing loop,
  exactly as they do in a catch today (perlsyn documents this). The
  exception is dropped because the whole construct has been left, as
  with `return` inside Python's `except`. A `die` replaces the exception
  as it does today. None of these means "finish the catch and carry on
  after the `try`". That needs a default `trap BLOCK` after the traps, or
  `last CATCH` (below).
- If control falls off the end of a catch body that contains at least one
  conditional trap, and none matched, the original exception is
  rethrown. A catch with no traps keeps today's meaning. A catch whose
  only traps are defaults never rethrows.
- `finally` runs in every case, after the catch and before a rethrow
  leaves the construct.

The rethrow is not `die $e`. It is `$exception->rethrow` (7.8): the same
object with no added diagnostic, the same compatibility value in the next
`$@`, and the captured stack unchanged. `__EXCEPT__` and `$SIG{__DIE__}`
do not run again (E18). Nothing handled it, so nothing should appear to
have touched it. This is C#'s `throw;` as opposed to `throw e;`, and the
unmatched remainder in Python's `except*`. Statements outside traps run
before the rethrow, which is how `log_failure` in the example sees every
failure, matched or not.

The rule has one effect that is not local. Adding the first trap to a
catch that used to swallow everything makes it rethrow what the trap
does not match. That is the intent, and the documentation must say it
next to the first example.

Whether the rethrow on falling off the end should be implicit at all is
E21. The alternative there makes the rethrow explicit and adds a
warning for a catch that forgets it.

#### Implied `TRY` and `CATCH` labels

Today nothing can leave a `catch` early except by leaving something
larger. A label in front of `try` parses, but the `try` cannot be a
target: `L: try {...} catch ($e) { last L }` dies with
`Label not found for "last L"`. The working idiom wraps the construct
in a labelled bare block:

```perl
CATCH: {
    try { ... }
    catch ($e) { last CATCH if transient($e); ... }
}
```

Proposal (E22): under the feature that enables `trap` (E1), every `try`
block carries an implied label `TRY`, and every `catch` block carries an
implied label `CATCH`.

- `last CATCH` ends the innermost catch body as handled. It skips any
  rethrow, `finally` runs, and execution continues after the construct.
  The catch's value is empty, as it is for `last` out of a bare block.
- `last TRY` ends the try block early with no exception. The catch does
  not run, and `finally` does.
- They are labels and nothing else. Plain `last`, `next` and `redo` skip
  these blocks and still reach the enclosing loop, so
  `for (...) { try {...} catch ($e) { last } }` keeps its meaning.
- `next CATCH`, `next TRY`, `redo CATCH` and `redo TRY` are errors. A
  catch is not a loop, and bare-block rules would make `redo CATCH`
  rerun the handler.
- The innermost construct wins. A `last CATCH` in a sub called from a
  catch body leaves that catch with the usual "Exiting subroutine via
  last" warning, which is how labels behave today.
- Inside the construct, an enclosing loop that a program has labelled
  `CATCH` or `TRY` is shadowed. The feature gate keeps existing programs
  unchanged.

```perl
for my $host (@hosts) {
    try { connect_to($host) }
    catch ($e) {
        trap ($d is ERROR_ASYNC_TASK_TIMEOUT) { retry($host) }
        last CATCH if transient($e);   # handled, carry on after the try
        last;                          # still leaves the for loop
    }
}
```

The labels belong to the blocks' own contexts, not to wrapper loops.

- **`TRY`.** The `try` body already runs in the context
  `pp_entertrycatch` pushes, a `CXt_EVAL` marked `CXp_TRY`.
  `S_dopoptolabel` in `pp_ctl.c` skips that context today. It would
  instead match it for the label `TRY`, and `pp_last` would leave it the
  way `pp_leavetrycatch` does on normal completion. Nothing is added to
  the path where nothing is thrown.
- **`CATCH`.** The catch body has no context of its own: `pp_catch` sets
  the variables and runs the body inside the block that encloses the
  `try`. It needs a small context, pushed by `pp_catch` and popped where
  the body ends, which label lookup can find. Only a caught exception
  pays for it.
- **Plain `last`.** `S_dopoptoloop` already steps over the `try`
  context, and it would step over the new catch context the same way, so
  plain `last` and `next` keep reaching the enclosing loop with no new
  flag. `CXt_DISPATCH` with `blk_dispatch.loop_transparent` is the
  nearest precedent for a context that loop control treats specially.
- **`next` and `redo`.** `pp_next` and `pp_redo` must refuse both
  contexts when a label resolves to one of them.

Three things need tests before the design is final:
- the value of a `try`/`catch` used as the last statement of a sub or a
  `do` block, after `last TRY` or `last CATCH` and without them;
- `finally` runs on both;
- `return` from a catch body still leaves the sub through the new
  context.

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
  filter, which hides bugs. The commonest guard is a parameter test, and
  a dispatch-style shape may read better for that than an `if`:
  `trap ($d is ERROR_X { parameter => 'colour' })`.
- **A head without a variable.** `trap (is ERROR_ASYNC_TASK_CANCELLED)
  { return }` for the handler that does not look at the diagnostic.
  Cheap, and it can come with alternation.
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
  smartmatch (Perl deprecated smartmatch after years of surprises and
  5.42 keeps it only behind a feature), and it cannot resume.
- **Syntax::Keyword::Try typed catch.** `catch ($e isa Class)` and
  `catch ($e =~ /re/)` as separate catch blocks. This is the shape most
  programmers know, from Java, Python and C#, and it has real
  advantages: an unmatched exception never enters a handler, so it needs
  no rethrow rule, no hidden subject and no placement rule. `trap` is
  still the better primary form here. One `catch` with one entry point
  lets common code (logging, cleanup) run before the selection, a
  mixture of selective and unconditional handling stays in one block,
  and existing `catch ($e)` blocks grow traps without being rewritten.
  The two forms are compatible if they share a head (E16).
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
- `XPerl::Diagnostic::Catalog` already has `diagnostic`, `exception` and
  `emit` for module codes. They become thin wrappers over `new` and
  `throw`, so there is one construction path.
- `die` is Perl's verb for throwing, so people will write
  `die XPerl::Diagnostic->new(...)`. Today `die $diagnostic` treats the
  diagnostic as a foreign object: the exception holds an
  `ERROR_USER_REFERENCE` carrier and `$@` is the diagnostic. It should
  build an exception whose root is the diagnostic. `throw` is then a
  convenience that also records the caller's location (E19).

The C side needs the same thing for XS: a documented function that builds
and throws a catalog diagnostic with named parameters. That item is
already in `perl-core-structured-errors.md`.

### 7.2 Exception-level `derive`

`$exception->derive(\@roots)` returns a new exception with the given
roots, the same stack and origin, fresh delivery state and `thrown`
cleared. It is the primitive under `split`, `context` and the copy made
by a rethrow (8.3), and it replaces `_with_context`.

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
of the given code, containing the original roots. Unlike `add_note`,
this does not mutate the original.

Whether an outer `trap` can still select the original failure is decided
by the relation of the code, not by the call. If the code is declared
`context`, `conditions` sees through it. If it is a plain `condition`,
its contents are closed: the cause is rendered in annotated output and
JSON, so nothing is lost for debugging, but it is not a candidate and
callers cannot come to depend on it.

That is the opt-in the survey asks for. Go made `%w` wrapping opt-in so
that wrapped error types do not become part of a package's API by
accident, and Haskell's `WhileHandling` proposal stalled partly over
leaking internal data through chains. Here the author makes the choice
once, in the catalog entry, where the rest of the code's contract is
written.

The first draft had a second spelling for the opaque case,
`XPerl::Exception->throw(CODE, cause => $e)`. The review removed it. It
put a reserved word into the namespace of catalog parameter names, and it
needed an annotation that holds an exception, which Note diagnostics
cannot do through contents because they are leaves (E15).

### 7.5 `split`

```perl
my ($timeouts, $rest) = $e->split(does => 'XPerl::Diagnostic::Role::Timeout');
```

Semantics follow PEP 654's `split`, adapted to relations:

- The selector uses the `find_condition` arguments, or a code reference
  called with each candidate.
- A selected condition keeps its annotations. A selected payload keeps
  its wrapper. A context is kept in a result if any of its contents are,
  and is re-derived with only those contents, as `ExceptionGroup.derive`
  does.
- The selector is tried on a context before its contents. If the context
  itself matches, the whole subtree goes to the matching side, as in PEP
  654, where "a match causes the whole subtree rooted at this node to be
  included".
- Roots that are not candidates, such as root-level annotations and
  free-standing warnings, describe the exception as a whole. They go to
  both results, as Python copies the traceback, cause and notes to both.
  PEP 654 has no equivalent case, because a Python group holds nothing
  but exceptions.
- Shared subtrees appear in each result where they occur. Nothing is
  deep-copied.
- Either result can be undef when it would be empty.

This is the operation the existing TODO asks for, with the "selected item
beneath an unmatched Error ancestor" question answered by the relation
of that ancestor. There is no separate `subgroup`: it is the first
element of `split`. The operation has no caller in the core today, so it
stays last in the plan and should not be built before a real aggregate
producer exists to test it against.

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
caught exception. Notes are leaves, so the note holds the exception in
an `sv` parameter, the way `ERROR_USER_REFERENCE` holds a thrown object.
Annotated rendering and JSON have to learn to descend into that
parameter. The same shape serves `NOTE_SUPPRESSED_FAILURE` in 8.3. It is
not a candidate, so handlers are unaffected. Legacy rendering does not
show it, so existing output stays the same. An explicit cause is what
`context` (7.4) is for (E11).

### 7.8 Neutral rethrow

```perl
catch ($value, $exception) {
    log_failure($exception);
    $exception->rethrow unless mine($exception);
    ...
}
```

`rethrow` continues the propagation of an exception as if the handler
had not caught it. It throws the same object, adds no diagnostic, keeps
the captured stack, and gives the next handler the same `$@` projection.
The hooks do not run again (E18). It is an error to call it on an
exception that was never thrown.

This is Python's bare `raise`, C#'s `throw;` and Raku's `.rethrow`, which
its documentation says "is different from `throw` in that it preserves
the original backtrace". The implicit rethrow at the end of an unmatched
catch (6.6) is this call. It also repairs two things `die` cannot do
today (3.8): rethrowing without leaving a mark, and rethrowing at all
from a handler that only has a thrown object in its catch variable,
where `${^ERROR_OBJ}->rethrow` keeps the original stack.

`die $exception` keeps its meaning: a deliberate new throw of an old
exception, recorded with a rethrow note.

## 8. Interplay with the rest of the language

### 8.1 `dispatch`/`on` and D14

Revert D14. Dispatch is for the shape of data, and a thrown object is
data: a class-qualified shape such as `on (My::Error { code => 404 })`
already works on the compatibility value (a `class` field is named with
its sigil), and guards can call `has_condition`. A special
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
  object. Explicit `die $e` still does. Three fixes are possible. Each
  `await` of a failed task can hand out `$stored->derive`. Rethrows can
  stop being diagnostics and become a propagation trace beside the
  stack. Or the rethrow itself can copy: `PROPAGATE` returns a derived
  exception that carries the note, and the caught object is left alone.
  I recommend the third (E6). `pp_die` already throws whatever
  `PROPAGATE` returns. It protects every shared exception, not only task
  failures. It costs nothing when nobody rethrows, and awaiters keep
  receiving the task's own stored failure. Kotlin's coroutines copy per
  receiver, and had to add a way to opt out because the copy is a
  different object from the one that was thrown.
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
  `trap` instead of a code test. Cancellation is still an `Error` class,
  so a broad trap catches it. E17 asks whether it should be.
- **Unobserved failures** are reported from the stored exception; no
  change.

### 8.4 `$@` compatibility

`trap` does not touch `$@`, `${^ERROR_OBJ}` or the catch variables. A
rethrow from an unmatched catch leaves the same compatibility value for
the next handler: a thrown reference arrives as the same reference.
`$SIG{__DIE__}` handlers see the exception once, at the original throw,
and not again when an unmatched catch passes it on.
`eval` has no traps; `eval` users keep `$@` and the new methods.

### 8.5 User-thrown objects

A thrown object is the first candidate. `isa` and `does` work on it as
ordinary Perl operators. `is` never matches it, because it has no code.
Many CPAN exception classes keep their own cause: Throwable's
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
does not enable it. `perltrap` already uses the word for a pitfall, so
the documentation for the feature belongs in `perlsyn` and `perlexcept`
and not in a page of its own with that name.

E2. **What `is` matches.**
Options: (a) codes and exact classes, told apart by casing; (b) codes
only; (c) codes and exact classes, with quoted strings for codes,
`is 'ERROR_X'`.
*Recommendation:* (b). Changed in review; the first draft recommended
(a). The casing rule does not hold. `DBI`, `CGI`, `JSON`, `URI`, `LWP` and
`POSIX` are all-caps package names, and `JSON::XS`, `Mojo::JSON` and
`Net::HTTP` end in an all-caps component, which is how a module code is
spelled. An exact-class test also has little use, because it fails for
every subclass. With (b) the operator names the namespace: `is` a code,
`isa` a class, `does` a role. If an exact-class test is wanted later it
can be added as its own operator without disturbing `is`.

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
contents, like Zig's error return traces; (c) leave as is and document;
(d) copy on rethrow: `die $exception` throws a derived exception that
carries the rethrow note.
*Recommendation:* (d), plus making the rethrow note an annotation.
Changed in review; the first draft recommended (a). The mutation happens
in one place, `PROPAGATE`, and the Perl 5 protocol already lets it return
a different object. Fixing it there protects every shared exception and
costs nothing on the common path. (a) changes the identity of the
exception for every awaiter in order to guard against one operation.
The cost of (d) is that the exception an outer handler receives after a
`die $exception` is not the object the inner handler held. `rethrow`
(7.8) is there for code that wants the same object. Identity does
matter in the core: `lib/XPerl/Async/IO/TLS.pm` compares a task's stored
error by address with a cancellation reason. That test is on the stored
object, so (d) leaves it alone. Under (a) the same test written against
a caught exception would fail.

E7. **Mutating or deriving notes.**
Options: `add_note` mutates (Python), or returns a new exception.
*Recommendation:* mutate, matching `append` and Python, with `derive` for
shared exceptions.

E8. **Role vocabulary, and where roles attach.**
The table in 5.4, and in particular `Transient` instead of `Retryable`.
Options for attachment: (a) per code, with `does` special-cased for
diagnostic instances; (b) per diagnostic class, inherited by subclasses.
*Recommendation:* (b), and start with `Timeout`, `Cancelled` and
`Internal`, which have unambiguous seed classes. Add the rest with
producer review. Changed in review; the first draft recommended (a). See
5.4 for the reasons. The cost of (b) is that some broad classes must be
split before their codes can take different roles. That split is wanted
anyway.

E9. **Parameter-dependent roles** such as errno-derived `Transient`.
*Recommendation:* later, and by choosing a subclass at construction as
PEP 3151 did, so that roles stay a property of the class.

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
their payload because they carry no meaning of their own. The review
kept this and added one condition: the producers that record a context
beside its cause must be converted before `trap` ships, or the order a
broad clause sees will change between releases (5.2).

E14. **What happens to D14.**
*Recommendation:* revert `f4ea1c2d88` with its docs and perldelta entry,
and point D14 in the conceptual-integrity plan here.

E15. **Transparent and opaque causes.**
Options: (a) contents are candidates by default and an opaque cause is a
separate annotation, written `throw(..., cause => $e)`; (b) every cause
is a candidate, as in Go with `%w` everywhere; (c) no cause is a
candidate, as in Python and Java; (d) closed by default: contents are
candidates only under a code declared `wrapper` or `context`, and one
`context` method serves both cases.
*Recommendation:* (d). Changed in review; the first draft recommended
(a). Core contexts such as `require` and `BEGIN` must be transparent or
`trap` is useless for them. One real case needs it: a task cancelled
while it is inside a `require` must still look cancelled to its awaiter.
Library authors need a way to cut the chain, and under (d) they get it
by doing nothing. The remaining risk of transparency is a handler such
as `does Timeout` firing on a timeout that happened while a module was
being loaded far below it. Exceptions are dynamically scoped, so that
handler would have seen the same timeout had the code been called
directly. The context does not widen what reaches it.

E16. **Typed `catch` heads.** Added in review.
Syntax::Keyword::Try has `catch ($e isa Class)`, and Perl 5 may adopt
it. XPerl follows blead and would then have two selective forms.
Options: (a) `trap` only; (b) typed catch only, no `trap`; (c) `trap`
now, with its head specified so that `catch ($d OP TARGET) BLOCK` can
later mean a catch holding that one trap.
*Recommendation:* (c). It costs nothing now and keeps the two forms from
diverging.

E17. **Cancellation and broad traps.** Added in review.
`ERROR_ASYNC_TASK_CANCELLED` is in `Error::Async::Cancelled`, so
`trap ($d isa XPerl::Diagnostic::Error)` and a default `trap BLOCK`
catch it. Python had the same arrangement and changed it in 3.8, moving
`CancelledError` under `BaseException`, because broad handlers kept
swallowing cancellation.
Options: (a) leave it; a plain `catch` swallows everything already;
(b) move cancellation, and perhaps `Error::Internal`, out from under
`XPerl::Diagnostic::Error` into a sibling family that broad `Error`
traps do not match; (c) keep the classes and warn when a default or
`isa XPerl::Diagnostic::Error` trap appears in an `async` sub.
*Recommendation:* decide before `trap` ships, because moving a class
afterwards breaks handlers. I lean to (b) for cancellation only. It
needs a fourth top-level family beside Error, Warning and Note, which is
a real cost, and I have not checked what in the async code relies on the
current class.

E18. **Hooks on a neutral rethrow.** Added in review.
Today `die $exception` runs `$SIG{__DIE__}` again, and `await` on a task
that has already failed re-raises without running any hook.
Options: (a) `rethrow` and the implicit rethrow run no hooks; (b) they
run `__DIE__` again, as `die` does.
*Recommendation:* (a). The exception was announced when it was thrown,
and nothing new has happened.

E19. **`die $diagnostic`.** Added in review.
Options: (a) keep wrapping a diagnostic as a thrown reference; (b) build
an exception whose root is the diagnostic.
*Recommendation:* (b), in the branch that makes construction public.
`$@` changes from the diagnostic to the exception for code that does
this today. Such code can only have obtained the diagnostic from a
caught exception or from the experimental catalog API, so there should
be very little of it.

E20. **Role names.** Added in review.
`XPerl::Diagnostic::Role::Timeout` is long for the most common trap.
Options: (a) full names only; (b) a shorter home such as
`XPerl::Role::Timeout`; (c) let a `does` or `isa` target in a trap that
starts with `::` resolve under `XPerl::Diagnostic`, so
`does ::Role::Timeout` and `isa ::Error::IO`.
*Recommendation:* (a) for the first branch, and revisit with real code.
(c) reads well, but a leading `::` means the main package everywhere
else in Perl.

E21. **Falling off the end with unmatched traps.** Added after review.
Options:
- (a) Implicit rethrow, as section 6.6 describes. Raku's `CATCH` and
  Python's `except*` work this way. Adding the first conditional trap
  to a catch changes what the rest of the body means, and swallowing
  needs `last CATCH` or a default trap.
- (b) Explicit rethrow. Falling off the end swallows, as a plain catch
  always has, and a rethrow is written `$e->rethrow`. A default-on
  `syntax` warning, like D5's unreachable-clause warning, flags a catch
  whose body has conditional traps but no default trap, no `rethrow`
  and no exit at its end.

*Recommendation:* (b). Nothing changes meaning at a distance, every
statement in a catch body keeps its ordinary meaning, and the warning
covers the risk that (a) exists to prevent: forgetting the rethrow and
swallowing every error nobody listed. With either option, `last CATCH`
(E22) is the plain way to finish a catch early.

E22. **Implied `TRY` and `CATCH` labels.** Added after review.
Options:
- (a) Implied labels on every `try` and `catch` block under the `trap`
  feature, with the rules in section 6.6.
- (b) As (a), and also let an explicit label in front of `try` name the
  construct, by the same mechanism.
- (c) No new labels; document the labelled bare block idiom.

*Recommendation:* (a) now. (b) is cheap once (a) exists and can follow
if anyone wants it. This item does not depend on the data model, so its
branch can land before `trap`.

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
| `xperl/begin-keeps-object` | 5.5 item 5 | diag-annotations |
| `xperl/diag-roles` | role packages, class `roles` in the registry, `does` and `DOES` on diagnostics, seed `Timeout`, `Cancelled`, `Internal` | none |
| `xperl/exception-rethrow` | 7.8, and copy on rethrow in `PROPAGATE` (E6) | none |

### Phase 2: syntax

| Branch | Item | Depends on |
| --- | --- | --- |
| `xperl/try-labels` | implied `TRY` and `CATCH` labels (E22) on the try and catch contexts, perlsyn docs | nothing |
| `xperl/trap` | `trap` with `is`, `isa`, `does`, default trap, compile-time checks, rethrow rule (E21), reachability warning, perlsyn and perlexcept docs | conditions, roles, rethrow, implied labels, and every context producer in 5.5 |

`trap` waits for the context producers because the candidate order a
broad clause sees depends on them (5.2). E17 must be settled first too.

TODO tests to write first: each operator against a core code, a class, a
thrown object and a fatalized warning; a trap outside a catch; an unknown
code; unmatched rethrow keeps identity, `$@` and stack and runs no hook;
`return` from the catch body does not rethrow; `finally` ordering; the
catch value; one-variable `catch`; a shadowed trap warning; a closed
condition's contents do not match.

TODO tests for `xperl/try-labels`, written first:
- `last CATCH` and `last TRY` leave the right block, and `finally` runs;
- plain `last` and `next` inside both blocks still reach the enclosing
  loop;
- `next` and `redo` with either label are errors;
- nested constructs, and a call from a catch body into a sub;
- the value of a try/catch used as a sub's last statement;
- a user loop labelled `CATCH` around the construct, with and without
  the feature.

### Phase 3: API

| Branch | Item | Depends on |
| --- | --- | --- |
| `xperl/diag-construct` | 7.1 and E19, removing `_from_code` and `_multisub_no_match` from callers | none |
| `xperl/exception-derive` | 7.2, 7.3, 7.4 | conditions |
| `xperl/async-shared-failures` | 8.3: suppressed annotations, role-based shutdown | derive, roles |
| `xperl/handling-context` | 7.7 | derive |
| `xperl/exception-split` | 7.5, once an aggregate producer exists | derive |

### Phase 4: later

Guards, alternation and a head without a variable (E4), typed catch
heads (E16), parameter-dependent roles (E9), user cause protocol (E12),
partial handling (E5), and column ranges in locations (section 4.1, PEP
657).

## 11. Review notes

An independent review checked the draft against the source, the probes
and the survey's citations, and revised it in place. The full critique,
with the probe scripts and rendered diagrams, is kept with the research
notes in the workspace `tmp/exception-review/` directory.

### Independent hierarchy designs

The [Codex design](exception-model/hierarchy-codex/design.md) proposes
an explicit trap target for cancellation even when an ordinary load
error wraps it (E17). It also covers roles (E8, E9), visibility of
causes (E15) and target names (E20). Its
[class map](exception-model/hierarchy-codex/mapping.txt) shows which
existing `isa` checks would need review.

### What the review changed

1. **`is` matches codes only** (E2, 6.4, 6.5). The casing rule that told
   codes from classes fails for `DBI`, `JSON`, `POSIX` and for any package
   ending in an all-caps component.
2. **Contents are closed by default** (5.1, 5.2, E15). Only `wrapper` and
   `context` codes expose anything to matching. The separate opaque-cause
   form, `throw(..., cause => $e)`, is gone; `context` covers both cases
   through the code's relation.
3. **Roles attach to classes, not codes** (5.4, E8), and `DOES` must agree
   with `does`. The seed codes already have classes of their own.
4. **`rethrow` is a method** (7.8), and the implicit rethrow is defined
   as that call. Hooks do not run again (E18).
5. **Copy on rethrow replaces per-awaiter copies** (8.3, E6).
6. **`trap` waits for the context producers** (5.2, section 10), because
   candidate order depends on them.
7. **`split` is narrowed** (7.5): no `subgroup`, two missing rules
   stated, and it moves to the end of the plan.
8. **Stated rules that were implied**: leaving the catch by `return`,
   `last`, `next`, `goto` or `die` counts as handled; adding the first
   trap to a catch-all changes it; candidate tests use the instance's
   severity; `conditions` is a mixed list.
9. **New producer item**: `BEGIN { die $obj }` loses the object (5.5).

### Facts corrected

- A BEGIN failure has two roots, not three. The third in the draft came
  from the probe's own `or die $@`. Table 2.3 and the `siblings-today`
  diagram are fixed.
- Smartmatch was not removed. Perl 5.42 keeps it behind a feature.
- Python's `except` does not match ABC-registered virtual subclasses, so
  the "Trait" cell for Python was wrong.
- The `delivery-catch` diagram drew `await` as a rethrow that appends
  context. Awaiting a failed task appends nothing and runs no hooks.
- The "same object for every awaiter" probe compared with `==`, which
  string overloading makes true for almost any two exceptions. The
  result holds when compared with `refaddr`.
- Notes are leaves, so a note cannot carry an exception in its contents
  (7.7).

### For Yves to decide

| Item | Question | Why it is yours |
| --- | --- | --- |
| E2 | `is` for codes only? | Your sketch used `is`, `isa` and `does`; this narrows `is` |
| E15 | Closed default for contents? | It decides how much core context handlers can see |
| E8 | Roles per class, not per code? | It forces some class splits |
| E6 | Copy on rethrow? | It changes exception identity across `die $exception` |
| E17 | Should broad traps catch cancellation? | It may need a fourth diagnostic family, and must be settled before `trap` ships |
| E18 | No hooks on a neutral rethrow? | It changes what `__DIE__` handlers observe |
| E16 | Reserve the typed `catch` head? | It depends on where you expect blead to go |
| E19 | `die $diagnostic` builds an exception? | It changes `$@` for that case |
| E20 | Shorter role names? | Taste |
| E21 | Implicit or explicit rethrow on falling off the end? | It decides whether adding a trap changes the rest of a catch |
| E22 | Implied `TRY`/`CATCH` labels? | Raised by you; this records the design and its limits |

### Not verified

No borrowing depends on these: the cells marked (u) in the second table
of 4.2, and in the survey the Elm page, RT #123918, the C# `Data` and
`HResult` details, Swift's `LocalizedError`, C++23 `stacktrace`, and ZIO's
`catchSome` and retry schedules. I did not read the async scheduler for
code that relies on cancellation being an `Error` (E17), and I did not
build anything: every behavioural claim about the proposed design is
unimplemented and untested.

## 12. The class hierarchy: two independent redesigns

Sections 2 to 9 take today's class tree as given. It is not given. It
grew during the migration to structured diagnostics, and Yves asked for
it to be redesigned from scratch, with parts turned into roles where
that makes sense. Two agents did this independently from one brief:
Claude Fable and Astra, run in Codex. Neither saw the other's work.
Their designs are kept unedited in
[exception-model/hierarchy-common/](exception-model/hierarchy-common/README.md):

- [Fable's design](exception-model/hierarchy-fable/design.md)
- [Astra's design](exception-model/hierarchy-codex/design.md)
- [Astra's response to Fable](exception-model/hierarchy-codex/response-to-fable.md)
- [the common brief](exception-model/hierarchy-common/BRIEF.md)

Each designer then reviews the other's design and writes a response,
kept beside its own design. A reconciliation, written by an agent that
worked on neither, will compare them in detail, recommend a merged design, and revise the
sections of this proposal that assumed today's tree, chiefly 2.2, 3.1,
5.4, 6.4, E8, E9, E17 and E20. Until then, this section records where
the two designs stand.

### Where they agree

- **Error, Warning and Note stay, with two new sibling families.**
  `Interrupt` takes task cancellation, so `isa ...::Error` no longer
  catches it. This settles E17 in favour of moving cancellation out from
  under `Error`. `Panic` holds interpreter failures that can still
  unwind.
- **A missed deadline stays an `Error`.** It does not become an
  `Interrupt`, even when the operation stopped work to enforce it.
- **Codes are the exact identity, and classes are kept for families a
  handler responds to.** The deep topic classes go.
- **Facts that cut across families are nominal roles on classes,** not
  per-code roles, and `Timeout` is the first of them.
- **Fatalization preserves the warning.** The original warning keeps
  its class and severity inside the fatal wrapper.
- **`relation` stays a per-code field,** and a diagnostic's contents are
  closed unless its code declares otherwise.
- **Codes and numbers stay stable,** and the producer and metadata work
  lands before `trap` ships.

### Where they differ

| Question | Fable | Astra |
| --- | --- | --- |
| What `Panic` holds | All of today's `Error::Internal` | Only audited interpreter failures; the rest stays in `Error::Internal` until reviewed |
| What a default `trap` catches | Everything except `Interrupt`, panics included | Ordinary unwinds only. An active interruption or panic requires an explicit target, even through a context. A suppressed diagnostic in an annotation has no effect. |
| Warning categories | Mirror the category tree in classes | Use category queries and retire the mirror in stages |
| Kinds | Eight kind roles (`NotFound`, `Exists`, `Denied`, `Invalid`, `Unsupported`, `Exhausted`, `Timeout`, `Unavailable`), with a generated `Subject::Kind` class for each pairing a code declares | Start with `Timeout` only, and add others when a producer needs them |
| Class shape | Fixed `Family::Subject::Kind`; topic classes become `subject:*` tags; 182 classes in place of 541, at most three levels | A small set of ordinary families such as `Error::IO` and `Error::Load`, keeping narrower ones where callers respond differently |
| `Transient` | Dropped for `Unavailable`, after Go deprecated `Temporary()` | The handler decides whether a retry is safe; no transience role yet |
| Names | Short roots: `XPerl::Error`, `XPerl::Panic`, roles under `XPerl::Kind::` | Qualified targets and module-owned catalogs; package names left open (H8) |

The largest difference is the second row. Fable keeps the trap rule
simple and puts the protection in the class tree. Astra argues that the
class tree alone cannot protect cancellation, because one exception can
hold both an ordinary context and the cancellation that caused it: a
`require` interrupted by a cancelled task is both a load failure and a
cancellation. Its answer is a dispatch rule, which this proposal's
`trap` semantics (section 6) do not yet have.

Each design lists its own open decisions, H1 to H14 for Fable and H1 to
H8 for Astra. The reconciliation will merge them into E-numbered
decisions here.
