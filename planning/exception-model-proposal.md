# Exception model: structure, `trap`, and API extensions

A design proposal for XPerl's exception and diagnostic model. It replaces
D14 in [conceptual-integrity-plan.md](conceptual-integrity-plan.md), the
`Diagnostic('CODE')` dispatch predicate that landed in `f4ea1c2d88` and
was withdrawn in `b6682bd7a3`. Nothing else here is implemented. Code,
pod and catalog claims refer to `xperl/main` at `9e398b8e72`, and the
text says where a later commit changed one of them. Experiments ran on a
build of `a7eca9b923`, which has the same exception code. Diagrams are
Graphviz sources in
[exception-model/](exception-model/) with rendered SVGs beside them.
An independent review has been folded in. Section 11 lists what it
changed and what it leaves for a decision. The diagnostic class tree was
then redesigned, and section 12 records the outcome. A joint review by
Fable and Astra was applied after that, and section 13 lists what it
changed. Sections that describe the current state still describe the
tree as it is in the source.

## Summary

**Start with [section 14](#14-which-failures-can-a-handler-separate).**
A module load can produce several diagnostics about one bad pattern.
A batch compiler can also report failures in several independent files.
Only the producer knows which failures a handler can separate.

1. Put selective handlers between `try` and an optional `catch`.
   `trap ($e, $d isa Class)` binds the canonical exception and the
   condition that matched. `trap ($e)` takes any remaining failure.
   The existing catch variables retain their compatibility meanings.
2. Use `trap_group ($group, @conditions isa Class)` to take matching
   members of an explicit exception group. Keep their nesting and
   stacks. Each selected failure contributes one condition to the
   array. Forward unhandled failures automatically.

**Questions for review**

- Should only explicit group membership allow partial handling (E5)?
- Does the exception-first binding make a separate catch unnecessary
  for new code? Should a group try allow a trailing catch (E3, E21)?
- When one failure carries an ordinary error and a panic, should the
  panic take precedence even through a wrapper (E17)?

Sections 6 and 7 describe the earlier nested syntax and diagnostic
splitting rules for comparison. Section 10 separates work that can
start now from decisions that affect callers.

**Supporting changes**

1. Declare in the catalog what each container means: `condition`,
   `wrapper`, `context` or `annotation`. The audit found that today most
   context and hints are recorded as fatal sibling errors, so a class
   test cannot tell "BEGIN failed" or "rethrown here" from a real failure.
2. Add `$exception->conditions`, the ordered list of things a handler can
   select on. Thrown objects and wrapped payloads come first, annotations
   never appear, and a diagnostic's contents are searched only when its
   code declares that. `trap`, a new `find_condition`/`has_condition`
   pair and a later `split` all use it. `diagnostics` stays the raw walk.
   `$exception->is_protected` lets code that cannot use `trap` decline a
   cancellation or a panic (5.3).
3. Replace the class tree with five families (`Error`, `Panic`,
   `Interrupt`, `Warning`, `Note`), one level of subjects under `Error`,
   and kinds: marker roles under `XPerl::Kind::` declared on diagnostic
   classes in the registry, so `does` can answer a question that cuts
   across subjects. `Timeout` is the one kind that ships. `does` does
   not work on diagnostics today. Section 12 has the design.
4. Fix the producers that lose or misfile information: `require` and
   `BEGIN` flatten their cause to text, load and rethrow hints are FATAL
   errors, and a rethrow mutates an exception that other holders share.
5. Make construction public (`XPerl::Diagnostic->new` and
   `XPerl::Exception->throw`), add exception-level `derive`, `with_note`,
   anyhow-style `context` and a neutral `rethrow`, and drop the
   `_from_code` allow-list, which broke `XPerl::Fork` once already.
6. D14 is withdrawn. Dispatch keeps working on thrown objects through
   class shapes and guards. It gets no special exception predicate.

Prototype group partitioning and forwarding before adding syntax.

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
12. [The class hierarchy: the reconciled design](#12-the-class-hierarchy-the-reconciled-design)
13. [The joint review](#13-the-joint-review)
14. [Which failures can a handler separate?](#14-which-failures-can-a-handler-separate)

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
entries. 70 of them are render-only formats, which a handler never
sees, so the counts below are over the other 1683, the ordinary
entries. 1376 ordinary entries name a class explicitly, using 364
distinct classes out of 460 declared. The 307 ordinary entries without
a class get one from `regen/diag_classes.pm`: a warning-category class,
`Error::Internal`, a `Note::Hint`, or the bare
`XPerl::Diagnostic::Error` base. Of the 364 explicitly named classes,
104 hold exactly one code.

The tree is organised mainly by subject: what part of the interpreter
reported the condition. It also encodes warning categories, internal
status and platform by position, so `Regexp` appears under six parents
and `Platform` under five. Subject is a good axis for browsing and
documentation. It is a poor axis for handling, because a handler usually
cares about the nature of the failure:

- `Error::Async` holds 69 codes directly. It mixes programmer errors
  (`ERROR_ASYNC_CEDE_OUTSIDE_TASK`), configuration errors
  (`ERROR_ASYNC_IO_REQUEST_TIMEOUT_REQUIRED`) and environment failures
  (`ERROR_ASYNC_LIBUV_UNAVAILABLE`).
- Timeouts sit in two unrelated branches, `Error::Async::Timeout` and
  `Error::IO::Async::Timeout`. No class answers "is this a timeout".
- `Error::Numeric::Domain` holds division by zero, modulus by zero, and
  an invalid `log`/`sqrt` argument.

The catalog already knows more than the classes say. 1372 ordinary
entries carry provisional `condition:*` tags (18 kinds such as
`missing_absent`, `mutation_access_restriction`, `type_mismatch`), and
53 carry `role:*` tags (`context_hint`, `opaque_payload`,
`compilation_summary`,
`composition_summary`, `summary_omission`). The catalog POD says tags
"do not select a diagnostic class", so none of this is visible at run
time.

This section describes the tree in the source. The reconciled design
replaces it (section 12). Its own count of today's tree, taken over
every registered class including the 85 generated from warning
categories, is 541 classes below `XPerl::Diagnostic`, up to six levels
deep. Its mapping projects 126 classes, at most three levels deep apart
from five classes below `Error::IO::Async`. The
[section on today's tree][design-today] has the figures
and their sources.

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
clause, which catches everything. `pp_catch` copies the two values into
the catch variables and then clears both globals. Inside a catch body
`${^ERROR_OBJ}` is empty, so a one-variable `catch ($e)` that received a
thrown object has no way to reach the exception.

The compatibility value is computed at each delivery from the roots the
exception has then. It is the payload of the first top-level reference
carrier, or the exception itself when there is none
(`Perl_diag_exception_compat_value` in `pp_ctl.c`). So it is not a
fixed property of the exception. If a handler catches a text failure,
which has no carrier, and appends a reference carrier to it, the next
`die` of that exception projects the carrier's object. A carrier
appended to an exception that already has one changes nothing, because
the first carrier still wins. A probe confirmed both: with Second's
carrier appended, a caught `die "text\n"` was next delivered as the
`Second` object, and a caught `die $first` was still delivered as
`First`.

An exception can be raised in three ways, and the rest of this proposal
keeps them apart:

- **First delivery.** The exception has not been delivered before. The
  hooks run and the stack is captured.
- **Forwarding a caught failure.** The exception's delivery is already
  complete, and it is raised again unchanged. `await` on a failed task
  does this with the task's stored exception, the same object for every
  awaiter. It appends nothing and runs no hook.
- **A deliberate new throw of an old exception.** `die $exception`
  calls `PROPAGATE`, which appends a rethrow-context root to that
  object, and then runs `$SIG{__DIE__}` again. `pp_die` throws whatever
  `PROPAGATE` returns, as the Perl 5 protocol allows. Today that is
  always the same object.

Which of the first two an `await` performs depends on the stored
exception, not on `await` and not on how the task came to hold it. A
task whose body died stores an exception that was already delivered,
and awaiting it runs no hook. A task rejected or cancelled with a fresh
exception, one that was never delivered, makes the first `await` its
first delivery. That await runs the hooks, and later awaits forward it.
`rejected` and `cancel` also accept an exception that was already
delivered, and then every `await` forwards it. A probe counted
`__DIE__` calls:

| Stored exception | First await | Second await |
| --- | --- | --- |
| from a task whose body died | 0 | 0 |
| fresh, passed to `rejected` | 1 | 0 |
| the default reason of `cancel` | 1 | 0 |
| already caught, then passed to `rejected` | 0 | 0 |
| already caught, then passed to `cancel` on a delayed task | 0 | 0 |

In the last two rows both awaits received the caught exception itself.

## 3. Problems, with evidence

### 3.1 Classes are the wrong grain to select on, and there is no second axis

Section 2.2 has the numbers. The tree is both too fine and too coarse.
The design's count of the registered tree finds that 241 of its 542
classes, counting the root, hold at most one code
([today's tree][design-today]). They repeat what the code already says,
while `Error::Async` groups 69 codes that share only their subsystem.
Narrower classes do not fix this, because a subject tree
cannot also be a tree of failure kinds. A fact such as "a deadline
passed" cuts across subjects. Two more things a handler needs are not
in the tree at all. A cancellation and an interpreter fault are both
under `Error`, so a handler for "the operation failed" matches them.

Perl's answer to cross-cutting membership is roles, and XPerl has `role`
and an infix `does`. But `does` only answers for `class` and `role`
stashes: `sv_does_role_sv` in `universal.c` returns false unless the
object's stash is a class or role. Diagnostic classes are plain packages
with `@ISA` set by the registry, so `$diagnostic does SomeRole` is
always false, even after pushing the role onto `@ISA`.

The reconciled design answers each point with one mechanism: the code
for the exact condition, a subject class for the operation that failed,
a kind role for a fact shared across subjects, and a family for what an
unrelated handler may see ([summary][design-summary]).

### 3.2 Containment is untyped

Nothing in the data says whether a contained diagnostic is a payload, a
cause, a note or a peer (section 2.3). `grouping_role` from
`get_diagnostic_data` is a free-text review comment ("ordinary
diagnostic; container-capable"), not something code can use.

### 3.3 Annotations are recorded as fatal errors

Load hints (`Error::Load::Context`), `ERROR_PHASE_BEGIN_FAILED`,
`ERROR_PHASE_CALL_QUEUE_ABORTED` and `ERROR_PROPAGATION_RETHROW_CONTEXT`
are FATAL_ERROR diagnostics in `Error::*` classes, recorded as sibling
roots. All of them carry the provisional `role:context_hint` tag, which
12 warnings and four notes carry as well (5.1). They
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
a role, and they cannot skip annotations. D14's predicate, since
withdrawn, inherited both limits. Its documentation example used a
one-variable `catch ($error)`, where a thrown reference arrives as the
reference itself, so the predicate silently never matched for
user-thrown objects.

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
  That code was not on the list, so the child croaked with the
  `_from_code` usage message instead of the intended diagnostic.
  `72d1af6b01` added the code to the list. The list itself remains, and
  the next caller with a new code will meet the same fault.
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
error. Python keeps the first failure without being asked, as the new
exception's `__context__`. Java and C# keep it only when the author
passes it as the cause. XPerl keeps nothing.

### 3.10 Documentation and implementation disagree

Items 1, 2 and 6 were fixed in `4e51f0f0c6`, and item 7 went with D14
in `b6682bd7a3`. Item 4 was fixed on `xperl/main` in `9aa0971e1e`
after this review branch diverged. Items 3 and 5 remain open.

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

| XPerl today | XPerl proposed | Python | What Python does |
| --- | --- | --- | --- |
| none; `derive` only replaces contents | `context` (7.4); the wrapping code's relation decides whether traps see the cause (E15) | [PEP 3134](https://peps.python.org/pep-3134/) `__cause__` | explicit chaining with `raise X from Y` |
| lost (3.9) | kept as an annotation, not shown in legacy output (7.7) | PEP 3134 `__context__` | implicit: the exception being handled when a new one is raised |
| n/a | keep "is it kept" and "is it shown" apart: relation decides matching, render style decides display | [PEP 409](https://peps.python.org/pep-0409/) / [PEP 415](https://peps.python.org/pep-0415/) | `from None` to suppress noisy context; then a separate `__suppress_context__` because `__cause__` must not double as a display flag |
| codes give the precision PEP 3151 approximated with classes; classes stay broad | match by code with `is`; a kind role for a fact shared across subjects, not more classes; a class chosen from `errno` deferred (E9) | [PEP 3151](https://peps.python.org/pep-3151/) | merged OS errors into `OSError`, subclass chosen from `errno` at construction; maps only a useful subset |
| an exception is always a group; `derive` on diagnostics | `split` and exception `derive` (7.2, 7.5) | [PEP 654](https://peps.python.org/pep-0654/) `ExceptionGroup` | groups are trees; `split`, `subgroup`, `derive` |
| none | not copied now; `split` first (6.9, E5) | PEP 654 `except*` | per-clause subgroup handling, remainder re-raised, special control-flow rules |
| `has_diagnostic` walks everything | `conditions`: searches wrappers and contexts (Go-like), never annotations | PEP 654 matching | matches group leaves only, never `__cause__` or `__context__` |
| Note diagnostics, catalogued only | `with_note` for free text, which returns a derived exception (7.3) | [PEP 678](https://peps.python.org/pep-0678/) notes | `add_note` adds text without changing the type a handler sees |
| file and line; parser keeps nearby text | column ranges later, with a measured cost and an opt-out (phase 4) | [PEP 657](https://peps.python.org/pep-0657/) / [PEP 626](https://peps.python.org/pep-0626/) | column ranges per instruction (about 22% larger `.pyc`, opt-out), exact line events |
| n/a | `conditions` is that helper, built in, and it does not mutate | [PEP 785](https://peps.python.org/pep-0785/) (draft) | real code keeps writing leaf-flattening helpers that lose tracebacks; re-raising a leaf overwrites its context |
| `die $exception` appends a root and reruns `__DIE__` | `$exception->rethrow`, and the rethrow of an unmatched catch (7.8, E21) | bare `raise` | re-raises the exception being handled with its traceback intact |
| cancellation is an ordinary `Error` class | cancellation moves to `Interrupt::Cancelled`, a protected family outside `Error` (E17) | asyncio `CancelledError` | "Changed in version 3.8: `CancelledError` is now a subclass of `BaseException` rather than `Exception`", because broad handlers swallowed cancellation ([asyncio](https://docs.python.org/3/library/asyncio-exceptions.html)) |
| always a group | keep it that way; groups report the first failure with suppressed annotations (8.3) | Trio / asyncio `TaskGroup` | Trio's "one exception or a group" mode "would work well in testing, and then crash under heavier load"; strict groups became the default ([Trio](https://trio.readthedocs.io/en/stable/reference-core.html)) |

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
  `with_note` adds the free-text case Python covers. It returns a
  derived exception where Python's `add_note` mutates, because an XPerl
  exception can be shared between waiters (7.3).
- **Codes are first class.** Python never got code-level catching and
  people still write `if e.errno == ...` inside handlers.

### 4.2 Comparison

The full table is in the survey. This one keeps the columns that bear on
the design and adds XPerl today and as proposed.

| Language | Chaining | Groups | Selective syntax | Type | Code / identity | Trait | Guards | Notes | Trace | Resume | Codes / i18n |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| **XPerl today** | rethrow appends a root; require flattens | exception is always a group | `catch ($v, $e)` | in body | `has_diagnostic` (raw walk) | none (`does` fails on diagnostics) | in body | Note diagnostics | stack at first delivery, `extend_stack` | - | 1753 codes, 21 language packs |
| **XPerl proposed** | `context`, transparent or opaque by the code's relation; handling note | `split`, suppressed annotations | `trap ($d is\|isa\|does X)` in `catch` | `isa` | `is CODE` | `does Kind`, marker roles on diagnostic classes | later, post-unwind | `with_note` | unchanged; `rethrow` keeps it; copy on `die $e` | - | relations and kinds in the catalog |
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

Two columns the table lacks matter to this design: how a handler
declines an exception without changing it, and whether a broad handler
swallows cancellation. Cells marked (u) are from memory and were not
checked against a source during the review.

| Language | Neutral rethrow | Does a broad handler catch cancellation? |
| --- | --- | --- |
| XPerl today | none: `die $exception` appends a root | yes: `Error::Async::Cancelled` is under `Error` |
| XPerl proposed | `$exception->rethrow`; implicit at the end of an unmatched catch under E21 (a) | no in a catch with traps: a cancellation is an `Interrupt`, which only a trap that names it can handle (6.4). A plain `catch` still does, and declines one with `$exception->is_protected` (5.3) |
| Python | bare `raise` | no since 3.8: `CancelledError` moved under `BaseException` ([asyncio](https://docs.python.org/3/library/asyncio-exceptions.html)) |
| C# | `throw;` (`throw e;` resets the trace) | yes: `OperationCanceledException` is an `Exception` (u) |
| Kotlin | `throw e` (trace is fixed at construction) | yes: `CancellationException` is caught by `catch (e: Exception)` (u) |
| Go | return the same `err` | cancellation is the sentinel `context.Canceled`, tested with `errors.Is` |
| Raku | `.rethrow`, which "preserves the original backtrace" ([Exception](https://docs.raku.org/type/Exception)) | n/a |
| Ruby | bare `raise` re-raises `$!` (u) | n/a |
| Dart | `rethrow;`, a statement that "must be inside of a catch clause" ([Dart](https://dart.dev/tools/diagnostics/rethrow_outside_catch)) | n/a |

### 4.3 What we take, and what we leave

Taken:

- **First-match clauses inside the handler, unmatched rethrow.** Raku
  `CATCH`/`when` ([Raku](https://docs.raku.org/language/exceptions)) for
  the shape; Python `except*` and C# `throw;` for "rethrow unchanged, with
  the original trace".
- **A spelling for the neutral rethrow.** Python's bare `raise`, C#'s
  `throw;` and Raku's `.rethrow`. The first draft took the behaviour and
  left out the spelling; 7.8 adds it. Dart's `rethrow;` is the closest
  precedent for an implicit rethrow, because it names no exception: it
  is a statement that is valid only in a handler and forwards what that
  handler caught. A method on a saved exception, as in 7.8, can be
  called anywhere.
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
  roles. gRPC defines each status code by what the caller may do, which
  is the test a kind has to pass (5.4).
- **Expected failure versus defect versus cancellation.** ZIO, Kotlin
  coroutines and asyncio all keep cancellation apart from failure. A
  role cannot do this, because it does not stop a broad class test from
  matching, which is the lesson of Python 3.8. So cancellation and
  interpreter faults are families of their own, `Interrupt` and `Panic`,
  beside `Error` (E17).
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
| `condition` (default) | A failure or warning in its own right | most codes | yes, if fatal (5.2) or under a wrapper. Its contents are not searched |
| `wrapper` | Adds no meaning of its own; the payload is the real condition. The payload is either the contents or, with `payload => 'NAME'`, a parameter | `ERROR_FATALIZED_WARNING_WRAPPER`; `ERROR_USER_REFERENCE` with `payload => 'object'` | if the wrapper is eligible (5.2): the payload first, then the wrapper. Otherwise neither, and its contents are walked as free-standing |
| `context` | A higher-level failure that explains how its contents propagated | `ERROR_LOAD_REQUIRE_COMPILATION_FAILED`, `ERROR_PHASE_BEGIN_FAILED`, `ERROR_OBJECT_COMPOSITION_FAILED`, `ERROR_COMPILATION_EXECUTION_ABORTED` | itself first if it is eligible (5.2), then its contents, each on its own eligibility |
| `annotation` | Explains or locates something else. Never selected on | `Note::*`, load hints, `ERROR_PROPAGATION_RETHROW_CONTEXT`, `NOTE_ASYNC_IO_OPERATION` | never |

Why per code and not per edge: in every case found, the relation is a
property of the container's condition, not of the particular pair. The
fatalized-warning wrapper is always a wrapper, a rethrow note is always
an annotation. A per-code field costs one byte in the generated metadata
and can be reviewed with the rest of the entry. The reconciled design
keeps the field per code and makes no relation a class or a role. The
named-parameter
producer, which nests peers inside the first peer, is the one exception;
section 5.5 changes the producer instead of adding a fifth relation.

The class registry already carries one structural property, `leaf_only`,
and the relation could live there instead. Per code is safer, because a
class holds codes with different relations. Under the reconciled design
a subject class holds dozens of codes.

The default is closed on purpose. A code that says nothing is a
`condition`, and nothing beneath a condition is a candidate. Exposing
contents to handlers is a promise about a code's behaviour, so it is
made in the catalog, by declaring `wrapper` or `context`. If a
declaration is missing, a trap fails to match and the exception is
rethrown, which is noticed. The opposite default would let a handler
fire on a diagnostic that some producer nested only for display.

Every code in a `Note` class is an annotation, and regen enforces it.
The converse does not hold: an error or warning code can be an
annotation, and a context is never a `Note`
([design Q6][design-q6]).

The producer audit on `xperl/diag-relations` found 49 entries tagged
`role:context_hint`. Of these, 19 are formats and four are notes. The
notes are annotations, including one with NOTE severity and no explicit
class.

Of the 14 codes in `Error` classes, ten explain another failure. These
include the missing-module hints in `pp_ctl.c`, the C3 merge details in
`ext/mro/mro.xs`, the property suffixes in `regcomp.c` and the eval and
rethrow locations. Three are contexts. Two report phase failures (5.5).
The third names a runtime Unicode property. In `regcomp.c`,
`Perl_diag_adopt_since` puts the failure inside that name, so skipping
the name as a hint would hide the cause. The remaining code,
`ERROR_COMPILATION_UNCLASSIFIED_PARSER_CONTEXT`, can carry the parser's
only error and stays a condition.

All 12 warnings stay conditions. Ten use a warning API as their primary
entry point. The two that use `APPEND_EXCEPTION` can also be fatalized.
In `dquote.c` the printable control escape warning can stand alone.
In `toke.c` the runaway string suggestion can get its own fatalized
warning wrapper alongside a syntax error. Neither warning triggers a
trap during ordinary warning delivery.

The two pattern locations and the file and error-count summaries are
contexts. Keep `ERROR_COMPILATION_FAILED` a condition because `pp_ctl.c`
can emit it alone when the error value is empty. The `opaque_payload`
tag also needs a per-code decision. `ERROR_USER_TEXT` is a condition
and only `ERROR_USER_REFERENCE` is a carrier. The prototype records
relations privately. The proposed `get_diagnostic_data` API would report
the relation and the payload parameter.

`regen/diag.pl` validates the field: `wrapper` with a `payload` names an
`sv` parameter; `annotation` is not allowed on a code whose emit API
throws on its own (an annotation cannot be the only root); a Note class
cannot be anything but an annotation. Regen also describes, for each
code, the public parameter types and whether the code is a legal root,
which the public constructor needs (7.1). Module catalogs accept
`relation` too. Their parameters cannot hold references, so a module
code can be a `wrapper` by contents but not by parameter.

### 5.2 The conditions view

"Condition" is used for four things in this proposal, and the text
keeps them apart as follows.

| Term | Meaning |
| --- | --- |
| the `condition` relation | The default value of a catalog entry's `relation` field (5.1) |
| `conditions` | The ordinary view: the method, and the list it returns |
| candidate | One member of a list that traps test. The ordinary candidates are the members of `conditions`. The protected candidates of 6.4 come from a different walk and can differ |
| `conditions =>` | The argument of `XPerl::Diagnostic::Catalog->define` that lists a module's codes (6.5). It is today's name for the catalog entries, whatever relation each one declares |

`$exception->conditions` returns the ordered list of things a handler can
select on. It is computed, not stored, from the current contents:

```text
visit(node, under_wrapper):
    relation = relation of node's code
    eligible = node is fatal or under_wrapper
    annotation       -> skip node and its contents
    wrapper          -> if eligible and payload parameter:
                            emit payload object
                        visit contents with under_wrapper = eligible
                        emit node if eligible
    context          -> emit node if eligible
                        visit contents with under_wrapper unchanged
    condition        -> emit node if eligible
                        (its contents are not visited)
for each root of the exception: visit(root, false)
```

"Fatal" means a severity of `FATAL_ERROR` or `INTERNAL_ERROR`. "Fatal"
and "annotation" are tested on the instance, not only on the code. A
producer can lower a diagnostic's severity when it emits it, and an
instance with NOTE severity is an annotation whatever its code's
relation is. The severity test applies to contexts and wrappers as well
as to leaves, so a context with warning severity that stands beside an
error is not a candidate. The wrapper flag passes through a context
unchanged. It is set only on descent through a fatalizing wrapper,
which is a wrapper that is itself eligible, and a flag that is already
true stays true. A wrapper of warning severity that stands free beside
an unrelated fatal error fatalized nothing. It is not eligible, so
neither its payload nor its contents are promoted, and a warning inside
it stays a free-standing warning.

`append` permits a shared node, so the walk needs visited state, and
the two walks of this proposal need it separately:

- The walks are iterative, and each keeps its own visited set. For the
  ordinary walk the set records a node together with the wrapper flag
  it was visited under. A diagnostic first reached under an annotation
  or inside closed contents is then still found by the ordinary walk,
  and a warning first seen as a free root is emitted when it is reached
  again under its fatalizing wrapper. A shared subgraph is visited once
  per flag value and not once per path.
- Output is deduplicated by identity, keeping the first eligible
  occurrence.
- One reference can occur both as a carrier's payload and as a
  diagnostic node. It is listed once and keeps both ways of matching
  for ordinary traps (6.4), so an earlier payload occurrence cannot
  hide a real diagnostic from `is CODE`. Protection looks at the
  diagnostic occurrence alone. The case can be built today. After
  `die $d` with a caught timeout record, `append($d)` on the new
  exception succeeds. Its roots are then `ERROR_USER_REFERENCE` and
  `ERROR_ASYNC_TASK_TIMEOUT`, and `$d` is both the thrown value and the
  second root.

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

The method computes its answer on every call. A catch with traps does
not call it per trap. It fixes its candidates once on entry, and for an
exception that carries an `Interrupt` or a `Panic` it offers a different
list (6.4). The list can be empty, for example after a handler removed
the only root.

### 5.3 `find_condition` and `has_condition`

The D14 commit noted that one string argument cannot be both a code and
a class. Named selectors solve that without guessing:

```perl
my $d = $exception->find_condition(is   => 'ERROR_ASYNC_TASK_TIMEOUT');
my $d = $exception->find_condition(is   => 'Example::EMPTY');
my $d = $exception->find_condition(isa  => 'XPerl::Diagnostic::Error::IO');
my $d = $exception->find_condition(does => 'XPerl::Kind::Timeout');
my $d = $exception->find_condition(
    is     => 'ERROR_CALL_BINDING_NAMED_PARAMETER_UNKNOWN_NAME',
    params => { parameter => 'colour' },
);
say 'late' if $exception->has_condition(does => 'XPerl::Kind::Timeout');
```

`is` takes a diagnostic code, core or module, as in `trap`. `isa` takes a
class and `does` a role. A call takes exactly one of the three
selectors. `params` keeps the existing exact-value parameter test and
applies to the candidate the selector matched. The methods search
`conditions` and return the first match. They live on
`XPerl::Exception`; on a diagnostic they search that diagnostic's own
subtree with the same rules. `find_diagnostic` and `has_diagnostic` are
unchanged.

A candidate is matched by the route the walk took to it, with the rules
6.4 gives for a trap. A registered diagnostic node is matched from the
registry and no method is called. A reference reached as a carrier's
payload is matched with the infix operators, which can run user code.
The methods take the name as a string, so they are also how a handler
selects on a name held in a variable, which a trap head cannot do
(6.1).

`has_condition` is not redundant. `find_condition` can return a thrown
object, and an object may overload `bool` to false, as `XPerl::Exception`
itself overloads `bool`.

These methods inspect and do not dispatch. They report an `Interrupt` or
a `Panic` wherever the `conditions` view shows it, and they do not apply
the protected rule of 6.4. That rule also looks inside closed contents,
so a trap can bind a protected cause for which `has_condition` is false
(7.4 has an example). The bound diagnostic or the raw `diagnostics` walk
shows that cause.

#### `is_protected`

Nothing outside a trap applies the protected rule. A plain `catch`, an
`eval` and Try::Tiny swallow a cancellation or a panic as before, and
`has_condition` deliberately does not apply the rule. Code that cannot
use `trap` would have to write the protected walk again. Async
libraries that keep `eval` for compatibility are the likely case.

```perl
catch ($value, $exception) {
    $exception->rethrow if $exception->is_protected;
    ...
}
```

`$exception->is_protected` is a boolean query that reuses the protected
walk of 6.4. It reads the live graph, where a trap uses its entry
snapshot. It does not return the candidates, because that would expose
a second ordering and binding interface that nothing needs. The remedy
is written with the two-variable catch, since the exception is what
answers the question and what is rethrown (7.8).

A projected object cannot answer. An adapter such as Try::Tiny hands
its handler the compatibility value, so the documentation has to show
how each adapter obtains the canonical exception before another `eval`
clears it. A hook that only observes a failure does not consume it and
needs no change.

Neither method takes a warning category. The reconciled design adds two
category queries for that, one for exact membership of a warning's
category set and one that also accepts an ancestor category
([design Q5][design-q5]).

### 5.4 Kinds: roles on diagnostic classes

Roles give the catalog a second classification axis that `does` can
answer. The reconciled design calls such a role a kind, and it settles
the questions this section first raised (E8, E9 and E20). Its
[Q2][design-q2] and [Q3][design-q3] have the argument.
In outline:

- A kind is a marker role under `XPerl::Kind::`, with no methods. It
  exists so that `does` has a role stash to test against and so users
  can name it. The name is unrelated to a diagnostic's `kind` accessor,
  which reports the phase.
- One kind ships, `XPerl::Kind::Timeout`. It means that the reporting
  boundary says its deadline elapsed. It says nothing about whether a
  retry is safe, whether the work was cancelled, or how much completed.
  Its two proposed members are `ERROR_ASYNC_TASK_TIMEOUT` and
  `ERROR_ASYNC_IO_TIMEOUT`, whose classes `Error::Async::Timeout` and
  `Error::IO::Async::Timeout` exist today. Every path that publishes
  either code is audited before the role ships.
- A kind is added only when a handler can act on it without knowing the
  subject, its contract is written down and has a test, and every
  producer of every code that claims it has been read. The list is
  open, and there is no catch-all kind.
- Roles attach to registered classes, never to codes. A catalog entry
  names its `subject` and, where a kind applies, its `failure_kind`.
  Regen creates the class `Subject::Kind` below the subject and records
  that it does the role of that name. That class is the conjunction a
  trap cannot otherwise write, since a trap has one test.
- Module catalogs (`XPerl::Diagnostic::Catalog->define`) accept `does`
  on a class. The roles are core kinds or the module's own roles
  ([design Q7][design-q7]).
- `sv_does_role_sv` learns one more case: if the object's class is a
  registered diagnostic class, consult the generated role set. `DOES`
  on a registered diagnostic keeps its answers for the class and its
  ancestors and adds the nominal roles. It does not fall back to `isa`
  for a role target, and roles are never added to `@ISA`. So `does`,
  `builtin::package_does`, `->DOES` and the MOP's role lists are
  required to agree. Class shapes in `dispatch` are not part of that
  requirement yet (below).
- `sv_does_role_sv` requires a real role stash, so each kind must be a
  `role` that exists at bootstrap. The existing C setup for a role
  depends on parser state. The roles branch factors out a path that
  creates and seals a role without a source declaration, and tests it
  early: the first kind lookup before any module loads, after
  interpreter cloning, and after a module class registers. Creating an
  error early in startup must not depend on a role lookup. Whether a
  role can be created and sealed from C without parser state is
  untested.
- `does`, `builtin::package_does` and the MOP share one enumeration.
  Membership lives in the generated registry. The MOP plan as first
  written read roles from the class aux structure alone, so `does`
  would have been true while the mirror listed no roles. Its revision
  at `1e7495f001` shares one private iterator over the direct native
  compositions and the direct registry assignments. `roles` gives the
  direct registered memberships and the native compositions, and
  `all_roles` gives their closure.
- `dispatch` is a separate question, and it is still open. It sends a
  role target down its native field path, and a diagnostic is a plain
  hash. The branch says which role-qualified hash shapes are supported
  and tests one. Until it does, no class shape in `dispatch` is
  promised to agree with `does` for a diagnostic.
- `Timeout` promises no parameter. `ERROR_ASYNC_TASK_TIMEOUT` has
  `seconds`. `ERROR_ASYNC_IO_TIMEOUT` has five other parameters, and a
  user object that does the role may have no parameter method at all. A
  handler that reads `seconds` selects the exact code (6.7).

The first draft of this proposal attached roles to codes, so that two
diagnostics of one class could differ in `does`. The review changed that
(E8). Everywhere else in Perl, `isa`, `can`, `DOES` and `does` depend
only on an object's class, and a `does` that depends on a field of the
instance would be the one exception. The review's answer for two codes
of one class that need different roles was to split the class by hand.
The design generates the `Subject::Kind` class by rule instead.

The earlier version of this section also proposed a vocabulary of eight
roles, borrowed from the gRPC status codes and PEP 3151. The design
keeps `Timeout` and treats the others as follows.

- `Cancelled` and `Internal` are not roles. A role leaves
  `isa XPerl::Diagnostic::Error` true, so it cannot keep a broad handler
  away. Cancellation and interpreter faults become the families
  `Interrupt` and `Panic` (E17).
- `Transient` is dropped. Go deprecated `net.Error.Temporary()` because
  temporary errors "are not well-defined". Whether to retry stays the
  handler's decision. A program that wants `Retryable` can declare its
  own role and attach it to its own module classes.
- `NotFound`, `Unavailable` and `Denied` are not ready. For each, the
  design's Q2 names a code that the name suggests and the contract must
  exclude, which is why the producer review comes first. The candidates
  found from
  tags and code names are a column of
  [mapping-codes.tsv](exception-model/hierarchy-final/mapping-codes.tsv),
  as a starting list for review. They are not classes.

A role that depends on a parameter, such as one for `EAGAIN` but not
`ENOENT` from the same system-call code, is the PEP 3151 problem.
Python solved it by choosing the `OSError` subclass from `errno` at
construction. The design defers this (E9). `errno` stays a parameter,
and a later reviewed table can choose a registered subclass of the
code's class at capture, so that `does` stays a property of the class.

Warning categories are not roles either. A warning's category set can
be chosen at run time, which would make membership depend on the
instance. Warning classes mirror the built-in `warnings::` tree, and the
category queries of 5.3 answer for every warning
([design Q5][design-q5]).

The role name is `XPerl::Kind::Timeout`, and the class roots keep their
present spelling (E20).

#### What the timeout producers promise

At `xperl/main` revision `15e2d47758`, both proposed members mean that
a deadline expired at the reporting boundary. Creating a diagnostic
can happen earlier. Several producers prepare it when arming a timer.

- `XPerl::Task::with_timeout` and `XPerl::Task::Group::shutdown` build
  `ERROR_ASYNC_TASK_TIMEOUT` with the duration in seconds. The observer
  first checks for a completed source, then checks the clock or races
  the source against a timer. The source can outlive the observer.
  Shutdown uses expiry to stop the group and then awaits the group.
  It need not expose the observer's timeout to the caller.
- `XPerl::Async::IO::_timeout_error` builds `ERROR_ASYNC_IO_TIMEOUT`.
  Reads, writes, buffered reads, UDP, TLS, process operations and worker
  requests either check the deadline directly or supply a timeout to
  the scheduler. The native worker step does both. A timed-out process
  wait can leave the child running.
- The libuv backend can replace a pending write timeout with one
  carrying the final byte count during `prepare_expiry`. Other writes
  can report unknown progress. Check `progress_known` before using
  `transferred`. A timeout alone cannot justify retrying a write.

Keep invalid durations, missing timeout arguments and invalid progress
templates outside the role. They report misuse. A role test should
cover a borrowed task that remains pending and a write with unknown
progress. The existing cases in `t/op/async_task_timeout.t`,
`t/op/async_io_diagnostics.t` and `t/op/async_uv_progress.t` exercise
those distinctions without a role.

### 5.5 Producer fixes the model needs

1. **`require` keeps its cause.** `ERROR_LOAD_REQUIRE_COMPILATION_FAILED`
   becomes a `context` that contains the inner exception's roots instead
   of rendering them into `error`. Legacy rendering must produce the same
   text, which it can do by rendering its contents where `%{error}` was.
   The `error` parameter then goes away or duplicates the contents.
   Either is visible to code that reads `params`, so the branch must
   choose and document it. The item covers more than compile failures:
   a run-time `die $obj` in a required file is flattened to text in the
   same way.
2. **Hints become annotations.** The `Error::Load::Context` hints and
   `ERROR_PROPAGATION_RETHROW_CONTEXT` become `annotation` codes. Whether
   they also move into `Note::*` classes and NOTE severity is the open
   item already in `perl-core-structured-errors.md`; the relation field
   lets matching be correct before that migration finishes. The design
   gives the rule for the move
   ([Q6][design-q6]): after a producer check, a
   code that is a leaf and only explains another diagnostic moves to
   `Note::Context` or `Note::Hint`. If a producer still emits the text
   as an independent fatal error, the producer changes first.
   `ERROR_PHASE_BEGIN_FAILED` and `ERROR_PHASE_CALL_QUEUE_ABORTED` are
   real higher-level failures and become `context`.
3. **Context contains its cause.** Producers that record context as a
   following sibling (BEGIN failure, compile summaries) move the cause
   into the context's contents, so that "outer first" is true of the
   data and not only of the traversal. Until then, `conditions` returns
   them in encounter order, which puts the cause first.
4. **Named-parameter peers become sibling roots**, rather than nesting
   the second error inside the first. With the closed default the
   nested peer is not a candidate until this is done.
   `ERROR_CALL_BINDING_NAMED_PARAMETER_SUMMARY` cannot be their parent.
   It is a render-only format and cannot be constructed. It stays as
   the formatter. The tests cover more than five names, including the
   omission note, and count the legacy hook calls.
5. **`BEGIN` keeps a thrown object.** `BEGIN { die $obj }` renders the
   object into `ERROR_USER_TEXT`. Once `ERROR_PHASE_BEGIN_FAILED` is a
   context it should contain the `ERROR_USER_REFERENCE` carrier, so that
   `trap ($e isa My::Error)` works through a failed `use`.
6. **A group cancels its members with a cancellation, when its primary
   is ordinary.** When a task group terminates its unfinished members
   because one member failed, each of them is cancelled today with that
   failure, so a waiter on a sibling cannot tell it from a failure of
   the sibling. `Task::Group::_cancel` passes each one a cancellation
   instead, with a note that refers to the failure. It does so only for
   an ordinary winning primary. A primary that is already protected is
   reused as it is, so that a panic in one member stays a panic for the
   waiters of its siblings (8.3). "Protected" is the whole rule of 6.4
   and not a test of the root's class, so it includes an interrupt or a
   panic inside the closed contents of a subgroup's failure.

Items 1 to 5 interact with the compatibility projection, which looks
only at top-level roots. For those producers `$@` does not change:
none of them has a top-level thrown reference today, because `BEGIN`
flattens it. Item 5 keeps that true, since the carrier sits under the
context and `$@` stays the exception, which stringifies as before.
Item 6 is outside this promise. When the winning primary is ordinary,
it changes the exception a sibling's waiter receives, and so that
waiter's `$@`. With a protected winner nothing changes. The
projection rule itself should stay top-level only. A thrown object
inside a context was wrapped by someone, and `$@` should show the
wrapping.

Each of these changes what `diagnostics` returns and so needs its own
branch, with tests that pin the current legacy text and the current
value of `$@`.

## 6. `trap`: syntax and semantics

This section describes the earlier nested form. See [14.3](#143-bind-the-exception-first) for the recommended sibling clauses.

### 6.1 Syntax

```perl
use feature 'trap';    # also in the xperl bundle

try { fetch($url) }
catch ($e) {
    log_failure($e);
    trap ($d does XPerl::Kind::Timeout) { retry_later($d) }
    trap ($d is ERROR_NUMERIC_DOMAIN_DIVISION_BY_ZERO) { 0 }
    trap ($d isa XPerl::Diagnostic::Error::Numeric) { undef }
    trap ($d isa My::App::Error) { report($d) }
}
# no trap matched: under E21 (a) the original exception is rethrown
# unchanged
```

```text
trap ( $NAME OP TARGET ) BLOCK
trap BLOCK                       # default: any ordinary exception (6.4)
OP     := is | isa | does
TARGET := bareword: a code after is, a class after isa, a role after does
```

`$NAME` declares a new lexical scoped to the block, like a `foreach`
variable. `is` is recognised only in this position, so Test::More's `is`
and other functions of that name are unaffected. For a thrown object
`isa` and `does` are the existing infix operators. For a registered
diagnostic the registry answers the same question (6.4).

A target is written as a bareword. That is a rule of syntax, and it
does not mean every name is resolved when the trap compiles (6.5). A
core code and a class under `XPerl::Diagnostic::` are checked then. A
module code can be deferred until its namespace registers. A user
class after `isa`, and a user role after `does`, are tested at run
time, as the operators always test them.

A handler that holds a name in a variable uses the queries instead.
`find_condition` returns the match, which is what a trap would bind,
and `has_condition` returns only a boolean:

```perl
catch ($value, $exception) {
    my $d = $exception->find_condition(isa => $class);
    if (defined $d) { ... }
}
```

The test is `defined`, because a thrown object can overload `bool`
(5.3).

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
trap. On entry to a catch whose body has a trap, the catch saves two
values in hidden pad slots, whether or not it declared a second
variable: the exception, and the first catch value it was delivered
with. It has to save them itself, because `pp_catch` clears
`${^ERROR_OBJ}` (2.4). Nested `eval`s in the catch body cannot change
the saved values, and reassigning the catch variables does not either.
A one-variable `catch ($e)` works: `$e` is still the compatibility
value, and the traps still see the full exception.

The saved first value is what an unmatched exit rethrows with (6.6). A
snapshot of the candidates could not reproduce it. The compatibility
value is computed from the roots at each delivery, so an edit made in
the catch body can change it. Appending a reference carrier to an
exception that had none is such an edit (2.4).

The catch also holds references to its candidates (6.4). Both saved
values and the candidate references are cleared on every exit from the
catch: after a matched trap, on falling off the end, on a control
transfer, on an exception, and when a cancellation closes the fiber
while the catch is suspended. Until then they stay alive across a
suspension, so a catch that awaits between two traps, or inside a
matched block, resumes with the same subject and the same candidates.

The tests for the slots are reassignment of the catch variable, a
nested `eval`, a carrier appended in the body to an exception that had
none, and two waiters on one failure. The tests for suspension cover an
`await` between traps and one inside a matched block, each with a
cancellation that arrives while the catch is suspended and with a
nested handler. Each exit is also tested for the release of both saved
values and of the candidates.

### 6.4 Matching

The candidates are fixed once, on entry to the catch. Before any
statement of a catch body that contains a trap runs, the catch computes
the candidates for all of its traps from the exception saved in 6.3.
Each trap then tests that list in order and binds the first candidate
that matches:

| Form | A registered diagnostic node matches when | A thrown object matches when |
| --- | --- | --- |
| `is CODE` | its code is `CODE` | never |
| `isa Class` | the registered ancestry of its class includes `Class` | `$obj isa Class`, the infix operator |
| `does Role` | its class does the role in the registry (5.4) | `$obj does Role`, the infix operator (ordinary class roles) |

There is no exact-class test. The first draft let `is` take a class name
as well and mean `ref($d) eq 'Class'`. That test fails for every
subclass, no surveyed language has it in a catch clause, and it forced a
rule to tell codes from classes by their spelling (E2).

The two columns differ in who answers, and the route the walk took to a
candidate decides which column applies. A thrown object is a reference
reached as a carrier's payload.

For a registered diagnostic node the registry answers: the node's code,
the catalog ancestry of its class and its nominal roles. No method is
called. This differs from the ordinary `@ISA` test of the design's
[Q3][design-q3] in two cases, and both are tested. If a package
overrides `isa`, or if its parents are changed after registration, a
trap still matches by the registered ancestry.

For a thrown object the trap applies the infix operators, and they can
run user code:

- Infix `does` calls no `DOES` method, so an old-style blessed object
  of a user package does no role. A registered diagnostic thrown as a
  payload is the exception. Its class is registered, so `does` answers
  from its nominal roles (5.4).
- Infix `isa` calls an overridden `isa` method, which can answer
  anything, or die. On the probe build an object whose `isa` method
  recognises only the registered async timeout class tested true for
  that class and false for its registered parent, `Error::Async`.
- An override that dies leaves the catch, like any exception from a
  catch body.
- The entry snapshot fixes which candidates there are and their order.
  It does not fix the answers their methods give later. A statement
  between two traps can rebless a payload, and the second trap then
  sees the new class.
- `is CODE` never matches a thrown object. The reason is the route and
  not the object. A registered diagnostic passed to `die` as a bare
  reference still has its code, but it was reached as a payload, and
  `is` does not test a payload occurrence (7.1).
- Protection always comes from registry metadata, never from a
  payload's answers.

One reference can be reached both ways. It is listed once, and each
trap of an ordinary exception tests it both ways (5.2). Protected
matching never uses the payload route. An object that is both a payload
and a diagnostic node counts there through its node occurrence only.

A thrown object arrives with its `ERROR_USER_REFERENCE` carrier, whose
class is under `Error`. A trap for `Error` placed first therefore takes
the exception before a later trap for the object's class can. So a trap
for the object's class goes before a trap for `Error`, `Error::User` or
the diagnostic root.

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

#### The entry snapshot

Statements may sit before and between traps (6.6), and `conditions`
computes its list from the current contents (5.2). If each trap computed
the list afresh, a statement between two traps that edits the exception,
with `append` for example, could change which diagnostic a later trap
binds. With the protected rule below it could also change
whether the exception is protected and which family is selected. So the
catch decides all of this once. It fixes on entry:

- whether the exception is protected, and if so which family is
  selected;
- the protected candidates;
- for an ordinary exception, the `conditions` list that the traps test.

The catch holds references to its candidates. A trap can therefore bind
a diagnostic that the body has since detached from the exception. The
binding is what was thrown, and the exception shows the edit. The
`conditions` method is not changed by this. It still computes its answer
on every call, so a statement in the body that calls it sees the edit.

The promise is one entry decision, not one physical walk. The protected
walk and the ordinary walk have different rules and separate visited
state (5.2), and an implementation may run them as two passes.

The snapshot belongs to one catch, and nothing is recorded on the
exception. A later catch walks the data it receives, so an edit made in
this catch can change the decision of the next one. Storing an
exception, rethrowing it unchanged or delivering it to a second waiter
gives the same decision each time.

The tests for this are a catch that edits its exception before the first
trap and one that edits it between two traps. Each checks which
diagnostic was bound as well as which trap ran. Removing a root before
entry is tested separately from removing it after the snapshot. The
[design's Q1][design-protected] has the reasoning, which the
reconciliation [log](exception-model/hierarchy-final/log.md) records in
turns 2 and 3.

#### Protected exceptions

`Interrupt` and `Panic` are protected families (E17). Leaving `Error` is
half of the protection. A trap handles the whole exception, so with an
ordinary context around a cancellation, `isa XPerl::Diagnostic::Error`
would match the context and consume the cancellation. The other half is
a rule about the exception. The design's
[protected rule][design-protected] states it in full. In outline:

- The entry walk also looks for `Panic` and `Interrupt` diagnostics. It
  follows the order of 5.2 with one change: it descends into closed
  contents too. It skips annotations and their subtrees, and it inspects
  registered diagnostics only, never payload objects or parameters. A
  protected record that occurs only as a payload is not found. One that
  is also a diagnostic node is found through that occurrence.
- If it finds a panic, the panics are the candidates. Otherwise the
  interrupts are. If it finds neither, the exception is ordinary and
  the traps test the `conditions` list as described above. That list
  can be empty. A default trap handles an ordinary exception with no
  candidates, and it stays ineligible for a protected selection.
- A protected exception offers only its protected candidates. A trap is
  eligible if its `isa` target is the selected family or a registered
  subclass of it, or if its `is` target is a code whose class is in the
  selected family. A `does` trap, a trap for the diagnostic root and the
  default trap are not eligible. The first eligible trap that matches
  handles the whole exception.
- If no eligible trap matches, the catch rethrows the exception
  neutrally (6.6).

Three consequences belong in the documentation. A catch whose only trap
is a default rethrows a protected exception, while the same catch with
no trap swallows it, as `eval` does. A handler that wants everything
writes three traps: `isa XPerl::Diagnostic::Interrupt`,
`isa XPerl::Diagnostic::Panic` and the default. And `find_condition` and
`has_condition` do not apply this rule, while `is_protected` does
(5.3).

The `trap-flow` diagram in 6.6 shows this path from the snapshot to the
exit. The design's
[trap dispatch diagram](exception-model/hierarchy-final/trap-dispatch.svg)
shows the protected path alone, and its
[section 8][design-checks] lists the deliveries an
implementation has to get right.

### 6.5 Name resolution and compile-time checks

The operator decides what kind of name `TARGET` is, so nothing depends on
how the name is spelled:

1. After `is`, a name without `::` is a core code. It must exist in the
   catalog, or compilation fails with an unknown-code error. The trap
   stores the code's number and compares integers at run time.
2. After `is`, a name with `::` is a module catalog code such as
   `Example::EMPTY`. A module code has no number, so the trap keeps the
   qualified name as the code's identity. A catalog registers when its
   `define` call runs, and `define` takes a namespace whole, so a
   registered namespace is complete.
   - A code missing from a namespace that is already registered is a
     compile error. A caller that loaded the module with `use` is in
     this case.
   - A code in a namespace that is not yet registered is deferred.
     Inside the defining module's own file `define` has not run when
     the traps below it compile, unless it sits in a `BEGIN` block.
     `define` is a run-time call, so neither the end of the compilation
     unit nor the first entry to the sub guarantees that it has run,
     and neither is the check point. Deferred targets are checked when
     their namespace is registered.
   - If a target is still unresolved when its trap is reached, the trap
     is not treated as an ordinary miss, because a default trap below
     it would then consume the failure. The check comes before the
     eligibility test, so it is made for a protected exception as well
     as an ordinary one. The catch forwards the original
     exception neutrally (7.8) and reports the bad target, with its
     source location, as a separate diagnostic. It does not raise an
     error from the handler. That would replace the exception being
     handled (3.9), and a typo such as `is My::Queue::EMTPY` would turn
     some other failure into an unknown-code error.

   An author who wants the static check for a module's own codes
   defines the catalog in a `BEGIN` block:

   ```perl
   BEGIN {
       XPerl::Diagnostic::Catalog->define(
           namespace  => 'My::Queue',
           conditions => { EMPTY => { ... } },
       );
   }
   ```

   The tests are a typo followed by a default trap, a late successful
   registration, registration after interpreter cloning, and a fatal
   warnings policy.
3. After `isa`, the name is a package, resolved at run time like any
   `isa`. A name under `XPerl::Diagnostic::` that is not in the class
   registry is a compile error, since the registry is complete at build
   time. From the first public release a trap head accepts, among core
   diagnostic names, only classes of the projected tree (section 12).
   A core class name the redesign retires is rejected even while the
   class still exists, and the error names the old contract and the
   replacement ([design Q8][design-q8]). Otherwise each of the roughly
   400 classes due to go would be a promise, and a trap written against
   one would become a compile error a release later. The runtime
   registry and the regen inputs are authoritative for this check. The
   planning mapping is a comparison fixture. The rule covers names
   under `XPerl::Diagnostic::` only. Classes of a module catalog and
   user classes are outside it and stay usable.
4. After `does`, the name is a role. Targets under `XPerl::Kind::` must
   be known kinds.

`is` with a code from an `annotation` is a compile error, because it can
never match. `is` with a warning code is allowed, since fatalized warnings
are candidates; it draws no warning. `isa XPerl::Exception` and
`isa XPerl::DiagGroup` are compile errors: exceptions are never
candidates, and Python found the equivalent `except* ExceptionGroup`
ambiguous enough to make it an error.

Reachability uses the same default-on `syntax` warning that D5 added for
multisub clauses and `dispatch`. That warning is silent when it cannot
be sure, and the trap check keeps that rule. It works from registered
ancestry and the eligibility rules of 6.4, never from spelling alone. A
package name prefix implies no inheritance, so `isa A` before
`isa A::B` proves nothing about two user classes. A trap gets at most
one of the two warnings below, and neither is a reason to remove the
later arm. The unreachable proof takes precedence: a pair that has it
gets that warning, whatever the ancestry of the two targets.

Both checks ask about eligibility before they look at ancestry. An
earlier trap covers nothing for a selection it is not eligible for. So
`isa XPerl::Diagnostic` before `isa XPerl::Diagnostic::Interrupt` draws
neither warning, although the registry has the first as an ancestor of
the second. The root trap is not eligible for a protected selection,
and an interrupt node is a candidate only in one.

**Unreachable.** A trap is reported as unreachable when the registry
and the eligibility rules show that an earlier trap covers every
candidate it could match, payloads included. No assumption is needed
for these cases:

- a default `trap BLOCK` before an ordinary trap. A `does` trap and a
  trap for a user class are ordinary traps here. Neither can take a
  protected exception, and the default matches every ordinary one,
  whatever a payload's methods answer;
- `isa` on a diagnostic class before `is` on a code of that class or a
  subclass, since `is` never matches a payload;
- any other pair where the proof covers every candidate. A protected
  selection is one, because it has no eligible payloads.

The check uses eligibility, so a default before an
`isa XPerl::Diagnostic::Interrupt` trap does not make the later trap
unreachable.

**Covered.** For a registered parent class before `isa` of its child
class, and for a repeated registered `isa` target, there is no such
proof. An `isa` override defeats it (6.4). So does a statement between
the traps. On the probe build, in a two-variable catch, an object
blessed into `Before` failed `isa XPerl::Diagnostic::Error::Async`.
After `bless $v, 'After'`, where `After` inherits from the registered
async timeout class, the same object passed the parent test and the
child test. Neither package overrides `isa`. For these two cases the
warning reports what the registry does prove:

> The earlier trap covers every registered diagnostic node matched by
> this trap. A thrown object may still match here.

It points to both arms. It needs a known, nonempty set of eligible
diagnostic matches for the later arm, and proof that the earlier arm
covers them all. A registered diagnostic that was passed only as a
reference is a payload for this purpose. The warning is on by default
because putting a parent first can silently divert every diagnostic
meant for the child, and an author who expects the most specific arm to
win has little reason to enable an optional check.

**No coverage warning.** Role and user-class targets stay out of the
coverage warning, as earlier arm and as later arm. They are not out of
the unreachable warning: a default before either is reported, as
above.

- A trap whose target is a user class never covers a different target,
  and a repeated user class gives no proof.
- A `does` trap before an `isa` trap for one of the role's classes is
  not reported. The design's Q3 gives that pair as an example of an
  unreachable trap, and it needs this qualification: an old-style
  subclass of a registered `Timeout` class is `isa` the class and does
  not `does` the kind, so the `isa` trap is reachable.
- In the opposite order, `isa XPerl::Diagnostic::Error::User` followed
  by `does XPerl::Kind::Timeout` is reachable, because a plain async
  timeout has no carrier.

The tests are unrelated classes `A` and `A::B`, an `isa` override that
throws, a payload reblessed between two traps with lexical suppression
and with fatal `syntax` warnings, an ancestry change at import time, an
old-style subclass of a registered `Timeout` class, a protected trap
after a default, a `does` trap and a user-class trap after a default,
and the root class before a protected family.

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
  the labelled bare block (below).
- If control falls off the end of a catch body that contains at least one
  conditional trap, and none matched, the original exception is
  rethrown. This is E21 (a). E21 is open, and the next subsection shows
  the alternative. A catch with no traps keeps today's meaning. A catch
  whose only traps are defaults never rethrows an ordinary exception.
- A protected exception that no eligible trap matched is rethrown in the
  same way, whatever traps the catch has (6.4).
- `finally` runs in every case, after the catch and before a rethrow
  leaves the construct.

The rethrow is not `die $e`. It is the neutral forwarding of 7.8, made
from the hidden slots of 6.3: the same object with no added diagnostic,
the saved first catch value as the next `$@`, and the captured stack
unchanged. `__EXCEPT__` and `$SIG{__DIE__}` do not run again (E18).
Nothing handled it, so nothing should appear to
have touched it. This is C#'s `throw;` as opposed to `throw e;`, and the
unmatched remainder in Python's `except*`. Statements outside traps run
before the rethrow, which is how `log_failure` in the example sees every
failure, matched or not.

The rule has one effect that is not local. Adding the first trap to a
catch that used to swallow everything makes it rethrow what the trap
does not match. That is the intent, and the documentation must say it
next to the first example. Adding any trap, even a default, also makes
the catch pass on a protected exception that it used to swallow.

#### E21: the two rules side by side

Whether the rethrow on falling off the end should be implicit at all is
E21, which is open. Everything else in this section is written for (a),
the implicit rethrow. Under (b) falling off the end swallows, as a
plain catch always has, and the rethrow is written out. This is one
cancellation handler under each rule.

```perl
# E21 (a): implicit rethrow
try { await $task }
catch ($e) {
    trap ($d is ERROR_ASYNC_TASK_CANCELLED) { return }
    log_failure($e);
}

# E21 (b): explicit rethrow
try { await $task }
catch ($value, $exception) {
    trap ($d is ERROR_ASYNC_TASK_CANCELLED) { return }
    log_failure($value);
    $exception->rethrow;
}
```

The explicit form needs the two-variable catch. The first catch
variable can be a thrown object, and `rethrow` is a method of the
exception (7.8). The last column of the table is the (b) handler with
its `rethrow` statement left out.

| Input | (a) | (b) as written | (b) without the `rethrow` |
| --- | --- | --- | --- |
| An unrelated ordinary failure | no trap matches; logged; rethrown at the end | logged; rethrown by the statement | logged; swallowed on falling off the end |
| A panic, which no trap here names | no eligible trap; logged; rethrown at the end | logged; rethrown by the statement | logged; still rethrown at the end, by the protected rule |
| The cancellation | the trap matches and returns | the same | the same |

The protected rule reads differently under each option.

- **(a).** An exception that no trap handled is rethrown when control
  falls off the end of a catch with a conditional trap. A protected
  exception that no eligible trap handled is rethrown there whatever
  traps the catch has. The two cases agree.
- **(b).** Falling off the end handles an ordinary exception. A
  protected exception that no eligible trap handled is still rethrown
  there, from the saved values of 6.3, as under (a). One fall-through
  then has two outcomes, and the documentation has to state the
  difference.

The examples in this proposal are counted by what changes on a miss.
Five handlers in 6.1 and 6.7 have traps, and all five fall off the end
when no trap matches. Under (b) each swallows the ordinary failures it
does not name unless it takes the two-variable catch and ends with
`$exception->rethrow`. Their matched paths do not change: a trap block
that returns, or yields a value, leaves the catch the same way under
both rules. The two plain catches, the query in 6.1 and the
`is_protected` handler in 6.7, have no trap. They keep the exits they
have today under either rule.

The flow chart at the head of this section draws both variants, and
they differ only at the exit for an ordinary exception.

#### Leaving a catch early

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

The first release adds no labels (E22). The labelled bare block is the
documented idiom, and under E21 (a) a default trap already finishes a
catch as handled.

An earlier draft gave every `try` block an implied label `TRY` and
every `catch` block an implied label `CATCH`. The review found that the
control paths this needs do not exist:

- `last TRY` needs two exits. `pp_leavetrycatch` only calls `pp_leave`,
  and `pp_poptry` is what leaves the eval.
- The unwind helper pops frames before `pp_last` looks at what it
  found. A rejected `next CATCH` would already have crossed a catch or
  run cleanup.
- There is no free context type for a catch body.
- An implied label can shadow a user's loop. `last TRY` inside a try
  body leaves a user's loop labelled `TRY` today, with no exception
  raised. Under the draft it would end the try block instead, so the
  change reaches the success path. `last CATCH` changes meaning in the
  same way while a failure is being handled.
- The gate was the feature that enables `trap`, yet the labels branch
  was meant to land first.

If `CATCH` is added later, it needs its own gate, a recorded
continuation, validation before unwinding, and `next` and `redo` left
free to find the user's loop.

An exception thrown inside a trap block leaves the catch like any other
exception from a catch body. Later traps in the same catch do not see it,
which is also Python's rule for sibling `except*` clauses. Because a trap
handles the whole exception, there is no reason for Python's ban on
`return`, `break` and `continue` in `except*`; that ban exists because
other clauses may still be pending for other parts of the group.

### 6.7 Examples

Each example with a trap relies on E21 (a) for the ordinary failures it
does not name. Under (b) each needs the two-variable catch and
`$exception->rethrow` as its last statement (6.6). The last example is
a plain catch and is the same under both rules.

The `perlasync` idiom becomes:

```perl
try { await $task }
catch ($e) {
    trap ($d is ERROR_ASYNC_TASK_CANCELLED) { return }
}
```

The code's class is in the protected `Interrupt` family, so this trap is
eligible for a cancellation. An `isa XPerl::Diagnostic::Error` trap in
its place would not match one.

A user exception hierarchy, with classes and roles mixed:

```perl
try { $client->call(@args) }
catch ($e) {
    trap ($err isa My::Client::Error::Auth) {
        reauthenticate();
        return $client->call(@args);
    }
    trap ($d is ERROR_ASYNC_TASK_TIMEOUT) {
        warn "timed out after ", $d->params_by_name->{seconds}, "s\n";
        undef;
    }
    trap ($d does XPerl::Kind::Timeout) {
        warn "timed out\n";
        undef;
    }
}
```

The exact code is selected where `seconds` is read, and the role gets a
generic message. The kind promises no parameter (5.4): the async I/O
timeout has no `seconds`, and a user object that does the role may have
no `params_by_name` method. Reading the parameter on any `does` match
could raise a new failure in place of the one being reported.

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

Declining a protected exception without `trap`, in code that keeps a
plain catch:

```perl
try { await $task }
catch ($value, $exception) {
    $exception->rethrow if $exception->is_protected;
    log_failure($value);
}
```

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
  syntax is built on it. `split` is itself not in the first release,
  because four of its rules are still undefined (7.5).

If aggregate failures become common, for example from a `collect` that
reports every failed input, the design can grow a `trap*`-style clause
whose semantics are "handle the subgroup that `split` selects, rethrow
the rest". That is E5.

**Review recommendation for E5.** Give XPerl a general exception group.
A producer can make a diagnostic a member when it represents an independent
failure. A member can also be another group. Keep the catalog code, typed
parameters, severity and source location on each diagnostic. Give a group
that needs a heading its own catalog entry, so the renderer can translate
both the heading and its members when the caller chooses a language.

Consider a tool that reads patterns from files and compiles them. For a
single bad pattern, a subject such as `Error::Regexp` lets the caller
report invalid input without enumerating every regexp compiler code.
A file-open error from the same operation can propagate to the caller.
If a batch contains two bad patterns and one unreadable file, a
Python-style arm for regexp errors would run **once**, receiving both
pattern failures. A later I/O arm could handle the file failure.
Each arm takes its matches from the remainder in source order. Splitting
preserves the nesting of batches on each side, and any unhandled members
propagate after the arms finish.

Suppose the bad pattern came from a module loaded by `require`. The
module name explains where the compilation failed, and a hint can point
to the offending character. Both belong with that failure when it is
selected or rethrown. Only group membership introduces another failure
for an arm to handle. Keep the cause and hint as structured diagnostics
so the renderer can explain them in the requested language.

This gives E5 two decisions. The first is whether ordinary `trap` should
partition an explicit group this way or whether partial handling takes
a separate spelling. The second concerns task groups. Under 8.3 a joiner
receives the first failure and the group report records cleanup failures.
A task group could instead collect independent failures as members.
Cancellation of siblings in response to the first failure is a consequence
of that failure. A compile batch can exercise general groups and `split`
while the task-group delivery policy is considered separately.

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
my $d = XPerl::Diagnostic->new(
    'ERROR_ASYNC_TASK_TIMEOUT', params => { seconds => 5 }
);
my $e = XPerl::Exception->new($d, @more);
XPerl::Exception->throw(
    'ERROR_ASYNC_TASK_TIMEOUT', params => { seconds => 5 }
);
```

- The signature is `new(CODE, params => {...}, location => ...)`.
  Catalog parameters travel in their own bag, so an option name cannot
  collide with a parameter name. 7.4 dropped `cause =>` for that
  reason, and a flat list with an optional `location` had the same
  fault. Every new interface that takes options as well as parameters
  uses the same bag. `find_diagnostic` keeps its flat list. The test is
  a catalog with parameters named `location`, `params` and `cause`.
- The location is the caller's, with an optional explicit `location`
  for wrappers (XStats and XBench need this today and call the private
  `_capture`).
- Severity, kind, class and roles come from the catalog. Callers cannot
  set them, which keeps `does` and `isa` trustworthy.
- Constructing a record and raising a valid failure are separate
  steps. `XPerl::Diagnostic->new` builds a record of any catalog code,
  core or module, that is not a `RENDER` format, and validates its
  parameters against the catalog types. `XPerl::Exception->new` and
  `throw` then check that the roots form a legal failure. Not every
  record does: an annotation alone violates 5.1, and a warning thrown
  alone would reach a catch with no ordinary candidate. Regen describes
  the public parameter types and the legal root shapes (5.1). The
  private constructor implements only some parameter types today and
  rejects references. An invalid combination is rejected with a catalog
  diagnostic. The tests cover annotations, warnings, forged classes and
  module-only names.
- `new` and `throw` refuse a code in either protected family (E10).
  The design says `Interrupt` and `Panic` are owned by the core, and a
  module requests cancellation through the task API. A protected record
  that code has caught can still be forwarded, appended or derived. If
  a scheduler ever has to originate a cancellation outside the task
  API, it gets a dedicated factory.
- The `_from_code` allow-list goes. It protected nothing that parameter
  validation does not, and it broke `XPerl::Fork` until `72d1af6b01`
  added the missing code.
- Python lets user code raise `TimeoutError` or any built-in exception
  directly. I recommend the same for ordinary core codes, so that
  libraries can report the conditions the core would (E10).
- `XPerl::Diagnostic::Catalog` already has `diagnostic`, `exception` and
  `emit` for module codes. They become thin wrappers over `new` and
  `throw`, so there is one construction path.

#### `die $diagnostic`

`die` is Perl's verb for throwing, so people will write
`die XPerl::Diagnostic->new(...)`. A diagnostic passed to `die` is a
reference payload, today and under this proposal (E19). The exception
holds an `ERROR_USER_REFERENCE` carrier, and `$@` and a one-variable
catch get the diagnostic itself. There are two spellings, and they mean
different things:

```perl
die $d;                             # pass the reference
die XPerl::Exception->new($d);      # raise a validated root
```

Code can already receive a diagnostic as its catch value without the
new constructor: from the module catalog's `diagnostic` method, or from
a record taken out of a caught exception. On the probe build both give
a one-variable `catch ($e)` and `$@` the diagnostic itself, so
`$e->code` works. Building an exception around the diagnostic instead
would change that value. It would also have no answer for a Note or a
lone warning, which cannot be a fatal root.

The consequence for matching is that `is CODE` cannot see the record.
It still has its code, but it is reached as a payload, and `is` does
not test a payload occurrence. `isa` still matches the payload through
the operator, and
`does` through its nominal role (6.4). A protected record passed as a
bare payload does not make its carrier protected. So this never
matches, and nothing at run time says so:

```perl
try {
    die XPerl::Diagnostic->new(
        'ERROR_ASYNC_TASK_TIMEOUT', params => { seconds => 5 }
    );
}
catch ($e) {
    trap ($d is ERROR_ASYNC_TASK_TIMEOUT) { ... }
}
```

The only root is the `ERROR_USER_REFERENCE` carrier. The same miss
exists today: `has_diagnostic` is false after `die $d` for a module
catalog diagnostic and for a caught timeout record.

The direct spelling `die XPerl::Diagnostic->new(...)` therefore draws a
`syntax` warning at compile time. It is on by default and can be
suppressed lexically. The reader can see both the construction and the
throw at the reported line. The warning explains that this passes a
reference, and suggests `XPerl::Exception->throw(...)` or
`die XPerl::Exception->new($d)` for a validated root. It describes the
spelling and does not claim to know what a method will return. The
check is local to that expression.

`die $d` on a variable stays silent at run time, and there is no
opt-in run-time check. Two results from the probe build decide this:

- The ordinary warning path can replace the throw. With an
  uninitialized-value warning just before `die $d`, a fatal category
  delivered `ERROR_FATALIZED_WARNING_WRAPPER` and a dying `__WARN__`
  hook delivered `ERROR_USER_TEXT`. The record reached neither catch.
- The warning would fire in the wrong place. A forwarder written as
  `catch ($e) { die $e }` passes a record on unchanged, and its author
  did not choose what it received.

The tests are the direct spelling, the explicit exception constructor
and a generic `die $d` forwarder, each with ordinary, suppressed and
fatal `syntax` warnings. In the fatal case compilation of the direct
form stops before the throw runs.

The C side needs the same thing for XS: a documented function that builds
and throws a catalog diagnostic with named parameters. That item is
already in `perl-core-structured-errors.md`.

### 7.2 Exception-level `derive`

`$exception->derive(\@roots)` returns a new exception with the given
roots, the same stack and origin, fresh delivery state and `thrown`
cleared. It is the primitive under `split`, `context` and `with_note`,
and it replaces `_with_context`.

The copy made by `die $exception` (8.3, E6) needs the same operation
earlier than the public method. A private copy primitive lands in
phase 1, ahead of the rethrow branch, and the public `derive` can stay
in phase 3 (section 10).

### 7.3 Notes

PEP 678's `add_note` was added because libraries kept wrapping exceptions
just to attach text. XPerl already has Note diagnostics; it lacks a way
for user code to add one without a catalog entry.

```perl
die $exception->with_note("while loading $config_file");
```

`with_note` returns a derived exception that carries a `NOTE_USER_TEXT`
annotation, which renders in both styles and serializes like any note.
It does not change the exception it is called on (E7). `await` hands
every waiter the stored object, so a handler cannot tell that its
exception is shared, and a method that mutated it would reproduce the
fault E6 removes (3.8).

Throwing the result is a new throw. A derivative has `thrown` cleared
(7.2) and `rethrow` refuses it (7.8), so
`$exception->with_note(...)->rethrow` is an error. The test is that a
second waiter sees neither the note nor a changed delivery state.

### 7.4 Context wrapping

anyhow's `.context()` is the most-liked part of Rust error handling:
wrap an error in a higher-level message without losing the source.

```perl
die $exception->context('MyApp::CONFIG_LOAD', params => { file => $path });
```

`context` returns a new exception whose single root is a new diagnostic
of the given code, containing the original roots. It does not change
the original. The code here is a module code. A name without `::`
would be a core code (6.5).

Whether an outer `trap` can still select the original failure is decided
by the relation of the code, not by the call. If the code is declared
`context`, `conditions` sees through it. If it is a plain `condition`,
its contents are closed: the cause is rendered in annotated output and
JSON, so nothing is lost for debugging, but it is not a candidate and
callers cannot come to depend on it.

Protection is the one thing a closed code cannot hide (6.4). If the
wrapped exception carries a panic, a trap that names the family still
matches it, while the ordinary view does not show it:

```perl
# My::WORKER_FAILED is a plain condition, so its contents are closed.
try { die $panicked->context('My::WORKER_FAILED') }
catch ($value, $exception) {
    # false: the panic is inside closed contents
    my $seen = $exception->has_condition(isa => 'XPerl::Diagnostic::Panic');

    trap ($p isa XPerl::Diagnostic::Panic) { ... }    # matches the panic
}
```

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

[Section 14](#14-which-failures-can-a-handler-separate) proposes splitting only explicit group members.

```perl
my ($timeouts, $rest) = $e->split(does => 'XPerl::Kind::Timeout');
```

`split` is not in the first release. The rules below are the draft, and
the review found four gaps in them, listed after the rules. They are
settled before `split` is offered.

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
  free-standing warnings, describe the exception as a whole. They are
  copied to each result that holds a selected occurrence, as Python
  copies the traceback, cause and notes to both. A side with no
  selected occurrence gets none of them and is undef. PEP 654 has no
  equivalent case, because a Python group holds nothing but exceptions.
- Shared subtrees appear in each result where they occur. Nothing is
  deep-copied.
- Either result can be undef when it would be empty.

The gaps, and what the rules have to say before `split` ships:

- The draft copied root annotations and free-standing warnings to both
  sides. If every candidate matched, the remainder then held only notes
  and warnings, which is not a legal failure (7.1). The rule above now
  builds each side from its selected occurrences and copies those roots
  only to a side that has one. What is still to be written is the test.
- A wrapper can match after its payload failed the selector. Wrapper
  selection has to be specified.
- A shared node can sit under a matched context and under an unmatched
  one. Closed contents stay with their owner.
- With a code reference as the selector, the identity of what it is
  called with, and how many times, are not stated.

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
- `text` is now documented as another name for `render`, and `light`
  and `context_follows_index` as internal compatibility fields
  (`4e51f0f0c6`, 3.10).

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
parameter. The same shape serves `NOTE_SUPPRESSED_FAILURE` in 8.3, and
the note that ties a collateral cancellation to the failure behind it.
The note is not a candidate, so handlers are unaffected. Legacy
rendering does not show it, so existing output stays the same. An
explicit cause is what `context` (7.4) is for (E11).

A note that carries an exception adds an edge that nothing checks
today. `append`'s cycle check looks at contents only. A cleanup can
throw the primary itself, and two exceptions can refer to each other
through notes. The edge is a strong reference, so the first exception,
its stack and any thrown payload live as long as the second, and a
retry loop that translates errors builds a chain without bound. These
rules are specified before any such note ships. Without them the
handling note is deferred (E11).

- **Episodes.** The rules say when a new handling episode starts.
- **Exclusions.** Neutral forwarding records nothing. A self link and a
  back edge are not recorded.
- **Cycles.** Insertion checks for a direct and an indirect cycle,
  through notes as well as contents.
- **A bound on history.** Retained history is bounded at insertion,
  with a defined truncation marker. A depth limit in rendering is not
  enough, because it leaves every edge alive.
- **Payloads.** The note takes no second reference to a thrown payload.
- **Repeats.** The rules say what a repeated reference prints.
  Rendering and JSON guard by identity.
- **Sharing.** A note is never attached to an exception that other
  holders already have. Attaching a cleanup note to a group's primary
  would be the fault of 3.8 made by the core. Until the sharing rule
  exists, cleanup information stays in the existing group report (8.3).

The note is built by one phase 1 branch, which owns its catalog code,
ownership, cloning, cycles, and annotated text and JSON (section 10).
The F1 change and the handling note both depend on it.

The tests are a shared primary, reciprocal failures, a dying `finally`,
a `DESTROY` counter on a payload in a long translation loop, and
cleanup that throws the primary. The identity checks in
`t/op/async_group.t` for the group's primary and its cleanup failures
are preserved.

### 7.8 Neutral rethrow

```perl
catch ($value, $exception) {
    log_failure($exception);
    $exception->rethrow unless mine($exception);
    ...
}
```

`rethrow` forwards a caught failure. It continues the propagation of an
exception as if the handler had not caught it: it throws the same
object, adds no diagnostic and keeps the captured stack. The hooks do
not run again (E18).

It is the second of the three kinds of delivery in 2.4, and the
proposal keeps the three apart:

| Delivery | Spelling | Hooks | Added to the exception | Stack |
| --- | --- | --- | --- | --- |
| First delivery | `die` or `throw` of an exception never delivered, which includes a fresh derivative, or the first `await` of a stored exception never delivered | run | nothing | captured |
| Forwarding a caught failure | `$exception->rethrow`, the unmatched exit of a catch (6.6), `await` of a stored exception already delivered | do not run | nothing | kept |
| A deliberate new throw | `die $exception` with an exception already delivered | run again | a rethrow note, on a copy (E6) | kept on the copy |

The last row and the first can both be spelled `die $x`. What differs
is the delivery state of `$x`. Throwing a caught exception again is a
new throw of an old failure, and it is recorded. Throwing the result of
`derive`, `context` or `with_note` is the first delivery of a new
exception, and nothing is added to it.

`rethrow` tests the completed-delivery state of the exception. Calling
it on an exception that was never delivered is an error. A derivative
has fresh delivery state (7.2), so the result of `derive`, `context` or
`with_note` is thrown with `die`. An uncaught fatal exception is still
reported once, however many handlers forwarded it. The tests check
hooks, replacement, origin and stack on all three kinds.

This is Python's bare `raise`, C#'s `throw;` and Raku's `.rethrow`, which
its documentation says "is different from `throw` in that it preserves
the original backtrace". It repairs the first thing `die` cannot do
today (3.8), rethrowing without leaving a mark.

The second, rethrowing from a handler that has only a thrown object in
its catch variable, needs more than the method. `${^ERROR_OBJ}` is
empty inside a catch (2.4), and `$e->rethrow` on a first catch variable
that holds a thrown object dispatches to that object's own class. The
limitation is on a projection that is not the canonical exception. A
text failure projects the exception itself, and there `$e->rethrow`
works in a one-variable catch. A handler seldom knows which it will
receive, so every explicit rethrow in this proposal uses the
two-variable catch and calls the method on the second variable, as
above. A one-variable catch that holds a thrown object can forward its
exception only through the unmatched exit of a catch with traps, which
rethrows from the hidden slots (6.3). For an ordinary exception that
exit is available under E21 (a) and not under (b). A protected
exception that no eligible trap handled leaves by it under both.

The two forms can give the next handler different compatibility
values:

- The unmatched exit of a catch rethrows with the first catch value it
  saved on entry. The next handler gets the same `$@` projection even
  if the body edited the exception.
- An explicit `$exception->rethrow`, in the catch or later outside it,
  has no saved value. It projects from the exception's current roots,
  as every delivery does. That is the same value unless a handler
  changed the top-level roots in between. If one appended a reference
  carrier to an exception that had none, the next handler's `$@` is
  the carrier's object. A carrier appended after an existing one
  changes nothing (2.4).

`die $exception` keeps its meaning: a deliberate new throw of an old
exception, recorded with a rethrow note. `PROPAGATE` makes the copy
that carries the note (E6), and the caught object is left alone. The
same applies on the argumentless path, where a bare `die` rethrows an
exception held in `$@`.

## 8. Interplay with the rest of the language

### 8.1 `dispatch`/`on` and D14

D14 is withdrawn (`b6682bd7a3`). Dispatch is for the shape of data, and
a thrown object is data, so a class-qualified shape already works on
the compatibility value. A special predicate for exceptions duplicates
`trap`, and its name (`Diagnostic`) reads as a class. If dispatch later
wants exception shapes, they should be built on `conditions`, not on
`has_diagnostic`. Guards can call `has_condition`.

The predicate has two replacements, and neither is a shape. It took an
`XPerl::Exception` and called `has_diagnostic(CODE)` on it. Code that
wants exactly those semantics calls the raw query itself, and ordinary
handling of a diagnostic uses a trap (6.1).

The example below is a different case, and it is here for the shape.
The predicate could never select an object such as `My::Error`
directly. A class-qualified shape on the compatibility value can:

```perl
class My::Error { field $code :param :reader; }

try { die My::Error->new(code => 404) }
catch ($value, $exception) {
    dispatch ($value) {
        on (My::Error { '$code' => 404 }) { not_found() }
        on (_)                            { $exception->rethrow }
    }
}
```

A field of a `class` is named with its sigil, `'$code'`. The shape
`My::Error { code => 404 }` is for a blessed hash whose key is `code`.
Against the `class` above it does not match, as a probe confirmed. The
last clause is a fallback. Without one a miss makes `dispatch` throw
"No matching clause", which replaces the exception being handled.

Two rules are shared on purpose: the default-on `syntax` warning for
unreachable clauses (6.5), and, when guards arrive, the dispatch guard
syntax (6.8).

### 8.2 Multisubs

A multisub that finds no candidate throws `ERROR_RUNTIME_MULTISUB_NO_MATCH`
(class `Error::Dispatch::NoMatch` today, `Error::Call` in the design's
mapping), which `trap` selects like any code.
`XPerl::Diagnostic::_multisub_no_match` should move behind the public
constructor once 7.1 exists. Nothing else changes.

### 8.3 Async

- **Await.** `await` raises the task's stored exception, the same object
  for every awaiter. Which of the three kinds of delivery that is
  depends on the stored exception (2.4, 7.8). It is a first delivery
  for a fresh rejection or cancellation, and forwarding for an
  exception that was already delivered. An `await` is never the
  deliberate new throw. With `trap`, the common "handle this, rethrow
  the rest" case no longer calls `die $e`, so it no longer mutates the
  shared object. Today an explicit `die $e` mutates it. Three fixes are
  possible. Each
  `await` of a failed task can hand out `$stored->derive`. Rethrows can
  stop being diagnostics and become a propagation trace beside the
  stack. Or the rethrow itself can copy: `PROPAGATE` returns a derived
  exception that carries the note, and the caught object is left alone.
  I recommend the third (E6), built on the private copy primitive of
  7.2. `pp_die` already throws whatever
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
  annotated output and JSON wherever the exception travels. That waits
  for the sharing rule of 7.7. The group's primary is an object its
  joiners already hold, and attaching a note to it would mutate a
  shared exception. Until the rule exists, cleanup information stays in
  the group report. They are
  not candidates: the group failed because of the first failure. Python's
  `TaskGroup` aggregates every failure into an `ExceptionGroup`, and
  Trio's experience with strict groups is that everyone then has to
  handle groups everywhere. First-failure semantics with suppressed
  annotations keep `trap` simple.
- **Collateral cancellation.** When a member fails, the group cancels
  its unfinished members with that same exception. A probe on
  `a7eca9b923` showed that the joiner and a waiter on a terminated
  sibling both receive the one object, with no cancellation diagnostic
  in it. A supervisor that restarts a worker on any `Error` would then
  restart a worker the group has just stopped. Yves decided (F1) how
  this changes ([design Q1][design-q1-f1]). The whole rule is:
  - The group keeps its first failure for its joiners, and the first
    token request is retained.
  - Only an ordinary winning primary is converted. `Task::Group::_cancel`
    then passes each collateral victim a cancellation that refers to
    the primary through a note.
  - "Ordinary" is decided by the whole protected rule of 6.4, the walk
    behind `is_protected`. A test for an `Interrupt` root or for the
    note link is not enough. Neither finds an interrupt or a panic
    inside the closed contents of a subgroup's failure.
  - A primary that is already protected is reused as it is, including
    when a subgroup is terminated. This avoids nesting cancellations
    and keeps a panic visible. Both walks skip the note, so a panic
    converted to a cancellation would vanish from every sibling's
    waiter.
  - `_cancel` hands the primary to a member on two paths, `cancel` and
    the private retirement that follows a failed `cancel`. Both make
    the same decision.
  - A note never promotes the failure it links to into the victim's
    protected set.

  For an ordinary winner this changes the identity of the sibling's
  exception. For a protected winner the sibling's waiter keeps
  receiving the primary itself, as today. A direct
  `$task->cancel($reason)` still publishes the reason it was given, so
  a caller that passes an ordinary exception gets an ordinary outcome.
  The note is the shape of 7.7 and is built by the phase 1 branch named
  there, with its catalog code and lifetime rules. The tests take an
  ordinary, an interrupt and a panic primary through a subgroup, and a
  cleanup that throws.
- **Cancellation and timeouts.** `ERROR_ASYNC_TASK_CANCELLED` moves to
  `Interrupt::Cancelled`, so a trap for `Error` and a default trap no
  longer handle it (6.4, E17). A cancelled task itself sees no
  exception: `XPerl::Task::cancel` closes the suspended fiber and its
  `defer` blocks run, so cleanup belongs in `defer`. The exception goes
  to the task's waiters. A missed deadline stays an `Error`. The two
  timeout codes get the `Timeout` kind, and `Task::Group::shutdown`,
  whose helper tests the timeout code with `has_diagnostic` today, can
  use `has_condition` instead. If closing the fiber fails, the waiter gets
  the cleanup failure in place of the cancellation.
- **Unobserved failures** are reported from the stored exception; no
  change.

### 8.4 `$@` compatibility

`trap` does not touch `$@`, `${^ERROR_OBJ}` or the catch variables. Both
globals are already clear when a catch body runs (2.4), which is why
the catch saves the exception and the first catch value itself (6.3). A
rethrow from an unmatched catch gives the next handler that saved
value: a thrown reference arrives as the same reference, even if the
body edited the exception. An explicit `rethrow` projects from the
current roots (7.8).
`$SIG{__DIE__}` handlers see the exception once, at its first delivery,
and not again when an unmatched catch passes it on.
`eval` has no traps; `eval` users keep `$@` and the new methods.

`eval`, a plain `catch` and Try::Tiny still swallow a cancellation or a
panic. `$exception->is_protected` is the query for them (5.3). It needs
the canonical exception, which `eval` users read from `${^ERROR_OBJ}`
before another `eval` clears it.

### 8.5 User-thrown objects

A thrown object is the first candidate. `isa` and `does` work on it as
ordinary Perl operators, so an `isa` override of its class runs during
matching (6.4). `is` never matches it. An object of a user package has
no code. A registered diagnostic thrown as a reference has one, but it
is reached as a payload, and `is` does not test a payload occurrence.
That diagnostic does its nominal roles all the same, where an
old-style object of a user package does no role.
Its package cannot make an exception protected: the protected rule of
6.4 looks at registered diagnostics only.
Many CPAN exception classes keep their own cause: Throwable's
`previous_exception`, Mojo::Exception's chained errors, and others.
`conditions` does not follow them. Calling further methods of a thrown
object during matching would run more user code in the middle of
exception handling, and the conventions differ. If there is demand, the
Go way is a declared
protocol, a role such as `XPerl::Exception::Role::Wraps` with a `wrapped`
method that `conditions` calls (E12).

Exception::Class users have `caught('Class')`; Throwable users have
`$e->isa(...)`. Both keep working, and `trap ($e isa Class)` is the
native spelling of the same test.

### 8.6 Hooks and warnings

`__EXCEPT__`, `__WARN__` and `__DIE__` are unchanged. `conditions` is
available inside them. A warning-only exception never reaches a catch,
so `trap` never sees one unless it was fatalized. A hook that only
observes a failure does not consume it, so it has no need of
`is_protected`.

### 8.7 Cost

`conditions` is computed on demand. A catch with traps makes one entry
decision (6.4). That can take two passes over the exception, since the
protected walk descends into closed contents and keeps its own visited
state (5.2). Neither pass visits a shared subgraph once per path. The
protected pass visits a node once, and the ordinary pass once for each
value of the wrapper flag it is reached under, so at most twice. An
`is` test of a core code against one candidate compares one integer. A
single root can yield many candidates, so a trap makes at most one
comparison for each. The relation
and role tables are generated constant data, a byte per code for the
relation and a small bitset or index list for roles. None of this has
been measured. The design asks for measurements of role lookup, late
registration by modules and interpreter cloning before any claim about
speed.

## 9. Open decisions

Read E3, E5, E17 and E21 alongside [section 14](#14-which-failures-can-a-handler-separate), which revisits them together.

E1. **Keyword and feature.**
Options: `trap`; `when` (Raku, but Perl's `given`/`when` history makes it
a poor choice); `on` (already dispatch's); `except` or `rescue` (other
languages' top-level clause, not a nested one). Feature name: `trap` on
its own, or part of `try`.
*Recommendation:* `trap`, feature `trap`, in the `xperl` bundle. A
separate feature keeps Test::Trap's exported `trap` working for code that
does not enable it. `perltrap` already uses the word for a pitfall, so
the documentation for the feature belongs in `perlsyn` and `perlexcept`
and not in a page of its own with that name. `trap BLOCK` is also
Test::Trap's call syntax, so Test::Trap and existing `use xperl`
callers are tested under the feature before it is on by default.
Recognising the keyword only inside a catch would help callers outside
one, at the cost of the misplaced-trap diagnostic of 6.2. Either way,
an explicitly qualified call to a sub named `trap` must still work
inside a catch.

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
*Recommendation:* (a) until aggregates are common in practice. `split`
itself waits for the rules listed in 7.5.

E6. **Rethrow and shared exceptions.**
Options: (a) per-awaiter derived copies; (b) a propagation trace outside
contents, like Zig's error return traces; (c) leave as is and document;
(d) copy on rethrow: `die $exception` throws a derived exception that
carries the rethrow note.
*Recommendation:* (d), plus making the rethrow note an annotation. The
copy is made on a deliberate repeat `die`, and it follows the private
copy primitive in the plan (7.2).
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
*Recommendation:* return a derived exception, thrown with `die`. The
method is `with_note` (7.3). Changed by the joint review; the earlier
recommendation was to mutate. A handler cannot tell that its exception
is shared, so a mutating method would reproduce the fault E6 removes.

E8. **Role vocabulary, and where roles attach.**
Options for attachment: (a) per code, with `does` special-cased for
diagnostic instances; (b) per diagnostic class, inherited by subclasses.
The review chose (b), where the first draft had (a), and proposed a
vocabulary of eight roles.
*Settled by the hierarchy design.* Roles attach to registered classes.
Where two codes of one subject need different roles, the class that
combines subject and kind is generated by rule, not split off by hand
([Q3][design-q3]). One kind ships, `Timeout`, and each
later kind needs a written contract and a producer review
([Q2][design-q2]). `Cancelled` and `Internal` became families (E17),
and `Transient` was dropped. Section 5.4 has the outline, with the
bootstrap and enumeration tests the nominal kind roles need.

E9. **Parameter-dependent roles** such as an errno-derived kind.
*Settled by the hierarchy design:* deferred. `errno` stays a parameter.
When a producer needs it, a reviewed table chooses a registered subclass
of the code's class at capture, as PEP 3151 did, so that roles stay a
property of the class ([Q3][design-q3]).

E10. **May user code construct core codes?**
*Recommendation:* yes for ordinary codes, with parameter validation, as
Python allows raising built-in exceptions. `new` and `throw` refuse
both protected families. The hierarchy design says `Interrupt` and
`Panic` are owned by the core and that a module requests cancellation
through the task API, and `$task->cancel` already produces a
cancellation. A caught protected record can still be forwarded,
appended or derived. If a scheduler must originate a cancellation
outside the task API, it gets a dedicated factory (7.1).

E11. **Recording the exception a handler was handling.**
Options: (a) annotation as in 7.7; (b) nothing; (c) a candidate cause.
*Recommendation:* (a), with the rules 7.7 lists for a note that carries
an exception. Without those rules, defer it.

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
*Done.* `b6682bd7a3` on `xperl/main` withdrew the predicate with its
docs, its test and its perldelta entry. Section 8.1 says what replaces
it, and shows the shape form for a thrown object.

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
The hierarchy design keeps the closed default and adds one exception to
it. The walk that decides whether an exception is protected descends
into closed contents, so a module that wraps a cancellation or a panic
in a closed condition cannot hide it (6.4). The cancelled `require`
above is then protected whatever the relation of the load code.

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
would catch it. Python had the same arrangement and changed it in 3.8,
moving `CancelledError` under `BaseException`, because broad handlers
kept swallowing cancellation.
Options: (a) leave it; a plain `catch` swallows everything already;
(b) move cancellation, and perhaps `Error::Internal`, out from under
`XPerl::Diagnostic::Error` into a sibling family that broad `Error`
traps do not match; (c) keep the classes and warn when a default or
`isa XPerl::Diagnostic::Error` trap appears in an `async` sub.
*Settled by the hierarchy design:* (b), with two sibling families and a
dispatch rule ([Q1][design-q1]). Cancellation moves to
`Interrupt::Cancelled`. Interpreter faults that can unwind move to
`Panic`. Both families are protected: only a trap that names the
family, a subclass or one of its codes can handle an exception that
carries one outside its annotations (6.4). A plain `catch` and `eval`
catch everything as before. Yves decided two points that the designers
left open. When a group's winning primary is ordinary, a waiter on a
sibling that the group terminated receives a protected cancellation
with a note. A winning primary that is already protected is reused as
it is on both paths, including an interrupt or a panic inside a closed
subgroup failure ([F1][design-f1], 5.5 item 6, 8.3).
All 283 codes of today's `Error::Internal` branch are audited before
`trap` ships, and a code moves to `Panic` only when the interpreter's
own invariant is at risk and the failure can unwind
([F2][design-f2]).
The item needs three things from this proposal: the whole F1 rule, so
that a panic is not turned into a cancellation (5.5 item 6, 8.3),
`is_protected` for code that cannot use `trap` (5.3), and the F2 audit
as a gate before `trap` is exposed (section 10).

E18. **Hooks on a neutral rethrow.** Added in review.
Today `die $exception` runs `$SIG{__DIE__}` again, and `await` forwards
a failure whose delivery is complete without running any hook.
Options: (a) `rethrow` and the implicit rethrow run no hooks; (b) they
run `__DIE__` again, as `die` does.
*Recommendation:* (a), for the neutral forwarding of a completed
delivery. The exception was announced when it was first delivered, and
nothing new has happened. A first delivery still runs the hooks. That
includes the first `await` of a task rejected or cancelled with an
exception that was never delivered. A task that stores an exception
already delivered forwards it on every `await`, the first included
(2.4).

E19. **`die $diagnostic`.** Added in review.
Options: (a) keep wrapping a diagnostic as a thrown reference; (b) build
an exception whose root is the diagnostic.
*Decided:* (a), against the earlier recommendation of (b). Yves
confirmed it on 2026-12-15. `die $diagnostic` keeps passing the
reference. The direct spelling `die XPerl::Diagnostic->new(...)` draws
a default-on `syntax` warning at compile time, `die $d` stays silent at
run time, and there is no opt-in run-time check. Section 7.1 has the
reasons and the tests.

E20. **Role names.** Added in review.
The first role names, such as `XPerl::Diagnostic::Role::Timeout`, were
long for the most common trap.
Options: (a) full names only; (b) a shorter home such as
`XPerl::Role::Timeout`; (c) let a `does` or `isa` target in a trap that
starts with `::` resolve under `XPerl::Diagnostic`, so
`does ::Role::Timeout` and `isa ::Error::IO`.
*Settled by the hierarchy design:* roles live under `XPerl::Kind::`, as
in `XPerl::Kind::Timeout`, and the class roots stay as they are, as in
`XPerl::Diagnostic::Error::IO`. Flattening the tree shortens the class
names. (c) is rejected, and so is a one-letter root. If real handlers
need shorter names, lexical package aliases are planned as a separate
language feature ([Q8][design-q8],
[F4][design-f4]).

E21. **Falling off the end with unmatched traps.** Added after review.
Options:
- (a) Implicit rethrow, as section 6.6 describes. Raku's `CATCH` and
  Python's `except*` work this way. Adding the first conditional trap
  to a catch changes what the rest of the body means, and swallowing
  needs a default trap.
- (b) Explicit rethrow. Falling off the end swallows, as a plain catch
  always has, and a rethrow is written `$exception->rethrow` in a
  two-variable catch. A default-on `syntax` warning, like D5's
  unreachable-clause warning, flags a catch whose body has conditional
  traps but no default trap, no `rethrow` and no exit at its end.

*Open.* Yves has left E21 for Stevan Little's review. Section 6.6 shows
one handler under both rules, with the protected-rule wording for each,
and the flow chart there draws both.

The proposal's own recommendation was (b): nothing changes meaning at
a distance, every statement in a catch body keeps its ordinary meaning,
and the warning covers the risk that (a) exists to prevent, forgetting
the rethrow and swallowing every error nobody listed.

The hierarchy design's protected rule was written against (a). It says
a protected exception that no eligible trap matched is rethrown, "as
the proposal already does for an unmatched exception", and that the
rule governs falling off the end. Under (b) an ordinary exception would
be swallowed there and a protected one rethrown.

The joint review found no defect in either option. Both reviewers
advise Stevan to choose (a). Their advice, for Stevan:

- **Fable.** Every clause form that selects errors rethrows what it
  does not select: ML and Erlang patterns, Swift and Scala `catch`
  cases, Java and Python typed handlers, Raku's `CATCH`. Under (b)
  naming the errors you handle swallows the ones you did not name. (b)
  protects the user with a warning that rests on a heuristic, which a
  rethrow inside an `if` or a helper defeats. And (b) gives one
  fall-through two outcomes: a protected exception continues and an
  ordinary one is swallowed. The protected rule was settled on the
  other reading.
- **Astra.** An unmatched trap is a failed selection. With (b), adding
  a logging statement at the end of a catch looks harmless, yet an
  unlisted ordinary failure can disappear. A warning cannot prove that
  a conditional transfer ran or that a method named `rethrow`
  propagated the right exception. With (a) the selective idiom works
  even for a thrown object in a one-variable catch, which (b) cannot
  offer (7.8).
- **The cost of (a), from both.** The first trap changes what the rest
  of the catch means. Teach it as one rule beside the first example,
  and show that an explicit default trap is how a catch opts into
  swallowing other ordinary failures.
- **If (b) is chosen.** Keep the mandatory fall-through for a protected
  exception, show the two-variable spelling everywhere, and label every
  example that relies on propagation. Fable would also make it an
  error, not a warning, for a catch whose traps are all conditional and
  whose last statement is a trap.

E22. **Implied `TRY` and `CATCH` labels.** Added after review.
Options:
- (a) Implied labels on every `try` and `catch` block under the `trap`
  feature: `last CATCH` ends the catch as handled and `last TRY` ends
  the try block with no exception.
- (b) As (a), and also let an explicit label in front of `try` name the
  construct, by the same mechanism.
- (c) No new labels; document the labelled bare block idiom.

*Recommendation:* (c), no implied labels in the first release. Changed
by the joint review; the earlier recommendation was (a). The control
paths the labels need do not exist, and an implied label can change the
meaning of a user's loop even on the success path (6.6). Under E21 (a)
a default trap already finishes a catch. If `CATCH` is added later it
needs its own gate, a recorded continuation, validation before
unwinding, and `next` and `redo` left free to find the user's loop.

## 10. Plan of attack

**Work that can start now.** Test the private copy operation in 7.2
with fresh delivery state, a separate root array and preserved stack
and origin. Leave `die`, hooks and public methods alone. Add tests
for shared failures, capture current warning and rethrow behaviour,
validate catalog metadata privately and audit timeout producers.
Exercise candidate order and partitioning in isolated tests.

**Decisions before changing behaviour.** Copy on rethrow changes
what another holder observes. Changing containment can affect hooks,
JSON and matching even when the printed message is identical. Review
those changes separately. Defer public group APIs, class moves, task
cancellation policy and grammar until the corresponding decisions in
section 14 are settled. The phase tables below record the earlier plan.

Each item is one branch from `xperl/main`. Every branch starts with a
commit that adds its tests as TODO, and the fix commit removes the TODO
markers. Items in the same phase are independent unless noted.

### Phase 0: bugs and cleanup

Phase 0 is done on `xperl/main`, except for 3.10 item 5.

| Branch | Item | Notes |
| --- | --- | --- |
| `xperl/revert-diagnostic-predicate` | E14 | done: D14 withdrawn in `b6682bd7a3` |
| `xperl/fork-result-io-code` | `_from_code` rejects `ERROR_FORK_SUB_RESULT_IO` | done in `72d1af6b01`; 7.1 removes the list later |
| `xperl/except-doc-fixes` | 3.10 items 1, 2, 5, 6 | items 1, 2 and 6 done in `4e51f0f0c6`; item 5 is open |

### Phase 1: data model

| Branch | Item | Depends on |
| --- | --- | --- |
| `xperl/diag-relations` | catalog `relation` and `payload`, generated table, `get_diagnostic_data` | none |
| `xperl/exception-conditions` | `conditions`, `find_condition`, `has_condition`, `payload`, `params_by_name`, with the walk rules of 5.2. The protected walk and `is_protected` join it once both protected families exist | relations |
| `xperl/require-keeps-cause` | 5.5 item 1, legacy text unchanged | relations |
| `xperl/diag-annotations` | 5.5 items 2 and 3, one producer family per commit | relations |
| `xperl/named-parameter-peers` | 5.5 item 4, as sibling roots | none |
| `xperl/begin-keeps-object` | 5.5 item 5 | diag-annotations |
| `xperl/diag-roles` | the bootstrap path that creates and seals a role without a source declaration, tested first (5.4); `XPerl::Kind::Timeout`, catalog `failure_kind`, role sets in the registry, `does` and `DOES` on diagnostics, one role enumeration for the MOP, the warning category queries | audit of the timeout producers |
| `xperl/exception-copy` | the private copy primitive (7.2) | none |
| `xperl/exception-rethrow` | 7.8: the saved delivery of 6.3, the completed-delivery test, and copy on rethrow in `PROPAGATE` (E6) | exception-copy |
| `xperl/exception-note-link` | a note that carries an exception: catalog code, ownership, cloning, cycles, annotated text and JSON (7.7) | relations |
| `xperl/group-collateral-cancel` | 5.5 item 6, the whole F1 rule on both paths in `Task::Group::_cancel` | exception-note-link, both protected families, and the protected walk of exception-conditions |
| `xperl/trap-internals` | eligibility, the entry snapshot and neutral forwarding, as internal pieces with no parser exposure. It uses the same protected walk as group-collateral-cancel and does not write a second one | conditions with the protected walk, roles, rethrow |

The saved delivery (6.3, 7.8) is settled before `xperl/exception-rethrow`
is written. E21 (b) depends on it more than (a) does, because under (b)
every selective catch writes the rethrow by hand.

The class tree itself changes by the stages of the design's
[migration plan][design-migration], which overlap this phase. Its
stage 1 adds the catalog fields `relation`, `subject`, `platform` and
`failure_kind` with no class change, and its stage 2 is the roles
branch above. Its stage 3, the protected boundary, is one milestone
that lands before `trap` is exposed:

- add `Interrupt` and `Panic`, and move the cancellation code to
  `Interrupt::Cancelled`;
- the protected rule, which `xperl/trap-internals` implements before
  the parser exposes anything;
- the context producers of 5.5, and the group change of 5.5 item 6;
- the audit of the 283 internal codes, after which `Error::Internal` is
  retired;
- the documented remedy for code that relied on `isa Error` matching a
  cancellation.

Stages 4 to 6 collapse the ordinary branches subject by subject, move
the hint codes that are leaves into `Note` classes, and accept `does`
on module classes. The design requires the subject list to be settled
before `trap` ships. It does not say whether the collapse itself has to
finish first, and this proposal adds the rule.

From its first public release a trap head accepts, among core
diagnostic names, only classes of the projected tree, and rejects a
retired core name with migration advice (6.5). Module catalog classes
and user classes are not restricted.
A parent in the projected tree must also already catch every code that
will be assigned to it. So the projected ancestry, the role memberships
and the producer ordering are delivered ahead of the physical collapse.
If they cannot be, the collapse finishes before the feature is enabled.
Parser work can start earlier. Three more conditions hold before the
release. The F2 audit is finished, which it is not yet (section 13).
F3's category queries are kept, and F4's roots are used. The same
cases are tested
through `isa`, code matching and reachability.

### Phase 2: syntax

| Branch | Item | Depends on |
| --- | --- | --- |
| `xperl/trap` | the parser side of `trap` with `is`, `isa`, `does` and the default trap, compile-time checks (6.5), the rethrow rule (E21), the two reachability warnings, perlsyn and perlexcept docs | trap-internals, every context producer in 5.5, the protected boundary, and the projected tree as above |

There is no labels branch (E22).

`trap` waits for the context producers because the candidate order a
broad clause sees depends on them (5.2). It also waits for the protected
boundary, because the family moves and the dispatch rule change what
`isa XPerl::Diagnostic::Error` and the default trap mean (E17). It is
not exposed while a trap head would accept a class name due to be
retired.

TODO tests to write first: each operator against a core code, a class, a
thrown object and a fatalized warning; a trap outside a catch; an unknown
code; unmatched rethrow keeps identity, `$@` and stack and runs no hook;
`return` from the catch body does not rethrow; `finally` ordering; the
catch value; one-variable `catch`; a shadowed trap warning; a closed
condition's contents do not match; a catch that edits its exception
before the first trap and between two traps, checking which diagnostic
each trap binds; and the deliveries in the design's
[section 8][design-checks], each against an
ordinary trap, a default and an explicit protected trap. Sections 5.2,
6.3, 6.4 and 6.5 list further tests for the walks, the hidden slots,
user classes and deferred module codes.

### Phase 3: API

| Branch | Item | Depends on |
| --- | --- | --- |
| `xperl/diag-construct` | 7.1: the parameter bag, the root-shape validation, the refusal of protected codes (E10) and the `syntax` warning for the direct `die` spelling (E19); removing `_from_code` and `_multisub_no_match` from callers | none |
| `xperl/exception-derive` | the public `derive` (7.2), `with_note` (7.3), `context` (7.4) | conditions, exception-copy |
| `xperl/async-shared-failures` | 8.3: suppressed annotations once the sharing rule of 7.7 exists, shutdown through `has_condition` | derive, roles, exception-note-link |
| `xperl/handling-context` | 7.7 | derive, exception-note-link |
| `xperl/exception-split` | 7.5, after the first release, once its open rules are settled and an aggregate producer exists | derive |

### Phase 4: later

Guards, alternation and a head without a variable (E4), typed catch
heads (E16), a `CATCH` label if one is wanted (E22), a class chosen from
a parameter (E9), more kinds, each
with a contract and a producer review, lexical package aliases (E20),
user cause protocol (E12), partial handling (E5), and column ranges in
locations (section 4.1, PEP 657).

## 11. Review notes

An independent review checked the draft against the source, the probes
and the survey's citations, and revised it in place. The full critique,
with the probe scripts and rendered diagrams, is kept with the research
notes in the workspace `tmp/exception-review/` directory.

### The hierarchy redesign

The class tree was redesigned after this review. Section 12 records the
outcome. It settles E8, E9, E17 and E20, and it amends 6.4 so that a
catch fixes its candidates on entry.

### What the review changed

1. **`is` matches codes only** (E2, 6.4, 6.5). The casing rule that told
   codes from classes fails for `DBI`, `JSON`, `POSIX` and for any package
   ending in an all-caps component.
2. **Contents are closed by default** (5.1, 5.2, E15). Only `wrapper` and
   `context` codes expose anything to matching. The separate opaque-cause
   form, `throw(..., cause => $e)`, is gone; `context` covers both cases
   through the code's relation.
3. **Roles attach to classes, not codes** (5.4, E8), and `DOES` must agree
   with `does`. The seed codes already have classes of their own. The
   hierarchy design later kept this and generates the class where a
   subject and a kind combine (5.4).
4. **`rethrow` is a method** (7.8), and the implicit rethrow is defined
   as that call. Hooks do not run again (E18). The joint review later
   defined the implicit rethrow from the values a catch saves (6.3).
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
  context. Awaiting a failed task appends nothing. The joint review
  later found that it runs no hooks only when the stored exception was
  already delivered (2.4).
- The "same object for every awaiter" probe compared with `==`, which
  string overloading makes true for almost any two exceptions. The
  result holds when compared with `refaddr`.
- Notes are leaves, so a note cannot carry an exception in its contents
  (7.7).

### For Yves to decide

E8, E17 and E20 were in this table. The hierarchy design settled them,
and Yves confirmed its four open points (section 12).

| Item | Question | Why it is yours |
| --- | --- | --- |
| E2 | `is` for codes only? | Your sketch used `is`, `isa` and `does`; this narrows `is` |
| E15 | Closed default for contents? | It decides how much core context handlers can see |
| E6 | Copy on rethrow? | It changes exception identity across `die $exception` |
| E18 | No hooks on a neutral rethrow? | It changes what `__DIE__` handlers observe |
| E16 | Reserve the typed `catch` head? | It depends on where you expect blead to go |
| E19 | `die $diagnostic` builds an exception? | It changes `$@` for that case |
| E21 | Implicit or explicit rethrow on falling off the end? | Left open for Stevan's review. It decides whether adding a trap changes the rest of a catch |
| E22 | Implied `TRY`/`CATCH` labels? | Raised by you; this records the design and its limits |

The joint review has since changed three of these rows (section 13).
E19 is decided: `die $diagnostic` keeps passing the reference. E22 is
recommended as (c), no implied labels. E21 is still open, now with both
reviewers' advice for Stevan.

### Not verified

No borrowing depends on these: the cells marked (u) in the second table
of 4.2, and in the survey the Elm page, RT #123918, the C# `Data` and
`HResult` details, Swift's `LocalizedError`, C++23 `stacktrace`, and ZIO's
`catchSome` and retry schedules. I did not read the async scheduler for
code that relies on cancellation being an `Error` (E17), and I did not
build anything: every behavioural claim about the proposed design is
unimplemented and untested. The hierarchy design later read
`XPerl::Task::cancel` and `Task::Group::_cancel` and probed four
cancellation paths. Its
[section 9][design-unverified] lists what it left
unread.

## 12. The class hierarchy: the reconciled design

Sections 2 and 3 describe today's class tree. It grew during the
migration to structured diagnostics, and Yves asked for it to be
redesigned from scratch, with parts turned into roles where that makes
sense. Two agents each wrote a design from one brief without seeing the
other's work: Claude Fable and Astra, run in Codex. Each then reviewed
the other's design, and the two reconciled them over six turns into one
design. Yves confirmed its four open points, F1 to F4, on 2026-12-15.

- [The reconciled design](exception-model/hierarchy-final/design.md)
- [The reconciliation log](exception-model/hierarchy-final/log.md),
  which records for each point which input was taken and why
- [The class mapping](exception-model/hierarchy-final/mapping.txt), the
  [per-code table](exception-model/hierarchy-final/mapping-codes.tsv)
  and the [script](exception-model/hierarchy-final/map-classes.pl) that
  produced them

Nothing in the design is implemented. Its figures are projections made
before the producer audits, and its
[section 9][design-unverified] lists what was not
verified.

### What was decided

- **Five families.** `Error`, `Warning` and `Note` stay. `Interrupt`
  and `Panic` are new siblings. `Interrupt::Cancelled` takes the
  cancellation diagnostic, and `Panic` takes interpreter faults,
  confirmed or suspected, that can unwind. A missed deadline is still an
  `Error` ([Q1][design-q1]).
- **`Interrupt` and `Panic` are protected.** When an exception carries
  one outside its annotations, only a trap that names the family, a
  subclass or one of its codes can handle it, and a panic takes
  precedence over a cancellation. The default trap cannot handle
  either. A `catch` with no trap, and `eval`, catch everything as
  before ([the protected rule][design-protected], 6.4).
- **A catch fixes its candidates on entry.** This amends 6.4.
- **A group cancels collateral members with a cancellation (F1).** The
  group's joiners keep its first failure. When that failure is
  ordinary, a waiter on a sibling that the group terminated receives a
  protected cancellation that refers to it through a note. A primary
  that is already protected is reused, so a panic stays visible (8.3).
- **All 283 internal codes are audited before `trap` ships (F2).** A
  code moves to `Panic` when the failed invariant is the interpreter's
  own and the producer throws. An ordinary failure moves to its
  subject. `Error::Internal` is a holding class during the audit and
  is then retired
  ([F2][design-f2]).
- **Codes are the identity.** There is no class per code and no topic
  class. Nineteen subjects sit under `Error`, with two carrier classes,
  `Error::User` and `Error::FatalizedWarning`. A short closed list of
  classes below a subject stays by name, and the async I/O classes that
  define accessor methods stay as they are
  ([Q4][design-q4]).
- **One kind ships, `Timeout`.** A kind is a marker role under
  `XPerl::Kind::` with a written contract and reviewed producers. A
  class that combines a subject and a kind is generated by rule
  ([Q2][design-q2], [Q3][design-q3], 5.4).
- **Warning classes mirror the built-in `warnings::` tree (F3).** They
  are permanent ancestry tests. Exact and ancestor category queries are
  added beside them, because one class cannot stand for a warning in
  two categories ([Q5][design-q5]).
- **`relation` stays a per-code field.** Every `Note` is an annotation.
  An annotation is not always a `Note`, and a context never is
  ([Q6][design-q6], 5.1).
- **Module catalogs declare kinds with `does` on a class.** Module
  classes stay in the module's `::Diagnostic::` namespace under a core
  family or subject. `Interrupt` and `Panic` are owned by the core
  ([Q7][design-q7]).
- **The class roots keep their names (F4).** Retired class names are a
  compile error in a trap head, and a retired narrow name is never an
  alias for a broader class ([Q8][design-q8]).
- **Platform, phase and topic are catalog metadata,** not classes.

The mapping projects 126 classes where the design counts 541 today.
85 of the 126 are warning categories. Codes, numbers, templates,
language packs, `diagnostics` and `find_diagnostic` do not change. In
the JSON document the classification does not change. Its shape does
where this proposal changes the data: 5.5 changes the root topology of
several producers, and 7.7 adds notes that link to another exception.
The design's [migration plan][design-migration]
stages the work, and section 10 says where those stages meet this
proposal's branches.

### What it changed here

| Section | Change |
| --- | --- |
| 2.2, 3.1 | Today's tree stays as the record of the current state, with the design's answer beside it |
| 4.1, 4.2, 4.3 | Cancellation and roles follow the design. XPerl rows and columns come first, then Python |
| 5.1, 5.5 | `Note` invariants, the rule for moving hint codes, and the group producer change |
| 5.2, 5.3 | `conditions` and the condition queries inspect and do not dispatch. Category queries are added |
| 5.4 | Rewritten around kinds |
| 6.4, 6.5, 6.6 | The entry snapshot, the protected rule, and their effect on reachability and the rethrow |
| 8.3 | Cancellation as a family, and collateral cancellation |
| E8, E9, E17, E20 | Settled |
| Section 10 | The protected boundary lands before `trap` |

### What is still open here

- E21 is open for Stevan's review. The protected rule assumes an
  implicit rethrow, and both reviewers of the joint review advise it
  (E21).
- The `class-hierarchy` diagram in 2.2 shows the tree before the
  design.
- Whether a role can be created and sealed from C without parser state
  is untested (5.4).

The joint review closed three earlier entries of this list. E10 is
answered, the `trap-flow` diagram is redrawn, and section 10 says what
has to precede `trap` if the design's stages 4 to 6 are not finished.

### Background

The two original designs and the two responses are kept unedited. Where
they differ from the reconciled design, the reconciled design holds.

- [The common brief](exception-model/hierarchy-common/BRIEF.md) and the
  [notes on the shared inputs](exception-model/hierarchy-common/README.md)
- [Fable's design](exception-model/hierarchy-fable/design.md)
- [Astra's design](exception-model/hierarchy-codex/design.md)
- [Fable's response to Astra](exception-model/hierarchy-fable/response-to-codex.md)
- [Astra's response to Fable](exception-model/hierarchy-codex/response-to-fable.md)

## 13. The joint review

Fable and Astra each reviewed this proposal, answered the other's
review, and reconciled the two over seven turns. Yves decided the items
they left for him on 2026-12-15.

- [The joint review](exception-model/reviews/final.md), whose "Applied"
  section maps each finding to the sections changed here
- [The reconciliation log](exception-model/reviews/log.md)
- The two reviews, the two responses and the probe scripts, in
  [exception-model/reviews/](exception-model/reviews/)

The review judged the data model sound, and found the syntax and the
order of implementation in need of work.

### What it changed here

| Section | Change |
| --- | --- |
| 2.2, 3.1, 5.1 | Counts are over the ordinary entries, with their denominators. The hint review list is 30 codes |
| 2.4, 7.8, 8.3 | First delivery, forwarding and a deliberate new throw are kept apart. The first `await` of a task rejected or cancelled with a fresh exception runs the hooks |
| 3.x, phase 0 | D14 is withdrawn, the Fork code is on the allow-list, and three documentation items are fixed |
| 5.2 | Separate visited state for the two walks, the severity test on every emitted node, and the terms defined side by side |
| 5.3 | One selector per call, and `is_protected` |
| 5.4 | The bootstrap path for a role, one enumeration with the MOP, and no parameter promised by `Timeout` |
| 5.5 | Named-parameter peers become sibling roots. The whole F1 rule |
| 6.3, 6.6 | The catch saves the exception and the first catch value, and an unmatched exit rethrows from them |
| 6.4, 6.5 | A registered node is matched from the registry and a thrown object by the operators, which can run user code. Two reachability warnings, each limited to what the registry proves. Deferred module codes. Among core names, only classes of the projected tree in a trap head |
| 6.6 | One handler under both E21 rules, and the flow chart redrawn. The implied labels are gone |
| 6.7, 8.1 | The timeout example reads `seconds` from the exact code. The dispatch example names the field with its sigil and has a fallback |
| 7.1 | A parameter bag, construction separate from raising, protected codes refused, and `die $diagnostic` kept as a reference with a compile-time warning |
| 7.3 | `with_note` returns a derived exception |
| 7.5 | `split` is out of the first release until four rules are settled |
| 7.7 | Rules for a note that carries an exception |
| Section 10 | The copy primitive, the note and the internal pieces of `trap` precede their dependants. `trap` is not exposed while it would accept a retired class name |

### Decisions

- **E19 (R1).** Confirmed by Yves: `die $diagnostic` passes the
  reference, with a default-on compile-time `syntax` warning for the
  direct constructor spelling and no opt-in run-time check.
- **Reachability (R3).** Confirmed by Yves: the narrower coverage
  warning is on by default (6.5).
- **E21 (R2).** Left open for Stevan. E21 records both reviewers'
  advice.

### Not verified

Nothing proposed here is built, so no claim about `trap`, the snapshot,
the protected rule or their cost was run. The review's own
"Not verified" section lists the rest, including the 283 producers of
the F2 audit and the prior-art tables.

## 14. Which failures can a handler separate?

**Working recommendation.** This revisits E3, E5, E17 and E21 together.
Sections 5 and 6 already answer much of the question "what can I
match?" A different question determines whether a handler may take
part of a failure away. **Who says which failures are independent?**
I suggest the producer says so by constructing an exception group.

### 14.1 One failure or two?

Suppose a module contains a bad pattern. A loader records the module
name, the regexp compiler records the bad pattern and a note points to
the offending character. If the loader exposes the regexp through a
context (5.2), a regexp handler can recognize the problem. It takes the
whole failure with it. There is no module failure left to throw.

Now compile two files independently. One contains the same bad pattern
and the other cannot be opened. Handling the regexp failure must leave
the open failure in flight. A count of errors, a depth in the tree or
the number of times a hook ran cannot tell these cases apart.

    ExceptionGroup  batch
        Exception  A
            load context
                regexp error
                    note about the offending character
        Exception  B
            file open error

Only the two edges out of the batch allow a split. The producer can
nest batches. Each leaf is a complete exception, including the case
where several candidates explain one failure. A producer with one
independent diagnostic can put it in a one-root exception. An existing
parser accumulator stays intact until its producer knows how to assign
warnings, locations and recovery messages to independent failures.

This changes the recommendation in 7.5. Reserve partial handling for
explicit members. Filtering a diagnostic graph for display is a useful
separate operation. It should never authorize discarding the rest of
a failure.

### 14.2 What a trap sees

Retain the relations and candidate order in 5.2, the protected walk in
6.4 and the saved delivery in 6.3. Apply them to one failure at a time.
Section 14.3 revises how a protected candidate matches a broad class.
The catalog describes which paths expose a cause. The producer supplies
the actual contents, severity, wrappers and membership. Delivery decides
whether to unwind. Only an unwind enters handler selection.

| What arrived | What a selective handler can see |
| --- | --- |
| An ordinary warning | Nothing. The warning hooks run and execution continues. |
| A warning beside an unrelated error | The error. Its handler retains the warning for inspection. |
| A fatalized warning | The original warning under the fatalizing wrapper, then the wrapper. A warning code can match. |
| A thrown user object | The payload before its carrier. Preserve the compatibility value even for a false object. |
| A cause exposed by a context | The context and its exposed cause. Either match consumes the same failure. |
| A note or a diagnostic inside closed contents | No ordinary match through that path. The protected walk still applies as in 6.4. |

Python's [warning filters](https://docs.python.org/3.14/library/warnings.html#the-warnings-filter)
can raise a warning as an exception. XPerl already keeps the warning's
identity in a more detailed record. A probe on `15e2d47758` with
`use warnings FATAL => 'uninitialized'` found
`WARNING_UNINITIALIZED_VALUE_WITH_OPERATION` at severity `WARNING`
inside `ERROR_FATALIZED_WARNING_WRAPPER`. The die hook ran once.
Retain that representation. Splitting never replays warning delivery.

The [executable prototype](https://github.com/demerphq/xperl/tree/103743ba4d68666a496bff1a38ddf5f57b6019ee/planning/exception-prototype)
shows why group construction needs a separate delivery decision. Take
the warning out of its fatalizing wrapper and append it to a fresh
exception. The warning retains its fatal flag, so `has_errors` returns
true. Its severity is still `WARNING`. Without the wrapper it supplies
no ordinary candidate. A warning captured during ordinary delivery
also supplies no candidate, but `has_errors` returns false. Keep the
whole delivery when grouping failures. Decide separately whether a
constructor should accept a reconstructed exception like the first
one.

A hook can leave an obligatory unwind with no visible candidate.
A conditional trap then misses. Preserve the failure for the fallback or the caller.
If a hook promotes a warning without identifying the responsible
warning, do not infer that every warning in the accumulator caused it.
Test that path before promising a more specific match.

### 14.3 Bind the exception first

Put the handlers after the try block. The first lexical always holds
the complete exception being handled. A selector adds a second lexical
for the condition that made the clause match. A handler can log the
stack or forward the exception without consulting `$@` or asking a
diagnostic to find its owner.

```perl
try { compile_batch(@files) }
trap ($e, $d isa XPerl::Diagnostic::Error::Regexp) {
    report_pattern($d, $e->stack_trace);
}
trap ($e) { report_failure($e) }
```

The first matching clause wins. The second lexical receives the first
eligible condition in the order of 5.2. It is the diagnostic itself or
the thrown object, including an object that overloads boolean conversion
to false. Use `is CODE`, `isa Class` and `does Role` as in 6.4.

For the example in 14.1, the unconditional trap receives the entire
batch. An ordinary trap can select the group itself by class but never
searches its members. A single ungrouped regexp failure would enter
the first clause.

#### One condition per selected failure

```perl
try { compile_batch(@files) }
trap_group ($group, @errors isa XPerl::Diagnostic::Error::Regexp) {
    my $paths = $group->leaf_paths;
    for my $i (keys @errors) {
        report_pattern_failure($errors[$i], $paths->[$i]);
    }
}
trap_group ($group) { report_remaining_failures($group) }
```

Read the selector as applying the ordinary trap test to each remaining
leaf. The clause runs once if any leaves match. Bind the resulting
subgroup to the scalar and put the first matching condition of each
selected leaf into the array in depth-first member order. Use the same
snapshot for selection and binding. Never run a user predicate again
to populate the array.

The batch in 14.1 gives the first handler a group containing A and an
array with one regexp diagnostic. B reaches the second handler. If A
has two matching diagnostics, it still occupies one slot. Both records
remain in A. If A occurs again under a second batch, it occupies another
slot even when the diagnostic reference is identical. A later clause
cannot claim A again through a different condition.

`leaf_paths` returns a detached array reference in the same order. Each
entry is an array reference from the subgroup root through the enclosing
groups to the complete leaf exception. The last element has the leaf's
stack. Earlier elements hold the shared segments of its history. Keep
the segments distinct, since a task boundary need not be a call frame.
For example, the paths for `batch(left(A),right(A))` distinguish the
two occurrences without a parent pointer on A. The index refers to
the initial bindings. Reordering the lexical array cannot change the
group or the interpreter's forwarding decisions.

A scalar condition in a group clause would hide all but one match.
Putting match records in the array would make `isa` describe something
other than the objects the programmer receives. Start with the actual
objects and provide paths on demand. A caller reporting the subgroup
as a whole never needs to construct the paths.

#### Fallback and propagation

- Choose ordinary clauses or group clauses for a given try. Keep
  `catch ($value)` and `catch ($value, $exception)` unchanged. The
  first catch variable still receives the compatibility value.
- Allow one unconditional clause at the end. Use `trap ($e)` for the
  canonical exception, `trap_group ($group)` for all remaining members,
  or a trailing catch for compatibility. Reject a following handler as
  unreachable. Unconditional handlers take responsibility for everything
  left, including panics, interrupts and failures with no candidates.
- A group clause always binds a group, even for one failure. Wrap a
  plain failure only when a group clause claims it. Otherwise keep its
  original delivery for a trailing catch or for forwarding. A trailing
  catch sees only unclaimed input. A failure from a handler belongs to
  the enclosing scope (14.5).
- With no fallback, forward the remainder automatically. This resolves
  E21 without changing how a catch body ends. Logging before every
  selection, as in 6.1, now needs an observer or a common routine.
- Run finally once after assembling the outgoing failure. Preserve
  existing finally semantics. Reject transfers out of a group handler
  that would bypass outstanding failures, including a return from the
  enclosing sub. Apply the same restriction to a trailing catch on a
  group try. A loop inside the handler can still finish normally.

#### Class selection and mixed failures

A panic is a sibling of Error in the proposed hierarchy. Ordinary
ancestry therefore lets `trap ($e, $d isa XPerl::Diagnostic::Panic)`
select it and keeps it out of an Error selector. A selector naming
their common ancestor deliberately includes both.

The harder case is one indivisible failure carrying both an error and
a panic. For that case, use the protected walk in 6.4 to restrict the
candidate list to protected causes before applying the ordinary class
test. An Error candidate cannot then consume a panic. Apply this rule
separately to each group member so an unrelated file failure remains
selectable. This revises E17's requirement to name a protected family
explicitly. A whole-group class test also takes responsibility for
everything inside the group. Review both changes together.

Defer `not $d isa Class`. With two candidates, finding one outside
the class and establishing that none belong to it answer different
questions. The latter supplies no object for `$d`. For now, put an
explicit positive clause first and forward the failure with
`$e->rethrow` if it should escape. A neutral rethrow never enters a
later clause of the same try.

Python [keeps the two handler families separate](https://docs.python.org/3.14/reference/compound_stmts.html#except-star).
The trailing catch on a group try is an XPerl extension. In Python the
nearest equivalent is a final broad `except*` arm. An outer catch has
a different job. It can also receive failures raised by the handlers.

Python uses [two group classes](https://docs.python.org/3.14/library/exceptions.html#exception-groups)
to keep a group containing a base exception such as KeyboardInterrupt
out of an ordinary Exception handler. BaseExceptionGroup construction
narrows to ExceptionGroup when all the members allow it. XPerl already
has a protected walk that looks inside closed contents. Use that walk
for the protection decision even if the group class stays the same.

### 14.4 The group API comes first

Give `XPerl::ExceptionGroup` a nonempty ordered sequence of members,
fixed at construction. Accept complete failures and nested groups.
Reject warning-only deliveries that would continue. Keep group metadata
such as a translatable heading and the shared segment of the stack on
the group. Preserve per-failure stacks on the members. Group headings
are never extra failures.

```perl
my $batch = XPerl::ExceptionGroup->new(members => [ $a, $b ]);
my ($patterns, $rest) = $batch->split(isa => $regexp_class);
my $timeouts = $batch->subgroup(does => 'XPerl::Kind::Timeout');
```

| Operation | Suggested contract |
| --- | --- |
| `members`, `member_count` | Read immediate members in order. Return a detached array reference from `members`. Keep diagnostic `contents` separate. |
| `subgroup` | Return the matching projection, or undef. |
| `split` | Return the matching and remaining projections in list context. Either can be undef. Reject scalar context to avoid silently losing a side. |
| `derive` | Rebuild one group node around replacement members, retaining its type and heading. Keep this internal until the subclass and delivery contracts are settled. |
| Construction | Collect independent inputs under a new parent. Preserve nesting even when there is only one member. |

Reuse the selector grammar of `find_condition`. A callback form, if
provided, receives the whole leaf exception once per member occurrence
in order. Let the caller inspect its conditions. A callback failure
aborts the query. No partial result is published. Inspection must
remain possible for protected failures. Handler dispatch additionally
enforces eligibility, just as 5.3 distinguishes queries from traps.

Python's [group methods](https://docs.python.org/3.14/library/exceptions.html#exception-groups)
also test group nodes and can select a subtree in one step. Restrict
XPerl's initial partition API to leaves. This keeps the meaning of
`isa` stable when an application adds a batch heading. Use ordinary
`trap` to select the group itself.

Do not infer a delivery's fatality from an empty group heading. Before
choosing inheritance, test an `XPerl::Exception` subclass against
`has_errors`, `kind`, `severity`, the projection of user references,
hook edits, cloning, serialization and stack capture. A group must
survive `catch ($value, $exception)` intact. Recommend projecting the
group itself as the compatibility value, even for one member. Keep
the existing projection for a plain exception. Specify an explicit
members field and schema version before changing structured output.
The logical delivery groups of perlexcept are still units of rendering.

### 14.5 Reassemble a partition or create a new group?

Suppose the input is `batch(A(a1,a2),B(b1,b2))`. The first clause
selects a1 and b1. The second handles a2. There is no catch.

| First clause | What propagates |
| --- | --- |
| Handles both | `batch(B(b2))` |
| Forwards both neutrally | `batch(A(a1),B(b1,b2))` |
| Raises a new failure X | A new group containing X and `batch(B(b2))` |
| Deliberately throws the caught subgroup again | A new group containing the new delivery of `batch(A(a1),B(b1))` and `batch(B(b2))` |

These four shapes were observed with CPython 3.12.3 using normal
completion, bare `raise`, `raise X` and `raise caught`. Even when X
matched the second clause's type, that clause saw only a2. See
[PEP 654](https://peps.python.org/pep-0654/)
and the [handler tests](https://github.com/python/cpython/blob/3.14/Lib/test/test_except_star.py).

Keep three ordered lists during dispatch. Only unclaimed original
members go to later clauses. Set aside neutral rethrows for reconstruction. Save
new failures separately in handler order with their own context. At
exit, project the unclaimed and neutrally forwarded occurrences back
onto the original tree together. Drop empty branches. Append that
projection, if any, to the new failures. Forward a sole result directly
and group multiple results. Never collapse an existing one-member
group. Nothing propagates when there are no results.

[CPython's implementation](https://github.com/python/cpython/blob/3.14/Objects/exceptions.c)
compares exception metadata and reconstructs a projection using leaf
identities. XPerl can record neutral forwarding directly (7.8). Assign
each member occurrence an ordinal in a traversal of the saved input.
Two slots may refer to the same exception. A per-slot decision survives
sharing and preserves order. Within a leaf retain the identity rules
of 5.2. Keep the original grouping and metadata alive until the last
handler finishes. A public `join` of arbitrary groups cannot recover
that information. Start with construction and private reconstruction.

On `15e2d47758`, `die $saved` added a rethrow context visible through
the original reference and ran the die hook again. Implement E6 and
neutral forwarding first. A subgroup made by the dispatcher needs the
saved delivery state for forwarding. A fresh group made by application
code starts a new delivery. Reassembling failures must not replay hooks
or report a member twice.

### 14.6 What to try before changing the grammar

1. Exercise 5.2 and 6.4 against real producer paths. Cover a free
   warning shared under a fatalizing wrapper, a hidden panic, a thrown
   false object and a hook that removes the last visible error. Keep
   the compatibility value and canonical exception together before
   `pp_catch` clears the error state.
2. Prototype groups with a batch compiler. Check the partition laws
   against nested, repeated and single members. Each occurrence appears
   on exactly one side, both sides preserve order and reconstruction
   recovers the input. Check translated output, hooks and shared stacks.
   Python's [split tests](https://github.com/python/cpython/blob/3.14/Lib/test/test_exception_group.py)
   and [contextlib.suppress](https://docs.python.org/3.14/library/contextlib.html#contextlib.suppress)
   give useful cases for filtering and forwarding.
3. Exercise the table in 14.5 before adding syntax. Include failure in
   the trailing catch, nested eval, an await inside a handler, cancellation
   while suspended and an exception in finally. Check that outstanding
   failures survive and retained references are released on every exit.
4. Then revisit `perly.y`, `newTRYCATCHOP` and `pp_catch`. Preserve the
   current path for plain try/catch. Test keyword collisions with
   Test::Trap, clause order, scalar and array bindings, lexical scope
   and illegal transfers. Update
   the flow chart, sections 6 and 7, and the implementation order in
   section 10 together if this alternative wins.

Keep the task policy in 8.3 separate. [asyncio](https://docs.python.org/3.14/library/asyncio-task.html#task-groups)
waits for cleanup and groups non-cancellation failures. It treats
external cancellation and process-level exceptions specially.
[Trio](https://trio.readthedocs.io/en/stable/reference-core.html#trio.run)
and [AnyIO](https://anyio.readthedocs.io/en/stable/migration.html#task-groups-now-wrap-single-exceptions-in-groups)
illustrate why a grouping producer should have a stable contract even
when only one task fails. XPerl's existing tests require the primary
exception's identity. Preserve that contract and F1 for now. Sibling
cancellation caused by that primary is a consequence. A separate
cleanup error may be an independent failure.

For review, the decisions that would change the rest of this proposal
are whether only explicit members can be separated (E5), whether to
adopt sibling clauses (E3 and E21), how broad class selectors treat
protected causes (E17), and whether to allow a trailing catch after
group handlers. The group API and reconstruction tests
can proceed without committing to a parser design.

[design-checks]: exception-model/hierarchy-final/design.md#8-checks-for-an-implementation
[design-f1]: exception-model/hierarchy-final/design.md#f1-what-should-a-cancelled-siblings-waiter-receive
[design-f2]: exception-model/hierarchy-final/design.md#f2-what-should-move-to-panic
[design-f4]: exception-model/hierarchy-final/design.md#f4-should-the-roots-be-shorter
[design-migration]: exception-model/hierarchy-final/design.md#5-migration-plan
[design-protected]: exception-model/hierarchy-final/design.md#the-protected-rule
[design-q1]: exception-model/hierarchy-final/design.md#q1-top-level-families
[design-q1-f1]: exception-model/hierarchy-final/design.md#which-cancellation-reaches-a-waiter-f1
[design-q2]: exception-model/hierarchy-final/design.md#q2-axes
[design-q3]: exception-model/hierarchy-final/design.md#q3-classes-or-roles
[design-q4]: exception-model/hierarchy-final/design.md#q4-granularity
[design-q5]: exception-model/hierarchy-final/design.md#q5-warnings
[design-q6]: exception-model/hierarchy-final/design.md#q6-notes-hints-and-context
[design-q7]: exception-model/hierarchy-final/design.md#q7-user-and-module-exceptions
[design-q8]: exception-model/hierarchy-final/design.md#q8-naming
[design-summary]: exception-model/hierarchy-final/design.md#1-summary
[design-today]: exception-model/hierarchy-final/design.md#2-what-todays-tree-shows
[design-unverified]: exception-model/hierarchy-final/design.md#9-what-could-not-be-verified
