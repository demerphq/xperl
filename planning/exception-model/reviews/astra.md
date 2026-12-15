# Independent review of the exception model proposal

## Summary

Keep selective traps in catch. One entry snapshot, a separate live
inspection API and the agreed protected families fit the way XPerl
already carries a canonical exception alongside a compatibility value.
I would choose implicit neutral rethrow for E21. Three changes come first.

1. Specify the saved delivery, including what happens to the projected
   value after an edit. A one-variable catch cannot recover it from
   the error globals.
2. Carry the whole F1 rule into the implementation plan. Replacing a
   panic with a cancellation hides the very fault the rule protects.
3. Settle whether matching calls user code. Ordinary infix isa does,
   which affects the proposed reachability warnings too.

Land a tested delivery path before exposing syntax. The remaining API
can follow independently once its invariants are clear.

## Findings

References are to `planning/exception-model-proposal.md` and core at
`e8b6087a29`. F1–F4 refer to the approved hierarchy.

### X1 · blocker · §§2.4, 6.3–6.6, 7.8, 8.4 and E21

The explicit recipe in §7.8 fails in the very case it addresses.
The probe throws a blessed reference. The first catch variable is the
original object, the second is the canonical exception, and a
one-variable catch reports `error_obj none`. `pp_ctl.c:9848–9861`
copies the arguments then calls `CLEAR_ERRSV`, which also clears
the canonical global (`perl.h:2377–2395`). A nested eval can replace
it again. Calling `$e->rethrow` on the first variable can even
dispatch to application code.

Use `catch ($value, $exception)` and `$exception->rethrow` in explicit
examples. Compile implicit propagation against the hidden slot.
Choose whether "same projection" means the saved first value or
reprojection of current roots. `pp_ctl.c:5799–5837` scans for the
first top-level reference carrier. The probe appends such a carrier
and today's next die projects the new object with unchanged exception
identity. A snapshot of candidates alone cannot reproduce the old
value. I would save both values for an unmatched exit and document
how a later method call outside that catch projects edits. Test
reassignment, nested eval, an appended carrier and two waiters.

### X2 · blocker · §§5.5 item 6, 8.3, 10 and 12

The integrated text says to pass each victim a cancellation referring
to the primary through a note. Read literally this converts an existing
panic into an interrupt. Both walks skip that note, so the panic
disappears from dispatch. The agreed [F1 rule](../hierarchy-final/design.md#which-cancellation-reaches-a-waiter-f1)
explicitly reuses an already protected primary. The probe confirms
the starting problem for an ordinary failure. Join and sibling both
receive the same abandonment object.

Apply the conversion only to an ordinary winning primary. Use the same
decision at `lib/XPerl/Task/Group.pm:207–223` for member cancellation
and private retirement. Retain the group result and first token request.
Test ordinary, interrupt and panic primaries through a subgroup, plus
a cleanup throw (`Task.pm:821–825`). §5.5's blanket promise about
unchanged $@ cannot include the changed sibling outcome. Make a
phase 1 branch responsible for the note and both paths.

### X3 · major · §§6.1, 6.4–6.5 and 8.5

The proposal uses infix `isa` and also argues against calling arbitrary
methods during matching. The probe's unrelated Pretend object answers
true to `isa Other` and increments a counter. `universal.c:218–259`
calls an override. The object can also throw. A prefix in a package
name implies no inheritance. Even with genuine inheritance an
override can accept the child alone. An old-style object can also
inherit a registered timeout class without acquiring a nominal role.
An earlier `does` then need not beat the later `isa`.

Keep ordinary Perl semantics for payloads if compatibility is the aim.
Say explicitly that overrides can run, that a dying test leaves the
catch, and that snapshotting fixes candidate identity and order, not
future method answers. Use registry metadata for protection. Warn
only on proven coverage across all eligible candidates. Test unrelated
`A` and `A::B`, an override that throws, an import-time ancestry
change and a package subclass without registered roles. If passive
matching is essential, specify nominal matching and its departure
from the operator instead.

### X4 · major · §§5.1–5.3, 6.4, 7.4 and 8.7

The hierarchy requires separate visitation state for protection and
ordinary inspection. A single seen flag would lose a shared diagnostic
first seen under an annotation or closed condition. A warning first
seen as a free root and later under its fatalizing wrapper must still
be emitted. Deduplicating only at the end can revisit a shared graph
once per path. Sharing is legal (`xperl_exception.inc:968–994`).

Specify iterative walks with separate visited sets, including the
under-wrapper bit for ordinary traversal, and deduplicate output by
first eligible identity. Retain references through suspension. Explicitly
pass the flag through contexts. Say whether a nonfatal warning declared
as a module context or wrapper can ever qualify by itself. §5.2 emits
both unconditionally despite its free-warning rule. Restrict those
relations or define the severity guard. Show a closed panic matching
a trap while `has_condition` is false in §7.4 as well. Promise one
entry decision, without assuming one physical walk or one comparison.

### X5 · major · §§2.4, 7.2, 7.8, 8.3 and E6/E18

A failed task need not contain an already announced exception.
`Task.pm:119–122` stores a rejection directly. With a fresh
`_from_code` object the probe sees cumulative die-hook counts 1 then 1
on consecutive awaits and the same object both times.
`util.c:4696–4717` forwards a completed fatal delivery directly and
otherwise invokes delivery. `run.c:5223,5413` uses that machinery.

Distinguish first delivery, forwarding a caught failure and an
intentional new throw. Use completed delivery state for the neutral
path, including reporting an uncaught fatal once. Test hooks,
replacement, origin and stack on all three. `pp_sys.c:645–699`
accepts the return of PROPAGATE and
`xperl_exception.inc:1192–1200` appends today. Copy there for E6,
including the argumentless path where applicable. Put the internal
derive primitive before this phase 1 branch, even if the public
method waits for phase 3. Correct §8.3's "still does" to label
current behaviour.

### X6 · major · §§7.3, 7.7 and 8.3

The annotation proposals introduce edges the existing cycle check
does not inspect. A cleanup can throw the same primary object. Attaching
it as a suppressed failure then points the primary back to itself.
Two different objects can also form a cycle through notes. The append
check at `xperl_exception.inc:984–985` concerns contents. Recursive
JSON and annotated rendering now descend through selected SV parameters.
Attaching cleanup notes directly also changes the primary seen by
independent holders, despite preserving the group's identity.

Define when a new episode starts. Exclude neutral forwarding, self
links and back edges. Guard rendering by identity and bound depth.
Specify the strong-reference lifetime and what a repeated reference
prints. Keep cleanup information in the existing group report until
sharing and lifetime are settled. Test a shared primary, reciprocal
failures, repeated references and a dying finally. Preserve the
identity checks at `t/op/async_group.t:71,116–119,336`.

### X7 · major · §§5.4, 6.7 and 8.1

`Timeout` promises a deadline, not a parameter interface. The example
at 1203 calls `params_by_name->{seconds}` on any match. The task
macro has seconds, the I/O macro has five other arguments
(`perldiag.h:20932,21082`), and a native thrown object composing the
marker need not have that method at all. The example can replace the
original failure while reporting it.

Use an exact task-code trap for seconds and a generic message for
the role. Replace `builtin::does` with `builtin::package_does`
(probe and `builtin.c:846–859,1147`). Test objects and class names.
Also test a role-qualified hash shape. After the membership test
`pp_ctl.c:12960–12978,12835–12845` takes the native field path for a
role. Plain diagnostic hashes have no native field layout. Specify
which shapes are supported before claiming agreement across dispatch,
roles and DOES. Share the nominal query with the planned MOP.

### X8 · major · §§5.1, 5.5, 7.1 and E10/E19

The named-parameter summary proposed as a parent is a formatting
helper (`diag_conf.pl:25699–25712`, `perldiag.h:19664`). It has no
constructible diagnostic today. The probe sees the second unknown
name under the first, as `pp.c:9171–9228,9462,9486` predicts. Use
sibling roots and preserve the existing formatter. Test more than
five names including the omission note and count legacy hook calls.

"Any non-render code" is too broad for throwing. An annotation alone
violates §5.1. A warning-only diagnostic thrown through E19 can reach
a catch with no ordinary candidate. A parameterized carrier also has
structural obligations. `pp_ctl.c:15503–15561` implements a limited
set of typed parameters and rejects references. The module API
distinguishes warn from die (`lib/XPerl/Diagnostic/Catalog.pm:37–46`).

Separate constructing a record from raising a valid failure. Have
regen describe public parameter types and legal root shapes. Reject
invalid combinations with catalog diagnostics. Reserve protected codes
for core construction and permit forwarding genuine caught records.
Keep E19's existing projection until that validation is in place.
Test annotations, warnings, forged classes and module-only names.

### X9 · major · §§6.5–6.6, E22 and phase 2

The proposed `last TRY` needs two exits. `pp_leavetrycatch` alone
only calls `pp_leave`. `pp_poptry` leaves the eval
(`pp_ctl.c:9805–9847`, `op.c:15280–15317`). `pp_last` currently
assumes a loop after its dispatch case. The common unwind helper
can unwind intermediate frames before returning the target
(`pp_ctl.c:7018–7115`). Rejecting next or redo too late can already
have crossed a catch or run cleanup.

I would defer implied labels. If adopted, record the feature on the
target, validate the transfer before unwinding, and route success
past the catch through the correct epilogue. Exercise computed labels,
a helper compiled with the feature off, defer, dying finally, list
and scalar results, and suspended async catches. A caller opting into
the xperl bundle can already have an enclosing CATCH label.

### X10 · major · §§6.5, 10 and 12

The dependency list makes trap implement part of its own prerequisite.
It can also expose classes about to disappear. A typed arm accepted
in one release could fail to compile in the next. Module codes create
a second timing issue. The probe registers `AstraTest::EMPTY` with
an undefined number. The rule "unknown at compile time" does not
distinguish a typo in a registered namespace from a future definition.

Build internal eligibility and neutral forwarding before parser
exposure. Freeze the public target list and retired-name diagnostics
before enabling the feature. Physical collapse may follow if retiring
targets are rejected from day one. Complete the F2 audit including its
provisional rule, preserve F3's queries and use F4's roots. Give
module codes a qualified identity. Reject missing entries in sealed
namespaces, defer genuinely unknown namespaces to first eligible
use, and test registration after compilation and interpreter cloning.

### X11 · minor · §§6.9 and 7.5

If every candidate matches and a root note is copied to both sides,
does the remainder contain only that note? A wrapper can itself match
after its payload failed the selector. A shared node can appear under
both a matched context and an unmatched one. The rules do not yet
determine these results or how often a callback runs.

Build result sides from selected occurrences, then attach annotations
only to nonempty sides. Keep closed contents with their owner. Specify
wrapper selection and callback identity before offering split.
[Python's split and derive](https://docs.python.org/3/library/exceptions.html#exception-groups)
give a useful model for copying metadata, without solving these
XPerl-specific questions. Keep this out of the first release.

### X12 · minor · §§2.2, 4.2, 6.6 and 12

The [catalog probe](astra-probe-catalog.pl) counts 1,753 entries with
70 formats. Of 1,683 diagnostics, 1,376 have explicit classes across
364 names and 307 use defaults. `class-hierarchy.dot` already says
1,376. The 460 catalog declarations yield 544 registered classes,
541 below Diagnostic, with 137 singleton classes after defaults.
Label the denominators at 156–162 and 180–193. There are 53 ordinary
entries with role tags. Keep formatting helpers out of handler counts.
Scope §12's unchanged JSON claim to classification alone. Changing
root topology in §5.5 and rendering linked notes in §7.7 is observable.

`trap-flow.dot` still searches live conditions per arm and routes a
default-only protected miss to handled. Replace it with one flow from
the snapshot through eligibility, ordinary statements, exit and
finally. Show both E21 variants until decided. The comparison tables
already put XPerl first and Python next.

### X13 · minor · §§3.9 and 4

[Java](https://docs.oracle.com/en/java/javase/21/docs/api/java.base/java/lang/Throwable.html)
and [.NET](https://learn.microsoft.com/en-us/dotnet/api/system.exception.innerexception)
let an author attach the earlier exception. Neither guarantees
automatic retention merely because a catch raises a new one. Use
Python for implicit context. The [Go traversal](https://pkg.go.dev/errors)
and [asyncio cancellation change](https://docs.python.org/3/library/asyncio-exceptions.html)
are sound comparisons with the qualifications in §§5.2 and 8.3.

## Decisions

| Item | Recommendation and reason |
| --- | --- |
| E1 | Separate trap feature. Check Test::Trap and existing xperl bundle callers before defaulting it on. |
| E2 | (b) Codes only. Names already overlap package spellings. |
| E3 | (a) Direct statements. This keeps the enclosing subject unambiguous. |
| E4 | Later. A guard can die or suspend during selection. Settle the simple case first. |
| E5 | (a) Whole exception now. Defer split until X11 has a client. |
| E6 | (d) Copy on deliberate repeat die. Keep first delivery and neutral forwarding separate. |
| E7 | Mutate explicit notes. Show derive first for shared objects. |
| E8 | Settled. Per-class nominal Timeout needs the cross-interface tests in X7. |
| E9 | Settled. Defer parameter-based classification to avoid unstable reachability. |
| E10 | Allow validated ordinary records. Reserve protected production for core and validate root shape separately. |
| E11 | (a) Only with cycle and ownership rules. Otherwise defer automatic links. |
| E12 | Defer arbitrary cause traversal. It can execute application code. |
| E13 | (a) Context first, payload before wrapper. Convert producers before promising order. |
| E14 | Revert the special predicate with a migration example for existing dispatch callers. |
| E15 | (d) Closed by default. Document the exception for protected selection. |
| E16 | (c) Keep one head grammar available for later typed catch. |
| E17 | Settled. Preserve protected group primaries and the full F2 release gate. |
| E18 | (a) No repeat hooks for neutral forwarding. Still report an uncaught fatal once. |
| E19 | (a) For now. Changing the first catch variable loses reference compatibility. |
| E20 | Settled. Retain the full class roots and XPerl::Kind::. |
| E21 | (a) Implicit rethrow. An unmatched trap is a failed selection. |
| E22 | (c) Labelled bare blocks first. Implied labels should earn the new control paths independently. |

E21 is a real choice. With (b), adding a logging statement at the end
looks harmless, yet an unlisted ordinary failure can disappear. A
warning about missing rethrow cannot prove that a conditional transfer
ran or that a method named rethrow propagated the right exception.
With (a), the whole selective idiom works even for a thrown object.

```perl
try { await $work }
catch ($value) {
    trap ($d is ERROR_ASYNC_TASK_TIMEOUT) { return cached_result() }
}
```

All other failures continue. Document the cost of adding the first
trap beside that example. An explicit default opts into swallowing
other ordinary failures. If (b) wins, keep mandatory protected
fallthrough, show the two-variable spelling and label every example
that relies on implicit propagation.

## Verification and limits

From `topic/multi-unreachable-clause` at `a7eca9b923` (threaded 5.45.6)
I ran [delivery probes](astra-probe-exceptions.pl) and the catalog
probe against the proposal checkout.

```sh
(ulimit -Sv 1572864 && ulimit -St 900 &&
 timeout 15 ./perl -Ilib ../exception-proposal/planning/exception-model/reviews/astra-probe-exceptions.pl &&
 timeout 45 ./perl -Ilib ../exception-proposal/planning/exception-model/reviews/astra-probe-catalog.pl)
```

Confirmed reference projection, repeat die mutation and hook delivery,
the Fork allow-list failure, lost require cause, BEGIN flattening,
named peer nesting, a fatalized warning wrapper, current group identity
and finally on loop exit. The probe refutes the proposed reliance on
the canonical global, the blanket failed-await hook statement and the
builtin spelling. The catalog counts above reconcile the diagram
with the generated model. I checked the integration against the agreed
hierarchy and the indicated source paths. I did not implement trap,
exercise proposed control transfers, audit the 283 producers, measure
performance, or verify every cross-language cell. The suggested
dispatch results and reachability tests are predictions.

## Errata

E14 is already done on `xperl/main`. Commit `b6682bd7a3` withdrew the
predicate, `72d1af6b01` fixed the Fork allow-list and `4e51f0f0c6`
covers §3.10 items 1, 2 and 6. The Fork failure above describes the
probe at `a7eca9b923`. Keep item 5 on repeat die open.

I withdraw my E7 recommendation to mutate explicit notes. Awaiters
cannot tell if they share an exception. Return a derivative and
throw it with `die`. Its cleared `thrown` flag rules out neutral
rethrow under §7.8. See [the response to X7](astra-response.md).
