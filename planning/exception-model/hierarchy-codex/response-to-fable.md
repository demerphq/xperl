# Astra’s response to Fable

## Summary

Both designs put cancellation and interpreter panics outside ordinary
Error, keep operation deadlines inside it, and use stable codes for
precise matches. Both use nominal roles on classes, preserve fatalized
warnings inside their wrapper and give the catalog control of cause
visibility. I would adopt those parts together.

The main disagreement is what a handler may consume. Fable lets a
default trap catch panics and excludes interrupts. I would require
explicit handling of both, including when a wrapper or another root
would otherwise satisfy an ordinary trap. The reason is that matching
one diagnostic disposes of the entire exception. The cost is a
distinction between inspecting an exception and handling a delivery.

Fable’s fixed class shape makes a combination such as an I/O timeout
easy to name. I would use that rule where producers can guarantee
the meaning, retain some narrower operation families and delay the
rest of the kind vocabulary. Keep warning category queries available
even if compatibility keeps the old classes around for years.

## What I missed

I would take Fable’s rule for generating a class when a handler needs
both a subject and a failure kind. I would also take the retired-name
table. I would change my own recommendation on custom cancellation
reasons. There is a tested identity contract that my preferred envelope
would break.

My mechanical map also sent too many operations straight to Error.
It would lose the ability to handle a family of decoding or object
errors as a group. Fable’s subject list is a better starting point for
those cases. My migration plan omitted a way to tell people that a
retired trap target used to be valid. A compiler diagnostic naming the
old contract and the closest replacement would help.

These are responses to [Fable’s design](../hierarchy-fable/design.md)
and [its per-code map](../hierarchy-fable/mapping-codes.tsv). The H
numbers below belong to Fable unless marked Astra. My [original design](design.md)
records the independent recommendation.

## Where the dispatch rule matters (H1, H3, H11, Astra H1–H2)

Take the supervisor in Fable’s section 6. Its ordinary error arm logs
and restarts a worker. Suppose the module being required calls
`$task->result` on an already cancelled task. Under the proposal’s
transparent context rule the candidates can be a load error followed
by the cancellation. An
`isa Error` trap matches the first candidate. The supervisor restarts
a worker it was asked to stop. Changing the default trap alone cannot
fix this example. There is no default in that handler.

I tried this with a scalar-reference INC hook supplying the module
body `$main::task->result; 1;` after cancelling a delay task.
On `a7eca9b923` the caught diagnostic walk contained only
`ERROR_LOAD_REQUIRE_COMPILATION_FAILED`. The loader must first retain
the cause as proposed in §5.5. This example concerns the observer.
[Closing a suspended fiber](../../../t/op/async_cancellation.t) runs
cleanup without throwing into its suspended catch.

For a catch with traps, decide whether the active unwind is protected
before trying the first arm. For a protected unwind, let a trap name
the primary protected code or its protected class or ancestor within
the family. Skip ordinary arms and the default. Keep the primary fixed
across the catch, including when user code edits the diagnostic list.
This adds a rule to §6.4 and changes §6.5 reachability. An ordinary
default before an explicit interrupt arm leaves the latter reachable.
Plain catch and eval keep their existing semantics.

| Delivery | What an ordinary trap should see | What an explicit trap can bind |
| --- | --- | --- |
| An observer’s deadline expires | A timeout | The task timeout diagnostic |
| A cancelled task has a load context | No ordinary match | The cancellation diagnostic |
| An ordinary load failure has an old cancellation in an annotation | The load failure | No active interruption |
| A cancellation uses a caller-supplied ordinary reason | No ordinary match | The cancellation diagnostic for this delivery |
| The same reason is independently thrown as a failure | The ordinary reason | No active interruption |

The last two rows change my answer to Astra H2. I ran a
[probe](cross-review.pl) with the threaded debugging build at
`a7eca9b923`. A running task cancelled itself with an
`ERROR_ASYNC_TASK_ABANDONED` exception and reached a suspension.
The caught `${^ERROR_OBJ}` had the same referent as the supplied
reason. The [group shutdown test](../../../t/op/async_group.t) also
checks identity with this particular ordinary reason after grace expiry.
A new canonical envelope would fail that test.

Carry the cancellation disposition and its primary diagnostic on the
task’s stored outcome and the corresponding unwind. Reuse an existing
cancellation diagnostic where available. For an ordinary custom reason,
create the cancellation diagnostic for that outcome, leaving the
canonical reason available in the second catch variable. Bind the
delivery diagnostic in an explicit cancellation arm. A neutral rethrow
must forward both together. A fresh throw of the ordinary reason alone
has ordinary semantics. A cooperative request that the task acknowledges
by returning normally creates no unwind.

Record disposition at the operation that chooses the winning outcome.
[Group::_cancel](../../../lib/XPerl/Task/Group.pm) passes the group's
first failure to each unfinished sibling as its cancellation reason.
If the failure was ordinary, joining the group still reports an ordinary
failure. Observing a sibling that was actually cancelled reports an
interruption. Both can carry the same exception. If closing the fiber
throws and [Task::cancel](../../../lib/XPerl/Task.pm) publishes that
failure instead, use the cleanup failure's own disposition. Never
infer cancellation merely from a call to `cancel` or `_group_stop`.

For §§6.6 and 7.8, save the delivery in the catch's hidden slot.
Fallthrough forwards that slot even in a default-only catch that
declined a protected delivery. Resolve `$exception->rethrow` against
the innermost active catch for that referent in the current execution.
Two nested catches can hold the same referent with different outcomes.
An explicit saved delivery handle is needed to forward the outer
delivery from inside the inner catch, or to resume it later. Without
an active match or a saved handle, an exception alone cannot recover a
custom reason's disposition. Reject an ambiguous neutral rethrow and
leave `die` available for an intentional fresh throw.

That choice has an API cost. An exception-only `has_condition` query
cannot reconstruct how a shared reason arrived. It can describe the
reason's contents, while `trap` also sees the saved delivery. Document
that distinction in §§5.2–5.3 and 6.3. If one identical candidate list
for both APIs is essential, preserving reason identity and transparently
synthesizing a cancellation candidate are in conflict. Expose a delivery
view to callers that need that distinction. This remains a design
choice to test across await, propagation, hooks and stored task groups.

## Which failures justify a new class (H2, H5–H10, H13–H14)

Fable gives a reason to generate `IO::Timeout` beyond making the
registry regular. A trap has one test. Two separate searches for IO
and Timeout can succeed on different diagnostics in one exception.
A generated subtype tests both facts on the same candidate. I would
generate those pairs for reviewed kinds, starting with task and I/O
timeouts (2828 and 2814). Use a new catalog field such as
`failure_kind`. The current `kind` already holds values such as
`CORE_RUNTIME`. Retain the option of additional independent marker
roles. A future role that promises an errno accessor would describe
available data and could coexist with any failure kind.

I would keep meaningful subject subgroups such as `Call::Binding`
and `Strict::Vars`. The [existing review policy](../../../Porting/diag-review/classification-review.md)
already calls out the latter. Fable's subject table gives a better
review starting point for Object, Unicode and Mutation than my map,
which sends all three to bare Error. Retain them through review. Ask
what a handler would do with the entire proposed group before folding
Strict into Syntax or putting all remaining cases under Error.

Three cases put limits on the vocabulary.

- **NotFound.** The seed map groups 1754 with 2029 and 2030.
  [The loader](../../../pp_ctl.c) emits 1754 when an include hook
  lacks the required methods. A broken hook should propagate past
  an optional-module fallback. Even after fixing that assignment,
  a missing dependency of an installed accelerator can itself be
  a load miss. Fable’s accelerator example needs to check which
  module failed and whether the miss came from the requested lookup.
  If that distinction is unavailable, propagate the exception.
- **Unavailable.** Row 2843 is admission to a closed task group.
  [The group API](../../../lib/XPerl/Task/Group.pm) rejects late
  admissions on saved handles. Waiting longer cannot reopen that group.
  Keep a closed handle out of a role intended for backoff. Separate
  would-block from permanent closure. Both designs should avoid a
  general retry promise.
- **Denied.** A lexical strictness violation and an OS access denial
  have different remedies. A handler requesting credentials should
  never run on a strict-refs error. Require a narrower contract and
  producer review before publishing this role.

Keep the existing class roots for migration. Putting a short root below
a long root preserves one direction of ancestry. An existing module
directly below the long root still misses the new short-root trap.
Shortening only the new role namespace to `XPerl::Kind` avoids that
problem. I would accept that spelling if the documentation distinguishes
failure kinds from the existing diagnostic `kind` accessor. Keep phase
and platform in metadata, retain eager bootstrap initially and measure
lookup including target resolution before promising a speedup.

### Async I/O methods and progress

Both maps move the I/O timeout out of `Error::IO::Async`. That would
break more than ancestry tests. [Async::IO](../../../lib/XPerl/Async/IO.pm)
defines `operation`, `message`, `errno` and `transferred` on this
parent. Its `_diagnostic` helper filters on the parent. Moving the
timeout immediately would cause `_with_progress` to reject its template.
Changing only the filter would still leave the method calls unresolved.
On the supplied build I constructed a write timeout with unknown progress
and verified that `_with_progress` produced a new timeout reporting 23.

Keep the current timeout class and add the marker there. Retain the
Resolver, Libuv and Limit accessors and the Framing message override
in [BufferedReader](../../../lib/XPerl/Async/IO/BufferedReader.pm).
Before folding any of them, test method availability and results,
including the distinction between zero and unknown progress. Also
migrate the AsyncIO context lookup in `_details` before retiring its
Note subclass. A generated subject and kind pair earns its place only
if it can preserve these contracts.

## Warnings and annotations (Q5–Q6)

The designs agree on the fatalization wrapper and disagree on the
category mirror. Fable’s strongest argument for keeping it is that
programmers know the category vocabulary. But its proposed equivalence
between lexical policy and an `isa` trap fails for a category set.
Take the [two-category fixture](../../../t/op/xperl_exception.t)
with numeric and uninitialized. Their common ancestor is Warning.
Neither narrower class can represent both memberships. A category
query can. Preserve existing category classes during migration and
make exact and ancestor category queries available before deciding
which old stashes can go. This fixture illustrates representation,
not an observed fatal delivery.

I agree that Note implies annotation. The converse requires more than
moving the 14 candidate hints. In particular, rows 2447 and 2450 in
the seed map are BEGIN failure and call queue abortion. Proposal §5.5
requires both to expose a cause as contexts. Keep them out of the
leaf-only Note family. A suppressed exception
with a diagnostic subtree needs either a reference payload or an
annotation container that permits children. Require an explicit
representation before enforcing the converse. Review severity changes
against hooks and error accounting independently of the stable code.

## Panic, modules and compatibility (H3–H4, H7, H11–H12)

Keep Panic outside the default. A supervisor can explicitly discard a
failed worker, as Fable’s example does. A generic fallback returning
cached data need not be allowed to continue after an invariant failure.
Trappability alone says little about safe continuation. Audit the 47
fatal-severity internal entries and the other internal producers before
moving them. A recoverable resource limit fits Exhausted. An allocator
path unable to construct a diagnostic cannot promise a catchable result.

Adopt Fable’s retired-name diagnostics for trap targets. Distinguish
exact replacements from broader suggestions and flag changed `ref`
results even where the old parent still matches. Keep the existing
module namespace checks and explicit parent option. Generating
`My::Queue::Error` needs a collision policy for an existing legacy
class of that name. Prefer generated names within the module’s current
`::Diagnostic::` namespace. Keep protected families core-owned at first.

I reproduced Fable's role probe. With a role added to the diagnostic
package’s localized `@ISA`, the result was `isa=1 does=0 DOES=0`.
[universal.c](../../../universal.c) explicitly excludes role targets
from the ordinary ancestry shortcut in `Perl_sv_does_sv`. The nominal
operator separately requires a class or role stash today. A registry
extension should supply nominal membership and test the default
`DOES` path as well. Fable’s proposed fallback to unrestricted `isa`
would return true for the role in this counterexample. Restrict that
fallback to ordinary class targets.

## Checks for reconciliation

Run the five delivery cases above against any implementation. Include
a mixed batch, a default before an explicit cancellation arm, and two
concurrent uses of one reason. Verify that only the cancelled delivery
bypasses ordinary traps. Test a malformed include hook and a missing
nested dependency separately from an absent optional module.

The probe checked current identity and role behavior. The remaining
dispatch cases are predictions about proposed semantics. I did not
test a new dispatcher, prove safe panic recovery, or audit every seed
assignment. The [original proposal](../../exception-model-proposal.md)
and both independent designs remain the inputs to reconciliation.

## Audit of claims about XPerl today

I counted registered ancestry using the [class registry](../../../Porting/diag-review/diagnostic-class-registry.tsv)
and effective assignments using [Diag::Classes](../../../regen/diag_classes.pm)
on the proposal branch at `ac49117d55`. The [tree summary](../hierarchy-common/tree-summary.txt)
and [subtree dump](tree-dump.txt) cover different populations. The
runtime probes used `a7eca9b923`. These verdicts cover XPerl claims
in Fable’s §§1–3, comparison, migration and verification notes.
Predictions about a future implementation are identified separately.

| Claim | Verdict | Evidence or qualification |
| --- | --- | --- |
| The tree encodes subject only | Wrong | It also distinguishes warning categories, internal disposition, carriers and deadline kinds. Subject is the dominant organizing principle. |
| Regexp, Process and Platform recur under six, seven and five parents | Confirmed | Counts of terminal components in the registry. |
| Internal has 118 descendants and repeats most Error subjects | Confirmed for 118, wrong for most | 19 of the 39 other immediate Error children recur by name directly below Internal. |
| 541 classes below Diagnostic, depth six, 384 Error and 148 Warning classes | Confirmed | Counts include each family root. Adding Diagnostic, DiagGroup and Exception gives 544 registered packages. |
| 241 of 544 hold zero or one direct code | Wrong | 241 of 542 in the Diagnostic subtree including its root. Across all 544 the count is 243. |
| 61 empty non-parent Error and Note classes | Wrong | 20 empty leaves in those families. Counting empty parents as well gives 60. |
| 39 second-level Error classes to fold | Confirmed with scope | There are 40 including Internal. The subject fold table handles the other 39. |
| The longest class ends in Windows::Process | Wrong | `Error::Internal::Syntax::QuotedString::Transliteration` is longer. |
| Async holds 69 direct codes of different kinds | Confirmed | Examples include cede outside a task, missing libuv and a busy backend. |
| 283 internal codes with that prefix, 236 internal severity and 47 fatal severity, plus both internal warning branches | Confirmed | Counts from the catalog model and the registry. Those fields alone cannot establish cause. |
| Two Note codes have unexpected catalog severities | Confirmed | One WARNING and one FATAL_ERROR. Instance overrides need separate review. |
| perldiag describes internal errors as trappable | Confirmed | [perldiag](../../../pod/perldiag.pod) marks F and P as trappable and X as untrappable. It makes no promise of safe continuation after an internal error. |
| 14 context hints in Error have fatal severity | Confirmed | Intersection of the tag, effective family and catalog severity. The tag alone cannot prove that every producer emits ancillary information. |
| All class stashes have parents at startup | Confirmed for diagnostic subclasses after bootstrap | [Registry bootstrap](../../../pp_ctl.c) installs registered ancestry eagerly. Before MRO initialization the stash helper can return without setting ancestry. DiagGroup is the parentless root. |
| Ordinary packages cannot satisfy nominal does, and adding a role to diagnostic ISA left DOES false | Confirmed | [Original probe](probe.pl), [cross-review probe](cross-review.pl) and [role checks](../../../universal.c). Native composition is transitive, as documented in [perlclass](../../../pod/perlclass.pod). |
| 16 direct isa calls in five files, seven checking FatalizedWarning | Confirmed | Literal names on the same line in lib, t and ext. Two calls are in [Async::IO](../../../lib/XPerl/Async/IO.pm), seven wrapper checks in [xperl_exception.t](../../../t/op/xperl_exception.t). |
| That inventory bounds the migration cost | Wrong | The same search for `isa_ok` adds nine assertions, including the I/O deadline class. Dynamic targets and external users remain unverifiable. |
| The warning tree supplies 85 categories | Confirmed | Includes the Warning base for all. Explicit overrides and dynamic least-common-ancestor selection are documented in [Diagnostic.pm](../../../lib/XPerl/Diagnostic.pm). |
| 41 uncategorized subject warnings move to Warning | Wrong | 41 is the proposed direct total, including the 17 already at the base. The map moves 24 from subclasses to that base. Of 72 codes assigned to non-category warning subclasses, 32 lack fixed catalog categories. A missing fixed set can mean runtime selection. |
| Fatalization retains the warning inside an Error wrapper | Confirmed | Code 2719 and the original warning severity and class are covered by the [probe](probe.pl) and [delivery manual](../../../pod/perlexcept.pod). Candidate order belongs to the proposal. |
| Three existing seed classes for Timeout | Wrong | 2814 and 2828 already have dedicated classes. Fable’s third timeout, 2474, shares Unicode::Property::Definition with five other codes. [The producer](../../../regcomp.c) exhausts a bounded retry loop waiting for another thread. Review whether that meets the deadline contract and split the class before assigning the role. Cancellation 2817 belongs to the proposal’s separate set of seeds. |
| Five sites construct the default task cancellation reason | Confirmed for defaults | Two in Task, two in Group and one in CleanupScope. [TLS](../../../lib/XPerl/Async/IO/TLS.pm) constructs another explicit cancellation. |
| A module needs class and parent under its namespace | Wrong as phrased | Only the new class has the namespace restriction. A matching existing diagnostic parent can be a core class. The [Catalog example](../../../lib/XPerl/Diagnostic/Catalog.pm) uses Numeric::Domain. |
| A thrown reference has a carrier and preserves its compatibility value | Confirmed | The probe checks a blessed object. Carrier code 2482 is in Error::User. The payload-first search is proposed behavior. |
| The documented diagnostic JSON omits class | Confirmed | The [field list](../../../lib/XPerl/Diagnostic.pm) specifies code, number, kind, severity and other data. Other renderers are unverifiable from this check. |
| The review TSV has platform, is_internal and is_panic | Confirmed | [Existing workbook header](../../../Porting/diag-review/diagnostic-error-family-proposal.tsv). |
| List::Util failed in the earlier session | Unverifiable | Loading it succeeded here with the supplied interpreter and `-Ilib`. The earlier environment is unknown. |
| A bit test makes does faster than isa, and each migration stage passes | Unverifiable | Neither the registry path nor the staged implementation exists to measure. |

For the proposed tree I checked the [map totals](../hierarchy-fable/mapping.txt)
against the per-code table. The 59 direct Async codes and 58 distinct
third-level Error pairs agree. The reported family totals sum to 182
including parents and empty categories. That is a projection. The claim
that Panic uses only the same 16 subjects as Error is wrong for the
map, which also assigns 40 codes to `Panic::Interpreter`. The 58 pairs
are a seed count, with no upper bound established for later reviews.

## Merged design I recommend

Each row names the original decisions on both sides. A Q reference
means the design discussed that question without a separate H item.

| Astra | Fable | Choice and recommendation |
| --- | --- | --- |
| H1 | H1, H3 | Merge the five families. Keep Astra’s explicit dispatch rule for both protected families, including wrapped causes and default-only catches. |
| H2 | H11 | Keep Fable’s core ownership of interrupts. Switch to Astra’s second option for supplied reasons, carrying disposition with delivery and preserving reason identity. |
| H3 | H1, H4 | Keep Astra’s producer audit. Adopt Fable’s Exhausted classification for a reported resource limit when the producer can deliver it. Reserve Panic for audited invariant failures. |
| H4 | H5, H13 | Merge class-level membership with generated subject and kind pairs. Begin with Timeout. Keep errno as a parameter pending E9. |
| H4 | H9, H10, H14 | Keep phase in metadata and defer subject roles. Keep Astra’s narrower vocabulary until Unavailable has a contract that excludes permanent closure. |
| H5 | H6, H8 | Merge Fable’s initial subject inventory with reviewed exceptions for operation subgroups. Keep eager initialization pending measurement. |
| H5 | H7 | Keep stable code names and numbers, including misleading historical prefixes. Adopt Fable’s retired-class diagnostics. |
| H6 | Q5 | Keep Astra’s category queries and Fable’s mirror during migration. Reassess retiring the mirror after the queries have callers. |
| H7 | Q6 | Merge the per-code relation and closed default. Require Note to imply annotation. Defer the converse until suppressed subtrees have a representation. |
| H8 | H2 | Keep Astra’s class roots. Adopt Fable’s shorter namespace for new roles if the two senses of kind are documented. |
| Q7 | H11, H12 | Keep protected families core-owned and use nominal role matching only. Accept generated module classes within existing ownership rules. |

## Remaining disagreements for the reconciler

1. Should an active interruption or panic restrict the entire catch’s
   eligible traps, or only which diagnostics a broad target matches?
   Decide with the interrupted loader and default-only catch cases.
2. Is an identical inspection and dispatch view worth changing the
   canonical identity of an ordinary cancellation reason? Retaining
   both needs an explicit delivery-aware API.
3. Should every internal diagnostic leave Error immediately? Decide
   which invariants justify protection and whether a default may resume
   after a panic.
4. Should generation own every third-level class? Decide whether
   Binding and Strict subgroups survive, and which failure kinds have
   reviewed contracts beyond Timeout.
5. Is warning ancestry a permanent compatibility surface? Decide using
   multi-category and runtime-selected warnings. Separately decide
   whether all annotations must be leaves.
6. Is the shorter spelling worth migrating existing class roots?
   Check existing module subclasses as well as core instances.
