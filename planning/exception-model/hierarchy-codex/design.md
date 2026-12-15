# A diagnostic hierarchy for handlers

This independent design reviews the [exception model proposal](../../exception-model-proposal.md)
at `ac49117d55`. The [open decisions](#open-decisions) summarize the
choices for cross-review. See also the [sources](sources.md) and
[side-by-side diagram](today-proposed.svg).

## Summary

A handler needs to answer three questions. Can this failure be handled
here? Which failure happened? Does a group of failures share a fact the
handler can use? Use a small class tree for the first question and for
ordinary families with a common handling boundary. Use the existing code
and number for exact identity. Use nominal roles for facts that cross
family boundaries, starting with `Timeout`.

Keep `Error`, `Warning` and `Note`. Add sibling families `Interrupt` for
runtime requests to unwind and `Panic` for interpreter failures where
continuing would be unsound but unwinding is supported. Move task
cancellation to `Interrupt::Cancelled`. An operation reporting a missed
deadline is still an `Error`, even when the operation stopped work to
enforce the deadline. Keep other internal diagnostics in
`Error::Internal` until someone reviews their producers.

Moving a class is only half of cancellation protection. A `require`
failure can carry both an ordinary load context and the cancellation
that caused it. Since a trap handles the whole exception, a selective
catch with either an ordinary class test or a default could still swallow
the cancellation. When a protected condition caused the unwind, let only
a trap that names its protected family, subtype or exact protected code
handle the exception. Apply this across a batch as well as a context.
Keep the legacy semantics of plain `catch` and `eval`.

For ordinary errors, retain families such as `Error::IO`, `Error::Load`,
`Error::Syntax` and `Error::Regexp`. Keep selected narrower families
where a caller has a distinct response. Fold implementation leaves into
their nearest retained family. The code identifies an operation-specific
case such as division by zero. A role groups two different deadline
reports without making asynchronous I/O inherit from the task scheduler.
Keep roles on registered classes. Select a different subclass at capture
time only when a reviewed parameter value changes which fact is true.

Keep warning policy in `warnings::` and the diagnostic's category set.
Retain the fatalization wrapper and original warning. Keep `relation`
explicit per code. It determines which records are visible to handlers,
independently of their class. Start with qualified class and role names
and a small documented matching surface. Settle the protected behavior
before shipping `trap`, then stage the ancestry changes with the producer
review workflow. Codes and numbers stay stable throughout.

[Proposed top levels](top-levels.svg) · [Today and proposed](today-proposed.svg)

## 1. Top-level families

Keeping three families gives existing handlers the most compatibility.
We could mark cancellation with a role or a delivery flag and require
every handler to check it. A sibling family gives an honest answer to a
plain `isa Error` query and a place for explicit interruption handlers.
A single sibling for cancellation and interpreter faults would give a
broad boundary handler one target, but would group conditions with very
different responses.

Use these immediate subclasses of `XPerl::Diagnostic`.

| Class | Boundary |
| --- | --- |
| `Error` | Ordinary failures, including mistakes in the caller, unavailable resources and operation deadlines. Broad fallback or failure reporting can be appropriate. |
| `Warning` | A report subject to warning delivery policy, including when it contributes to an unwind. |
| `Note` | Ancillary information. Keep the existing leaf restriction. |
| `Interrupt` | A request for execution to leave its current scope, with `Interrupt::Cancelled` as the first subtype. |
| `Panic` | An interpreter invariant failure for which the runtime can still deliver and unwind. A boundary may log, terminate or discard the affected interpreter. |

`XPerl::DiagGroup` remains the shared parent of the exception collector
and the diagnostic base. There is no need to build another
`BaseException` between them. The diagnostic base already gives
inspection code a common type. `Error::ControlFlow` currently describes
illegal uses of control constructs, such as a bad `goto`. Keep those
as ordinary errors, folded into `Error` where the leaf brings no value.
A future structured exit request or interrupt raised by safe signal
delivery would belong under `Interrupt`. Existing `exit`, raw signals
and ordinary loop or routine control retain their own execution paths.
Likewise an interrupted syscall reporting `EINTR` is an operation
failure. A task's `with_timeout` reports failure to its observer.
Cancellation injected to enforce a deadline inside a task is control
flow, and a timeout result returned to its caller is ordinary failure.
Python's `asyncio.timeout` makes that boundary explicit. [asyncio timeout](https://docs.python.org/3/library/asyncio-task.html#asyncio.timeout)

Neither `INTERNAL_ERROR` nor the existing `Error::Internal` branch is
a proof of unsafe state. The snapshot has 283 codes in that branch and
236 with that catalog severity. Review panic emit APIs, any producer
overrides, and the invariant that failed. Migrate a code to `Panic` only
when every supported throwing path can meet that contract. A runtime
abort that cannot unwind stays an abort. An OS failure observed inside
the interpreter can remain an ordinary error. Keep `Panic` available
for audited cases without bulk-promoting the internal branch.

### Protect the unwind, including when it has context

E17 offers a sibling class alone, leaving everything catchable, or a
warning around broad async traps. None covers a mixed exception.
When cancellation reaches `require`, a transparent load context can be
an `Error`. A batch can also contain an unrelated ordinary error.
An `isa Error` arm can match either one and consume the whole exception.

Use the following rule in a catch containing traps, even if its only
trap is a default.

- For ordinary unwinds, use the proposal's conditions and source-order
  matching. A default handles any ordinary unwind that reaches it,
  including one carrying an opaque user reference.
- If the unwind carries a protected condition, dispatch on the
  protected candidates only. An arm is eligible if its `isa` target
  is `Interrupt`, `Panic`, or a registered subclass of either, or if
  its `is` target is a code declared to produce a protected condition.
  A marker role, the diagnostic root, and a default offer no such opt-in.
  Among eligible arms, first match still wins. As with ordinary traps,
  a match acknowledges the entire exception. If more than one protected
  condition can be thrown together, a handler for one would thereby
  acknowledge the others. For the first release, aggregate producers
  should forward a single primary protected condition and retain cleanup
  failures as annotations. If independent protected roots are admitted
  later, revisit whole-exception handling alongside `split`.
- With no eligible matching arm, use the proposal's unmatched neutral
  rethrow, preserving the original exception and compatibility value.
  Explicit ordinary statements in a catch can still consume an unwind
  by leaving the catch themselves. The protection applies to trap
  selection and falling through, not to arbitrary user control flow.
  Plain `catch` and `eval` keep their existing catch-all semantics.

Reachability must use the same eligibility rule. An earlier default or
`isa XPerl::Diagnostic` arm can make a later ordinary arm unreachable,
while a later protected arm remains reachable. A default-only catch that
falls through on a protected unwind must rethrow just as a catch with a
conditional trap does.

Ordinary `conditions` inspection still sees context and its exposed
cause. Track a protected unwind at the throw and propagation boundaries
so its primary condition is selectable even if ordinary causes are
closed. A context or wrapper that retains a protected cause must keep
that cause visible, or carry it as a root if it closes its contents.
Do not infer protected delivery by searching the raw tree. A previously
caught cancellation attached for debugging and a suppressed cleanup
panic are annotation data. Neither should change trap selection for
the failure that actually caused the unwind.

Audit custom cancellation reasons before shipping this rule.
`Task::cancel` currently accepts a supplied exception, and a reason can
also be delivered as a normal failure during another operation. The
cancellation boundary should associate a primary
`ERROR_ASYNC_TASK_CANCELLED` diagnostic with a new canonical envelope
when the supplied reason is ordinary. Retain the supplied reason by
reference as explanatory data and keep the legacy compatibility value
where that boundary currently exposes it. Publish the envelope once
per delivered cancellation. This leaves shared reasons reusable and
does change canonical envelope identity for those deliveries. Do not
substitute a cancellation for a failure that wins the race or for a
panic during cleanup that actually prevents safe execution. If identity
constraints rule out a new envelope, a protected primary carried by
the unwind state is the alternative. That state must survive storage
and rethrow. An ambient flag on the task or a scan for a matching code
is insufficient.

## 2. Axes

A pure subject tree is browsable but cannot answer a question such as
“was a deadline exceeded?” A pure cause tree puts assumptions about
blame into parentage. The same type mismatch can come from a bug, parsed
user data or an extension. A recoverability tree would answer a question
that depends on the caller's context.

Keep the family boundary in classes. Within `Error`, use the failed
interface or operation family where it tells a caller what to do. Treat
the producing subsystem, phase and platform as catalog metadata for
browsing. Keep the existing `kind` and delivery metadata. Add a role
only when the fact is both cross-cutting and invariant over all instances
of its class.

| Candidate axis | Representation |
| --- | --- |
| Subject | Primarily the ordinary family, such as `IO`, `Load` or `Regexp`. Fine-grained producer grouping stays in catalog and review metadata. |
| Cause | No blame classes for user, application or environment. Expose facts such as a captured OS error in parameters, or a narrow role such as `WouldBlock` after review. Use `Panic` for a delivery boundary, not a generic interpreter-origin label. |
| Recoverability | The handler owns it. Partial progress, idempotence and available fallback determine whether it can continue. |
| Transience | Prefer specific facts such as `Timeout` or a reviewed `WouldBlock`. Avoid a public `Transient` or `Retryable` marker until there is a contract beyond a guess about a future attempt. |

Start `Timeout` with `ERROR_ASYNC_TASK_TIMEOUT` and
`ERROR_ASYNC_IO_TIMEOUT`. It means the operation's reporting boundary
says its deadline elapsed. It says nothing about whether retry is safe,
whether the underlying work was cancelled, or how much completed.
Use `Interrupt::Cancelled` for the first cancellation match. Defer a
separate `Cancelled` role until there is a use spanning more than that
family. Also defer `NotFound` and `PermissionDenied` until their
contracts and producer paths are reviewed. For example, a failed
`@INC` search has a narrower contract than a resource reported absent
by one filesystem operation. Go deprecated `net.Error.Temporary`
because its semantics did not hold across callers. [Go net.Error](https://pkg.go.dev/net#Error)

## 3. Classes and roles

Two alternatives are per-code tagging in `does` and converting the
diagnostic implementation wholesale to native `class`. Keep registered
package classes and attach a small set of real nominal marker roles to
each class, inherited transitively. This agrees with E8. Per-code
tags may remain useful in review or an accessor, but a membership test
depending on the instance would disagree with the same test on the
class. Moving to native classes would be a representation project and
would tie this design to changing the current C allocation, blessing and
registry paths. Multiple `@ISA` parents can express overlapping
categories, at the cost of method resolution and multiple ways to
inherit the same promises. Marker roles need no extra parent.

Retain subject classes only when callers have reason to name them, and
retain distinct concrete classes when they carry a different role set.
For example, the task deadline and I/O deadline share the `Timeout`
role while staying in their respective families. Fold the platform
branches into review metadata and turn the warning category mirror
into category data. Do not create a role for each retired class.

Extend the registered-diagnostic path of `sv_does_role_sv`. A diagnostic
object and its registered package name report the same nominal roles.
`isa` continues to use ancestry. `DOES` on a registered diagnostic
should retain the normal affirmative answers for self and ancestors,
and add its nominal role answers. The two operators can therefore agree
on declared role membership without making `DOES` and `does`
synonyms. Preserve normal method overrides for legacy user objects.
The matcher uses the infix semantics and needs no user-supplied
`DOES` invocation. Check `builtin::does` and any other structural
callers where applicable for the registered default. Never add roles
to `@ISA` to make existing `isa` return true.

Core class descriptors can flatten the inherited core role set at
generation time. For a registered stash, resolve the role target to an
actual role stash and compare an interpreter-local ID or stash identity
in the flattened set. A small sorted set suffices initially. Append or
intern module sets when their catalog is registered. Keep cache ownership
per interpreter, with clone and late registration tests. Avoid creating
stashes for missing names, doing a package method lookup per core
candidate, or traversing roles on every throw. Generated core
registries already initialize class stashes at bootstrap. Install
core marker stashes before checking built-in role targets in normal
compilation, accounting for diagnostics thrown before full bootstrap.
Keep roles immutable after registration and tie nominal membership to
the registered ancestry contract. Arbitrary edits to `@ISA` of a diagnostic stash
are outside that contract. Do not freeze the general Perl package
system. Measure before introducing bitsets or a per-trap cache.

E9 can use a reviewed table of `(code, error domain, captured value)`
to choose a registered subclass beneath the code's default class.
For example, an I/O failure that captures a POSIX `EAGAIN` for a
nonblocking operation can get an I/O subclass with a `WouldBlock` role,
if the operation contract supports that interpretation.
The original code, number, default family, captured errno and other
parameters survive. Unrecognized or missing data selects the default
class. Keep POSIX errno distinct from resolver and platform-specific
domains, and account for numeric aliases such as `EWOULDBLOCK`.
Choose the class once at capture and preserve it on `derive`. Type
selection must use validated immutable capture data or explicitly
reject subsequent edits to classification inputs. Reachability
analysis must consider all possible classes of a code. Defer the table
until there is a concrete caller. A parameter check suffices today.
[PEP 3151](https://peps.python.org/pep-3151/) · [POSIX errno.h](https://man7.org/linux/man-pages/man0/errno.h.0p.html)

## 4. Granularity

One class per code adds a second spelling for the same condition and
hundreds of stashes. A base class plus codes is small, but makes every
handler that deals with a family enumerate its cases. Keep a middle
layer when a common response or extension contract justifies it.
PEP 3151 is the model for such a boundary. Python merged several
implementation-dependent OS exception names and then introduced
subclasses around conditions callers actually distinguish.
[PEP 3151](https://peps.python.org/pep-3151/)

The proposed starting public `Error` children are `Async`, `Call`,
`Compilation`, `FatalizedWarning`, `IO`, `Internal`, `Load`,
`Numeric`, `Regexp`, `Strict` and `Syntax`. A compile summary and a
syntax failure remain useful distinct targets. `Load` includes module
lookup and load context. `IO` includes operation failures at the
I/O interface, including its async backend. It does not cover every
diagnostic emitted by a system call or every scheduler failure. Retain
`Call::Binding` for call signature failures and the established
`Strict::{Refs,Subs,Vars}` boundaries. Keep the two concrete deadline
classes for role membership, pitching the I/O deadline as `IO::Timeout`
after compatibility review. `Error::Internal` is a migration boundary
for unreviewed internal cases. A module can still add a stable family
in its own namespace. These seed choices are review targets, not claims
that every current member satisfies the intended contract.

Keep `Warning` and `Note` small. Keep unmatched operations at their
family root and common diagnostic interfaces at their existing root.
The mapping projects current paths onto that starter tree. It marks
branches that need producer review rather than treating a prefix as
proof of membership. A typical trap uses a code to supply one fallback,
a family to translate or report a whole operation's failures, or a role
to handle a fact shared by multiple operations. A numeric domain
handler that only wants division by zero should name the code.

## 5. Warnings

Keeping the warning category mirror preserves `isa` and familiarity.
Making each category a nominal role looks smaller, but dynamic category
sets would require instance-dependent membership or registered classes
for combinations. Both would make category policy part of the type
system. Use one `Warning` class by default, with a retained category
set and an explicit category query if callers need one. Define separate
exact-set membership and ancestor-category matching. The old
least-common-ancestor class does not represent every member of a
multi-category warning. Preserve the category IDs, lexical policy,
delivery checks and hooks, including dynamic and uncategorized cases.
The `warnings::` tree belongs in warning policy. [Perl warnings](https://perldoc.perl.org/warnings)

Retain `ERROR_FATALIZED_WARNING_WRAPPER` and its
`Error::FatalizedWarning` class. Its relation is `wrapper`. In a
fatalized group the original warning, with its original code,
categories, severity and identity, is a candidate before the wrapper.
A warning alongside an unrelated fatal error stays out of
`conditions`. A fatalized warning can run a warning-code trap or a
broader `isa Warning` trap. A broad `isa Error` matches the wrapper.
Changing warning policy does not rebless the original warning, as a
shared record can appear at more than one delivery boundary. Clang
and rustc also let policy raise a group's effective delivery level
without reassigning the individual diagnostic or lint. [Clang controls](https://clang.llvm.org/docs/UsersManual.html#options-to-control-error-and-warning-messages) · [rustc lint levels](https://doc.rust-lang.org/rustc/lints/levels.html)

## 6. Notes, hints and context

Inferring `relation` from class would save catalog entries and work
for some notes today. Putting it only on containment edges would allow
a code to play arbitrary roles at different sites. Keep it per code as
in E15, with a closed default. A primary `condition` is closed.
A `wrapper` yields to its payload. A `context` is an actionable
outer failure and exposes its retained inner failure. An
`annotation` and its subtree are excluded from selection. Keep the
proposal's instance-level note treatment when producers lower severity.

Require explicit `relation => 'annotation'` for registered Note
codes. Generation can report a missing declaration and can verify the
Note class's existing leaf restriction. Use that restriction for
structure and use relation for matching. Avoid shared defaults inferred
from class names. A warning or an error code may need transitional
annotation treatment without a class change. A hint unrelated to a
particular primary record can still be an independently delivered
warning if that is what its producer means. A require failure is an
`Error::Load` context even if its cause is also a load error. A
rethrow location is an annotation even if its old code starts
`ERROR_`. If a producer still emits fatal context text as an
independent error, change the producer before marking the record
ancillary. Keep the raw `diagnostics` walk for reports and tools.
The proposed protected unwind rule is an explicit propagation
invariant. It does not open arbitrary closed subtrees.

## 7. User and module exceptions

One option is a required user exception base analogous to
`ApplicationException`. Another is to let modules continue throwing
opaque references and leave registration entirely optional. Keep the
second option and make registration useful where a module wants to
publish a stable code and typed parameters. Microsoft now advises
custom exception authors to derive from `Exception` and skip
`ApplicationException`. Authoring origin does not help the caller
choose a response. [Microsoft design guidelines](https://learn.microsoft.com/en-us/dotnet/standard/design-guidelines/using-standard-exception-types)

Extend the existing experimental `XPerl::Diagnostic::Catalog` API.
A module owns codes such as `Example::EMPTY`, English templates, typed
parameters and a class in `Example::Diagnostic::` under a supported
parent such as `Error::Numeric`. Publish qualified codes, with no core
number allocation. Allow several codes to share one class where they
declare the same roles, parent and class capabilities. Reject
conflicting definitions atomically and allow identical registrations.
Require marker roles to exist when registered and allow module-owned
ones alongside core markers. A marker on a catalog package declares
membership only. If a module needs a role with methods or fields, use
ordinary native role composition on its own object instead. Keep
reserved namespace and ancestry checks. The core owns the protected
classes initially. Module authors should use task cancellation APIs to
request cancellation and use ordinary errors for an operation outcome.

A thrown plain blessed object is offered as the original payload ahead
of the carrier. Use its ordinary `isa` and, for classes with nominal
roles, `does`. Keep `is` for registered diagnostics, including
the carrier's own code if deliberately targeted. A custom `DOES`
override retains its value to callers of that method. Do not call it
in a role trap or traverse arbitrary methods to locate an object's
cause. Unblessed payloads remain available through the catch binding
and their carrier, with no typed role or class match. Preserve the
ordinary thrown-reference compatibility projection, also for false
objects. Explain that `isa Error` may match the ordinary carrier
after skipping a plain object. A more specific foreign object arm
belongs before such a broad fallback.

## 8. Naming

Moving to `XPerl::Error` or a short bare namespace reduces typing,
but moves existing package names or creates a second public spelling.
Special-casing leading `::` would give a Perl package token a
trap-only meaning. Retain `XPerl::Diagnostic::Error::IO`,
`XPerl::Diagnostic::Interrupt::Cancelled` and
`XPerl::Diagnostic::Role::Timeout` for the first version. Flattening
unneeded subdivisions shortens class names, with no effect on the
role prefix in E20. Revisit explicit lexical aliases for class and role
targets if actual handlers show a need. Resolve such an alias to the
same registered package before validation and reachability analysis.
Avoid global short aliases. Keep the existing namespace and validation
rules for module code targets.

## 9. Migration

An all-at-once collapse makes it difficult to see whether a regression
came from a new class, changed grouping, or altered dispatch. Carrying
both full trees forever would keep the stash costs and ambiguous
ancestry. Stage it as follows.

1. **Record the baseline and classify dependencies.** Freeze code and
   number identity. Use the review registry, browser and producer
   evidence to inventory actual `isa`, `ref`, subclass and C/XS stash
   users. Record dynamic warning class production separately from the
   catalog class. Reconcile proposals by family before accepting them.
   The shared snapshot has 1,753 entries, including 70 renderers, 544
   classes (85 warning categories) and 307 implicit assignments.
   The dump includes the root but excludes the exception collector
   classes. Its 241 count for classes with at most one direct code
   applies to that diagnostic subtree.
2. **Add metadata and usable selectors.** Introduce explicit relations
   and nominal markers on existing classes. Test the two timeout seeds
   first. Keep type and code access for existing callers while making
   category queries available. Correct producer containment in
   `require`, phases, and other transparent contexts before exposing
   them to `trap`. Validate construction and propagation through
   the existing exception paths and hooks.
3. **Settle the protected boundary before exposing syntax.** Move the
   task-cancellation code from `Error::Async::Cancelled` to
   `Interrupt::Cancelled`. Update internal users and documented
   recommendations to use the stable code or the new class. Any
   published former class can be recognized by a targeted migration
   guide. It cannot retain its old `Error::Async` and `Error`
   ancestry while providing the new `isa` boundary. Ship scoped
   breakage explicitly. Python users who used broad catches for cleanup
   reported that their cleanup stopped running after the reparenting.
   Document the cancellation-specific remedy before the change.
   [CPython discussion](https://github.com/python/cpython/issues/76709)

   Handle custom reasons, wrapped cancellation, mixed roots, and fatal
   cleanup paths in the same milestone. Limit the first panic moves to
   audited producers and allow the set to start empty.
4. **Collapse ordinary branches in reviewed batches.** First change
   callers to a retained family, a code or a supported role,
   depending on the contract they need. Keep compatibility classes as
   leaves below the retained parent where they still have callers
   and their old meaning survives. Where necessary keep a larger
   branch temporarily so its leaf still inherits its old parents.
   Do not make a retired narrow name an alias for a broad family.
   That would make old handlers silently match unrelated failures.
   Retire or move each class at an announced compatibility boundary.
   The `Error::IO::Async::Timeout` assertion in
   `t/op/async_io_diagnostics.t` is a concrete dependency.
5. **Remove the warning mirror once callers can migrate.** Retain
   old behavior while consumers move to a code or category query.
   Review static classes and runtime category-derived stashes as
   separate inputs. Removing the mirror breaks class-based filters
   and exact `ref` checks, and changes subclass planning for
   consumers that inherited a warning class. Test user-facing
   hooks, lexical category masks and parent expansion, multi-category
   payloads, and envelopes and reports across the transition.
6. **Regenerate and test by actual assignment and delivery.** Use
   `regen/diag.pl` and refresh the class registry with
   `regen/diag_mapping.pl` when implementation is authorized.
   Feed generated deltas back to the review browser. Test every
   deliberate ancestry break, stable codes and numbers, role matches
   for objects and class names, module registration and interpreter
   cloning. Validate selector reachability with subclasses and
   candidate filtering, including a default trap and neutral rethrow
   identity and hooks. This stage is an implementation plan.

The [mapping](mapping.txt) lists 542 classes from the diagnostic subtree
and the two collector packages. A collapse row gives the eventual
landing class, subject to producer and caller review.
Run [map-classes.pl](map-classes.pl) with Perl to reproduce the table
from the [snapshot](tree-dump.txt) beside it.

## Worked traps

The examples use the proposed syntax and proposed protected behavior.
Handler functions stand for application policy.

~~~perl
try {
    return await $task->with_timeout($seconds);
}
catch ($value, $exception) {
    trap ($d is ERROR_ASYNC_TASK_TIMEOUT) {
        return use_cached_result();
    }
    trap ($d does XPerl::Diagnostic::Role::Timeout) {
        return report_deadline($d);
    }
    trap ($d isa XPerl::Diagnostic::Error::IO) {
        return report_io_failure($d);
    }
    trap {
        return report_other_failure($exception);
    }
}
~~~

The observer deadline uses the cache. An ordinary I/O deadline reaches
the role arm. The default handles other ordinary failures. Cancellation
passes through unchanged even if the operation adds load or I/O context.

~~~perl
try {
    await $work;
}
catch ($value, $exception) {
    trap ($d isa XPerl::Diagnostic::Interrupt::Cancelled) {
        remember_cancellation($d);
        $exception->rethrow;
    }
    trap ($d isa XPerl::Diagnostic::Error) {
        report_error($d);
    }
}
~~~

This handler explicitly observes cancellation then passes it on. The
error arm is separate. Use the catch's canonical exception rather than
rethrowing the bound diagnostic and losing the original context.

~~~perl
try {
    use warnings FATAL => 'uninitialized';
    process_input();
}
catch ($value, $exception) {
    trap ($d is WARNING_UNINITIALIZED_VALUE_WITH_OPERATION) {
        report_bad_input($d);
    }
    trap ($d isa XPerl::Diagnostic::Error::FatalizedWarning) {
        report_fatalized_warning($d);
    }
}
~~~

The code trap binds the warning. The next arm handles a different warning
that was also made fatal and binds its wrapper.

~~~perl
use Example;
try {
    Example::read_data();
}
catch ($value, $exception) {
    trap ($d is Example::EMPTY) {
        return no_data();
    }
    trap ($obj isa Example::LegacyError) {
        return convert_old_error($obj);
    }
}
~~~

A catalog handler gets the diagnostic. A legacy handler gets the object
that was thrown.

## Comparison

| System | Identity, grouping and handling | What informs XPerl |
| --- | --- | --- |
| XPerl today | Code and number identify a condition. A largely subject-based tree includes warning policy classes. Catch takes the whole unwind and code queries walk the raw diagnostics. | The shared catalog contains enough data for identity, display and migration. It needs a smaller public matching surface. |
| XPerl proposed | Code and number give identity. Single ancestry gives the handling family, nominal roles express cross-cutting facts, and relation controls visibility. Protected unwinds require an explicit arm. | A caller can name the required case at the narrowest useful level. |
| Python | A single raised value uses the `BaseException` tree. `Exception` is the ordinary base, with `SystemExit` and `KeyboardInterrupt` outside it. PEP 3151 merged competing OS/IO types and added errno-selected subclasses of `OSError`. `asyncio.CancelledError` moved outside `Exception` in 3.8 after broad catches swallowed it. | Borrow the ordinary/interruption boundary and constructor selection for factual subtypes. Preserve XPerl's codes and account for its multiple candidates. [Built-ins](https://docs.python.org/3/library/exceptions.html) · [PEP 3151](https://peps.python.org/pep-3151/) · [asyncio exceptions](https://docs.python.org/3/library/asyncio-exceptions.html) · [CPython discussion](https://github.com/python/cpython/issues/76709) |
| Java | `Throwable` branches into `Error` and `Exception`. The latter includes `RuntimeException`. The `Error` and `RuntimeException` hierarchies are unchecked. Checked exceptions must be handled or declared when the compiler sees them escaping. | Borrow the distinction for failures that normal application handlers should let through. The JLS already cites declaration clutter as a reason for leaving common runtime failures unchecked. Keep classification out of signature checking. [JLS §11](https://docs.oracle.com/javase/specs/jls/se25/html/jls-11.html) |
| .NET | `ApplicationException` was an intended home for application-defined exceptions. Current framework guidance says to derive custom exceptions from `Exception` and avoid catching or deriving from `ApplicationException`. | Publish semantic families and module codes. A type whose only contract is where it was authored has no useful handling boundary. [Framework guidelines](https://learn.microsoft.com/en-us/dotnet/standard/design-guidelines/using-standard-exception-types) · [ApplicationException](https://learn.microsoft.com/en-us/dotnet/api/system.applicationexception) |
| Ruby | Bare `rescue` matches `StandardError` and descendants. The full `Exception` hierarchy also includes `SystemExit` and signal exceptions outside that ordinary base. | An ergonomic default can mean ordinary failures. In XPerl this scope belongs to the new trap form because plain catch already has a compatibility contract. [Rescue](https://docs.ruby-lang.org/en/master/syntax/exceptions_rdoc.html) · [Hierarchy](https://docs.ruby-lang.org/en/master/Exception.html) |
| Raku | Domain-named `X::` exceptions coexist with roles such as `X::Comp` for compile-time exceptions and `X::OS` for OS reports. | Different axes can be named without adding parallel trees. Keep the distinction between compile phase metadata and nominal conformance visible. [Types](https://docs.raku.org/types.html) · [X::Comp](https://docs.raku.org/type/X/Comp) · [X::OS](https://docs.raku.org/type/X/OS) |
| Rust | `io::ErrorKind` provides a portable, non-exhaustive grouping. Trait bounds describe shared behavior across types. | Allow new subgroups without requiring a handler to enumerate all of them. Preserve raw OS data and use a nominal role to express an orthogonal classification contract. [ErrorKind](https://doc.rust-lang.org/std/io/enum.ErrorKind.html) · [Traits](https://doc.rust-lang.org/book/ch10-02-traits.html) |
| Go | `errors.Is` can match a sentinel through wrapping or custom equivalence. `errors.As` can find a typed or interface match in the tree. Interface implementation depends on the type's method set. | Exact code matching and selective cause exposure compose well. Exposing a wrapped error becomes part of the API. `net.Error.Temporary` was deprecated for its unclear contract. XPerl can keep role selection nominal. [errors](https://pkg.go.dev/errors) · [Go 1.13 rationale](https://go.dev/blog/go1.13-errors) · [Interfaces](https://go.dev/ref/spec#Interface_types) · [net.Error](https://pkg.go.dev/net#Error) |
| Swift | Types conform to the `Error` protocol. An enum can carry several cases with different associated data. Types can conform to multiple protocols. | Codes and typed parameters cover cases within a family. Cross-cutting conformance does not require more inheritance. [Errors](https://github.com/swiftlang/swift-book/blob/main/TSPL.docc/LanguageGuide/ErrorHandling.md) · [Protocols](https://github.com/swiftlang/swift-book/blob/main/TSPL.docc/LanguageGuide/Protocols.md) |
| POSIX | `errno` values use symbolic names; some, such as `EAGAIN` and `EWOULDBLOCK`, can share a value. The operation provides the context in which a result and its error number mean something. | Store the domain, operation and original value. Classify reviewed meanings and provide a fallback for unknown platform values. [POSIX errno.h](https://man7.org/linux/man-pages/man0/errno.h.0p.html) |
| Common Lisp | `serious-condition` identifies conditions requiring intervention if unhandled, while the signaling operation determines what happens if a handler declines. | Class can describe the handling boundary while delivery remains a separate decision. [serious-condition](https://www.lispworks.com/documentation/HyperSpec/Body/e_seriou.htm) · [error](https://www.lispworks.com/documentation/HyperSpec/Body/f_error.htm) |
| Clang | Warning flag groups can control other flags, and `-Werror` changes the level. | A diagnostic's group membership is useful for policy without driving the class of its record. [Diagnostic groups](https://clang.llvm.org/docs/DiagnosticsReference.html) · [Warning options](https://clang.llvm.org/docs/UsersManual.html#options-to-control-error-and-warning-messages) |
| rustc | A lint group can turn several distinct lints on, and lint levels can make a lint an error. | Maintain identity across delivery levels and treat policy group membership as data. [Lint groups](https://doc.rust-lang.org/rustc/lints/groups.html) · [Lint levels](https://doc.rust-lang.org/rustc/lints/levels.html) |
| Perl | Lexical `warnings::` categories and category groups enable, disable or fatalize reports, with a registration path for modules. | Keep that policy and its API. Avoid an additional public class for each category. [warnings](https://perldoc.perl.org/warnings) |

## Open decisions

- **H1. Protected families and trap dispatch (E17).** Keep all failures
  under Error, add siblings alone, or also require a protected target
  when a protected condition caused the unwind. Use siblings and the
  trap rule. Confirm that `trap { ... }` means default for ordinary
  unwinds and that legacy plain catch stays general.
- **H2. Custom cancellation reasons.** Derive a canonical cancellation
  envelope once, or preserve canonical identity and carry the
  protected primary in unwind state. Prefer the envelope if actual
  compatibility and delivery paths allow it. Review custom reasons
  and first-failure task races before settling it.
- **H3. Panic membership.** Map all internal diagnostics, map all
  panic-tagged producers, or audit the unwind contract case by case.
  Reserve Panic and take the third route. Decide with the interpreter
  and embedding owners which cases can unwind and where they can
  be caught. Give interpreter-owned panic codes separate consideration
  if E10 opens core code construction to application callers.
- **H4. Role attachment and parameter selection (E8/E9).** Use instance
  tags, class-level membership, or no roles initially. Start with
  class-level Timeout. Defer capture-selected subtypes until a real
  POSIX or other producer needs them and permits a stable captured
  input.
- **H5. Public granularity and ancestry retirement.** Keep the full
  registry public, publish a small set with compatibility leaves, or
  collapse immediately. Publish the small set and retain specific old
  leaves while verified consumers migrate. Accept the cancellation
  ancestry break before first release of trap.
- **H6. Warning policy matching.** Keep the category mirror, encode
  categories as roles or use explicit metadata queries. Use queries.
  Confirm the spelling and exact/ancestor semantics before retiring
  category stashes.
- **H7. Relations and protected visibility (E15).** Infer relations
  from classes, make every cause searchable, or require declarations
  with closed ordinary contents. Choose explicit declarations and
  preserve the protected primary at propagation boundaries. Decide
  mutation and derivation rules with the public construction work.
- **H8. Package spelling (E20).** Move namespaces, add short lexical
  aliases or use qualified names. Use qualified names initially and
  measure how they read in actual handlers.

## What I could not verify

The trap syntax, protected dispatch, proposed classes and registrations
are design work. I ran a bounded [probe](probe.pl) on the build at
`a7eca9b923` for current cancellation ancestry, nominal versus
structural membership, a thrown legacy reference, and fatalized warning
class and severity. That probe does not establish semantics
for the redesign.

I did not exhaustively trace cancellation publication, custom reason
identity, task races, internal producers or panic safety. The mapping is
a mechanical class projection. It does not settle per-code relations,
producer overrides, or the inventory of external `isa`, XS and
subclass users. Role lookup, initialization, late registration and
interpreter cloning need implementation measurements and coverage. I
used the POSIX Programmer's Manual republication because the Open
Group's standard URL was inaccessible through web research.

## Errata

In the fatalized warning example, the lexical pragma at the call site
does not enable fatal warnings in a separately compiled
`process_input`. Put `use warnings FATAL => 'uninitialized'` in the
lexical scope of the operation that reads the undefined value. For
example, replace the call within the existing try block with
`my $input; my $result = $input + 1;`. The [probe](probe.pl) exercises
that form.

The deadline example in §1 needs a distinction between runtimes.
Python's timeout context can cancel work internally. XPerl's
[`with_timeout`](../../../lib/XPerl/Task.pm) owns an observer and
leaves the borrowed source running on expiry. Cancelling a suspended
XPerl task closes its fiber. The example of catching cancellation
applies to an observer of that outcome. The task's suspended catch
does not run during close. See the [cancellation test](../../../t/op/async_cancellation.t).

In §3 I named the wrong builtin. [`builtin::package_does`](../../../lib/builtin.pm)
performs the nominal composition check used by infix `does`.
Neither path calls user methods. Check the separate `DOES` method path
for consistent answers on registered roles.

The map and diagrams omit an important condition on the I/O moves.
[`Error::IO::Async`](../../../lib/XPerl/Async/IO.pm) supplies methods
inherited by its timeout class. Keep that ancestry and the specialized
classes until callers and method contracts migrate together. The
first Timeout role assignment needs no class move. See the
[cross-review](response-to-fable.md#async-io-methods-and-progress).
