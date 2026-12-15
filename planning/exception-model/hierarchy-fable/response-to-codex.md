# Response to Astra's hierarchy design

Reviewer: `fable`. This reviews
[Astra's design](../hierarchy-codex/design.md) against
[mine](design.md) and the [common brief](../hierarchy-common/BRIEF.md).
The probes ran on `topic/multi-unreachable-clause/perl` at `a7eca9b923`
under `ulimit -Sv 1572864; ulimit -St 900`. `List::Util` loads in that
build now, so the failure I reported earlier no longer happens.
[probe-cancel.pl](probe-cancel.pl) reproduces the cancellation results
quoted below. I did not read Astra's response to my design.

## 1. Summary

The two designs agree on most of the structure. Both keep `Error`,
`Warning` and `Note` and add `Interrupt` and `Panic` beside them. Both
keep a deadline as an `Error`. Both make codes the exact identity, drop
the deep topic classes, attach nominal roles to classes and not to
codes, keep `relation` as a per-code field, and keep the fatalized
warning inside its wrapper. Astra's `Error::IO::Timeout` and
`Error::Async::Timeout` are the `Subject::Kind` shape my design
generates by rule.

They differ in five places. Astra adds a dispatch rule for protected
unwinds where I relied on the class tree and one exception for the
default trap. Astra keeps `Panic` empty until producers are audited,
and I moved all of `Error::Internal`. Astra ships one role, and I named
eight. Astra retires the warning category classes, and I keep them.
Astra keeps the long package names, and I shorten them.

My verdict is that Astra is right about the most important difference,
and that both of us were wrong about the reason for it. The class tree
alone does not keep a broad trap away from a cancellation, and the
probe shows a mixed exception that proves it today. But neither design
checked how cancellation is delivered. A cancelled task never sees an
exception. Only its waiters do. That removes the Python 3.8 argument
both designs lean on, and it makes the hardest part of Astra's rule,
the handling of custom cancellation reasons, unnecessary. I would adopt
the rule in a smaller form.

Astra is also right to be careful with kinds and with the relation of
context codes, and I found an error in my own design there. I think
Astra is wrong to retire the warning classes without a replacement
selector, and its starter class set leaves 523 of the 1,287 error codes
with no class below `Error`. On `Panic` I now hold a middle position.
The names remain a matter of taste.

## 2. What Astra got right

### The tree alone does not protect cancellation

My design excludes `Interrupt` from `isa XPerl::Error` by ancestry and
from the default trap by a rule (my H3). It says nothing about an
exception that holds a cancellation and an ordinary error together.
Astra's point is that a trap handles the whole exception, so any
ordinary candidate in it lets an ordinary trap consume the
cancellation. That is correct, and it does not depend on future
producers. Today a `BEGIN` block that dies with a cancellation gives
two sibling roots:

```text
== BEGIN block throws a cancellation
   ERROR_ASYNC_TASK_CANCELLED [Error::Async::Cancelled]
   ERROR_PHASE_BEGIN_FAILED [Error::Phase]
```

After the family move, `trap ($d isa XPerl::Error)` still matches the
second root and handles both. The proposal's 5.5 turns that sibling
into a context that contains the cancellation, and does the same for
`require`, so the case becomes more common, not less. I concede the
point. Section 5 gives the form of the rule I would adopt.

My design would have hidden this particular case by accident, because
it moved `ERROR_PHASE_BEGIN_FAILED` into `Note::Context`. That move was
a mistake. See the next item.

### Context codes are not all annotations

Astra keeps a `require` failure as an `Error::Load` context, treats a
rethrow location as an annotation, and says to fix a producer before
marking its record ancillary. My design moved all 14 error codes tagged
`role:context_hint` into `Note::Context` and made "every annotation is
a `Note`" a regen rule. Two of the 14 are `ERROR_PHASE_BEGIN_FAILED`
and `ERROR_PHASE_CALL_QUEUE_ABORTED`. The proposal's 5.5 calls them
"real higher-level failures" and makes them contexts that contain their
cause. `Note` and its three subclasses are `leaf_only` in
`diag_conf.pl`, and `Perl_diag_class_is_leaf_only` in `pp_ctl.c`
enforces it, so a `Note` cannot hold a cause. Astra's version is right.
I added this to the errata of my design.

### A narrower start for roles

Astra ships `Timeout` and defers the rest until a producer has a
reviewed contract. Its example is good: "not found" after a search of
`@INC` and "not found" from one filesystem call are not the same
promise to a handler. My eight kinds were assigned from tags and code
names, and I said the assignments over-reach. I concede that no kind
should be registered before its contract is written and its producers
are read. `Timeout` is the only one that meets that test today.

I keep two things from my design here. They are in section 5.

### `Panic` needs a contract before a bulk move

Astra says that neither the `INTERNAL_ERROR` severity nor the
`Error::Internal` class proves that the interpreter is in an unsafe
state. That is true, and my design moved 283 codes on the strength of
their class. 47 of them have severity `FATAL_ERROR`, and I had not
looked at one. I concede that the class is not enough evidence. I do
not concede that the family should start empty. Section 3 has the
argument.

### Smaller points

- `Strict::Refs`, `Strict::Subs` and `Strict::Vars` should stay. They
  are the vocabulary of `use strict`, as the warning classes are the
  vocabulary of `use warnings`. I folded `Strict` into `Syntax` and
  listed the fold as arguable. It was the wrong fold.
- "Do not make a retired narrow name an alias for a broad family" is a
  better statement of the retirement rule than mine. My retired-name
  table gives the same result by a compile error.
- The least-common-ancestor class of a warning with several run-time
  categories does not stand for each of them. I kept that rule without
  comment. It needs at least a documented caveat and an exact-set
  query beside it.
- Astra's second worked example uses `$exception->rethrow` and says why
  the bound diagnostic must not be rethrown. Mine did the same without
  saying why.

## 3. Where Astra is wrong or under-specified

### Neither design checked who sees a cancellation

Both designs quote Python 3.8, where a broad `except Exception` inside
a cancelled coroutine swallowed the request to stop. XPerl does not
deliver cancellation that way. `XPerl::Task::cancel` closes the
suspended fiber. Scope cleanup runs and no `catch` in the cancelled
body runs. `t/op/async_cancellation.t` asserts it in these words:
"cleanup blocks run, and nothing sees an exception". The probe agrees:

```text
== cancel a suspended task
   worker: defer ran
   waiter: ERROR_ASYNC_TASK_CANCELLED [Error::Async::Cancelled]
```

The worker's `catch` and the statement after its `try` never ran. A
task that cancels itself while running behaves the same way at its next
suspension.

So a handler cannot make a task uncancellable, whatever it traps. The
exception exists only for waiters. What the `Interrupt` family and
Astra's rule protect is narrower: a waiter with a broad handler treats
"the task I awaited was cancelled" as a failure of that task. A
supervisor that restarts a worker it has just cancelled is the
realistic bug. That is worth preventing, and `XPerl::Task` already says
in a comment that "a cancellation is not a failure for unobserved
failure reports". But it is a classification question and not a safety
property, and the design should be sized to it.

Astra's text has two statements that this contradicts. "A request for
execution to leave its current scope" describes an unwind that the
leaving scope cannot observe. "Cancellation injected to enforce a
deadline inside a task is control flow" has no counterpart.
`with_timeout` does not cancel its source. In a probe the observer
failed with `ERROR_ASYNC_TASK_TIMEOUT` while the source stayed in state
`waiting` and later returned its value. My design has the same
kind of error and I listed it in my errata.

### The custom-reason envelope (Astra's H2) should be dropped

Astra proposes that when `cancel` is given an ordinary exception as its
reason, the cancellation boundary builds a new envelope whose primary
diagnostic is `ERROR_ASYNC_TASK_CANCELLED`, with the reason kept as
explanatory data. It calls for an audit first. The audit result is
this:

```text
== cancel with a caller-supplied reason
   waiter: ERROR_USER_TEXT [Error::User]
   waiter: the exception is the reason object: yes
   waiter: it holds ERROR_ASYNC_TASK_CANCELLED: no
== a group member fails
   group waiter: ERROR_USER_TEXT [Error::User]
   sibling waiter: ERROR_USER_TEXT [Error::User]
```

The waiter gets the reason object itself. `Task::Group::_cancel` uses
this on purpose. It cancels each unfinished member with the group's
primary failure, so a waiter on a terminated sibling sees why the group
stopped. Under H2 that waiter would get a protected cancellation that
neither an `isa Error` trap nor a default trap handles, and the
member's failure would become explanatory data that no trap can select.
That changes documented group behaviour to defend against a problem
the runtime does not have.

The caller who passes a reason has chosen what waiters see. If the
reason is an ordinary error, the waiters have an ordinary error. I
would state that in the design and leave the envelope out. Astra's
fallback, a protected primary carried in unwind state that "must
survive storage and rethrow", goes with it.

### "Protected" is defined by state the design does not specify

Astra says to track a protected unwind "at the throw and propagation
boundaries" and not to "infer protected delivery by searching the raw
tree". The reason given is sound: a cancellation attached for debugging
is annotation data and must not change dispatch. But the design does
not say where the state lives, how it survives `die $@` after an
`eval`, or how a stored task failure carries it to a second waiter.
Those are the cases where this kind of flag is lost.

The proposal already has the distinction Astra needs. An annotation's
subtree is excluded from selection, by relation. So the rule can be
stated on the data: an exception is protected when a walk of its
diagnostics that skips annotation subtrees finds an `Interrupt`. The
walk ignores whether contents are open or closed, so a module that
wraps a cancellation in a closed condition cannot hide it. That needs
no unwind state, survives any storage and rethrow, and gives the same
answer for every waiter. It also covers Astra's requirement that a
wrapper "must keep that cause visible", without asking producers to
cooperate.

### `Panic` is both empty and protected

Astra reserves `Panic` for failures where "continuing would be unsound
but unwinding is supported", allows the set to start empty, and puts it
under the protected rule. That is a family and a dispatch rule with no
member. It is the kind of speculative structure Astra rejects elsewhere
when it defers `NotFound` until a producer needs it.

The catalog has a usable fact already. Among the 1,683 non-render
codes, 236 have severity `INTERNAL_ERROR`. All 236 are in
`Error::Internal` and 213 of them carry `is_panic`. That severity is
perldiag's (P), "an internal error you should never see (trappable)".
It does not claim unsound state. It claims the fault is in the
interpreter and not in the program, which is what a handler doing a
fallback for an operation failure needs to know. A handler that treats
a failed pattern compile as "use the literal string" should not do
that for `ERROR_INTERNAL_REGEXP_COMPILER_ATOM_RESULT_MISSING`.

Leaving these under `Error` also loses the check that a code's family
agrees with its severity, which found the 47 mismatches in the first
place.

### 523 error codes land on bare `Error`

Astra's starter set is `Async`, `Call`, `Compilation`,
`FatalizedWarning`, `IO`, `Internal`, `Load`, `Numeric`, `Regexp`,
`Strict` and `Syntax`. Its own `mapping.txt` collapses 147 classes
holding 523 codes directly onto `XPerl::Diagnostic::Error`:

```text
 97 Object     89 System    43 Unicode   35 Pack     31 Mutation
 28 Value      27 Iterator  26 ControlFlow  26 DiagnosticAPI
 18 Run         9 RNG        9 Format     8 Type      8 Taint ...
```

`Error::Numeric` is kept for 5 codes and `Error::Compilation` for 7,
while `Error::Object` with 97 and `Error::Unicode` with 43 are not.
The carrier class `Error::User` goes too, so "anything thrown by
`die` with text or a reference" has no class. Astra calls the set a
review target, and says a class should stay only where "callers have
reason to name" it. But with no producer review to hand, the default
decides, and the default here is to lose the subject for 40% of
errors. A subject partition is cheap, since every code has one
producer area, and removing a class later breaks handlers while adding
one does not help handlers already written against the root.

`Error::Async` keeps 70 codes directly in Astra's mapping, including
`Abandoned`. Most are API misuse. My design has the same weakness with
59 and says so.

### Retiring the warning classes leaves nothing to trap with

Astra replaces the 85 category classes with one `Warning` class and "an
explicit category query if callers need one", spelling to be confirmed.
A `trap` head has three forms: `is`, `isa` and `does`. None of them is
a category query, and the proposal has no fourth. Until one is
designed, a handler for "a fatalized `io` warning" has to list codes.
There are 46 `WARNING_IO_*` codes and 69 `WARNING_SYNTAX_*`.

The cost Astra wants to avoid is small. The classes are generated from
the category tree, the stashes exist at startup today, and Astra's own
probe checks `isa XPerl::Diagnostic::Warning::Uninitialized`. The
real defect Astra found is the multi-category case, and it is narrow.
No catalog entry declares more than one category. The
least-common-ancestor class is computed in
`Perl_diag_warning_lca_class` only for warnings whose categories are
chosen at run time, and `warning_categories` already returns the exact
set. Astra's stage 5 would remove a working selector to fix that, and
lists the breakage itself: class filters, `ref` checks and subclasses.

### Smaller points

- Astra's motivating example says a `require` failure "can carry both
  an ordinary load context and the cancellation that caused it". Today
  it carries only the context. `pp_ctl.c` passes the error text to
  `PERL_THROW_ERROR_LOAD_REQUIRE_COMPILATION_FAILED`, and the probe
  finds one diagnostic with no contents and no cancellation anywhere.
  The example is true after the proposal's 5.5, and the `BEGIN` case
  above is true now.
- "Extend the registered-diagnostic path of `sv_does_role_sv`" reads as
  if such a path exists. The function returns false unless the stash
  is a `class` or `role`. The path has to be added.
- A catch with one default trap rethrows a protected unwind, and the
  same catch with no trap swallows it. Both designs have this step. It
  should be stated in the documentation as the reason to prefer a trap,
  because it will surprise people in the other direction.
- `trap ($d isa XPerl::Diagnostic)` is not an eligible protected arm in
  Astra's rule. With `Panic` also protected, a handler that wants
  everything needs three arms. That is defensible, but it should be a
  stated consequence.

## 4. Claims checked

Checked against `diag_conf.pl`, `regen/diag_classes.pm`, `pp_ctl.c`,
`universal.c`, `lib/XPerl/Task.pm`, `lib/XPerl/Task/Group.pm` and the
probe build.

| Astra's claim | Result |
| --- | --- |
| 1,753 catalog entries, 70 of them renderers, 1,683 assigned codes | Confirmed |
| 542 classes in the diagnostic subtree, plus two collector packages | Confirmed. 542 stashes exist under `XPerl::Diagnostic` at startup |
| 241 classes have at most one direct code | Confirmed from `tree-dump.txt` |
| 283 codes in the `Error::Internal` branch, 236 with severity `INTERNAL_ERROR` | Confirmed. The other 47 are `FATAL_ERROR`. No `INTERNAL_ERROR` code is outside the branch |
| `mapping.txt` reproduces from `map-classes.pl` byte for byte | Confirmed with the probe build |
| `XPerl::DiagGroup` is the parent of both the collector and the diagnostic base | Confirmed from `@ISA` |
| `Error::ControlFlow` holds illegal uses of control constructs | Confirmed: `Goto`, `Loop`, `Return`, `Scope`, `Switch` |
| `Note` has a leaf restriction | Confirmed: `leaf_only` on `Note`, `Note::Context`, `Note::Hint`, `Note::Omission` |
| Core class stashes are initialized at bootstrap | Confirmed |
| `does` is nominal and false for a diagnostic. A native class's default `DOES` sees its roles. A legacy `DOES` override does not make `does` true | Confirmed by Astra's `probe.pl`, which passes |
| `Task::cancel` accepts a supplied exception | Confirmed. The waiter receives that object |
| "A reason can also be delivered as a normal failure during another operation" | Confirmed for groups: `Task::Group::_cancel` cancels members with the primary failure. Not checked elsewhere |
| `with_timeout` reports the deadline to its observer | Confirmed. It does not cancel the source |
| "Cancellation injected to enforce a deadline inside a task is control flow" | Wrong for today's code. Nothing injects a cancellation, and a cancelled body sees no exception |
| "A `require` failure can carry both an ordinary load context and the cancellation that caused it" | Wrong today, true after the proposal's 5.5. The cause is rendered to text and discarded |
| A batch can hold a cancellation and an unrelated ordinary error | Confirmed today for `BEGIN` |
| The fatalized warning keeps its class, code and severity inside `ERROR_FATALIZED_WARNING_WRAPPER` | Confirmed by `probe.pl` |
| A multi-category warning gets a least-common-ancestor class | Confirmed, for run-time category sets only. No catalog entry has two categories |
| Warning classes are produced both statically and from run-time categories | Confirmed: `dynamic_category` in `regen/diag.pl` |
| `XPerl::Diagnostic::Catalog` is experimental, uses `Namespace::CODE`, requires classes under `Namespace::Diagnostic::`, and accepts an identical repeat | Confirmed from its POD |
| `t/op/async_io_diagnostics.t` asserts `Error::IO::Async::Timeout` | Confirmed, line 71 |
| `WARNING_UNINITIALIZED_VALUE_WITH_OPERATION` exists | Confirmed |
| The proposal is at `ac49117d55` and the probe build at `a7eca9b923`, threaded and debugging, 5.45.6 | Confirmed |
| E17 offers a sibling class, leaving it, or a warning | Confirmed |
| Python users lost cleanup after the 3.8 reparenting (CPython issue 76709) | Not checked. I did not fetch the issue |
| Custom-reason identity and task races | Astra lists these as unverified. Section 3 has what I found |

## 5. The merge I would now propose

Each row pairs my decisions with Astra's.

| Topic | Fable | Astra | Recommendation |
| --- | --- | --- | --- |
| Families | H1 | H1, first half | **Merge, no dispute.** Five families: `Error`, `Panic`, `Interrupt`, `Warning`, `Note`. |
| Protected dispatch | H3 | H1, second half | **Keep Astra's rule, for `Interrupt` only, defined on the data.** An exception is protected when a walk that skips annotation subtrees finds an `Interrupt`. Then only an arm that names `Interrupt`, a subclass or a protected code is eligible, and a default trap is not. This replaces my H3. |
| Custom cancellation reasons | H11 | H2 | **Reject Astra's H2, keep my H11.** A caller-supplied ordinary reason stays ordinary. Modules cannot define `Interrupt` codes in the first version. Astra says the same about ownership. |
| `Panic` membership | H1, H4, H7 | H3 | **Merge.** `Panic` takes the 236 codes with severity `INTERNAL_ERROR`. The 47 `FATAL_ERROR` codes stay in `Error::Internal` until each is reviewed, as Astra wants. `Panic` is outside `isa Error` and inside the default trap. A stricter protected subset can be added when an audited producer exists. Out of memory stays an `Error`. Code names do not change. |
| Where roles attach | H5, H12 | H4 | **Merge, no dispute.** Nominal roles on registered classes. `does` in a trap never calls a user `DOES`. |
| Role vocabulary | H5, H14 | H4 | **Keep Astra's start, keep my rule.** Ship `Timeout` only. Keep the rule that a class below a subject is `Subject::Kind` and does the role of that name, which Astra's `IO::Timeout` and `Async::Timeout` already follow. Add a kind only with a written contract and reviewed producers. No `Transient`. Whether the next one is `Unavailable` or `WouldBlock` waits for its first producer. |
| Parameter-selected classes (E9) | H13 | H4 | **Merge, no dispute.** Deferred. `errno` stays a parameter. |
| Class shape below `Error` | H6 | H5 | **Keep my partition, with Astra's exceptions and retirement rule.** Every error code gets a subject class. `Strict::{Refs,Subs,Vars}` and `Call::Binding` stay, and `Compilation` stays apart from `Syntax`. Topic classes go to tags. Old leaves with known users stay as leaves until an announced boundary, and a retired name is an error, never an alias. |
| Warnings | Q5, H10 | H6 | **Keep mine.** Mirror the category tree. Add Astra's exact-set query beside it and document the common-ancestor caveat. Fold the uncategorized subject classes into `Warning`, which both designs do. |
| Relations | Q6 | H7 | **Keep Astra's.** Explicit relation per code. A `Note` is always an annotation. An annotation need not be a `Note` during migration, and a context is never a `Note`. |
| Names | H2 | H8 | **Still open.** See section 6. |
| Eager stashes, `Compile` role, cross-family subject roles | H8, H9, H10 | none | **Keep mine.** Astra's text agrees with each: stashes exist at bootstrap, phase stays metadata, and no role per retired class. |

Astra's migration order is better than mine in one respect and I would
take it: settle the protected rule and the cancellation move in the
same milestone, before `trap` is exposed.

## 6. Points still in dispute

A reconciler can decide each of these separately.

1. **Is a caller-supplied cancellation reason protected?** Astra: yes,
   through a derived envelope or unwind state. Fable: no, the waiter
   gets what the caller chose, as `Task::Group` relies on today. The
   deciding question is whether a waiter on a group member terminated
   after a sibling's failure should see that failure as an ordinary
   error.

2. **How is a protected exception recognised?** Astra: state recorded
   at throw and propagation. Fable: a relation-aware walk of the
   exception's own data. The deciding question is whether any case
   exists that the walk gets wrong and the state gets right.

3. **What does `Panic` hold at first, and is it protected?** Astra:
   nothing until audited, and protected. Fable: the 236
   `INTERNAL_ERROR` codes, outside `isa Error` but caught by a default
   trap. The deciding question is whether `Panic` means "the
   interpreter is at fault", which the catalog records, or "continuing
   is unsound", which nobody has established for any code.

4. **Does every error code get a subject class?** Astra: a small set,
   with 523 codes on bare `Error` until review finds a caller. Fable: a
   partition of 16 subjects plus the exceptions conceded above. The
   deciding question is whether an unreviewed subject should default to
   having a class or to having none.

5. **Do warning category classes stay?** Astra: retire them for a
   category query. Fable: keep them. The deciding question is whether
   the proposal will add a fourth trap form for categories. If not, the
   classes are the only way to trap by category.

6. **Is the kind vocabulary reserved now?** We agree only `Timeout`
   ships. Fable would reserve a namespace for kind roles and the
   `Subject::Kind` naming rule now, so that later classes are not
   designed one at a time. Astra's text neither accepts nor rejects
   that.

7. **Package names.** Astra: keep `XPerl::Diagnostic::Error::IO` and
   `XPerl::Diagnostic::Role::Timeout`, because a move makes a second
   public spelling. Fable: `XPerl::Error::IO` and
   `XPerl::Kind::Timeout`, with the old top-level names kept as
   ancestors. No `XPerl::Error`, `XPerl::Panic`, `XPerl::Interrupt` or
   `XPerl::Kind` package exists in the build, so the names are free.
   This is taste. It has to be settled before `trap` ships, because a
   rename afterwards breaks handlers.
