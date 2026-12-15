# Review of the exception model proposal: Fable

Reviewed: `planning/exception-model-proposal.md` on
`xperl/exception-proposal` at `e8b6087a29`, with
`planning/exception-model/hierarchy-final/design.md` as settled input.
Facts were checked against the source and the probe build at
`a7eca9b923` (`topic/multi-unreachable-clause`). Written independently,
without reading Astra's review or the earlier review notes.

## 1. Summary

The model is sound, and every behavioural claim about today that I
probed held but one (X14). The data-model half is ready to plan in detail. The syntax
half is not yet one design: the text, the examples and the settled
hierarchy design assume an implicit rethrow, and E21 recommends the
opposite. No blockers, five major findings. The three main changes:

1. **Show E21 both ways, then choose (X1).** Under (b) the examples in
   6.7 swallow every error they do not list. I recommend (a).
2. **Fix the plan's order (X2, X3).** Copy-on-rethrow needs `derive`,
   and F1 needs the note that carries an exception. Both come after
   their dependants. `trap` must not ship while a trap head still
   accepts the 400 class names due to be retired.
3. **Give handlers that are not traps the protected test (X4).** Plain
   `catch`, `eval` and hooks cannot ask whether an exception is
   protected.

## 2. Findings

### X1. major. E21: the recommendation contradicts the rest of the document

**Section:** summary item 1, 6.1, 6.6, 6.7, E21, design sections 3 (Q1)
and 6.

**Problem.** E21 recommends (b), explicit rethrow. Everything else is
written for (a). The summary says an unmatched catch rethrows. The 6.1
example ends with the comment "no trap matched: the original exception
is rethrown unchanged". Section 6.6 defines the rule. The hierarchy
design's protected rule says "the catch rethrows neutrally, as the
proposal already does for an unmatched exception", and its supervisor
example relies on "a cancellation diagnostic alone matches neither arm
and propagates". E21 being open is intended. The defect is that the
document does not show option (b) anywhere, so a reader cannot weigh
it.

**Evidence.** Rewrite 6.7's first example under (b):

```perl
try { await $task }
catch ($e) {
    trap ($d is ERROR_ASYNC_TASK_CANCELLED) { return }
}
```

Under (a) this is the `perlasync` idiom. Under (b) it swallows every
failure of the task, which is worse than the code it replaces, and the
only defence is a warning. All four examples in 6.7 and six of the
seven in design section 6 have no default trap and no `rethrow` at the
end, so all of them change meaning. Under (b) the same catch would
also rethrow a protected exception and swallow an ordinary one, which
E21 itself notes.

**Fix.** Add a short subsection that shows the 6.1 and 6.7 examples in
both forms, and state the protected-rule wording for each. Then one
option can be chosen and the other deleted. My recommendation is in
section 3.

### X2. major. The plan schedules two prerequisites after their dependants

**Section:** 7.2, 7.7, 8.3, section 10.

**Problem.**

- `xperl/exception-rethrow` (phase 1, "depends on: none") includes
  copy-on-rethrow in `PROPAGATE`. Section 7.2 says exception-level
  `derive` "is the primitive under ... the copy made by a rethrow".
  `derive` is in `xperl/exception-derive` in phase 3, which depends on
  `conditions`.
- The protected boundary (design stage 3, before `trap`) includes F1:
  a collateral victim gets a cancellation "that refers to that failure
  through a note". That note is "a leaf annotation that holds the other
  exception in an `sv` parameter", the shape 7.7 introduces. 7.7 is
  `xperl/handling-context` in phase 3, after `trap`. Annotated
  rendering and JSON "have to learn to descend into that parameter",
  and the design's section 9 says the note still "needs a catalog code
  and a lifetime design". None of that has a branch before `trap`.

**Evidence.** Section 10's tables, and `lib/XPerl/Task/Group.pm:207-225`
(`_cancel` passes `$primary` to every member today, confirmed by
`fable-probe-async.pl`: the joiner and the sibling's waiter get the
same object).

**Fix.** Move exception `derive` into phase 1 ahead of
`exception-rethrow`. Add a phase 1 branch for "a note that carries an
exception": the catalog rule for an `sv` parameter on a `Note`, cycle
and lifetime rules, cloning, rendering and JSON. Make the F1 change and
7.7 both depend on it.

### X3. major. `trap` can ship while retired class names are still valid targets

**Section:** 6.5 item 3, section 10, section 12 ("What is still open
here"), design Q4, Q8 and stage 4.

**Problem.** The design says a subject list must be settled before
`trap` ships because "removing one breaks handlers". The proposal notes
that the design "does not say whether the collapse itself has to finish
first" and leaves it there. If `trap` is exposed between stage 3 and
stage 4, `trap ($d isa XPerl::Diagnostic::Error::Numeric::Domain)`
compiles, because the class is in the registry, and then becomes a
compile error when stage 4 retires it. Every one of the roughly 400
classes due to go becomes a promise for the length of that window.

**Evidence.** 6.5 item 3 accepts any registered name. Design Q8 makes a
retired name a compile error. `mapping.txt` part 1 lists the classes
that fold.

**Fix.** Decide it here. The cheap rule: from the first release of
`trap`, a trap head accepts only classes in the projected tree. Regen
already has the mapping, so the retired-name table can be complete
before the classes themselves are removed. Stage 4 then changes the
registry without changing what a trap accepts.

### X4. major. No way to apply the protected rule outside a trap

**Section:** 5.3, 6.4, 8.4, 8.6.

**Problem.** The protected rule exists only as trap dispatch. A plain
`catch`, an `eval`, a `__DIE__` or `__EXCEPT__` hook, a dispatch guard
and Try::Tiny all swallow a cancellation or a panic as before, and
`has_condition` deliberately does not apply the rule, because the
protected walk also looks inside closed contents. So code that cannot
use `trap` has to re-implement the walk over `diagnostics`, including
the annotation and NOTE-severity exclusions, to behave correctly. The
people most likely to need it are the authors of async libraries that
keep `eval` for compatibility.

**Evidence.** 5.3: "a trap can bind a protected cause for which
`has_condition` is false". 6.4: "the same catch with no trap swallows
it".

**Fix.** Expose the entry walk's answer as a query, for example
`$exception->protected`, returning the selected family's candidates or
an empty list. `$e->rethrow if $e->protected` is then the one-line
remedy for a plain catch, and the documentation for the family move can
give it.

### X5. major. Late resolution of a module code fails inside the handler

**Section:** 6.5 item 2.

**Problem.** A module code unknown at compile time "is resolved the
first time the trap runs, and is an error then if still unknown". That
error is raised in a catch body, on the failure path, which is the
least tested code a program has. Today it also discards the exception
being handled (3.9). A typo in `is My::Queue::EMTPY` therefore turns
some other failure into an unknown-code error at run time.

**Evidence.** `lib/XPerl/Diagnostic/Catalog.pm` POD: `define` is an
ordinary run-time call, so in the defining file it has not run when the
traps below it compile.

**Fix.** Check deferred codes when the compilation unit finishes, or at
the latest when the enclosing sub is first entered, not when the trap
runs. If a truly late form is kept, an unknown code should be a
default-on warning at compile time and a no-match at run time, so the
original exception continues.

### X6. minor. E22: the gating, the mechanism and `next CATCH` need another pass

**Section:** 6.6 "Implied `TRY` and `CATCH` labels", E22, section 10.

**Problem.**

1. The labels are enabled "under the feature that enables `trap`", and
   E22 says the branch "can land before `trap`". There is no feature to
   gate on until `trap` lands.
2. "It needs a small context, pushed by `pp_catch`" cannot be a new
   context type. All sixteen values under `CXTYPEMASK` are taken
   (`cop.h:1229-1252`, `CXt_NULL` to `CXt_DISPATCH_ON`). It also need
   not be new. `pp_entertrycatch` calls `pp_enter` first
   (`pp_ctl.c:9822`), and that `CXt_BLOCK` is still on the stack while
   the catch body runs, until `pp_leavetrycatch`. `pp_catch` can flag
   it. The block context has no field for the op to continue at, so
   that has to be added.
3. For `TRY`, the context does not hold the normal exit either.
   `cx_pushtry` stores the catch op, and `pp_leavetry` takes its
   continuation from `PL_op->op_next` (`pp_ctl.c:9954`). `last TRY`
   from a called sub has neither.
4. `next CATCH` and `redo CATCH` are errors, and an enclosing user loop
   labelled `CATCH` is shadowed. So
   `CATCH: for (...) { try {...} catch ($e) { next CATCH } }` under
   `use xperl` starts to die, on the failure path only.
5. No example in the proposal uses `last TRY`.

**Fix.** Name the gate (the `try` feature in the `xperl` bundle, or a
feature of its own). Reuse and flag the existing block context. For
`next` and `redo`, skip the implied labels and keep searching outward,
which finds the user's loop or reports the usual missing label. Drop
`TRY` until someone has a use for it.

### X7. minor. `add_note` mutates a shared exception, the fault E6 removes

**Section:** 7.3, E6, E7, 3.8.

**Problem.** 3.8 treats one awaiter's rethrow note showing up in
another awaiter's exception as a bug, and E6 fixes it by copying in
`PROPAGATE`. `add_note` is then specified to mutate, with the advice
that "code that holds a shared exception should `derive` first". A
handler cannot tell that its exception is shared: `await` hands every
waiter the stored object (`fable-probe-async.pl`). The common use,
`$e->add_note(...); $e->rethrow`, reproduces 3.8.

**Fix.** Make it return a derived exception, as `context` does:
`$e->with_note("...")->rethrow`. See E7.

### X8. minor. Reserved names in `new` after `cause` was removed for that reason

**Section:** 7.1, 7.4.

**Problem.** 7.4 removed `throw(CODE, cause => $e)` because it "put a
reserved word into the namespace of catalog parameter names". 7.1 keeps
"an optional explicit `location`" in the same flat list as the
parameters of `XPerl::Diagnostic->new`.

**Fix.** Use the shape 5.3 already uses for the same problem:
`new(CODE, params => {...}, location => ...)`, or a separate
`->at($location)`. `find_diagnostic` takes a flat list and
`find_condition` a `params` hash, so settle one convention for the new
methods.

### X9. minor. Implicit handling context changes object lifetime

**Section:** 7.7, E11.

**Problem.** Recording the caught exception on any exception raised in
a catch body keeps the first exception, its stack trace and any thrown
object alive for as long as the second one lives. Perl programs rely
on `DESTROY` timing, for example a thrown object that owns a lock or a
handle. A retry loop that translates errors builds an unbounded chain.
The reference sits in an `sv` parameter, where `append`'s cycle check
does not look.

**Fix.** Keep (a), and specify a cap on chain length, that the note
holds no reference to a thrown payload beyond the exception itself, and
a test for a cycle made through a note parameter.

### X10. minor. The `conditions` pseudocode leaves cases open

**Section:** 5.2.

**Problem.**

- `under_wrapper` is passed to a wrapper's contents. It is not said
  whether a context inside a wrapper passes it on, or whether a wrapper
  inside a context resets it.
- A `context` node is emitted unconditionally. A context instance whose
  severity was lowered to WARNING would be a candidate, where a
  condition of that severity is not.
- "Fatal" is not defined. `INTERNAL_ERROR` has to count, as it does in
  `kind` and `severity` derivation (2.1).
- The default trap is not said to match when the candidate list is
  empty, for example after a handler removed the only root.

**Fix.** State all four. I would test severity on every emitted node
and pass `under_wrapper` down through contexts.

### X11. minor. The hint review list is 31 codes, not 14

**Section:** 5.1, 3.3; design section 2.

**Problem.** 5.1 says "of the 14 `context_hint` codes, two are contexts
... and the other twelve each need a producer check". The design's
sentence is narrower and correct: 14 such codes "are fatal errors in
`Error` classes". In the catalog at this branch 49 entries carry the
tag. Apart from render-only formats, 31 are real diagnostics: the 14,
four `Note::Hint` codes, and 13 warnings such as
`WARNING_IO_EXEC_SYSTEM_INSTEAD_OF_EXEC_SUGGESTION` and
`WARNING_MISC_EXCEPTION_DURING_CLEANUP`. The warnings matter once one
is fatalized: a suggestion emitted as its own warning becomes a
candidate under the wrapper.

**Evidence.** Counted from `diag_conf.pl` on this branch.

**Fix.** Say "14 in `Error` classes" and add the 13 warnings to the
producer review.

### X12. minor. Reachability misses the commonest shadowing

**Section:** 6.5, design Q7.

**Problem.** A thrown object always arrives with its
`ERROR_USER_REFERENCE` carrier, whose class is under `Error`. So
`trap ($d isa XPerl::Diagnostic::Error)` followed by
`trap ($e isa My::Error)` never reaches the second trap for an ordinary
exception. The design says only that "a specific arm for the object's
class belongs before a broad one". The list in 6.5 also gives "`isa X`
before `isa X::Y`" without saying that this holds for registered
classes only.

**Fix.** Add: an `isa` or `does` trap whose target is not a registered
diagnostic class is unreachable after a trap for `Error`,
`Error::User` or the root. Restrict the name-prefix rule to the
registry.

### X13. minor. The status and phase 0 are out of date

**Section:** header, summary item 7, 3.5, 3.7, 3.10, 8.1, E14, phase 0.

**Problem.** `xperl/main` has moved past `9e398b8e72`. D14 is withdrawn
(`b6682bd7a3`), `ERROR_FORK_SUB_RESULT_IO` is on the allow-list
(`72d1af6b01`), and 3.10 items 1, 2 and 6 are fixed (`4e51f0f0c6`).
Item 5 of 3.10 is still open. The document presents all of phase 0 as
future work and 3.7's Fork bug as live.

**Fix.** Mark phase 0 done except 3.10 item 5, and say "withdrawn"
where it says "revert".

### X14. minor. The 8.1 dispatch example does not match

**Section:** 8.1.

**Problem.** `on (My::Error { code => 404 })` is given as something
that "already works". For a `class` with `field $code` it does not
match, and the dispatch then throws "No matching clause", replacing the
caught exception. `on (My::Error { '$code' => 404 })` matches. The
parenthesis mentions the sigil but the code omits it.

**Evidence.** `fable-probe-dispatch.pl`.

**Fix.** Correct the example.

### X15. minor. Kinds need a real role stash, and the MOP has to see them

**Section:** 5.4; design Q3; `planning/mop-plan.md` on `xperl/mop`.

**Problem.** `sv_does_role_sv` returns false unless the target is a
role stash (`universal.c:481-483`), so `XPerl::Kind::Timeout` must be a
real `role` created at bootstrap, from C, before any diagnostic can be
raised. Nothing creates a role from C today. Separately, membership
lives in a generated registry and not in the class's role list. The MOP
plan defines `roles` as "the declared relationship, the one the `does`
operator ... test", read from the stash's aux structure. With both
designs as written, `$d does XPerl::Kind::Timeout` is true and the
mirror for `Error::Async::Timeout` lists no roles. 5.4 also names
`builtin::does`, which does not exist. The builtin is
`builtin::package_does`.

**Fix.** Make bootstrap creation of the role an early test in
`xperl/diag-roles`. State that `builtin::package_does` agrees with
`does` for registered classes, and tell the MOP plan to read the same
registry.

### X16. nit. Smaller points

- **2.2 counts.** From `diag_conf.pl` on this branch I get 382 explicit
  classes, not 383, 107 holding one code, not 104, and 1418 entries
  with a `condition:*` tag of 18 kinds, not 1372 and 17. 73 entries
  carry a `role:*` tag, not 79. 3.1 cites "241 classes" as a number
  from 2.2, where it does not appear. None of this affects the
  argument.
- **7.4 example.** `ERROR_MYAPP_CONFIG_LOAD` has no `::`, so by 6.5 it
  is a core code. A module code is `MyApp::CONFIG_LOAD`.
- **"Condition" has three meanings**: a catalog entry (`conditions =>`
  in `define`), the default `relation`, and the `conditions` view,
  which also holds wrappers, contexts and thrown objects. The text
  calls the members candidates. `candidates` may be the better method
  name.
- **5.3.** Say whether `is`, `isa` and `does` can be combined in one
  call and whether they then apply to the same candidate.
- **6.1.** A target is a bareword only. A helper that takes a class
  name in a variable has to use `find_condition`. Worth one sentence.
- **6.3.** The hidden slot must be cleared when the catch ends, as
  `pp_catch` does for the catch variables with `save_clearsv`, or the
  exception lives until the sub is entered again.
- **E1.** `trap BLOCK` is exactly Test::Trap's call syntax. Since the
  parser must know it is directly inside a catch to report a misplaced
  trap, it could recognise the keyword only there.
- **Section 10 tests.** Add `await` inside a trap block and between two
  traps in an async sub.
- **E19.** Say what `die $diagnostic` does for a `Note` or a warning,
  which cannot be the only root.
- **4.2.** Dart's `rethrow;` statement is a closer precedent for 7.8
  than the ones listed, as a spelling that is only valid in a handler.

## 3. Recommendations on the open decisions

| Item | Recommendation |
| --- | --- |
| E1 | `trap`, feature `trap`. Consider recognising it only inside a catch (X16). |
| E2 | (b), codes only. The casing rule cannot work. |
| E3 | (a). Direct statements only. |
| E4 | Later. `find_condition(params => ...)` is enough to start. |
| E5 | (a). No partial handling until an aggregate producer exists. |
| E6 | (d), copy on rethrow. Verified that `pp_die` throws what `PROPAGATE` returns (`pp_sys.c:646-665`). It needs `derive` first (X2). |
| E7 | Return a new exception. Mutation re-creates 3.8 for shared task failures (X7). |
| E8, E9, E17, E20 | Settled by the design. No objection. E17 needs X4 beside it. |
| E10 | Allow core codes, including `Interrupt::Cancelled`. Refuse `Panic` codes. A scheduler or channel library has to be able to produce a cancellation, and `$task->cancel($reason)` already accepts any exception. A panic asserts something about the interpreter that user code cannot know. Say plainly that this is a convention: a caught protected diagnostic can still be appended or derived. |
| E11 | (a), with the limits in X9. |
| E12 | Not now. |
| E13 | (a). The condition that producers convert first is right. |
| E14 | Done on `xperl/main`. |
| E15 | (d), closed by default. |
| E16 | (c). Costs nothing. |
| E18 | (a), no hooks. `await` on a failed task already re-raises without them. |
| E19 | (b). |
| E21 | (a), implicit rethrow. See below. |
| E22 | (a) for `CATCH` only, with the changes in X6. |

**E21.** I recommend (a).

- Every clause form that selects errors rethrows what it does not
  select: ML and Erlang patterns, Swift and Scala `catch` cases, Java
  and Python typed handlers, Raku's `CATCH`. Under (b) XPerl would be
  the one language where naming the errors you handle swallows the
  ones you did not name.
- (b) protects the user with a warning that depends on a heuristic
  ("no default trap, no `rethrow` and no exit at its end"). A rethrow
  inside an `if`, or in a helper, defeats it in one direction or the
  other.
- (b) gives a catch two outcomes for one fall-through: a protected
  exception continues and an ordinary one is swallowed. That cannot be
  explained in one sentence, and the protected rule was settled on the
  other reading.
- The cost of (a) is real: the first trap changes the rest of the
  catch. It can be taught as one rule, "a trap is `if (match) { ...;
  last CATCH }`, and a catch with a conditional trap ends with
  `rethrow`", and `last CATCH` or a default trap is the visible way to
  opt out.

If (b) is chosen anyway, the warning should be an error for a catch
whose traps are all conditional and whose last statement is a trap,
since that form has no reading in which swallowing is intended.

## 4. Verification

### Verified against the probe build or the source

- The method sets in 2.1 (the table omits `DESTROY` and the catalog's
  private methods).
- Table 2.3 rows for `die` with text and with an object, `BEGIN`
  failures with text and with an object (two roots, object flattened),
  `require` of a missing module (three roots, two of them
  `Error::Load::Context`, all FATAL), `die $exception` (same object, an
  appended `ERROR_PROPAGATION_RETHROW_CONTEXT`, `__DIE__` runs again),
  `die $e` from a one-variable catch (new exception), `die $diagnostic`
  (wrapped as a reference) and `die` in a catch body (first failure
  lost).
- A run-time `die $obj` in a required file is also flattened into
  `ERROR_LOAD_REQUIRE_COMPILATION_FAILED`, so 5.5 item 1 covers more
  than compile failures.
- `does` is false on a diagnostic, and a role on `@ISA` gives
  `isa=1 does=0 DOES=0`.
- `XPerl::Exception` overloads `""` and `bool`, and two different
  exceptions compare equal with `==`.
- `await` gives every waiter the same object, and one waiter's
  `die $e` adds a root the other sees.
- A cancelled task's body sees no exception. Its waiter gets
  `ERROR_ASYNC_TASK_CANCELLED` in `Error::Async::Cancelled`, which is
  `isa Error`.
- A group passes its primary failure to a terminated sibling, same
  object.
- `L: try {...} catch ($e) { last L }` dies with `Label not found`, and
  the labelled bare block works. A `try`/`catch` yields a value as the
  last statement of a `do` block and of a sub.
- `S_dopoptolabel` and `S_dopoptoloop` skip `CxTRY`, `pp_catch` pushes
  no context, and `loop_transparent` exists on `CXt_DISPATCH`
  (`pp_ctl.c:4310-4360, 4501-4535, 9848-9862`).
- `pp_die` calls `PROPAGATE` for a thrown exception passed to `die` and
  throws its return value.
- `sv_does_role_sv` requires class or role stashes on both sides.
- `Task::Group::shutdown` tests the timeout code with `has_diagnostic`
  (`Group.pm:178`; 8.3 calls it `_shutdown`), and `TLS.pm:468`
  compares a stored error by address.
- 1753 catalog entries, `ERROR_ASYNC_TASK_TIMEOUT` has a `seconds`
  parameter, `ERROR_NUMERIC_DOMAIN_DIVISION_BY_ZERO` and
  `ERROR_SYNTAX_DISPATCH_ON_OUTSIDE_DISPATCH` exist. Module catalog
  classes sit under `namespace::Diagnostic::` and module parameters
  reject references.
- The design's tree figures against `tree-summary.txt`: 541 classes, a
  maximum depth of six, 104 empty and 137 single-code classes of 542.

### Refuted or corrected

- The 8.1 dispatch example (X14), the count of hint codes in 5.1 (X11),
  `builtin::does` (X15), the status of phase 0 (X13), and the small
  count differences in X16.

### Not verified

- Nothing proposed is built, so no claim about `trap`, the snapshot or
  the protected rule was run.
- The prior-art tables were read against memory only. I fetched no
  source. From memory the three (u) cells in 4.2 are right, and I found
  no error in the Python, Go, C#, Raku or Syntax::Keyword::Try rows.
  The quotations were not checked word for word.
- The delivery path in 2.4 (`__EXCEPT__` once, legacy hooks per group)
  and the claim that `await` runs no hook were not traced.
- `mapping.txt`, `mapping-codes.tsv` and the design's F2 examples in
  `locale.c` and `regexec.c` were not re-read.
- The diagrams were not compared with the text beyond what section 12
  already lists as out of date.

### Probe scripts

Beside this file, run as `./perl -Ilib FILE` from the probe build:

- `fable-probe-model.pl`: sections 2 and 3.
- `fable-probe-async.pl`: 3.8 and 8.3.
- `fable-probe-dispatch.pl`: 8.1.

## 5. Errata

Added in the cross-review. Astra's review and probes showed the
following in this review to be wrong or incomplete. The text above is
left as written. `fable-response.md` has the detail.

1. **X16, the 2.2 counts.** I counted over all 1753 entries, including
   the 70 render-only formats, and the proposal counts ordinary
   entries. On the proposal's denominator its "1372 entries with a
   `condition:*` tag" and "104 classes with one code" are correct, and
   my 1418 and 107 are not corrections. Still wrong in the proposal:
   there are 18 distinct `condition:*` tags, not 17, and the `role:*`
   count is 53 ordinary entries, or 73 with formats, not 79. The
   explicit class count is 364 for ordinary entries and 382 with
   formats, against the proposal's 383. Astra's fix, to label the
   denominators, is the right one.
2. **X11, the hint list.** The count is 30 diagnostics, not 31: the 14
   in `Error` classes, four `Note::Hint` codes and 12 warnings, not 13.
   The other 19 of the 49 tagged entries are formats. The finding
   stands.
3. **E18, the reason given.** I wrote that "`await` on a failed task
   already re-raises without them". That is true only when the stored
   exception has already been delivered. The first `await` of a task
   that was cancelled, or rejected with an exception nobody had thrown,
   runs `$SIG{__DIE__}` once (`fable-probe-await-hooks.pl`, and Astra's
   X5). Section 4 listed the claim as not traced, and the table should
   not have relied on it. The recommendation, (a), does not change.
4. **X4, the one-line remedy.** `$e->rethrow if $e->protected` works
   only when `$e` is the exception. In a one-variable catch of a thrown
   object `$e` is that object, and `${^ERROR_OBJ}` is already cleared
   (Astra's X1). The remedy has to be written with the two-variable
   catch, or as a function that takes the catch value.
5. **Section 1, "no blockers".** I missed two defects that Astra
   rates as blockers and that I agree are the most serious found: the
   7.8 rethrow recipe cannot work in a one-variable catch (Astra's
   X1), and the proposal's wording of F1 turns a panic primary into a
   cancellation for its siblings (Astra's X2). My X2 saw only the
   ordering half of the second.
6. **Section 4, prior art.** I reported no error in the Java and C#
   rows. The rows are accurate, but 3.9's sentence that Java and C#
   "keep the first failure somewhere" is not: neither does so unless
   the author passes it as the cause (Astra's X13).
7. **E10 and E22, recommendations withdrawn.** I now agree with Astra:
   `new` and `throw` refuse both protected families, since
   `$task->cancel` already produces a cancellation, and implied labels
   wait (option (c)), since a default trap covers the need under
   E21 (a) and an implied `TRY` would silently change a loop labelled
   `TRY`.
