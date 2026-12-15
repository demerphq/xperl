# Joint review of the exception model proposal

Reviewed: `planning/exception-model-proposal.md` on
`xperl/exception-proposal` at `e8b6087a29`, with
`planning/exception-model/hierarchy-final/design.md` as settled input.
Sources: `fable.md`, `astra.md`, both responses and the probe scripts
beside this file. `log.md` records how each point was settled. "Fable
X3" and "Astra X3" name findings in the two reviews. A bare `X3` is a
finding of this document.

## Summary

The data model is sound. The entry snapshot and live inspection fit
the way XPerl carries an exception alongside a compatibility value.
The syntax and implementation order need work. We found two blockers
and eleven major issues.

1. **Specify the saved delivery (X1).** `pp_catch` clears
   `${^ERROR_OBJ}`, so the 7.8 recipe fails in a one-variable catch.
2. **Carry the whole F1 rule into the plan (X2).** As worded, a panic
   in one group member reaches its siblings as a cancellation.
3. **Show E21 both ways (X3).** Everything but E21 assumes implicit
   rethrow. Both reviewers recommend (a).
4. **Reorder the plan (X4, X5).** The copy primitive and the note that
   carries an exception precede their dependants, and `trap` must not
   ship while it accepts class names due to be retired.
5. **Say that matching can run user code (X7)**, and defer the
   implied labels (X13).

Keep `die $diagnostic` passing the reference. Both reviewers favour
default-on compile-time warnings (R1, R3) and advise Stevan to
choose implicit rethrow (R2).

## Agreed findings

### X1. blocker. The saved delivery is not specified, and the 7.8 recipe cannot work

**Section:** 2.4, 6.3, 6.6, 7.8, 8.4, E21. From Astra X1, with Fable's
erratum 4.

**Problem.** 7.8 offers `${^ERROR_OBJ}->rethrow` for "a handler that
only has a thrown object in its catch variable". By then the global is
empty. Calling `$e->rethrow` on the first catch variable instead
dispatches to the thrown object's own class. Separately, 6.6 promises
the next handler "the same compatibility value", and that value is not
a function of the exception: appending a reference carrier to a caught
exception changes what the next `die` projects. A snapshot of
candidates cannot reproduce the old value.

**Evidence.** `pp_ctl.c:9848-9861` copies the catch arguments and runs
`CLEAR_ERRSV`, which clears the canonical global
(`perl.h:2377-2395`). `fable-probe-await-hooks.pl` prints `ERROR_OBJ
undef` for a one-variable catch of an object and of text.
`astra-probe-exceptions.pl` prints `edited projection 1 same exception
1`. The projection scan is `pp_ctl.c:5799-5837`.

**Fix.** The hidden slot of 6.3 saves both the exception and the first
catch value. An unmatched exit rethrows from that slot. Every explicit
example uses `catch ($value, $exception)` and `$exception->rethrow`.
State whether a later `rethrow` outside that catch reprojects the
current roots. Delete the `${^ERROR_OBJ}->rethrow` sentence from 7.8
and correct 8.4. Test reassignment of the catch variable, a nested
`eval`, an appended carrier and two waiters. Settle this before
`xperl/exception-rethrow` is written. E21 (b) depends on it more than
(a) does, because under (b) every selective catch writes the rethrow by
hand.

### X2. blocker. The plan's wording of F1 turns a panic into a cancellation

**Section:** 5.5 item 6, 8.3, section 10, section 12. From Astra X2 and
the second half of Fable X2.

**Problem.** The proposal says each victim of a group failure gets "a
cancellation instead", tied to the primary through a note. The design
says "Reuse an already protected primary, including when terminating a
subgroup. This avoids nesting cancellations and keeps a panic visible"
(`design.md:324-326`). Both walks skip the note, so a panic primary
would vanish from every sibling's waiter. The note itself is the shape
7.7 introduces in phase 3, after `trap`, and has no catalog code,
lifetime rule or branch before it.

**Evidence.** `lib/XPerl/Task/Group.pm:207-225` passes `$primary` on
both the `cancel` and the `_retire_private` path. Both probes confirm
that the joiner and a sibling's waiter get the same object today.

**Fix.** Convert only an ordinary winning primary. Reuse a primary that
is already protected. Apply the same decision on both paths in
`Group.pm`. The joiner keeps the original failure and the first token
request is retained. A note never promotes the linked failure into the
victim's protected set. Add a phase 1 branch for "a note that carries
an exception" (catalog code, ownership, cloning, cycles, annotated
text and JSON), and make F1 and 7.7 depend on it. 5.5's closing
promise that `$@` does not change cannot cover item 6. Test ordinary,
interrupt and panic primaries through a subgroup, and a cleanup that
throws (`Task.pm:821-825`).

### X3. major. E21's recommendation contradicts the rest of the document

**Section:** summary item 1, 6.1, 6.6, 6.7, E21, `trap-flow.dot`,
design sections 3 and 6. From Fable X1, Astra's response to it, and
the diagram half of Astra X12.

**Problem.** E21 recommends (b), explicit rethrow, and everything else
is written for (a). The document shows (b) nowhere, so a reader cannot
weigh it. Under (b) the first 6.7 example swallows every failure of
the task except the one it names. `trap-flow.dot` still searches live
conditions per trap and routes a default-only protected miss to
"handled".

**Fix.** Add a subsection that shows one cancellation handler under
both rules, with three inputs: an unrelated ordinary failure, an
unmatched panic and a successful match. Under (b) the ordinary failure
disappears on fall-through and the panic propagates. Use the
two-variable catch for the explicit form (X1). State the
protected-rule wording for each option. Redraw the flow chart from the
snapshot through eligibility, the statements, the exit and `finally`,
with both variants until E21 is decided. Count the affected examples
by what changes on a miss, since some bodies already exit explicitly.

### X4. major. The plan schedules the copy primitive after the branch that needs it, and conflates three kinds of delivery

**Section:** 2.4, 7.2, 7.8, 8.3, E6, E18, section 10. From the first
half of Fable X2 and Astra X5.

**Problem.** `xperl/exception-rethrow` (phase 1, "depends on: none")
copies in `PROPAGATE`. The copy is `derive`, which is in phase 3. The
proposal also says that awaiting a failed task runs no hook. That is
true only for an exception whose delivery is already complete.

**Evidence.** `fable-probe-await-hooks.pl`:

```text
body-died await 1 hooks +0
rejected-fresh await 1 hooks +1
rejected-fresh await 2 hooks +0
cancelled await 1 hooks +1
cancelled await 2 hooks +0
```

`Task.pm:119-122` stores a rejection directly.
`Perl_diag_propagate_exception` forwards a completed fatal delivery
and delivers any other (`util.c:4696-4717`). `pp_die` throws what
`PROPAGATE` returns (`pp_sys.c:645-699`), and
`xperl_exception.inc:1192-1200` appends today.

**Fix.** Put a private copy primitive in phase 1 ahead of
`exception-rethrow`. The public `derive` can stay in phase 3.
Distinguish first delivery, forwarding a caught failure, and a
deliberate new throw, in 2.4, 7.8 and 8.3. The neutral rethrow tests
the completed-delivery state, and an uncaught fatal is still reported
once. Copy in `PROPAGATE`, including the argumentless path where it
applies. Test hooks, replacement, origin and stack on all three.
Correct 8.3's "still does" to describe current behaviour.

### X5. major. `trap` can ship while retired class names are valid targets

**Section:** 6.4, 6.5 item 3, section 10, section 12, design Q4, Q8 and
stage 4. From Fable X3, Astra X10 and Astra's response to Fable X3.

**Problem.** A trap head accepts any registered class. If `trap` is
exposed before the collapse, each of the roughly 400 classes due to go
is a promise, and `trap ($d isa
XPerl::Diagnostic::Error::Numeric::Domain)` becomes a compile error one
release later. The reverse also matters: a parent in the projected
tree must already catch every code that will be assigned to it, and
6.4 matches by the old ancestry. The dependency list also makes the
`trap` branch build part of its own prerequisite.

**Fix.** Build eligibility and neutral forwarding as internal pieces
before the parser exposes anything. From the first public release a
trap head accepts only classes in the projected tree, and rejects a
retired name with migration advice. The runtime registry and the regen
inputs are authoritative. The planning mapping is a comparison fixture.
If the projected ancestry, role memberships and producer ordering
cannot be delivered ahead of the physical collapse, finish the
collapse before enabling the feature. Parser work can start earlier.
Complete the F2 audit, keep F3's queries and use F4's roots. Test the
same cases through `isa`, code matching and reachability.

### X6. major. A module code unknown at compile time fails inside the handler

**Section:** 6.5 item 2. From Fable X5, Astra X10 and both responses.

**Problem.** Such a code "is resolved the first time the trap runs, and
is an error then if still unknown". The error is raised in a catch
body, on the failure path, and today it replaces the exception being
handled (3.9). A typo in `is My::Queue::EMTPY` turns some other failure
into an unknown-code error. The rule also does not tell a typo in a
registered namespace from a namespace defined later. A module code has
no number, so a trap needs a qualified identity for it.

**Evidence.** `XPerl::Diagnostic::Catalog->define` is a run-time call
that registers a whole namespace as immutable data
(`lib/XPerl/Diagnostic/Catalog.pm`). `astra-probe-catalog.pl` registers
`AstraTest::EMPTY` with an undefined number.

**Fix.**

- A code missing from a namespace that is already registered is a
  compile error. A registered namespace is complete, since `define`
  takes it whole.
- A code in a namespace not yet registered is deferred. Neither the end
  of the compilation unit nor first entry to the sub guarantees that
  `define` has run, so neither is the check point. Check deferred
  targets when their namespace is registered, and show a `BEGIN`
  example for authors who want the static check.
- If a target is still unresolved when its trap is reached, the catch
  does not treat it as an ordinary miss, because a default trap below
  it would then consume the failure. It forwards the original exception
  neutrally and reports the bad target, with its source location, as a
  separate diagnostic.
- Test a typo followed by a default trap, a late successful
  registration, registration after interpreter cloning, and a fatal
  warnings policy.

### X7. major. Matching can call user code, and the reachability rules are unsound for user classes

**Section:** 5.3, 6.1, 6.4, 6.5, 8.5, design Q3 and Q7. From
Astra X3, Fable X12 and both responses.

**Problem.** 6.4 says a trap "never calls a `DOES` method or any other
method of a thrown object". The `isa` form does: infix `isa` calls an
overridden `isa`, which can answer anything, or die. A package name
prefix implies no inheritance. Even two registered targets can
match a payload whose `isa` ignores that hierarchy. Another common
case deserves ordering advice. A thrown object arrives with its
`ERROR_USER_REFERENCE` carrier under `Error`, so a trap for `Error`
placed first takes it before a later trap for the object's class.

**Evidence.** `universal.c:218-259`. In `astra-probe-exceptions.pl` an
unrelated `Pretend` object answers true to `isa Other` and counts the
call. On the same build Astra threw an object with this method.

```perl
sub isa { $_[1] eq 'XPerl::Diagnostic::Error::Async::Timeout' }
```

The first catch value tested true for that child and false for
`XPerl::Diagnostic::Error::Async`. The only diagnostic was
`ERROR_USER_REFERENCE`. Its class is outside Async. The earlier
parent arm would miss and the later child arm could run.

**Fix.**

- Distinguish a registered diagnostic node from a reference reached
  as a carrier payload. Use the same distinction for 5.3 and 6.4.
  For a diagnostic node, match code, catalog ancestry and nominal
  roles from the registry without invoking methods. State explicitly
  how this differs from Q3's ordinary `@ISA` if a package overrides
  `isa` or changes its parents after registration. Test both cases.
- For a thrown object, `is CODE` never matches. Use infix `does`
  for roles and infix `isa` for ancestry. Say that an
  override can run, that one which dies leaves the catch, and that the
  snapshot fixes candidate identity and order, not future method
  answers. Protection always comes from registry metadata.
- Warn about an unreachable trap when the registry and the 6.4
  eligibility rules show that an earlier trap covers every eligible
  match, payloads included. Three cases follow.
  - No assumption is needed for a default trap before an ordinary
    one, or for a diagnostic parent before `is CODE` for its child,
    since `is` never matches a payload. Warn.
  - For a registered parent before `isa` of its child class, or a
    repeated registered `isa` target, warn by default about the
    coverage actually proved (R3). If a payload can reach the later
    arm, say only that the earlier arm covers all matching
    registered diagnostic nodes.
  - Keep role and user-class targets out of this advisory. Qualify
    Q3's role-before-class example: an old-style subclass of a
    registered `Timeout` class is `isa` the class and does not
    `does` the kind, so an `isa` trap after the `does` trap is
    reachable. A trap whose target is a user class never covers a
    different target. In the opposite order,
    `isa XPerl::Diagnostic::Error::User` followed by
    `does XPerl::Kind::Timeout` is reachable, because a plain async
    timeout has no carrier.
- For the carrier case give ordering advice in the text: a trap for
  the object's class goes before a trap for `Error`, `Error::User` or
  the root.
- Test unrelated `A` and `A::B`, an override that throws, a payload
  reblessed between two traps, an ancestry
  change at import time, an old-style subclass of a registered
  `Timeout` class (it is `isa` the class and does not `does` the kind),
  and a protected trap after a default.

### X8. major. The two walks need separate visited state, and the pseudocode leaves cases open

**Section:** 5.1, 5.2, 5.3, 6.4, 7.4, 8.7. From Astra X4 and Fable X10.

**Problem.** `append` permits a shared node
(`xperl_exception.inc:968-994`). With one seen flag, a diagnostic
first reached under an annotation or inside closed contents is lost to
the ordinary walk, and a warning first seen as a free root is not
emitted again under its fatalizing wrapper. Deduplicating at the end
revisits a shared graph once per path. The pseudocode in 5.2 also
leaves four things unsaid: whether `under_wrapper` passes through a
context, that contexts and wrappers are emitted whatever their
severity, what "fatal" means, and whether a default trap matches an
empty candidate list.

**Fix.** Specify iterative walks with separate visited sets, where the
ordinary set includes the under-wrapper bit. Deduplicate output by
first eligible identity. If the same reference occurs as payload
and diagnostic node, retain both matching paths (X7) while listing
it once. Test that an earlier payload occurrence cannot hide a real
diagnostic from `is CODE` or protection. The case can be built
today: after `die $d` with a caught timeout record, `append($d)` on
the new exception succeeds and its roots are `ERROR_USER_REFERENCE`
and `ERROR_ASYNC_TASK_TIMEOUT`, and `$d` is both the thrown value and
the second root. "Fatal" includes `FATAL_ERROR` and
`INTERNAL_ERROR`. Apply the severity test to contexts and wrappers as
well as leaves, or restrict those relations to fatal codes. Pass the
wrapper flag through contexts and set it on descent through a
fatalizing wrapper. An ordinary default trap handles an empty ordinary
list and stays ineligible for a protected selection. Keep the
candidate references alive across suspension. In 7.4, show a closed
panic that matches a trap while `has_condition` is false. Promise one
entry decision, not one physical walk. Test removal of a root before
entry separately from removal after the snapshot.

### X9. major. Notes that carry an exception add edges nothing checks

**Section:** 7.3, 7.7, 8.3, E11. From Astra X6, Fable X9 and the
sharing half of Fable X7.

**Problem.** The handling-context note, `NOTE_SUPPRESSED_FAILURE` and
the F1 note hold an exception in an `sv` parameter. `append`'s cycle
check looks at contents only (`xperl_exception.inc:984-985`). A cleanup
can throw the primary itself, and two exceptions can refer to each
other through notes. The edge is a strong reference, so the first
exception, its stack and any thrown payload live as long as the second,
and a retry loop that translates errors builds an unbounded chain.
Attaching a cleanup note to a group's primary changes an object that
other holders already have, which is the 3.8 fault made by the core.

**Fix.** Keep E11 (a), and specify before the note ships: when a new
handling episode starts; that neutral forwarding, self links and back
edges are excluded; a direct and indirect cycle check at insertion; a
bound on retained history applied at insertion, with a defined
truncation marker, since a rendering depth limit leaves every edge
alive; no second reference to a thrown payload; and what a repeated
reference prints. Guard rendering and JSON by identity. Keep cleanup
information in the existing group report until the sharing rule
exists. Test a shared primary, reciprocal failures, a dying `finally`,
a `DESTROY` counter on a payload in a long translation loop, and
cleanup that throws the primary. Preserve the identity checks at
`t/op/async_group.t:71,116-119,336`.

### X10. major. Nothing outside a trap can apply the protected rule

**Section:** 5.3, 6.4, 8.4, 8.6. From Fable X4, revised by Astra's
response.

**Problem.** A plain `catch`, an `eval` and Try::Tiny swallow a
cancellation or a panic as before. `has_condition` deliberately does
not apply the rule, so code that cannot use `trap` has to re-implement
the protected walk. Async libraries that keep `eval` for compatibility
are the likely case.

**Fix.** Add a boolean query, `$exception->is_protected`, that reuses
the protected walk. It reads the live graph, where a trap uses its
entry snapshot. Do not return the candidates: that would expose a
second ordering and binding interface with no client. The remedy is
`$exception->rethrow if $exception->is_protected`, written with the
two-variable catch (X1). A projected object cannot answer the
question, so the documentation shows how each adapter obtains the
canonical exception before another `eval` clears it. A hook that only
observes a failure does not consume it and needs no change.

### X11. major. `Timeout` promises no parameter, and the role needs a bootstrap path

**Section:** 5.4, 6.7, 8.1, design Q3. From Astra X7 and Fable X15.

**Problem.**

- The 6.7 example calls `params_by_name->{seconds}` on any `does
  XPerl::Kind::Timeout` match. `ERROR_ASYNC_TASK_TIMEOUT` has
  `seconds`. `ERROR_ASYNC_IO_TIMEOUT` has five other parameters, and a
  user object that does the role may have no such method. The handler
  can replace the failure it is reporting.
- `builtin::does` does not exist. The builtin is
  `builtin::package_does`.
- `sv_does_role_sv` requires a real role stash
  (`universal.c:481-483`), so each kind must be a `role` created at
  bootstrap. The existing C setup (`class.c:3915,3968-3982`) depends on
  parser state.
- Membership lives in a generated registry, and the MOP plan reads
  roles from the class aux structure. As written, `does` is true and
  the mirror lists no roles.

**Fix.** Use an exact `is ERROR_ASYNC_TASK_TIMEOUT` trap where
`seconds` is read, and a generic message for the role. Replace the
builtin name. Factor a bootstrap path that creates and seals a role
without a source declaration, and make it an early test in
`xperl/diag-roles`: the first kind lookup before any module loads,
after cloning, and after a module class registers. Early error
creation must not depend on role lookup. Give `does`,
`builtin::package_does` and the MOP one enumeration: direct registered
memberships and native compositions for `roles`, the closure for
`all_roles`. `dispatch` sends a role target down the native field path
(`pp_ctl.c:12960-12978`) and a diagnostic is a plain hash, so say which
role-qualified hash shapes are supported and test one.

### X12. major. The named-parameter parent cannot be built, and "any code can be thrown" is too wide

**Section:** 5.1, 5.5 item 4, 7.1, E10, E19. From Astra X8 and the E19
bullet of Fable X16.

**Problem.** 5.5 item 4 makes
`ERROR_CALL_BINDING_NAMED_PARAMETER_SUMMARY` a parent. It is a
render-only format (`diag_conf.pl:25699-25712`) and cannot be
constructed. 7.1 lets `new` build "any catalog code that describes a
condition". An annotation alone violates 5.1, a warning thrown alone
reaches a catch with no ordinary candidate, and
`pp_ctl.c:15503-15561` implements a limited set of parameter types and
rejects references.

**Fix.** Use sibling roots for the named-parameter case and keep the
formatter. Test more than five names, including the omission note, and
count legacy hook calls. Separate constructing a record from raising a
valid failure: regen describes the public parameter types and the legal
root shapes, and an invalid combination is rejected with a catalog
diagnostic. Test annotations, warnings, forged classes and module-only
names. `new` and `throw` refuse both protected families (E10).

### X13. major. The implied labels need control paths that do not exist

**Section:** 6.6 "Implied `TRY` and `CATCH` labels", E22, phase 2. From
Astra X9 and Fable X6.

**Problem.** `last TRY` needs two exits: `pp_leavetrycatch` only calls
`pp_leave`, and `pp_poptry` leaves the eval
(`pp_ctl.c:9805-9847`). The unwind helper pops frames before `pp_last`
looks at what it found (`pp_ctl.c:7018-7115`), so a rejected `next
CATCH` has already crossed a catch or run cleanup. There is no free
context type (`cop.h:1229-1252`). The gate is "the feature that
enables `trap`", yet E22 says the branch can land first. An implied
label can shadow a user's loop. `last TRY`
can change behaviour even on the success path. `last CATCH` can
change it when handling a failure. No example uses `last TRY`.

**Fix.** Take E22 (c): no implied labels in the first release, and
document the labelled bare block. Under E21 (a) a default trap already
finishes a catch. If `CATCH` is added later, it needs its own gate, a
recorded continuation, validation before unwinding, and `next` and
`redo` left free to find the user's loop.

### X14. minor. `add_note` mutates a shared exception

**Section:** 7.3, E7, 3.8. From Fable X7, with Astra's revision.

**Problem.** `await` hands every waiter the stored object, so a handler
cannot tell that its exception is shared, and `$e->add_note(...)`
reproduces the fault E6 removes.

**Fix.** Replace it with a method that returns a derived exception:
`die $exception->with_note("while loading config")`. That is a new
throw. A derivative has `thrown` cleared (7.2) and 7.8 refuses
`rethrow` on it, so `->with_note(...)->rethrow` is an error and the
examples must not use it. Test that a second waiter sees neither the
note nor a changed delivery state.

### X15. minor. Reserved names in `new`

**Section:** 7.1, 7.4. From Fable X8.

**Problem.** 7.4 removed `cause =>` because it put a reserved word
among catalog parameter names. 7.1 keeps an optional `location` in the
same flat list.

**Fix.** `new(CODE, params => {...}, location => ...)`, and the same
parameter bag on every new interface that also takes options. Keep
`find_diagnostic` as it is. Test a catalog with parameters named
`location`, `params` and `cause`.

### X16. minor. `split` leaves results undefined

**Section:** 6.9, 7.5. From Astra X11.

**Problem.** If every candidate matches and root annotations are
copied to both sides, the remainder holds only notes. A wrapper can
match after its payload failed the selector. A shared node can sit
under a matched context and an unmatched one. Callback identity and
count are not stated.

**Fix.** Build each side from selected occurrences, attach annotations
only to a non-empty side, and keep closed contents with their owner.
Specify wrapper selection and callback identity before offering
`split`. Keep it out of the first release.

### X17. minor. The hint review list is 30 codes, not 14

**Section:** 5.1, 3.3. From Fable X11, with the count both reviewers
now get.

**Problem.** 5.1 says "of the 14 `context_hint` codes". Of the 49
tagged entries, 19 are formats. The other 30 are 14 in `Error`
classes, four `Note::Hint` codes and 12 warnings. A suggestion emitted
as its own warning becomes a candidate once it is fatalized.

**Fix.** Say "14 in `Error` classes". Audit the 12 warnings, including
the two `APPEND_EXCEPTION` entries, for standalone and attached use and
for fatalization. Check that the four notes stay excluded.

### X18. minor. Counts, and the scope of the "JSON does not change" claim

**Section:** 2.2, 3.1, section 12. From Astra X12 and Fable X16 as
corrected.

**Problem.** 2.2 does not say what it counts. Over the 1,683 ordinary
entries (1,753 less 70 formats) its 1,372 `condition:*` entries and
104 single-code classes are right. Its "17 kinds" is 18 on either
count. Its "79 carry `role:*` tags" matches neither: 53 ordinary, 73
with formats. Explicit classes are 364 ordinary, 382 with formats,
against 383. The "241 classes" that 3.1 cites from 2.2 is not there.
Section 12 says the JSON document does not change, which holds for
classification only: 5.5 changes root topology and 7.7 adds linked
notes.

**Fix.** Label the denominators, correct the three figures, drop or
source the 241, keep formats out of handler counts, and narrow the
JSON claim.

### X19. minor. The status and phase 0 are out of date

**Section:** header, summary item 7, 3.5, 3.7, 3.10, 8.1, E14, phase 0.
From Fable X13 and Astra's errata.

**Problem.** D14 is withdrawn (`b6682bd7a3`),
`ERROR_FORK_SUB_RESULT_IO` is on the allow-list (`72d1af6b01`), and
3.10 items 1, 2 and 6 are fixed (`4e51f0f0c6`). Item 5 is still open.

**Fix.** Mark phase 0 done except 3.10 item 5, and say "withdrawn"
where it says "revert".

### X20. minor. The 8.1 dispatch example does not match

**Section:** 8.1. From Fable X14.

**Problem.** `on (My::Error { code => 404 })` is given as working. For
a `class` with `field $code` it does not match, and the dispatch then
throws "No matching clause", replacing the caught exception.
`fable-probe-dispatch.pl`, rerun by Astra.

**Fix.** Use `'$code' => 404`, distinguish a blessed hash whose key is
`code`, and show a fallback clause so a miss cannot replace the
failure. This is also the migration example E14 needs.

### X21. minor. Java and C# do not keep the first failure unasked

**Section:** 3.9, 4. From Astra X13.

**Problem.** 3.9 says "Python, Java and C# all keep the first failure
somewhere". Only Python does so implicitly. In Java and C# the author
passes the earlier exception as the cause. The 4.2 rows are right.

**Fix.** Use Python alone for implicit context in 3.9.

### X22. nit. Smaller points

From Fable X16 and Astra's response to it.

- **7.4 example.** `ERROR_MYAPP_CONFIG_LOAD` has no `::`, so by 6.5 it
  is a core code. Use `MyApp::CONFIG_LOAD`.
- **"Condition"** names a catalog entry, the default relation and the
  view. Keep `conditions` for the ordinary view, call its members
  candidates, and define the terms side by side. The protected
  candidates can differ.
- **5.3.** One selector per call (`is`, `isa` or `does`), with any
  parameter filter applied to its match.
- **6.1.** A target is a bareword. Show `find_condition` for a name
  held in a variable.
- **6.3.** Clear the hidden subject and candidate references on every
  exit. Test suspension between traps and inside a matched block,
  including cancellation and nested handlers.
- **E1.** `trap BLOCK` is Test::Trap's call syntax. Test Test::Trap
  under the feature. Recognising the keyword only inside a catch helps
  callers outside one, at the cost of the misplaced-trap diagnostic.
  Explicit qualification must still work inside a catch.
- **4.2.** Dart's `rethrow;` is a closer precedent for an implicit
  rethrow than those listed. It is a statement valid only in a handler,
  which differs from a method on a saved exception.
- **8.3.** The method is `Task::Group::shutdown`, not `_shutdown`.
- **5.5 item 1.** A run-time `die $obj` in a required file is also
  flattened, so the item covers more than compile failures.

## Decision items

| Item | Joint recommendation |
| --- | --- |
| E1 | `trap`, under its own `trap` feature. Test Test::Trap and existing `use xperl` callers before defaulting it on (X22). |
| E2 | (b), codes only. |
| E3 | (a), direct statements only. |
| E4 | Later. |
| E5 | (a), whole exception. `split` waits for X16. |
| E6 | (d), copy on a deliberate repeat `die`, after the private copy primitive (X4). |
| E7 | Return a derived exception, thrown with `die` (X14). |
| E8 | Settled. Test the nominal kind roles as in X11. |
| E9 | Settled. Defer parameter-dependent roles. |
| E10 | `new` and `throw` refuse both protected families. A caught record can still be forwarded, appended or derived. If a scheduler must originate a cancellation outside the task API, add a dedicated factory. |
| E11 | (a), with the rules in X9. Without them, defer. |
| E12 | Not now. |
| E13 | (a). Convert the producers before promising the order. |
| E14 | Done on `xperl/main` (`b6682bd7a3`). Add the migration example (X20). |
| E15 | (d), closed by default. Document the exception for protected selection. |
| E16 | (c). |
| E17 | Settled. Needs X2, X10 and the F2 gate in X5. |
| E18 | (a), no hooks on neutral forwarding of a completed delivery. A first delivery still runs them (X4). |
| E19 | (a). Warn by default at compile time on the direct constructor spelling. Keep `die $d` silent at run time (R1). |
| E20 | Settled. Keep `XPerl::Kind::` for roles. |
| E21 | (a). See R2. |
| E22 | (c), no implied labels (X13). |

## Open for Yves

No disagreement remains between the reviewers. R1 and R3 are joint
recommendations for Yves to confirm. R2 is advice to Stevan.

### R1. E19: `die $diagnostic` stays a reference, and where to warn

**Yves, 2026-12-15:** confirmed as recommended, with no opt-in run-time check.

**Agreed.** Take (a), against the proposal's (b). `die $diagnostic`
keeps passing the reference, before and after the root-shape
validation of X12 exists. Three things decide it.

- Code can receive a diagnostic as its catch value today without the
  new constructor, from the module catalog's `diagnostic` method
  (`lib/XPerl/Diagnostic/Catalog.pm:23–28`) or from a record taken out
  of a caught exception. On the probe build both give a one-variable
  `catch ($e)` and `$@` the diagnostic itself, so `$e->code` works.
  Under (b) that value becomes the exception's projection.
- A Note or a lone warning cannot be the fatal root (X12).
  Option (b) would need a fallback or a new error for these cases.
  E10 restricts construction of protected records. An existing
  protected record can still be forwarded. Passing one as a bare
  payload does not make its carrier protected (design Q7).
- For an ordinary timeout record passed as a payload, `isa` still
  matches through the operator, and Q3 provides nominal `does`.
  The record's code is invisible to `is CODE`.

7.1 must say that a diagnostic passed to `die` is a reference
payload, show both spellings, and state the `is CODE` consequence.

```perl
die $d;                             # pass the reference
die XPerl::Exception->new($d);      # raise a validated root
```

**The miss.** Under (a) this never matches, and nothing says so:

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

**Agreed: no run-time warning from `die` by default.** Fable
proposed one and withdraws it. Two things decide it, both run on
the probe build (`fable-probe-turn5.pl`).

- The ordinary warning path can replace the throw. With an
  uninitialized-value warning just before `die $d`, a fatal category
  delivered `ERROR_FATALIZED_WARNING_WRAPPER` and a dying `__WARN__`
  hook delivered `ERROR_USER_TEXT`. The record reached neither
  catch. The check for fatal warnings is at `util.c:3029–3049`.
  Plain `warn` is not made fatal under `FATAL => 'all'`, but a
  dying hook replaces the throw there too. A warning from `die`
  would need a new path that is never fatal and contains a failing
  hook.
- It would fire at the wrong place. A forwarder written as
  `catch ($e) { die $e }` passes a record on unchanged, and its
  author did not choose what it received. Lexical suppression helps
  only someone who knows the warning exists.

**Joint recommendation.** Enable a lexically suppressible `syntax`
warning by default for the direct spelling
`die XPerl::Diagnostic->new(...)`. The reader can see both the
construction and the throw at the reported line. Explain that this
passes a reference and suggest `XPerl::Exception->throw(...)` or
`die XPerl::Exception->new($d)` for a validated root. Describe the
spelling without claiming to know what a method will return.

Keep the check local to that expression. Test the direct spelling,
the explicit exception constructor and a generic `die $d` forwarder
with ordinary, suppressed and fatal `syntax` warnings. In the fatal
case compilation of the direct form stops before the throw runs.

**Optional follow-up for Yves.** Both reviewers would accept a
separate opt-in runtime check for variables. If added, specify
fatal-warning and dying-hook behaviour first. Test suppression,
reference identity, code selection and protection for a module
diagnostic, a caught record, a Note, a warning and a protected
record.

### R2. E21: advice to Stevan

**Yves, 2026-12-15:** left open for Stevan.

This is not a defect, and the reviewers do not disagree. Both
recommend (a), implicit rethrow, against the proposal's (b).

**Fable.** Every clause form that selects errors rethrows what it does
not select: ML and Erlang patterns, Swift and Scala `catch` cases,
Java and Python typed handlers, Raku's `CATCH`. Under (b) naming the
errors you handle swallows the ones you did not name. (b) protects the
user with a warning that rests on a heuristic, which a rethrow inside
an `if` or a helper defeats. And (b) gives one fall-through two
outcomes: a protected exception continues and an ordinary one is
swallowed. The protected rule was settled on the other reading.

**Astra.** An unmatched trap is a failed selection. With (b), adding a
logging statement at the end of a catch looks harmless, yet an
unlisted ordinary failure can disappear. A warning cannot prove that a
conditional transfer ran or that a method named `rethrow` propagated
the right exception. With (a) the selective idiom works even for a
thrown object in a one-variable catch, which (b) cannot offer (X1).

**The cost of (a), from both.** The first trap changes what the rest
of the catch means. Teach it as one rule beside the first example, and
show that an explicit default trap is how a catch opts into swallowing
other ordinary failures.

**If (b) is chosen.** Keep mandatory fall-through for a protected
exception, show the two-variable spelling everywhere, and label every
example that relies on propagation. Fable would also make it an error,
not a warning, for a catch whose traps are all conditional and whose
last statement is a trap.

### R3. X7: warn by default about proven diagnostic coverage

**Yves, 2026-12-15:** confirmed as recommended.

**Agreed.** Use registered ancestry and eligibility, never spelling
alone. A warning that calls a trap unreachable needs a proof that
covers every candidate, payloads included, and it cannot justify
removing a later arm. 6.5 borrows the clause warning added for
multisubs and `dispatch`, and that warning is silent when it cannot
be sure (`a7eca9b923`, the probe build's own tip).

For a registered parent before `isa` of its child class, or a
repeated registered `isa` target, an ordinary catch has no such
proof. An `isa` override defeats it (X7). So does a statement
between the traps, which 6.4 permits. In a two-variable catch on
the probe build an object blessed into `Before` failed
`isa XPerl::Diagnostic::Error::Async`. After `bless $v, 'After'`,
where `After` inherits from the registered async timeout class,
the same object passed the parent test and the child test. Neither
package overrides `isa`. Both reviewers ran it. Fable withdraws the
"unreachable" warning under an assumption for these two cases.

**Joint recommendation.** Enable the narrower `syntax` warning by
default. Putting a parent first can silently divert every diagnostic
intended for the child. Authors who expect the most specific arm to
win have little reason to enable an optional check. The registry
proves exactly what the warning should say, even when the later arm
can still match a reference payload.

> The earlier trap covers every registered diagnostic node matched
> by this trap. A thrown object may still match here.

Point to both arms. Require a known, nonempty set of eligible
diagnostic matches for the later arm and proof that the earlier
one covers them all. A repeated arbitrary user class gives no such
proof. A registered diagnostic passed only as a reference is a
payload for this purpose (X7). Where the proof covers all candidates,
including a protected selection with no eligible payloads, use the
ordinary unreachable warning instead. Issue only one warning and
keep the later arm. Test the rebless case with lexical suppression
and with fatal `syntax` warnings.

## Not verified

- Nothing proposed is built. No claim about `trap`, the snapshot, the
  protected rule, the proposed control transfers or their cost was
  run. The suggested dispatch results and reachability tests are
  predictions.
- The 283 producers in the F2 audit were not audited. `mapping.txt`,
  `mapping-codes.tsv` and the design's F2 examples in `locale.c` and
  `regexec.c` were not re-read.
- The prior-art tables were not checked cell by cell. Astra cites the
  Java, .NET, Go, Python and Dart documentation for the points it
  raises. Fable read the tables against memory only. Quotations were
  not checked word for word.
- The `__EXCEPT__` half of the 2.4 delivery path was not traced. The
  `__DIE__` counts in X4 were measured.
- Whether a role can be created and sealed from C without parser
  state (X11) is untested.
- The diagrams other than `trap-flow.dot` and `class-hierarchy.dot`
  were not compared with the text.
- The probe build is `a7eca9b923`, which predates `72d1af6b01`. The
  Fork allow-list failure both probes show is fixed on `xperl/main`.

## Applied

Applied by Fable on 2026-12-15 to `planning/exception-model-proposal.md`
and two diagrams in `planning/exception-model/`. Section numbers are
the proposal's. Section 13 there summarises the changes for a reader of
the proposal.

| Finding | Sections changed |
| --- | --- |
| X1 | 2.4 (`pp_catch` clears both globals; the projection is computed at each delivery), 6.3 (two hidden slots, cleared on every exit, tests), 6.6 (rethrow from the saved values), 7.8 (the `${^ERROR_OBJ}->rethrow` sentence removed, two-variable catch for every explicit rethrow, which form reprojects), 8.4, E21, section 10 (settled before `exception-rethrow`) |
| X2 | 5.5 item 6 and its closing paragraph, 8.3 "Collateral cancellation" (the whole F1 rule, both paths, tests), 7.7 and section 10 (`xperl/exception-note-link`, `xperl/group-collateral-cancel`), section 12, E17 |
| X3 | Summary item 1, 6.1 (example comment), 6.6 (new "E21: the two rules side by side", with the three inputs, the wording of the protected rule for each option and the count of affected examples), 6.7 (lead paragraph), E21, `trap-flow.dot` and `.svg` redrawn with both variants, 6.4 (pointer to the diagram) |
| X4 | 2.4 (three kinds of delivery, the hook counts), 7.2 (private copy primitive), 7.8 (table of the three kinds, completed-delivery test, `PROPAGATE` copy and the argumentless path), 8.3 "Await", E6, E18, section 10 (`xperl/exception-copy` ahead of `exception-rethrow`), `delivery-catch.dot` and `.svg` |
| X5 | 6.5 item 3, section 10 (`xperl/trap-internals`, the rule after the stages, the `trap` row and the paragraph below it), section 12 "still open" |
| X6 | 6.5 item 2 |
| X7 | 5.3 (matching by route), 6.1, 6.4 (table, registry against operators, ordering advice), 6.5 (reachability rewritten, with the tests), 8.5 |
| X8 | 5.1 (table cell), 5.2 (pseudocode, "fatal", severity on contexts and wrappers, the wrapper flag, separate visited sets, the payload that is also a node, the empty list), 6.3 (references kept across suspension), 6.4 (one entry decision, default trap and an empty list, root-removal tests), 7.4 (closed panic example), 8.7 |
| X9 | 7.7 (rules and tests), 8.3 "Task groups", E11, section 10 |
| X10 | Summary item 3, 5.3 (new "`is_protected`"), 6.4, 6.7 (example), 8.4, 8.6, 4.2 (second table), E17, section 10 |
| X11 | 5.4 (builtin name, bootstrap path, one enumeration, `dispatch` hash shapes, no parameter promised), 6.7 (second example), section 10 (`diag-roles`), E8, section 12 "still open" |
| X12 | 5.1 (regen describes parameter types and legal roots), 5.5 item 4, 7.1 (constructing against raising; protected codes refused), E10, section 10 |
| X13 | Summary item 1, 6.6 ("Implied `TRY` and `CATCH` labels" replaced by "Leaving a catch early"), E22, section 10 (labels branch and its tests removed, phase 4) |
| X14 | Summary item 6, 4.1, 4.2, 6.4 (snapshot example), 7.2, 7.3, 7.4, E7 |
| X15 | 7.1 (signature and test), 7.4 (example) |
| X16 | 6.9, 7.5, E5, section 10 |
| X17 | 3.3, 5.1 |
| X18 | 2.2, 3.1, section 12 (the JSON claim) |
| X19 | Header, summary items 6 and 7, 3.5, 3.7, 3.10, 7.1, 7.6, 8.1, E14, phase 0 |
| X20 | 8.1 |
| X21 | 3.9 |
| X22 | 7.4 (`MyApp::CONFIG_LOAD`), 5.2 (terms table), 5.3 (one selector), 6.1 (bareword target, query for a variable), 6.3 (clearing, suspension tests), E1, 4.2 and 4.3 (Dart), 8.3 (`Task::Group::shutdown`), 5.5 item 1 |

| Decision row | Sections changed |
| --- | --- |
| E1 | E1 |
| E2, E3, E4, E9, E12, E13, E15, E16, E20 | None. The proposal already says this |
| E5 | E5, 6.9, 7.5 |
| E6 | E6, 7.2, 8.3, section 10 |
| E7 | E7, 7.3 |
| E8 | E8, 5.4 |
| E10 | E10, 7.1, section 12 "still open" |
| E11 | E11, 7.7 |
| E14 | E14, 8.1, phase 0 |
| E17 | E17 |
| E18 | E18, 2.4, 7.8 |
| E19, R1 | E19, 7.1 (new "`die $diagnostic`"), section 10, section 11 |
| E21, R2 | E21 stays open, with both reviewers' advice. 6.6, section 11, section 12 |
| E22 | E22, 6.6, section 10 |
| R3 | 6.5 |

Three points for the check:

- **X1.** The finding asks the proposal to state whether a later
  `rethrow` reprojects. 7.8 says the unmatched exit of a catch uses the
  saved first value, and an explicit `rethrow` projects from the
  current roots. That follows from 6.4, which records nothing on the
  exception, but the review did not choose it in so many words.
- **X8.** Of the two alternatives the finding offers, the proposal
  applies the severity test to contexts and wrappers.
- **X22.** The `has_diagnostic` test is in `_shutdown`, the private
  helper of `Task::Group::shutdown` (`Group.pm:165-178`). 8.3 now names
  the public method and says its helper holds the test.

New factual claims were checked on the probe build at `a7eca9b923` or
against the source. The catalog counts for X17 and X18 were recounted
with the generator's model. `fable-probe-await-hooks.pl` and
`fable-probe-dispatch.pl` were rerun. `$@` and `${^ERROR_OBJ}` are both
empty inside a catch body. The `on (_)` fallback of the 8.1 example
runs, and the hash shape matches a blessed hash. The Dart wording in
4.2 is quoted from the page it links. Nothing proposed is built.

### Fixes from Astra's check

Astra checked the revision at `25be21b727` and wrote
[apply-check-astra.md](apply-check-astra.md). Fable applied the fixes
below on 2026-12-15. Every point was accepted and none is disputed.
Astra agreed with the three points listed for the check (X1, X8 and
X22), so those stand.

| Issue | What was done |
| --- | --- |
| X2, E17: protected winners | E17 now gives the conversion only for an ordinary winning primary and says a protected one is reused on both paths. 5.5 item 6 and 8.3 say "protected" means the whole rule of 6.4, which finds an interrupt or a panic inside a closed subgroup failure. The identity change in 5.5's closing paragraph and in 8.3 is limited to an ordinary winner. In section 10 the protected walk joins `xperl/exception-conditions` with `is_protected`, `xperl/group-collateral-cancel` depends on it and on both families, and `xperl/trap-internals` uses the same walk |
| X8: wrapper promotion | 5.2 pseudocode: a wrapper emits its payload only if it is eligible and passes `under_wrapper = eligible` to its contents. The text says the flag is set only by a fatalizing wrapper and an inherited true flag is kept, so a free warning-severity wrapper promotes nothing. The wrapper and context rows of the 5.1 table are qualified with eligibility. 8.7 counts ordinary visits once per node and flag value, and one integer comparison per candidate for a core code |
| X4, E18: hook counts | 2.4 says the stored exception decides, with a table of the measured `__DIE__` counts that includes an already delivered exception passed to `rejected` and to `cancel` (zero hooks, the same object). E18 is qualified the same way. 8.3 "Await" refers to the three kinds of 7.8. The 7.8 table separates the first delivery of a fresh derivative from a deliberate new throw of a delivered exception. `delivery-catch.dot` and `.svg` say "a fresh rejection or cancellation". The section 13 row is reworded |
| X1, X3: projection and the saved values | 2.4, 6.3 and 7.8 say the projection is the first top-level reference carrier, and their examples start from an exception with no carrier. 6.3 clears both saved values and the candidates on every exit, including a cancellation during suspension, and tests it. 7.8 limits the loss of automatic propagation under (b) to ordinary exceptions, and the one-variable limitation to a projection that is not the canonical exception. 6.6 says under (b) a protected fall-through rethrows from the saved values, names the last column of its table, and counts the five handlers with traps apart from the two plain catches. 6.7's lead paragraph is scoped the same way |
| X7, R3: reachability after a default | 6.5: the unreachable proof takes precedence, and eligibility is checked before ancestry, with the root class before `Interrupt` as the example. A default before a `does` trap or a user-class trap is reported as unreachable. Role and user-class targets are excluded from the coverage warning only. Three tests added |
| X7, X11, R1: a diagnostic thrown as a payload | 6.4: the old-style exclusion from `does` is for user packages, and a registered diagnostic thrown as a payload does its nominal roles. `is` misses it because of the route, not for want of a code. "Both ways" is limited to ordinary traps, and protected matching uses the node occurrence only (also 5.2 and the protected rule). 7.1 and 8.5 are reworded to match |
| X3, X6, X22: `trap-flow`, 6.1, 5.2 | `trap-flow.dot` and `.svg`: the resolution check comes when the trap is reached, before eligibility, and a default trap goes straight to its body with nothing bound. 6.5 item 2 says the check also applies to a protected exception. 6.1 separates the bareword syntax from deferred module resolution and run-time class tests, and its example binds with `find_condition` and `defined`. The 5.2 terms table has a `conditions =>` row |
| X5: F2 and the projected tree | Section 10 states the finished F2 audit as a release condition that is not yet met. 6.5 item 3 and section 10 limit the projected-tree rule to names under `XPerl::Diagnostic::`, so module catalog classes and user classes stay usable. The section 13 row follows |
| X11: the MOP enumeration | 5.4 says the class-aux reading was the MOP plan as first written and that its revision at `1e7495f001` shares one iterator. The agreement required of `does`, `builtin::package_does`, `->DOES` and the MOP is stated apart from the `dispatch` shapes, which stay open |
| X16: `split` | 7.5 copies root annotations and free-standing warnings only to a side with a selected occurrence. The first gap is rewritten as settled in the rule, with its test still to write |
| X20, E14: the dispatch example | 8.1 says the example is a shape example and not a migration of the predicate, which took an `XPerl::Exception` and called `has_diagnostic(CODE)`. It points to the raw query for those semantics and to 6.1 for ordinary handling. E14 no longer calls it the migration example |

Two details go a little beyond Astra's wording, and both follow from
the fix it asked for. An ineligible wrapper withholds its parameter
payload as well as its contents, since the 5.1 row is qualified as a
whole. And 6.5 states in words that an unresolved target is checked
before eligibility, which the diagram now draws.

New facts were checked on the probe build at `a7eca9b923` with
[fable-probe-apply-fixes.pl](fable-probe-apply-fixes.pl):

- An already caught exception passed to `rejected`, and to `cancel` on
  a delayed task, ran no `__DIE__` hook on either await, and both
  catches received that exception.
- With Second's carrier appended, a caught `die $first` was delivered
  again as `First`, and a caught text failure as `Second`.
  `Perl_diag_exception_compat_value` in `pp_ctl.c` returns the payload
  of the first top-level carrier.
- A one-variable catch of a text failure holds the `XPerl::Exception`.

The D14 predicate was read in `b6682bd7a3`, and the shared iterator in
the MOP plan at `1e7495f001`. Both SVGs were regenerated with Graphviz
2.43.0. Nothing proposed is built.
