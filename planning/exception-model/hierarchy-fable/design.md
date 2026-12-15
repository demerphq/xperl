# Redesign of XPerl's diagnostic classification

Designer: `fable`. Input to the reconciliation pass for the exception
model proposal. Nothing here is implemented. Section 8 lists what was
not verified. Citations are numbered in `sources.md`.

Class names in this document are written relative to the root, so
`Error::IO` means `XPerl::Diagnostic::Error::IO` today. Question 8
recommends a shorter root, and the `trap` examples use it.

## 1. Summary

A handler asks four different questions about a diagnostic, and today's
tree answers only one of them.

| Question | Who asks | Answered by |
| --- | --- | --- |
| Should a broad handler see this at all? | every `catch` that is not specific | the **family**, a class |
| What part of the language is it about? | handlers for an area, documentation, review | the **subject**, a class under the family |
| What went wrong, whatever the subject? | retry, fallback and reporting policy | the **kind**, a role |
| Exactly which condition is it? | specific handlers, tests | the **code**, unchanged |

The design gives each question one mechanism and a fixed place in the
name:

```text
Family :: Subject :: Kind          XPerl::Error::IO::NotFound
```

- **Five families**, one per default severity: `Error`, `Panic`,
  `Interrupt`, `Warning`, `Note`. `Panic` takes today's
  `Error::Internal`. `Interrupt` takes cancellation. Neither is an
  `Error`, so `trap ($d isa XPerl::Error)` does not swallow them. Only a
  class can say "not an Error". A role cannot exclude anything.
- **Sixteen subjects** under `Error`, such as `IO`, `Load`, `Async` and
  `Regexp`, plus two carrier classes. `Panic` uses the same subject
  names. `Warning` uses the `warnings::` category tree and nothing else.
- **Eight kinds**, as roles: `NotFound`, `Exists`, `Denied`, `Invalid`,
  `Unsupported`, `Exhausted`, `Timeout`, `Unavailable`.
- **The third class level is always a kind, never a topic.** A code
  that declares the kind `NotFound` in subject `Load` gets the generated
  class `Error::Load::NotFound`, which does the role `NotFound`. This is
  PEP 3151's `FileNotFoundError` [P4], produced by rule. Roles stay a
  property of the class, as E8 wants, and the classes do not have to be
  designed one at a time.
- **Codes are the leaves.** There is no class per code and no topic
  class such as `Error::Regexp::Group::Backreference`. Topics remain as
  `subject:*` tags for documentation.
- **Platform is a catalog field**, not a class. The five `Platform`
  subtrees go away.
- **Relation stays a per-code field.** One invariant ties it to the
  class: a `Note` is always an annotation, and an annotation is always a
  `Note`.

The mechanical mapping gives about 180 classes instead of 541, at most
three levels deep instead of six. 85 of them are the `warnings::`
categories. The typical `trap` targets become:

```perl
trap ($d is  ERROR_LOAD_NOT_FOUND_IN_INC) { ... }   # exactly this
trap ($d isa XPerl::Error::Load::NotFound) { ... }  # this kind, this subject
trap ($d does XPerl::Kind::NotFound)       { ... }  # this kind, any subject
trap ($d isa XPerl::Error::Load)           { ... }  # this subject
trap ($d isa XPerl::Error)                 { ... }  # any ordinary failure
```

The three things I would most like the reconciliation to keep are the
family split by disposition, the rule that the third level is a kind,
and the removal of `Transient` in favour of `Unavailable`. The reasons
are in questions 1, 3 and 2.

![Proposed top levels](top-levels.svg)

![Today and proposed](today-vs-proposed.svg)

## 2. What today's tree shows

These come from `common/tree-summary.txt`, `mapping.txt` and probes
against the built interpreter.

- The tree is by subject only. The same subject name is repeated under
  several parents because the tree has to encode a second property by
  position. `Regexp` appears under six parents, `Process` under seven,
  `Platform` under five. `Error::Internal` repeats most of the `Error`
  subjects below itself, with 118 subclasses.
- 241 of 544 classes hold zero or one code. A class with one code tells
  a handler nothing that the code does not.
- `Error::Async` holds 69 codes directly, and they differ in kind:
  misuse, missing platform support, busy resources.
- "Internal" is recorded four ways: the severity `INTERNAL_ERROR` (236
  codes), the class `Error::Internal` (283 codes, 47 of them with
  severity `FATAL_ERROR`), `Warning::Internal`, and
  `Warning::Severe::Internal`.
- 14 codes tagged `role:context_hint` are fatal errors in `Error`
  classes. A class test cannot tell them from failures.
- `$diagnostic does Role` is false today. I confirmed that with a probe.
  The class stashes are plain packages. All of them exist with `@ISA`
  set as soon as the interpreter starts.
- Core and tests hold 16 `isa` tests on diagnostic classes, in five
  files. Seven of them test `Error::FatalizedWarning`. The cost of
  renaming classes now is small.

## 3. The nine questions

### Q1. Top-level families

**Options.**

- (a) Keep `Error`, `Warning`, `Note`. Cancellation and internal errors
  stay under `Error`, and get roles.
- (b) Add one family for everything a broad handler must not swallow,
  as Python's `BaseException` does [P1].
- (c) Split by disposition: `Error`, `Panic`, `Interrupt`, `Warning`,
  `Note`.

**Recommendation: (c).**

The family answers one question: what does this mean for a handler that
did not ask for it by name? There are five answers.

| Family | Meaning | Severity | Broad `isa Error` | Default `trap` |
| --- | --- | --- | --- | --- |
| `Error` | An operation failed. The program may handle it | `FATAL_ERROR` | matches | matches |
| `Panic` | The interpreter found a defect in itself | `INTERNAL_ERROR` | no | matches |
| `Interrupt` | Someone asked this code to stop. Not a failure | (new) | no | no |
| `Warning` | Execution continues unless fatalized | `WARNING`, `DEPRECATION` | no | only when fatalized |
| `Note` | Explains another diagnostic | `NOTE` | never a candidate | never |

The family is the default severity of the code. That gives regen a
check it does not have today: a code's class family must agree with its
catalog severity. The check fails now for 47 codes in `Error::Internal`
with severity `FATAL_ERROR`, and for two codes in `Note` classes with
severity `FATAL_ERROR` and `WARNING`. Each of those is a review item.

Perl has drawn these lines before. `perldiag` classifies messages as
(W) warning, (D) deprecation, (S) severe warning, (F) fatal error, (P)
internal error, (X) very fatal and (A) alien [L1]. `Warning`, `Error`
and `Panic` are W/D/S, F and P.

*Why `Interrupt` is a family and not a role.* Python had cancellation
under `Exception`, and moved it in 3.8 because broad handlers kept
swallowing it: "sometimes coroutines are not cancellable" [P6]. Trio
made the same choice and says why: "To remind you of this, it inherits
from BaseException" [P9]. The languages that left cancellation as an
ordinary exception document the problem instead. Kotlin's manual says
"Catching CancellationException can break the cancellation propagation"
[K1]. Java's `InterruptedException` is an ordinary checked `Exception`
[J4]. .NET's `OperationCanceledException` is an ordinary `Exception`
[N4]. Raku goes further than Python and gives control exceptions their
own handler: they do the role `X::Control` and are caught by `CONTROL`,
not `CATCH` [R4]. A role cannot do this job for us, because `isa Error`
would still be true.

`Interrupt` holds one code today, `ERROR_ASYNC_TASK_CANCELLED`. It is
the place for a later task-level exit, a generator close, or a group
shutdown. `Timeout` does not go there. A timeout is a failure the
caller usually wants to handle. Ruby learned this in the opposite
direction: `Timeout::Error` was a subclass of `Interrupt` in 1.8, which
a bare `rescue` does not catch, and became a `RuntimeError` in 1.9
[Y4]. Python's `TimeoutError` is an `OSError` [P2].
`ERROR_ASYNC_TASK_ABANDONED` also stays an `Error`: the awaiter did not
get a result.

*Why `Panic` leaves `Error`.* An interpreter defect is not something a
program planned for, and a handler written for "the operation failed"
should not treat a corrupted pad as a failed operation. Java says an
`Error` "indicates serious problems that a reasonable application
should not try to catch" [J1]. Common Lisp has `serious-condition`
above `error` so that `ignore-errors` "will succeed in trapping a file
error but not a stack overflow" [C2]. Ruby keeps `NoMemoryError` and
`SystemStackError` outside `StandardError` [Y1].

I keep `Panic` weaker than `Interrupt` on purpose. A default `trap`
still catches a panic, because "log it and keep serving" is a
defensible policy for a panic and perldiag calls (P) trappable. It is
never a defensible policy for a cancellation. So `Panic` is invisible
to `isa Error` only, and `Interrupt` is invisible to `isa Error` and to
the default trap. A plain `catch` with no traps catches everything, as
it always has. H3 covers the default trap.

Out of memory is not a panic. It is a limit, not a defect, so it is
`Error::System::Exhausted`. Common Lisp makes the same distinction but
puts it outside `error` [C1]. Python keeps `MemoryError` under
`Exception` [P2]. H4 records the choice.

*What I did not copy.* Ruby's split puts `LoadError` and
`NotImplementedError` under `ScriptError`, outside `StandardError`
[Y3], so a bare `rescue` misses a failed `require`. That is a family
chosen by subject, and it is the mistake to avoid: families are about
disposition only. .NET's `SystemException` and `ApplicationException`
split by who threw, and its designers gave it up: "the
ApplicationException class lost all meaning" [N2]. So there is no
family or level for "core" against "user".

### Q2. Axes

| Axis | Expressed by | Why |
| --- | --- | --- |
| Disposition | family class | Exclusive, and a handler needs "is not" |
| Subject | class under the family | A partition. Every code has one producer area |
| Kind of failure | role, and the generated third level | Cuts across subjects |
| Platform | catalog field | Never a handler's question |
| Phase (compile, run) | the existing `kind` field | Already there. H9 asks about a role |
| Cause or blame | nothing, except `Panic` | Depends on the caller |
| Recoverability | nothing | Policy of the handler |
| Transience | the kinds `Timeout` and `Unavailable` | "Transient" alone is not well defined |

**Subject is the class axis.** A tree needs a partition, and subject is
the only axis here that is one. The review workflow already assigns
each producer to one area. Kinds are partial and may grow. A tree built
on kinds needs an "other" branch, and Rust shows the cost of that:
`ErrorKind::Other` was used for everything unclassified, so every new
kind changed what existing matches saw, and 1.55 had to hide the
catch-all [U2].

Python's tree mixes the two axes and cannot be consistent.
`FileNotFoundError` is an `OSError`, `ModuleNotFoundError` is an
`ImportError`, `KeyError` is a `LookupError`, and no class means "not
found" [P2]. Raku uses roles for the cross-cut: `X::IO` and `X::OS` are
roles, and classes such as `X::IO::Rename` do them [R1][R2].

**Cause is not encoded**, with one exception. "Bug in the interpreter"
is the `Panic` family. "User mistake", "environment" and "bug in the
program" depend on who is asking. A failed `open` is the environment's
fault in a script and the caller's fault in a library that built the
path. Java's checked and unchecked split is this axis made part of the
type system. Its critics' objection was not to the idea but to its
effect on evolution: adding an exception "is a breaking change" [J3],
and Java itself added `UncheckedIOException` in 8 to get around it
[J2]. The kind `Invalid` covers the part of "caller's mistake" that is
a fact about the call.

**Recoverability is not encoded.** It is the handler's decision. The
family gives the minimum that is a fact: Common Lisp's definition of
`serious-condition` is "serious enough to require interactive
intervention if not handled" [C1], and that is the Error and Panic
side.

**Transience is not a role.** The proposal's 5.4 has `Transient`. Go
had the same thing as `net.Error.Temporary()` and deprecated it:
"Temporary errors are not well-defined. Most "temporary" errors are
timeouts, and the few exceptions are surprising" [G2]. gRPC does not
have "transient" either. It has `UNAVAILABLE`, defined by what the
client may do: "the client can retry just the failing call" [M1]. So I
propose two factual kinds. `Timeout` means a deadline passed.
`Unavailable` means the thing exists and is permitted, but cannot serve
now: busy, closing, would block. A retry policy tests for those two.

**The kind vocabulary.** A kind exists when a handler can act on it
without knowing the subject.

| Kind | Meaning | gRPC [M1] | Rust `ErrorKind` [U1] | PEP 3151 [P4] |
| --- | --- | --- | --- | --- |
| `NotFound` | A named thing does not exist | `NOT_FOUND` | `NotFound` | `FileNotFoundError`, `ProcessLookupError` |
| `Exists` | It exists already, or conflicts | `ALREADY_EXISTS` | `AlreadyExists` | `FileExistsError` |
| `Denied` | Refused by policy: OS, taint, read-only, strict | `PERMISSION_DENIED` | `PermissionDenied` | `PermissionError` |
| `Invalid` | The caller passed something unusable | `INVALID_ARGUMENT`, `OUT_OF_RANGE` | `InvalidInput` | - |
| `Unsupported` | Not in this build or on this platform | `UNIMPLEMENTED` | `Unsupported` | - |
| `Exhausted` | A limit was reached: memory, depth, ids | `RESOURCE_EXHAUSTED` | `OutOfMemory`, `QuotaExceeded` | - |
| `Timeout` | A deadline passed | `DEADLINE_EXCEEDED` | `TimedOut` | `TimeoutError` |
| `Unavailable` | Cannot serve now | `UNAVAILABLE` | `WouldBlock`, `ResourceBusy` | `BlockingIOError` |

`Cancelled` and `Internal` are in the proposal's role table. Here they
are families, for the reason above.

A kind can be refined later without breaking anything, because the role
algebra lets a role compose a role. `WrongType` can be added as a role
that does `Invalid`, and every handler for `Invalid` keeps matching.
That is the growth path Rust lacked.

A code has at most one kind. Most codes have none. That is expected:
PEP 3151 chose "a reasonable subset" and called mapping every errno
"foolish, pointless" [P4]. Syntax errors get no kind at all. A handler
cannot act on "this construct is not allowed here" differently from any
other syntax error.

### Q3. Classes or roles

**Options.**

- (a) Everything a class: today's design, more levels.
- (b) Families as classes, everything else a role.
- (c) Classes for family and subject, roles for kind, roles attached per
  class (the proposal's E8 recommendation). This forces a class wherever
  two codes need different roles, so classes stay fine-grained and
  hand-designed.
- (d) As (c), but roles attached per code. Classes can be coarse. `does`
  then depends on the instance's code and not only on its class.
- (e) Classes for family and subject, roles for kind, and a generated
  `Subject::Kind` class for each pair in use.

**Recommendation: (e).**

It meets E8's constraint and removes its cost. The catalog entry says
`subject => 'Load', kind => 'NotFound'`, or keeps a `class` field that
regen checks against that shape. Regen creates `Error::Load::NotFound`,
makes it a subclass of `Error::Load`, and records that it does
`NotFound`. Two diagnostics of one class always agree on `does`.
Nobody designs or reviews the third level. It follows from two reviewed
facts about the code.

The generated class is also the conjunction that `trap` cannot
otherwise write. `trap` takes one test. "A load error that is a not
found" is `isa Error::Load::NotFound`.

What becomes of today's tree:

| Today | Becomes | Example |
| --- | --- | --- |
| `Error`, `Warning`, `Note` | family class | unchanged |
| `Error::Internal` and its 118 subclasses | family `Panic`, one subject level | `Panic::Regexp` |
| `Error::Async::Cancelled` | family `Interrupt` | `Interrupt::Cancelled` |
| second-level subjects | subject class, 39 folded into 16 | `Error::Numeric` to `Error::Value` |
| `*::Timeout`, `*::NotFound`, `Unsupported::*` | kind role and generated class | `Error::IO::Timeout` |
| topic classes at depth 3 to 6 | `subject:*` tags, already in the catalog | `Error::Regexp::Group::Name` |
| `*::Platform::OS2` and the like | catalog field `platform` | - |
| `*::Unclassified` | the parent subject | `Error::Syntax` |
| `Error::Load::Context` and other hint classes | `Note::Context` | - |
| `Error::FatalizedWarning`, `Error::User` | carrier classes, kept | - |
| uncategorized `Warning::System::...` | `Warning` | - |

**How `isa`, `does` and `DOES` interact.** The rules are those of
`perlclass` roles, which the probe confirmed for ordinary classes: an
object `does` its roles, and `isa RoleName` is false. For diagnostics:

- `$d isa Error::Load` is ordinary `@ISA`, as today.
- `$d does NotFound` is answered from the generated registry.
  `sv_does_role_sv` returns false today unless the stash is a class or
  role, so it needs one more case for registered diagnostic classes.
- `$d->DOES('...::NotFound')` must agree with `does`. `XPerl::Diagnostic`
  gets a `DOES` that checks roles and then falls back to `isa`.
- `$d isa NotFound` is false. Kinds are not in `@ISA`.

One probe result I do not understand: pushing a role package onto a
diagnostic class's `@ISA` at run time left `->DOES('Role')` false. It
does not affect the design, but someone should know why before the
`DOES` override is written.

**Speed.** With eight core kinds, and room for 64, the role set of a
class is one integer in the generated registry row. `does` on a
diagnostic is a table index and a bit test, which is cheaper than
`isa`. Module-defined roles need a short list walk. I did not measure
this.

**Generated stashes.** Today 541 stashes are created at startup. The
mapping gives about 180. H8 asks whether to create them lazily.

**Existing `isa` users.** 16 sites. Section 5 lists what changes.

**Module authors.** A module names a family, gets one subject class of
its own, and declares kinds from the core list or roles of its own. See
Q7.

**What roles cost that I accept.** Two ways to say one thing:
`isa Error::Load::NotFound` implies `does NotFound`. That is the point
of the rule, and the unreachable-clause warning in the proposal's 6.5
should learn it: `does NotFound` before `isa Error::Load::NotFound`
makes the second trap unreachable.

### Q4. Granularity

**Options.** (a) one class per code; (b) mid-level classes by topic, as
today; (c) broad families plus codes; (d) family, subject and a
rule-generated kind level, plus codes.

**Recommendation: (d).**

Codes already give the precision that one class per code would give,
with compile-time checking and a stable number. Python has no codes,
so PEP 3151 had to approximate them with classes, and people still
write `e.errno ==` for the rest [P4]. Rust's `io::Error` and POSIX work
the other way: a flat list of codes, and consumers classify [X1][U1].
XPerl has both, so classes should carry only what a code cannot: a
group that a handler wants as a group.

A class earns its place by one of two tests.

1. It is a family or a subject. The lists are closed and short. Adding
   a subject is a design decision, not a migration step.
2. It is `Subject::Kind`, and exists because some code declares that
   pair.

A `Subject::Kind` class with one code is fine. `Error::Load::NotFound`
with three codes has a predictable name and a meaning beyond its
members. Today's one-code classes are topics, and their names have to
be looked up.

Results of the mechanical mapping, with seed kinds (`mapping.txt`):

| | Today | Proposed |
| --- | --- | --- |
| Classes under the root | 541 | 182 |
| Of which `warnings::` categories | 85 | 85 |
| Classes under `Error` | 384 | 77 (16 subjects, 2 carriers, 58 `Subject::Kind`) |
| Internal classes | 119 | 14 |
| Maximum depth | 6 | 3 |
| Classes under `Warning` | 148 | 85 |
| Classes holding no code that are not `warnings::` categories or parents | 61 under `Error` and `Note`, more under `Warning` | 0 |

The 58 `Subject::Kind` classes are an upper bound. The seed kinds come
from tags and code names and over-assign `Invalid` and `Denied`. After
review I expect fewer.

The subjects: `Async`, `Call`, `ControlFlow`, `DiagnosticAPI`,
`Format`, `IO`, `Iterator`, `Load`, `Mutation`, `Object`, `Regexp`,
`Security`, `Syntax`, `System`, `Unicode`, `Value`. The carriers are
`User` and `FatalizedWarning`. `map-classes.pl` has the table that
folds today's 39 second-level classes into these. Some folds are
arguable (`Phase` into `Load`, `Strict` into `Syntax`), and H6 covers
the list.

`Error::Async` still holds 59 codes after the mapping. That is the one
subject where review has to assign kinds before the class is useful,
because most of its codes are `Invalid` (misuse of the API) and are not
tagged.

A typical handler under this design:

```perl
catch ($e) {
    trap ($d is ERROR_ASYNC_TASK_TIMEOUT)   { retry() }
    trap ($d does XPerl::Kind::Unavailable) { backoff() }
    trap ($d isa XPerl::Error::IO)          { report($d) }
}
```

### Q5. Warnings

**Options.** (a) mirror the `warnings::` tree and add subject classes
for the rest, as today; (b) mirror the `warnings::` tree exactly; (c)
give warnings the `Error` subjects and make categories roles.

**Recommendation: (b).**

The category is what a Perl programmer already knows about a warning.
`use warnings FATAL => 'io'` and `trap ($d isa XPerl::Warning::IO)`
should name the same set. Python does the same: a warning category is
a class, and the filter matches by subclass [P8].

The `warnings::` tree is not a clean taxonomy. It mixes subjects (`io`,
`regexp`, `utf8`) with kinds (`deprecated`, `experimental`, `misc`,
`void`, `once`) [L2]. I would still not tidy it under `Warning`. It is
the vocabulary of `use warnings`, it is stable, and a second
vocabulary for the same diagnostics is what we have now and want to
remove. So:

- A warning class exists if and only if a `warnings::` category does.
  All 85 are generated from the tree, as today.
- The 41 warnings whose class today is a subject with no category
  (`Warning::System::Platform::OS2`, `Warning::Run::Environment`) move
  to the base `Warning`. `Warning::Internal::*` moves to
  `Warning::Severe::Internal`, which is the category `internal`.
  Whether those warnings should also be registered in that category is
  a separate question for review.
- A warning with several run-time categories keeps today's rule: the
  common ancestor. `warning_categories` gives the exact set.
- If cross-family subject is ever needed ("anything about regexps,
  warning or error"), it is a role over the subject names, generated
  from the same table. I would not add it until something asks (H10).

Category sets that overlap are normal elsewhere. Clang groups nest and
share members: `-Wsign-compare` is controlled by both `-Wextra` and
`-Wnon-gcc` [D2]. rustc lints can be in two groups [D4]. Perl's tree is
a strict tree, so a class tree fits it. If Perl ever gets overlapping
categories they would be roles.

**Fatalized warnings** keep today's shape. The warning keeps its class
and code, and sits inside `ERROR_FATALIZED_WARNING_WRAPPER`, a
`wrapper` in the proposal's terms. `conditions` yields the warning and
then the wrapper. So:

- `trap ($d isa XPerl::Warning::IO)` matches a fatalized io warning.
- `trap ($d isa XPerl::Error)` matches the wrapper.
- `trap ($d is WARNING_IO_...)` matches by code.

A diagnostic's class never depends on how it was delivered. Python
reaches the same result differently: it raises the warning object
itself, and `Warning` is an `Exception` [P8].

clang and rustc keep severity apart from identity: `-Werror=foo` and
the lint levels change what a diagnostic does, not what it is called
[D3][D5]. Our wrapper does the same.

### Q6. Notes, hints and context

**Options.** (a) the class implies the relation; (b) the relation is
separate, and classes say nothing about it; (c) separate, with one
invariant for `Note`.

**Recommendation: (c).**

The four relations are not one axis with the class. `wrapper` and
`context` describe a failure in some subject:
`ERROR_LOAD_REQUIRE_COMPILATION_FAILED` is a load error and a context.
Making `Context` a class would put it in a second tree, and making it a
role would let `trap ($d does Context)` select on a structural property
that no handler should need. The `conditions` walk is the only
consumer. So `relation` stays a per-code field, as the proposal's 5.1
has it.

`annotation` is different, because it coincides with a family:

- Every code in a `Note` class has relation `annotation` and severity
  `NOTE`.
- Every code with relation `annotation` is in a `Note` class.

Regen enforces both. The second rule moves the 14 `context_hint` codes
out of `Error` classes into `Note::Context`. Their code names keep the
`ERROR_` prefix because codes are stable. H7 asks whether to add
aliases. After the move, `isa XPerl::Error` can no longer match a hint,
which is problem 3.3 of the proposal solved by the class and not only
by the walk.

`Note` has three subclasses, by what the note is for: `Hint` suggests a
fix, `Context` says where or during what, `Omission` says something was
left out. rustc draws the same line between `note` and `help` [D6].
The five subclasses of `Note::Context` (`AsyncIO`, `Locale`, `OS2`,
`ThreadState`, `Windows`) fold into it. `XPerl::Async::IO` tests
`isa Note::Context::AsyncIO` and would test the code instead.

clang has the same rule in other words: a note "always follow[s] the
severity of the previously emitted diagnostic" and cannot be mapped on
its own [D1].

### Q7. User and module exceptions

**How a module defines diagnostics.** Today each condition needs a
`class` and a `parent` under `Namespace::Diagnostic::`. Proposed:

```perl
my $catalog = XPerl::Diagnostic::Catalog->define(
    namespace  => 'My::Queue',
    conditions => {
        EMPTY => {
            kind      => 'NotFound',          # optional, a core kind
            params    => [ { name => 'queue', type => 'text' } ],
            templates => { en => 'Queue %{queue} is empty' },
        },
        STALLED => {
            kind      => 'My::Queue::Stalled', # the module's own role
            ...
        },
        SLOW => { family => 'Warning', ... },
    },
);
```

- `family` defaults to `Error`. A module may also use `Warning` and
  `Note`. It may not define a `Panic`. H11 asks about `Interrupt`.
- The namespace is the subject. Regen's run-time counterpart creates
  `My::Queue::Error` as a subclass of `XPerl::Error`, and
  `My::Queue::Error::NotFound`, which does the core role.
- `parent => 'XPerl::Error::IO'` is allowed when a module's errors
  belong to a core subject. Families and subjects are the public,
  stable parents. `Subject::Kind` classes are generated and are not
  parents.
- A module's own kind is its own `role` declaration.

So a caller writes `is My::Queue::EMPTY`, `isa My::Queue::Error`, or
`does XPerl::Kind::NotFound`, and the last one needs no knowledge of
the module. That is the reason kinds are core roles. In Go terms the
module's error answers `errors.Is(err, fs.ErrNotExist)` [G3].

There is no `Error::User` or `Error::Module` level that module classes
must inherit from. .NET had one and its guidelines now say "DO NOT
throw or derive from ApplicationException" [N1][N3]. `Error::User`
remains only as the carrier class for `die "text"` and
`die $reference`, as Raku's `X::AdHoc` is [R5].

Go's advice on wrapping applies to modules that pass core diagnostics
on: "Do not wrap an error when doing so would expose implementation
details" [G5]. The proposal's closed default for contents (E15) already
gives that.

**Plain blessed objects.** A thrown object is the first candidate, and
`isa` works on it as ordinary Perl. It has no family, so
`isa XPerl::Error` does not match the object. It matches the
`ERROR_USER_REFERENCE` wrapper after it, which is right: something
failed.

For kinds:

- An object of a `class` that declares
  `:does(XPerl::Kind::Timeout)` matches `does XPerl::Kind::Timeout`
  with no extra work, because the kinds are real roles.
- An old-style blessed object (Exception::Class, Throwable) cannot
  `does` anything nominally. H12 asks whether `trap`'s `does` should
  fall back to the object's `->DOES`. I recommend not in the first
  version, for the reason the proposal gives in 8.5: matching would run
  user code.

An exception object that must not be swallowed by broad handlers has no
spelling in this design. A thrown object is always seen through its
`Error::User` wrapper. H11 covers it.

### Q8. Naming

**Options.**

- (a) Keep `XPerl::Diagnostic::Error::...` and
  `XPerl::Diagnostic::Role::...`.
- (b) Shorter roots: `XPerl::Error`, `XPerl::Panic`, `XPerl::Interrupt`,
  `XPerl::Warning`, `XPerl::Note`, and `XPerl::Kind::` for the roles.
- (c) A one-letter root as in Raku: `X::Error::IO`.
- (d) Short names resolved specially in a `trap` head, such as
  `isa ::Error::IO` (E20's option c) or bare `does Timeout`.

**Recommendation: (b).**

The hierarchy solves most of E20 by itself. The longest name today is
`XPerl::Diagnostic::Error::Internal::System::Platform::Windows::Process`.
Under this design no name has more than three components below the
root, and every component comes from one of three short lists. Moving
the families up one level does the rest:

```perl
trap ($d does XPerl::Diagnostic::Role::Timeout)             # proposal
trap ($d does XPerl::Kind::Timeout)                         # here
trap ($d isa  XPerl::Diagnostic::Error::IO::Async::Timeout) # today
trap ($d isa  XPerl::Error::IO::Timeout)                    # here
```

`XPerl::Diagnostic` stays as the common base and the home of the
methods. `XPerl::Kind::` is better than `XPerl::Role::`, which would
claim all roles in XPerl for diagnostics.

The old top-level names can stay valid for a release at no cost by
keeping them in the ancestry: `XPerl::Error` is a subclass of
`XPerl::Diagnostic::Error`, which is a subclass of `XPerl::Diagnostic`.
Then `isa XPerl::Diagnostic::Error` is still true for every error.

I would not do (c). `X::` is short, but a one-letter top-level
namespace is a large claim for a fork to make. I would not do (d).
A leading `::` means `main::` everywhere else, and a bare `Timeout`
would change meaning when a program declares its own role of that
name.

Code names do not change. The 283 `ERROR_INTERNAL_*` codes keep that
prefix although their class is `Panic`, and the cancellation code stays
`ERROR_ASYNC_TASK_CANCELLED`. A code name is an identifier, not a
classification. rustc keeps retired codes documented for the same
reason [D7].

### Q9. Migration

Codes, numbers, templates, language packs, warning categories,
`diagnostics`, `find_diagnostic` and the JSON document do not change.
The class is not part of `xperl.diagnostic.v2` as documented in
`XPerl::Diagnostic`. Section 5 has the stages.

**What breaks.**

- `isa` tests on retired classes. In core that is about half of the 16 sites:
  `Error::IO::Async`, `Note::Context::AsyncIO`,
  `Error::Unsupported::Feature`, `Error::IO::Async::SystemFailure`,
  `Error::Strict::Vars`, and the two `Error::Numeric` tests in
  `xperl_catalog.t`.
- `isa XPerl::Diagnostic::Error` stops matching panics and
  cancellation. That is the purpose. `XPerl::Task` documents
  `Error::Async::Cancelled`, and its awaiters need an audit.
- Module catalogs that name a retired parent, such as the
  `Error::Numeric::Domain` example in the `Catalog` POD.
- `ref($d) eq '...'` comparisons, if any exist outside tests.
- The class browser and the registry TSV in `Porting/diag-review/`.

A retired class should fail loudly. The proposal's 6.5 already makes an
unknown name under `XPerl::Diagnostic::` a compile error in a `trap`
head. Regen should keep a table of retired names and their
replacements, so the error can say "use `XPerl::Error::Value`". rustc
does this for lints with `register_renamed` and `register_removed`
[D6].

**What can be staged.** Everything except the two family moves. Those
change what `isa Error` means and should land together, before `trap`
ships, as E17 says.

**The review workflow** gets simpler questions. Today a reviewer
chooses or invents a class. Under this design a reviewer answers four
closed questions per code: which family (checked against severity),
which subject (from 16), which kind if any (from 8), and which
relation. Topic stays a tag. The existing review data carries over: the
`subject:*` and `condition:*` tags are the evidence for subject and
kind, and `diagnostic-error-family-proposal.tsv` already has
`is_internal`, `is_panic` and `platform` columns.

## 4. Comparison

| System | Top-level split | What the type tree encodes | Cross-cutting mechanism | Finest unit a handler names | Does a broad handler catch cancellation? | What its designers regretted |
| --- | --- | --- | --- | --- | --- | --- |
| **XPerl today** | Error, Warning, Note | subject, 6 levels, 541 classes | none (`does` is false on diagnostics) | code, via `has_diagnostic` | yes | grown by migration, not designed |
| **XPerl proposed** | Error, Panic, Interrupt, Warning, Note | disposition, then subject, then kind | kind roles, also the third class level | code (`is`), 1683 of them | no for `isa Error` and default `trap` | - |
| Python | `BaseException` over `Exception` [P1] | mixed: kinds (`LookupError`) and subjects (`OSError`, `ImportError`) | multiple inheritance | class, then `errno` by hand | no since 3.8 [P5] | old `IOError`/`OSError` split [P4]; cancellation under `Exception` [P6]; bare `except` [P7] |
| Java | `Throwable`: `Error`, `Exception` [J1] | package and subject | interfaces | class | yes, `InterruptedException` [J4] | checked exceptions [J2][J3] |
| .NET | `Exception`: `SystemException`, `ApplicationException` | who threw | interfaces, `when` filters | class, `HResult` | yes [N4] | `ApplicationException` [N1][N2] |
| Ruby | `Exception`, with `StandardError` as the default rescue [Y2] | mixed | modules | class | n/a | `Timeout::Error` under `Interrupt` [Y4]; `LoadError` outside `StandardError` [Y3] |
| Raku | `Exception`, and `X::Control` for control flow [R4] | one class per condition | roles `X::IO`, `X::OS`, `X::Comp` [R1][R2][R3] | class | control exceptions go to `CONTROL` | - |
| Rust | `Result` and `panic!` [U3] | none: enums per library | traits, `ErrorKind` [U1][U4] | enum variant | n/a | `ErrorKind::Other` [U2] |
| Go | error values and `panic` | none | sentinels with `errors.Is`, interfaces [G1][G3] | sentinel value | caller tests `context.Canceled` [G4] | `Temporary()` [G2] |
| Swift | `Error` protocol | none: enums per library | protocols | enum case | yes, `CancellationError` is an `Error` [S1] | - |
| POSIX errno | none | flat list of codes [X1] | none | code | `EINTR` is a code | aliased values (`EAGAIN`/`EWOULDBLOCK`) [X1]; codes reused "under circumstances other than those described" [X2] |
| Common Lisp | `condition`: `serious-condition`, `warning` [C1] | subject and kind, multiple inheritance | mixins | class | n/a | - |
| clang | 6 levels from Ignored to Fatal [D1] | none: IDs in groups | nested, overlapping groups [D2] | diagnostic ID | n/a | - |
| rustc | error, warning, note, help [D6] | none: codes and lints | overlapping lint groups [D4] | `E0308`, lint name | n/a | renames need a table [D6] |
| Perl `warnings::` | W, D, S, F, P, X, A in perldiag [L1] | category tree mixing subjects and kinds [L2] | none | category | n/a | `FATAL => 'all'` [L3] |
| Kotlin | JVM | JVM | interfaces | class | yes [K1] | documented as a hazard [K1] |
| Erlang | error, exit, throw [E1] | none | patterns | term | `exit` is its own class | - |

What I take from each:

- **Python**: the family above the ordinary error class, the 3.8 move,
  and PEP 3151's idea of a small set of kind subclasses. I leave its
  mixed tree.
- **Java**: `Error` apart from `Exception`. I leave checked exceptions,
  and so any axis for "must handle".
- **.NET**: the negative lesson. No level for who threw.
- **Ruby**: the default handler should not see everything. Not its
  choice of what goes outside.
- **Raku**: roles for the cross-cut, a role that carries data
  (`X::OS` has `os-error`), control exceptions on a separate path.
- **Rust**: a small kind vocabulary that must be able to grow. No
  catch-all kind.
- **Go**: kinds that any module's error can answer for. `Temporary` is
  not a kind.
- **Swift**: nothing structural. Its `CancellationError` is one more
  case of cancellation as an ordinary error.
- **POSIX**: codes are identity and stay flat. Classification is a
  separate layer.
- **Common Lisp**: serious conditions that are not errors.
- **clang and rustc**: severity is not identity. Notes belong to
  another diagnostic. Renames are recorded.
- **Perl**: W/D/S/F/P as the families. The category tree as the warning
  classes, untidied.

## 5. Migration plan

Each stage builds and passes the suite alone.

**Stage 0. Decide, and freeze.** Settle H1 to H5. Stop adding classes
through the review workflow. New codes take an existing class.

**Stage 1. Catalog fields, no class changes.** Add `subject`, `kind`,
`platform` and `relation` to catalog entries. Fill `subject` from the
table in `map-classes.pl`, `platform` from the review TSV, and `kind`
only where reviewed. Regen validates the values against closed lists
and reports family and severity mismatches as warnings. Nothing
observable changes.

**Stage 2. Roles.** Create the `XPerl::Kind::*` role packages. Teach
`sv_does_role_sv` and `DOES` about registered diagnostic classes.
Generate the role bit set in the registry. Start with `Timeout`, where
the three seed classes exist already. This is the proposal's 5.4 with a
different namespace.

**Stage 3. Families.** One branch, before `trap` ships:

- add `Panic` and `Interrupt`, move `Error::Internal::*` and
  `Error::Async::Cancelled`;
- move the `context_hint` codes to `Note::Context`, with the producer
  fixes of the proposal's 5.5;
- resolve the 47 severity mismatches in `Error::Internal`;
- make regen's family and severity check an error;
- audit `XPerl::Task`, `Task::Group` and `CleanupScope` for code that
  relies on cancellation being an `Error`.

**Stage 4. Collapse the tree.** Regen derives each class from
`family`, `subject` and `kind`, and the hand-written `class` fields and
most of `diagnostic_classes` are removed. Add the retired-name table.
Update the 16 `isa` sites, the `Catalog` POD and `perlexcept`. Fold the
uncategorized warning classes into `Warning`.

**Stage 5. Short roots.** Add `XPerl::Error` and the others, keeping
the old top-level names as ancestors. Skip if H2 goes the other way.

**Stage 6. Kinds by review.** Subject by subject, assign kinds with
producer review, `Async`, `IO`, `Load` and `System` first. Each
assignment adds a `Subject::Kind` class and breaks nothing, because the
new class is a subclass of the old one.

**Stage 7. Module catalogs.** `family` and `kind` in
`XPerl::Diagnostic::Catalog->define`, with `class` and `parent`
accepted for a release.

**Later.** Kind chosen from a parameter at construction (E9). Under
this design that is concrete: a catalog rule maps `errno` values to
kinds, and the constructor picks `Error::IO::NotFound` for `ENOENT`.
This is what PEP 3151 does [P4].

## 6. Worked `trap` examples

Short roots are assumed (H2).

Retry policy that does not care about the subject:

```perl
try { $result = await fetch($url) }
catch ($e) {
    trap ($d does XPerl::Kind::Timeout)     { return retry_later($url) }
    trap ($d does XPerl::Kind::Unavailable) { return retry_later($url) }
    trap ($d does XPerl::Kind::NotFound)    { return undef }
}
# Anything else, including a cancellation, is rethrown unchanged.
```

Optional module, with the conjunction as a class:

```perl
try { require Some::Accelerator }
catch ($e) {
    trap ($d isa XPerl::Error::Load::NotFound) { $have_xs = 0 }
}
# A syntax error inside Some::Accelerator is not NotFound and propagates.
```

A supervisor that logs failures and lets cancellation through:

```perl
try { $worker->run }
catch ($e) {
    trap ($d isa XPerl::Panic) { log_fatal($e); exit 70 }
    trap ($d isa XPerl::Error) { log_error($e); restart($worker) }
}
# Interrupt::Cancelled matches neither trap and is rethrown.
```

Cleanup on cancellation, which has to name it:

```perl
catch ($e) {
    trap ($d isa XPerl::Interrupt) { $conn->abort; $e->rethrow }
    trap { $conn->close; $e->rethrow }
}
```

A fatalized warning, by category:

```perl
use warnings FATAL => 'numeric';
try { $n = $text + 0 }
catch ($e) {
    trap ($d isa XPerl::Warning::Numeric) { $n = 0 }
}
```

A module's condition, three ways:

```perl
catch ($e) {
    trap ($d is My::Queue::EMPTY)        { ... }   # exactly
    trap ($d isa My::Queue::Error)       { ... }   # anything from the module
    trap ($d does XPerl::Kind::NotFound) { ... }   # without knowing the module
}
```

A thrown object from a CPAN class:

```perl
catch ($e) {
    trap ($x isa HTTP::Exception) { handle_http($x) }  # the object itself
    trap ($d isa XPerl::Error)    { ... }              # binds the wrapper
}
```

## 7. Open decisions

H1. **Families.**
Options: (a) three, as today, with `Cancelled` and `Internal` as roles;
(b) four, one "do not swallow" family; (c) five, by disposition.
*Recommendation:* (c). It settles E17.

H2. **Root names.**
Options: (a) `XPerl::Diagnostic::Error`, `XPerl::Diagnostic::Role::`;
(b) `XPerl::Error` and `XPerl::Kind::`, old top levels kept as
ancestors; (c) `X::`.
*Recommendation:* (b). It replaces E20.

H3. **What the default `trap` matches.**
Options: (a) everything; (b) everything except `Interrupt`; (c) only
`Error` and thrown objects.
*Recommendation:* (b). Python's bare `except` catches `BaseException`
and a PEP tried to remove it for that reason [P7]. Ruby's bare `rescue`
catches only `StandardError` [Y2]. Under the proposal's implicit
rethrow (E21 a) an unmatched cancellation continues by itself.

H4. **Is out of memory a `Panic`?**
Options: (a) `Error::System::Exhausted`; (b) `Panic`; (c) a sixth
family, as Common Lisp's `storage-condition` suggests.
*Recommendation:* (a).

H5. **Where roles attach.**
Options: (a) per class with hand-designed classes (E8 as written);
(b) per code; (c) per class, with `Subject::Kind` classes generated.
*Recommendation:* (c).

H6. **The subject list.**
The 16 in Q4, and the folds in `map-classes.pl`. The arguable ones are
`Phase` and `LexicalImport`/`LexicalExport` into `Load`, `Strict` and
`Compilation` into `Syntax`, `Pack` and `Format` together, `Taint` into
`Security`, and `Memory`, `Run`, `RNG`, `Threads` and `Debugger` into
`System`.
*Recommendation:* accept the list as a start and let review move
individual folds.

H7. **Code names that disagree with the family.**
`ERROR_INTERNAL_*` under `Panic`, `ERROR_LOAD_CONTEXT_*` under `Note`,
`ERROR_ASYNC_TASK_CANCELLED` under `Interrupt`.
Options: (a) leave them; (b) add alias names (`PANIC_*`, `NOTE_*`) that
resolve to the same number.
*Recommendation:* (a) now. Aliases can come later without breaking
anything.

H8. **Class stashes: eager or lazy.**
Options: (a) create all at startup, as today; (b) create a class when
its first diagnostic is constructed or when it is named.
*Recommendation:* (a) while the count is near 180. Measure first.

H9. **A `Compile` role**, as Raku's `X::Comp`.
Options: (a) leave phase in the `kind` field; (b) add a role for
`CORE_COMPILE` codes.
*Recommendation:* (a). No handler need has been shown.

H10. **Subject roles across families.**
Options: (a) none; (b) generate `XPerl::About::Regexp` and the like,
done by `Error::Regexp`, `Panic::Regexp` and `Warning::Regexp`.
*Recommendation:* (a).

H11. **Module-defined interrupts.**
Options: (a) modules may not define `Interrupt` codes; (b) they may;
(c) also a role that a thrown object can do to be treated as one.
*Recommendation:* (a) for the first version. Cancelling with a custom
reason already exists in `XPerl::Task`, and what family such a reason
has needs its own look.

H12. **`does` on old-style blessed objects in a `trap`.**
Options: (a) nominal only; (b) fall back to `->DOES`.
*Recommendation:* (a).

H13. **A role that carries `errno`.**
Raku's `X::OS` provides `os-error` [R1].
Options: (a) `errno` stays a parameter by convention; (b) a role
`XPerl::Kind::OS` with an `errno` method, orthogonal to the one-kind
rule.
*Recommendation:* (a) until E9 is taken up. Then (b) is the natural
home.

H14. **`Unavailable` in place of `Transient`.**
*Recommendation:* yes. See Q2.

## 8. What I could not verify

- Nothing here is built. Every statement about proposed behaviour is a
  design claim.
- The kind assignments in `mapping.txt` and `mapping-codes.tsv` are
  seed guesses from tags and code names. I read no producer. The count
  of 58 `Subject::Kind` classes is an upper bound from those guesses.
- I did not read the async scheduler, `XPerl::Task` or `Task::Group`
  for code that depends on cancellation being an `Error`. I saw only
  that five call sites construct `ERROR_ASYNC_TASK_CANCELLED` as a
  default reason.
- I did not check whether the 47 `Error::Internal` codes with severity
  `FATAL_ERROR` are panics or misfiled errors.
- I read `sv_does_role_sv` and ran probes. I did not read `class.c` or
  `pod/perlclass.pod` in full, so the claims that a role may compose a
  role and that `DOES` is structural rest on the API comment and the
  brief. The probe in which `DOES` stayed false after a role was pushed
  onto `@ISA` is unexplained.
- The cost of `does` as a bit test, and of 180 against 541 stashes at
  startup, is not measured.
- I did not check whether the class name appears in any rendered output
  other than the documented JSON fields.
- The built interpreter named in the brief could not load `List::Util`
  ("undefined symbol: PL_body_roots"), so `map-classes.pl` was run with
  `xperl/perl`. The probes ran on the interpreter the brief names.
- Sources: Ruby's `Timeout::Error` change is confirmed from the 1.8.7
  and 1.9.1 sources, but no NEWS entry was found and the exact release
  is not pinned down. The Kotlin documentation does not say in so many
  words that `catch (e: Exception)` swallows cancellation; that follows
  from the class hierarchy and the quoted warning. The phrase "does not
  add significant value" often attached to `ApplicationException` is
  not in the current Microsoft page and is not used here. clang's
  manual does not state that notes have no group. Apple's
  `CancellationError` page was not fetched; SE-0304 was.
- I did not read the other designer's work or the
  `exception-hierarchy` directory.

## Errata

Found during the cross-review of Astra's design. The text above is
unchanged. `response-to-codex.md` has the details and
`probe-cancel.pl` reproduces the first two items.

1. **A cancelled task does not see its cancellation as an exception.**
   Q1 describes `Interrupt` as "someone asked this code to stop", and
   section 6 has a "cleanup on cancellation" example that traps
   `XPerl::Interrupt` and rethrows. Both are wrong for today's runtime.
   `XPerl::Task::cancel` closes the suspended fiber. Scope cleanup runs,
   and no `catch` in the cancelled body runs
   (`t/op/async_cancellation.t` asserts "cleanup blocks run, and nothing
   sees an exception"). The exception goes to the task's waiters. So the
   Python 3.8 problem quoted in Q1, a broad handler in the cancelled
   coroutine swallowing the request, cannot happen here. What the
   `Interrupt` family protects is a waiter that would otherwise treat
   "the task I awaited was cancelled" as an ordinary failure. Cleanup in
   the cancelled task belongs in `defer`, not in a trap.

2. **A cancellation with a caller-supplied reason holds no cancellation
   diagnostic.** The waiter receives the reason object itself. A task
   group terminates the siblings of a failed member this way, so their
   waiters see the member's failure. H11 said this "needs its own
   look". The fact is that the `Interrupt` family as designed covers
   only the default reason.

3. **Not all 14 `context_hint` error codes can move to `Note::Context`.**
   Q6 and Stage 3 move all of them. The proposal's 5.5 makes
   `ERROR_PHASE_BEGIN_FAILED` and `ERROR_PHASE_CALL_QUEUE_ABORTED`
   contexts that contain their cause, and `Note` classes are
   `leaf_only` in `diag_conf.pl`, so a `Note` cannot hold contents.
   Those two stay `Error` classes with relation `context`. The other
   twelve need a producer check before they move. The rule "every
   annotation is in a `Note` class" therefore cannot be a regen error
   from the start. "Every `Note` is an annotation" can.

4. **`List::Util` loads in the probe build.** Section 8 reports that
   `topic/multi-unreachable-clause/perl` failed to load it with
   "undefined symbol: PL_body_roots". At `a7eca9b923`, with the build
   products dated 15 December, `use List::Util` works there. I did not
   find out what had been wrong.
