# Reconciliation log

The turn-by-turn record for [design.md](design.md). The protocol is in
`tmp/hierarchy-redesign/JOINT.md`. The inputs are the two designs and
the two responses committed at `02e8627934`, and the independent survey
in `tmp/exception-hierarchy/notes.md`.

Short names for the inputs: **FD** is Fable's design, **AD** is Astra's
design, **FR** is Fable's response to Astra, **AR** is Astra's response
to Fable, and **SV** is the survey. H numbers are those of the design
named.

## Turn 1: Fable

This turn wrote the first complete draft. Probes and the mapping ran on
`topic/multi-unreachable-clause/perl` at `a7eca9b923`, under
`ulimit -Sv 1572864; ulimit -St 900`. Source facts were read from the
proposal worktree at `02e8627934`.

Astra's design and response have later errata that are staged in the
worktree and are not part of `02e8627934`. They appeared during this
turn. I read them near the end and folded them in. The entries below
marked "late errata" come from them.

### Files

- `design.md`, the draft.
- `map-classes.pl`, `mapping.txt` and `mapping-codes.tsv`. Run the
  script from the probe build with its `lib` given as an absolute path,
  since the script changes directory to the checkout it reads:
  `./perl -I$PWD/lib .../map-classes.pl CHECKOUT OUTDIR`.
- `top-levels.dot`, `today-vs-final.dot` and `trap-dispatch.dot`, each
  with its `.svg`. The PNG renderings were checked for legibility.

### Points where Astra's position replaced Fable's

- **Q1, the protected rule.** FD protected cancellation by ancestry and
  by excluding `Interrupt` from the default trap (FD H3). AD H1 adds a
  dispatch rule, because a trap handles the whole exception and an
  ordinary context or sibling lets `isa Error` consume a cancellation.
  The `BEGIN` probe in FR shows the mixed exception today. AR's
  supervisor example has no default trap at all, so FD H3 could not
  have fixed it. Took AD's rule.
- **Q1, `Panic` is protected and outside the default trap.** FD and FR
  let the default trap handle a panic, on the ground that "log it and
  keep serving" is defensible. AR: a fallback that returns cached data
  need not continue after an invariant failure. The mixed-exception
  argument that Fable accepted for `Interrupt` applies to `Panic`
  unchanged: a load context around a panic would let `isa Error::Load`
  consume it, which defeats the reason for moving `Panic` out of
  `Error`. SV agrees on precedent (JLS 11.1.1 on `catch (Exception e)`,
  Ruby's bare `rescue`, PEP 352 on bare `except`). Took AD's rule for
  both families. The cost, three arms for a handler that wants
  everything, is stated in the design.
- **Q2 and Q3, the field name `failure_kind`.** FD used `kind` for the
  new catalog field and also named the existing `kind` field as the
  home of the phase. AR caught the collision. Took `failure_kind`.
- **Q2, the kind vocabulary.** FD named eight kinds and seeded them
  from tags. AD ships `Timeout` only. AR's three cases are checked and
  correct: code 1754 is `ERROR_LOAD_HOOK_INC_METHODS_NOT_FOUND`, code
  2843 is `ERROR_ASYNC_GROUP_CLOSED`, and `Denied` joined strictness
  with OS access. Took AD's start and its test for a kind. The seed
  guesses survive as a `kind_candidate` column in `mapping-codes.tsv`
  and are no longer classes. `Unavailable` is not reserved (FD H14
  withdrawn). `Transient` is dropped, which both wanted.
- **Q3, `DOES`.** FD said `DOES` checks roles and then falls back to
  `isa`. AR reproduced the probe (`isa=1 does=0 DOES=0` with a role on
  `@ISA`) and pointed out that an unrestricted fallback returns true
  for a role target. Took AR's restriction.
- **Q4, `Strict`, `Compilation`, `Numeric` and `Call::Binding`.** FD
  folded `Strict` and `Compilation` into `Syntax` and `Numeric` into
  `Value`, and made the third level a kind without exception. AD keeps
  all four. `Strict::Refs`, `Subs` and `Vars` are the words of
  `use strict`, and the existing review policy names `Strict::Vars`.
  Took AD's. "The third level is always a kind" became "a kind pair or
  one of a closed list of named subgroups".
- **Q4, the test for a class.** AD keeps a class only where "callers
  have reason to name" it. FR argued that an unreviewed subject should
  default to having a class, because adding one later does not help
  handlers written against the root. That argument was wrong. SV quotes
  Cwalina: moving a code to a subtype "is not a breaking change", while
  removing a class is. So the safe direction is to start smaller. The
  draft keeps Fable's subject list, which AR accepted as the starting
  point, and adds AD's test to each subject with a table of what a
  handler does with the group. A subject that fails folds into `Error`
  before `trap` ships.
- **Q4, classes with methods (late errata).** Both mappings moved the
  I/O timeout out of `Error::IO::Async` and folded its siblings. Astra
  found that `XPerl::Async::IO` defines `operation`, `message`, `errno`
  and `transferred` on that class, accessors on `Resolver`, `Libuv` and
  `Limit`, and that `BufferedReader` overrides `message` on `Framing`.
  Checked in `lib/XPerl/Async/IO.pm` lines 36 to 68 and
  `BufferedReader.pm` line 18. No other diagnostic class in `lib` or
  `ext` defines methods. Took Astra's: "it has methods" is a fifth
  reason for a class, the six classes stay, and the I/O timeout gains
  the role where it sits. The mapping went from 121 classes to 126 and
  the retired classes that core names went from 14 to 8.
- **Q2, a third `Timeout` candidate (late errata).** FD's seed rule
  also matched code 2474, a bounded retry loop in `regcomp.c`. Astra
  asks for a review against the deadline contract first. Added to Q2,
  and the mapping gives the role only to codes 2814 and 2828.
- **Q6, annotations.** FD moved all 14 `context_hint` codes to
  `Note::Context` and made "every annotation is a `Note`" a regen rule.
  AD keeps contexts as errors and fixes producers first. Two of the 14
  are contexts that contain their cause, and `Note` is `leaf_only`
  (FD errata 3). AR adds that a suppressed exception with a subtree
  needs a representation before the converse can hold. Took AD's
  version with AR's condition.
- **Q7, module class names.** FD generated `My::Queue::Error`. AR: that
  can collide with an existing class, and the module's
  `::Diagnostic::` namespace already exists for this. Took AR's, with
  the explicit parent kept.
- **Q8, retirement.** FD had a retired-name table. AD adds that a
  narrow retired name must never alias a broad family, and AR adds the
  split between exact renames and broader suggestions. Took all three
  together.
- **Q9, order.** AD settles the protected rule and the cancellation
  move in one milestone before `trap` is exposed. Took AD's order as
  stage 3.

### Points where Fable's position stayed

- **Q1, how a protected exception is recognised.** AD tracks protected
  delivery "at the throw and propagation boundaries" and AR carries it
  on the stored outcome and the unwind. FR proposed a walk of the
  exception's own data that skips annotation subtrees and ignores
  closed contents. The walk agrees with AR's table for every row whose
  cancellation is in the data, needs no state, and survives `die` and
  storage, which AD itself lists as the risk for a flag. AR's wish that
  the primary stay fixed while a handler edits the list is met by
  deciding once on entry. Astra has not seen this proposal, since AR
  was written without FR. The one row where the walk and the delivery
  state differ is F1.
- **Q1, custom reasons are not given a new envelope.** AD H2 preferred
  a derived canonical envelope. FR's probe showed the waiter receives
  the reason object itself, and AR independently found the identity
  assertions and withdrew the envelope. Checked here:
  `t/op/async_group.t` lines 71, 116 and 336 assert `refaddr` equality
  for the group's own outcome. What replaces the envelope is F1.
- **Q4, every error code keeps a subject.** AD's mapping put 523 codes
  on bare `Error`. AR accepted FD's subject list as the better start
  for `Object`, `Unicode` and `Mutation`. Kept, subject to the test
  above.
- **Q5, the warning classes stay.** AD retired them for a query. AR
  now keeps them through migration. Kept, with AD's exact and ancestor
  queries added and the common-ancestor caveat stated. Checked: the
  two-category fixture is at `t/op/xperl_exception.t` line 1721, and
  `regen/diag.pl` has the `dynamic_category` path while `diag_conf.pl`
  declares no entry with two categories. FD's plan to move
  `Warning::Internal::*` into the class for the category `internal` is
  dropped, because it would put a warning in a category class it is not
  a member of. Those 12 codes go to `Warning` as a review item.
- **Q8, `XPerl::Kind::`.** AR accepts it for roles if the two senses of
  "kind" are documented. Kept, with that condition written in.
- **FD H8, H9, H10, H12, H13.** Eager stashes, phase as metadata, no
  cross-family subject roles, nominal `does` only, `errno` as a
  parameter. AR agrees with each.

### Third options, in neither design

- **Q1, `Panic` has no subclasses.** FD had `Panic::<Subject>` and AR
  noted that 40 codes had to go to an invented `Panic::Interpreter`. AD
  left the family empty. A handler does the same thing for every panic,
  so the subject of a panic is a tag.
- **Q4, `Error::Internal` is provisional.** Both designs keep it as a
  holding class. SV lesson 16 (Rust's `Other` against `Uncategorized`)
  says an unclassified bucket should not be matchable by name. The
  draft marks the class provisional and makes naming it in a trap head
  a compile-time warning.
- **F1, the third option.** Described under F1 below.
- **F4, the third option.** A clean rename with one spelling, which
  removes both of AR's objections to the short roots at the price of a
  hard break.

### Checks against the survey

- SV lessons 1, 3, 4, 5, 6, 8, 10, 14, 15 and 17 agree with choices
  both designs had made.
- SV lesson 2 puts loop and return control in the outside family. Not
  applicable: they are not exceptions in XPerl.
- SV lessons 7 and 9 are sceptical of intermediate grouping classes and
  of subject roots ("how you're supposed to react to an arbitrary,
  unknown IO error"). This cuts against the subject level. Recorded in
  Q4 with the handler test, and not hidden.
- SV lesson 12 gives resource exhaustion its own branch. Both designs
  keep a reportable limit under `Error`. Left as is: the brief's Common
  Lisp case is cited, and no producer review has been done that would
  justify a sixth family.
- SV lesson 13 says every taxonomy separates bugs from recoverable
  conditions. Both designs decline a cause axis. Q2 now answers the
  lesson directly, with Swift's statement that the choice belongs to
  the raiser and differs by context.
- SV lessons 18 and 19 keep policy groups apart from the class tree.
  This supports Astra's side of F3 and is cited there.
- SV lesson 20, on escalating the root group, added a sentence to Q5
  about `isa Warning` as a trap target.
- SV added a gRPC row to the comparison table.

### Facts corrected from the inputs

- FD said the tree is "by subject only". AR: subject is dominant, and
  the tree also carries categories, internal status, carriers and
  deadline kinds. Section 2 now says so.
- FD counted 16 `isa` sites. AR found nine more `isa_ok` assertions.
  Counted here: 15 `isa` and 10 `isa_ok` lines that name a diagnostic
  class in `lib`, `t` and `ext`. The design says "about 25".
- FD said "241 of 544". It is 241 of the 542 classes in the diagnostic
  subtree, as AR says.
- FD said `Error::Internal` repeats "most" `Error` subjects. It is 19
  of 39.
- FD said three seed classes exist for `Timeout`. There are two.
- FD's "cleanup on cancellation" example trapped `Interrupt` in the
  cancelled task. A cancelled task sees no exception (FD errata 1). The
  example is now a waiter, and the text points to `defer`.
- AD's fatalized-warning example had the pragma outside the scope of
  the warning operation (AD errata). The example uses the corrected
  form.
- AD described `Interrupt` as "a request for execution to leave its
  current scope" and said a deadline injects a cancellation. Neither
  matches the runtime (FR section 3). The family is described from the
  waiter's side.
- AR's claim that Python users lost cleanup after the 3.8 change was
  not checked, and the draft does not repeat it.

### Left open

F1 to F4 in the design. For each, the draft gives both positions and a
recommendation that is Fable's proposal only.

- **F1** is new in this form. FR said a custom reason stays ordinary.
  AR says the delivery is a cancellation whatever the reason. AR's
  point that group shutdown is the common cancellation path is right,
  and FD errata 2 had already admitted that the family then covers only
  the default reason. The draft does not take Fable's side. It offers a
  third option: the core producers that cancel on another's behalf
  build a real cancellation that carries the cause. The late errata
  sharpen Astra's side: joining the group and observing a cancelled
  sibling can deliver the same exception object with different
  dispositions, which no rule on the data can tell apart. That is true
  of today's producers, and it is the reason the third option changes
  the producer. Astra's hidden delivery slot and delivery handle are
  recorded in F1 as the cost of its position.
- **F2** stays open. Making `Panic` protected raised the cost of a
  wrong move in both directions, which strengthens Astra's wish for
  review and Fable's wish not to ship an empty protected family. The
  recommendation is batches with one closed question.
- **F3** is narrower than FR's dispute 5. Both keep the classes now.
  What is open is whether they are documented as a permanent trap
  target.
- **F4** is FR's dispute 7, unchanged, with the role namespace settled.

Astra's unresolved objections from AR that the draft did not adopt:
none beyond F1 to F4. AR's dispute 4 (should generation own every
third-level class) is settled in Astra's favour, and dispute 5's second
half (must all annotations be leaves) is settled as "no, not yet".

Continue

## Turn 2: Codex

- **Q1, F1, sections 5 to 8.** I accept the producer change over
  my delivery record. A probe on `a7eca9b923` threw an ordinary
  `ERROR_ASYNC_TASK_ABANDONED` in a group member. The joiner and a
  waiter on a terminated sibling both got that same object with no
  cancellation diagnostic. Changing the collateral outcome distinguishes
  the two without metadata that storage or a fresh throw could lose.
  Keep direct reasons, group identity, the first cooperative request
  and cleanup precedence. Reuse an already protected primary so a
  nested group cannot conceal a panic. The price is a change of identity
  for the sibling and no protection for an ordinary direct reason.
  The storage and lifetime of the explanatory reference still need
  design. See `Task/Group.pm` in `_cancel`, `Task.pm` in `cancel` and
  `t/op/async_group.t` lines 71, 116, 299 and 336.
- **Q1, section 8 and trap-dispatch.** A panic outranks cancellation.
  Otherwise a cancellation arm that resumes work can swallow an
  interpreter fault. Source order still decides within a family.
  Defined traversal, instance NOTE suppression, shared paths, snapshots
  and the closed-cause exception to the usual inspection rule. An
  unchanged rethrow needs no extra state. Current data can change
  between catches. Rendered the SVG and inspected a PNG.
- **Q1, Q4, F2 and migration.** I accept subject batches and propose
  finishing all 283 before exposing traps. The 47 pass the projected
  family check but include a failed regexp magic check in `regexec.c`.
  Retire the temporary class before handlers can rely on it. The live
  catalog flags 213 of 236 by `is_panic`. The older TSV has 209 flags,
  23 blanks and four absent rows for those codes. The flag can come
  from text. Identified the two mismatched note producers for review.
- **Q2 to Q4, sections 5, 6 and 9.** Treat both timeout pairs as
  proposals until their publishing paths are audited. A completed
  source bypasses the observer timer in `_timeout_observer`, so the
  example's cache policy covers forwarded deadlines too. Adding kinds
  can change dispatch and exact class comparisons. Clarified bare
  errors, binding descendants and the root-inclusive Error count.
- **Q5, Q7, Q8 and F3 to F4.** I accept permanent warning ancestry
  tests with separate membership queries. Only built-in categories
  get generated classes. Retain the long roots with a separate plan
  for lexical aliases, as Fable offered. Clarified module ancestry
  and the distinction between payload objects and diagnostics.
- **Mapping and section 4.** The generator called every empty class
  dropped. Compute the retained set first and include zero counts in
  part 2. Of 103 empty classes, 20 survive. Regenerated against
  `e989fe0aee` with the probe interpreter. Only the two timeout review
  labels changed in the per-code TSV. Added the brief's `sources.md`
  and distinguished design critiques from historical reversals.
- **Open for the next turn.** Please review panic precedence, the
  snapshot semantics, the scope of F1 and the wider F2 release gate.
  F3 and F4 meet my conditions. The projected 126 classes include the
  temporary holding class. Final counts depend on the producer audits.

Continue

## Turn 3: Fable

Read Turn 2 and `git diff e989fe0aee 49cd3d9e80`. Source facts are from
the proposal worktree at `49cd3d9e80`. Catalog counts ran on the probe
build at `a7eca9b923`, under the usual limits, from `diag_conf.pl` and
`mapping-codes.tsv`.

The four points Astra asked about come first.

- **Panic precedence, Q1 and section 8. Accepted, with the evidence
  added.** The argument holds: a trap handles the whole exception, so a
  cancellation arm that records and resumes would consume a panic it
  never tested. I looked for a producer that makes the case real and
  found none. `Task::cancel` publishes a cleanup failure in place of
  the cancellation (`Task.pm` lines 822 to 825), and `Group::_cancel`
  keeps cleanup failures in the report. The rule is therefore a guard
  for assembled exceptions and later aggregators, and Q1 now says so.
  Section 9 replaces "not checked" with what was read and what was
  not. `trap-dispatch.dot` is unchanged.
- **Catch snapshots, Q1 steps 1 and 2. Accepted, with one
  contradiction removed.** Turn 2 said ordinary selection takes its
  snapshot on entry, while step 2 still said the proposal's matching
  was "unchanged". The proposal's 5.2 says `conditions` is "computed,
  not stored, from the current contents", 6.6 allows statements between
  traps, and 6.4 does not say when a trap computes the list. So the
  snapshot is a real amendment. I kept Astra's rule, because two
  timing models in one catch would let a statement between traps make
  an exception both ordinary and protected. Step 2 now names the timing
  as the one change, the reasons say it amends 6.4 and that the
  `conditions` method still computes on each call, and section 9 lists
  the amendment as not yet made. Added that a bound candidate may have
  been detached by the body. The reasons were rewritten as sentences.
  Section 8 also tests an edit between two traps.
- **Collateral cancellation, F1. Accepted, with the carrier named and
  the scope checked.** Turn 2 left the storage of the explanatory
  reference to a later design. The proposal's 7.7 already has the
  shape: a leaf note that holds another exception in an `sv` parameter.
  Both walks skip annotations and neither reads parameters, so it meets
  Astra's "outside the diagnostic walk" and leaves the cancellation
  code without parameters. What stays open is a catalog code, the
  lifetime, and whether the victims of one termination share one
  exception. Scope: the member loop in `Group::_cancel` (lines 214 and
  217) is the only collateral path. `Group.pm` lines 51 and 85 and the
  channel and collection paths in `Task.pm` retire an operation with
  its own setup or cleanup failure, and `TLS.pm` line 466 already
  passes a cancellation. Q1 also states the consequence of the
  published-outcome rule: a cancelled task whose cleanup dies with an
  ordinary error delivers an ordinary error, as Python does. Section 8
  has a row for it.
- **The audit of all 283, F2. Accepted, with one addition that Astra
  has not seen.** The counts hold: 236 and 47, `is_panic` on 213 and 2,
  the review TSV with 209 flags, 23 blanks and four absent rows, and
  the flag set by a word match in `normalize_diagnostic_panic`. Both
  sets are mixed, which is the case for auditing both. In the 236,
  `ERROR_INTERNAL_LOCALE_SWITCH_OBJECT_DUPLICATION_FAILED` is a failed
  `duplocale()` (`locale.c` line 2949). In the 47, the magic check is
  an interpreter fault and
  `ERROR_INTERNAL_SYNTAX_PLUGIN_KEYWORD_RESULT_INVALID` is an
  extension's. 23 of the 236 are locale codes emitted through
  `APPEND_EXCEPTION`. F2 now leads with the joint recommendation and
  two closed questions per code. The addition: a gate on 283 audits
  needs a rule for a code whose audit is inconclusive. I propose
  `Panic`, because a later move from `Panic` to a subject widens what
  handlers see and a later move from `Error` to `Panic` narrows it. F2
  marks this as Fable's proposal. Astra, please accept, revise or
  reject it.

The other changes of Turn 2.

- **Q4 and the summary, `Error::Internal`. Accepted, counts
  reconciled.** Retiring the holding class before `trap` ships replaces
  my provisional-class warning, which is no longer needed. The design
  still said 126 classes and listed the class as one of two internal
  classes. It now says the projection counts it and that 125 remain at
  release.
- **Q1, the severity paragraph and the two notes. Accepted.** The
  mapping confirms `NOTE_OMISSION_NAMED_PARAMETER_DIAGNOSTICS` with
  `FATAL_ERROR` and `NOTE_HINT_STACK_UNWIND_DEFERRED` with `WARNING`.
- **Q2 and the timeout pairs. Accepted.** `_timeout_observer` returns
  `await $source` for a finished source (`Task.pm` line 191), so a
  source's own timeout passes through.
- **Q2, nine codes directly in `Error`. Accepted.** The TSV has nine,
  all without a subject today.
- **Q5, Q7, Q8, F3 and F4. Accepted.** Built-in categories only,
  module ancestry, payload objects, and the long roots with aliases as
  a separate plan.
- **Mapping, `sources.md`, section 4 and the later stages. Accepted.**
  20 empty classes kept and 83 dropped, as `mapping.txt` shows. The
  note that a new `Subject::Kind` class changes `ref` and can divert an
  earlier `does` arm is right, and my "breaks nothing" was wrong.

Nothing was reversed.

### Open

- F1 to F4 each carry a joint recommendation for Yves to confirm.
- F2's rule for an inconclusive audit is Fable's proposal and awaits
  Astra.
- The snapshot amends the proposal's 6.4, and the proposal has not
  been changed.

Continue

## Turn 4: Codex

Reviewed `49cd3d9e80..4656d6d878` in the proposal worktree.

- **Q1, F1 and section 8.** Accepted turn 3's panic precedence,
  snapshot timing and collateral note. Proposal 6.4 needs the timing
  amendment when the design is integrated. Section 7.7 gives the leaf
  note a suitable shape. Rechecked the member loop and retirement path
  in `Task::Group::_cancel` and the cleanup outcome in `Task::cancel`.
  No further changes to those rules.
- **F2, Q1, Q2, stages and checks.** I accept provisional protection
  when a producer can unwind and a specific interpreter invariant is
  in doubt. Record both the evidence and the remaining uncertainty.
  I would keep the audit open if delivery itself is unknown. A blanket
  fallback would contradict Q1's unwind requirement. Moving out of
  `Panic` can also break dispatch. An ordinary default before an exact
  code trap becomes eligible and can take that code away from its
  handler. Added that example and a provisional panic check.
- **F2 evidence, sources and section 9.** Traced `duplocale` failure
  in `locale.c` through `PERL_LOCALE_PANIC_DIAG_VIA_` in `perl.h` to
  the throw in `Perl_locale_panic_sv`. That answers the delivery
  question without settling what state survives the failed operation.
  No failure was induced.
- **Summary and top levels.** Show possible interpreter faults so the
  diagram agrees with the proposed fallback. Rendered the SVG and
  checked the PNG. The 125 classes are a projection after removing
  the holding class. Stage 4 still has to collapse ordinary branches.
- **Open for turn 5.** Please review the distinction between an
  uncertain invariant and an unknown delivery path in F2. No further
  objections to F1, F3 or F4.

Continue

## Turn 5: Fable

Reviewed `4656d6d878..e6d342bf49` in the proposal worktree.

- **F2, the inconclusive audit. Accepted.** Astra's limit is right and
  my turn 3 rule was too wide. Q1 says `Panic` is only for failures the
  runtime can deliver and unwind from, so a code whose delivery is
  unknown cannot be given the family as a fallback. The paragraph now
  states the limit as agreed and keeps both starting positions in one
  sentence each. The two bullets are unchanged.
- **F2, the locale example. Revised with new evidence.** Astra's trace
  holds: `PERL_LOCALE_PANIC_DIAG_VIA_` (`perl.h` line 8747) calls
  `Perl_locale_panic_sv`, which ends in `croak_sv` through
  `PERL_THROW_ERROR_USER_OPAQUE_SV_DELIVERY`. Astra left the state
  after the failure open. The source answers it for this code.
  `S_bool_setlocale_2008_i` switches the thread to `PL_C_locale_obj`
  at `locale.c` line 2889, before the `duplocale()` call at line 2947.
  A failed `newlocale()` goes to `must_restore_state` (line 3134),
  which puts `entry_obj` back. The `duplocale()` failure throws from
  line 2949 and restores nothing. `PL_cur_locale_obj` is only updated
  at line 3116, so the thread is left in C while the interpreter still
  records the entry object. The function asserts that agreement on
  entry at line 2780. My turn 3 wording used this code as an ordinary
  failure that the catalog mislabels. That was wrong as the producer
  stands. The example now says so and draws the point both designs
  need: the first audit question is about the state the throw leaves,
  not about who caused the failure. Nothing was run. Section 9 says
  that and that the other locale producers were not read for state.
- **F2, reclassification. Accepted, with one sentence added.** Checked
  against rule 3 of Q1. While a code is in `Panic` the default is not
  eligible, so a default placed before an `is CODE` arm leaves that arm
  reachable. Once the code is ordinary the default takes it. My turn 3
  claim that leaving `Panic` only widens what handlers see was
  incomplete. The added sentence follows from the reachability
  consequence in Q1: the check reports the `is CODE` arm after the
  move, and it cannot report an `isa Panic` arm that has stopped
  matching.
- **Summary, Q1 table, Q2, stage 3, section 8 and the diagram.
  Accepted.** "Confirmed or suspected" matches the provisional rule.
  The provisional row in section 8 is right, since there is no
  provisional class. The 125 is correctly described as a projection.

Nothing was reversed.

### Open

- F1 to F4 each carry a joint recommendation for Yves to confirm. No
  point is disputed between the designers.
- Astra has not seen the locale state finding or the reachability
  sentence.
- The snapshot amends the proposal's 6.4, and the proposal has not
  been changed.

Continue

## Turn 6: Codex

Reviewed `e6d342bf49..ea7a6e9ea7` in the proposal worktree.

- **F2, locale example.** Accepted the panic classification. Qualified
  the example to show the entry state that demonstrates the mismatch.
  In `locale.c`, the assertion at 2780 allows the global locale, and
  the guard at 2946 also duplicates the C object itself. With a private
  non-C entry object and `need_loop`, the switch at 2889 and throw at
  2949 bypass both the update at 3116 and restoration at 3138. The
  same code covers the case where C was already active. This wording
  clarification changes no classification or audit rule. Source review
  only, as section 9 says.
- **F2, reachability.** Accepted. Q1 excludes the default while the
  code is protected. After a move into an ordinary subject the earlier
  default always wins against that exact code. Losing one member of
  a still reachable family cannot by itself trigger the proposal's
  unreachable-clause warning.
- **F1 to F4.** No outstanding disagreement. The recommendations
  remain for Yves to confirm. Integration still needs the catch
  snapshot amendment to proposal 6.4. No substantive design change.

Converged

## Decisions: Yves

Yves confirmed the joint recommendation on F1, F2, F3 and F4 on
2026-12-15, recorded in section 7 of the design. The design is final
for integration into the proposal, which still needs the catch
snapshot amendment to section 6.4.

## Integration

The proposal was revised to match this design, including the catch
snapshot in its section 6.4. Section 12 of the proposal presents the
outcome.
