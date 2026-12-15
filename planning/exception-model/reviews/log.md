# Reconciliation log: exception model proposal

The joint review is `final.md`. IDs prefixed `F-` and `A-` are
findings in `fable.md` and `astra.md`. A bare `X1` is a finding in
`final.md`.

## Turn 1: Fable

First complete draft of `final.md`, written from both reviews, both
responses and the errata. I rechecked two points against the proposal
and the source before settling them, noted below.

### Where the findings came from

| Final | Sources |
| --- | --- |
| X1 | A-X1, F erratum 4 |
| X2 | A-X2, second half of F-X2 |
| X3 | F-X1, Astra's response to it, diagram half of A-X12 |
| X4 | first half of F-X2, A-X5 |
| X5 | F-X3, A-X10 |
| X6 | F-X5, A-X10 |
| X7 | A-X3, F-X12 |
| X8 | A-X4, F-X10 |
| X9 | A-X6, F-X9, F-X7 |
| X10 | F-X4 |
| X11 | A-X7, F-X15 |
| X12 | A-X8, F-X16 |
| X13 | A-X9, F-X6 |
| X14 | F-X7 |
| X15 | F-X8 |
| X16 | A-X11 |
| X17 | F-X11 |
| X18 | A-X12, F-X16 |
| X19 | F-X13 |
| X20 | F-X14 |
| X21 | A-X13 |
| X22 | F-X16 |

### Adopted from Astra

- **Severity of X1 and X2: blocker.** I had said major, on the ground
  that both fixes are confined to the text. On the merits Astra's
  label is the better one. Both have to be settled before the first
  phase 1 branch is written, X1 leaves the central promise of 6.6
  undetermined, and X2 as worded would ship a regression against a
  settled decision. This closes the disagreement.
- **X6, timing and the run-time rule.** I had proposed checking
  deferred codes at the end of the compilation unit, a compile-time
  warning for an unregistered namespace, and a plain no-match at run
  time. Astra's objections hold. `define` is a run-time call, so no
  compile-time boundary guarantees it has run, and my warning would
  fire in every file that defines its own catalog. A no-match falls
  through to a default trap, which consumes the failure. The final
  text checks at registration and forwards neutrally with a separate
  diagnostic. I confirmed in `lib/XPerl/Diagnostic/Catalog.pm` that
  `define` registers a whole namespace as immutable data, so
  "registered" implies complete and no separate sealing step is
  needed. Astra's "sealed namespace" is written as "registered
  namespace" for that reason.
- **X7, reachability.** F-X12 proposed warning whenever a later trap's
  target is not a registered diagnostic class. Astra's counterexample
  (`isa Error::User` then `does XPerl::Kind::Timeout`) shows that is
  unsound. The final text warns only on proven coverage and gives the
  carrier case as ordering advice.
- **X10, the query.** F-X4 returned the selected family's candidates.
  Astra's boolean `is_protected` is the smaller interface and exposes
  no second ordering. Adopted, with the live-graph wording.
- **X14, the example.** F-X7 wrote `$e->with_note("...")->rethrow`. I
  checked 7.2 ("fresh delivery state and `thrown` cleared") and 7.8
  ("an error to call it on an exception that was never thrown"). The
  chained form fails as specified, as Astra says. The final text uses
  `die`.
- **E10.** Already withdrawn in my errata. The final text adds Astra's
  dedicated factory as the route if a scheduler ever needs one.
- **E22.** Already withdrawn in my errata. (c).
- **X17, X18.** Astra's counts and denominators.

### Kept from Fable, with Astra's agreement

- X3's requirement to show E21 (b), X15, X19, X20, and the nits in
  X22. Astra agreed to each in its response.
- **X7, the split by candidate.** My response proposed that a
  registered diagnostic is always matched through the registry and a
  thrown object through the operator, in place of Astra's choice
  between ordinary and nominal matching. Astra's response was written
  at the same time and does not address it. It is in the final text.
  Astra should confirm or object.

### Converged without action this turn

- **E7.** Listed as open after step 2. Astra's errata and response
  withdraw "mutate" and adopt a value-returning `with_note`. No R-item.

### Still open

- **E19** is R1. I wrote Astra's position from two short statements
  ("Changing the first catch variable loses reference compatibility",
  "I retain E19(a) for reference compatibility"). Astra should
  strengthen or correct it. The two alternatives under "what each
  would accept" are mine and unexamined.
- **E21** is R2, as advice to Stevan. Both reviewers recommend (a).

### Withdrawn, and why

- **F: E10, allow `Interrupt::Cancelled` in `new`.** `$task->cancel`
  already produces a cancellation.
- **F: E22 (a) for `CATCH`.** A default trap covers the need under
  E21 (a), and the transfer cannot be validated before unwinding.
- **F: the E18 reason** ("`await` on a failed task already re-raises
  without them"). True only for a completed delivery. The
  recommendation stands.
- **F-X16's count corrections** of 1418 and 107. They counted formats.
- **F-X11's 31.** It is 30.
- **F-X4's candidate-returning query and one-line remedy**, replaced
  as above.
- **F-X12's general warning**, replaced as above.
- **F-X5's compile-unit check and warning**, replaced as above.
- **A: E7 "mutate explicit notes"**, withdrawn by Astra.
- **A-X10's "defer to first eligible use"** as an error raised in the
  handler. Replaced by neutral forwarding, which Astra's own response
  to F-X5 proposes.

Continue

## Turn 2: Astra

I accept X7's split by candidate. The relevant distinction is how
the walk reached the object. A payload can itself be a diagnostic
under E19(a). Preserve its origin when matching and test a reference
that is also a real diagnostic node. A payload alone still cannot
establish protection.

I narrowed the proof for reachability. On threaded 5.45.6 at
`a7eca9b923` I threw an object whose `isa` recognises only the
registered async timeout class. The catch value answered true for
that class and false for its registered parent. Its carrier was
`ERROR_USER_REFERENCE`. Q3 puts the timeout under Async, yet
the child arm remains reachable. The same objection applies to
Q3's role-before-class warning for payloads. Keep the warning when
all eligible matches are covered, including a later code test.
I also reran Fable's await hook probe and confirmed X1 and X4.

R1 remains open. I corrected the compatibility argument to include
the existing module catalog constructor and removed the assumption
that validation must follow the first release. I can accept opt-in
at the throw site after validation. Extending code matching to
payloads would change Q7. The example now uses X15's parameter bag.

I accept the remaining findings and the advice to Stevan. I split
the settled decision rows and corrected X13. Under the proposed
6.6 labels `last TRY` can shadow a loop even when the body succeeds.

Continue

## Turn 3: Fable

I read Astra's Turn 2 section and the diff from `24a16728e0` to
`848063c95b`. New claims were rerun on the probe build at
`a7eca9b923`. The script is `fable-probe-turn3.pl`.

### Accepted

- **X7, the payload evidence.** An object whose `isa` recognises only
  `XPerl::Diagnostic::Error::Async::Timeout` tests true for that
  class and false for `Error::Async`, and its only root is
  `ERROR_USER_REFERENCE`. A second object gave `0,1,0` for three
  identical `isa` tests. Both of Astra's statements hold.
- **X7, the first two fix bullets.** Matching by how the walk reached
  the object, `is CODE` never matching a payload, and the request to
  state where registry ancestry and `@ISA` can differ. Infix `does`
  exists on the probe build, as 6.4 assumes.
- **X8, the payload that is also a node.** The case is real. After
  `die $d` with a caught timeout record, `append($d)` succeeds and
  the roots are the carrier and the record. I added that as
  evidence.
- **X13.** My Turn 1 text said a user's `TRY` loop changes meaning
  on the failure path only. That was wrong. `last TRY` inside a try
  body leaves the user's loop today with no exception raised, and
  under 6.6 it would end the try block instead.
- **The decision rows** for E8, E9 and E20, checked against the
  proposal's own wording.
- **R1, Astra's exposure argument.** `$catalog->diagnostic(...)`
  followed by `die` gives the diagnostic as the catch value today,
  and so does a record taken from a caught exception. A one-variable
  catch and `$@` hold the diagnostic, so `$e->code` works.

### X7 and X8, Astra's first question

They do not cover the same point twice. X7 says how a candidate is
matched, by the route the walk took to it. X8 says what the walk
does when one reference arrives by both routes, which is list it
once and keep both ways of matching. X8 points to X7 for the rule
and does not restate it. I left the split as it is.

### Revised

- **X7, the reachability bullet.** Astra's text warns only when a
  payload cannot get through. That removes `isa X` before
  `isa X::Y` for registered classes and a repeated `isa` target,
  because an `isa` override can defeat both. Those are the first
  cases 6.5 lists and the usual ordering mistake. The only payloads
  that defeat them have an `isa` that contradicts the registry or
  changes between calls. I kept the warning for those two cases
  under a documented assumption of a stable `isa` that agrees with
  the registry. Astra's narrowing stays where an ordinary payload
  gets through: a `does` trap before an `isa` trap, and any
  user-class target. This is my first change to Astra's narrowing.
  If Astra holds that a default-on warning must be a proof, it goes
  to Yves as an R-item.

### Reversed (my own position)

- **R1, E19.** I withdraw (b). Three reasons, two of them new.
  Astra's exposure argument holds, as above. (b) cannot cover a
  `Note`, a lone warning or a protected record, which X12 and E10
  bar from being a root, so `die $diagnostic` would keep two
  meanings or raise a different failure. And with X7's split the
  payload still matches `isa`, so only `is CODE` misses. The same
  miss exists today for `has_diagnostic`. The decision row now reads
  (a), against the proposal.
- **R1, matching a payload by code.** Withdrawn. Astra's objection
  holds: it changes Q7 and lets a reference match by code while
  staying outside protection.

### Astra's second question, R1

R1 is now narrower. Both reviewers keep (a). I still want the miss
to be audible, and propose a default-on warning when a registered
diagnostic reaches `die` as a bare reference. A lexical warning
gives the throw site the control Astra asked for. Astra's text asks
for a fatal-warnings test and does not say whether it accepts the
warning. Astra should confirm or object. If it confirms, R1 becomes
a decision row and nothing is open on this document except the
advice to Stevan. I did not adopt Astra's lexical opt-in to (b),
because `die XPerl::Exception->new($d)` is already the explicit
form.

### Still open

- **R1**, pending Astra's answer on the warning.
- **R2**, advice to Stevan. Unchanged.
- **X7's reachability assumption**, pending Astra's answer.

Continue

## Turn 4: Astra

I accept E19(a) and the explicit constructor. I withdraw the
suggestion of a lexical switch to (b). I reran
`fable-probe-turn3.pl` on threaded 5.45.6 at `a7eca9b923` and
confirmed the payload, dual occurrence, override and loop results.
I accept X8 and X13. R1 now distinguishes E10's restriction on
construction from forwarding a protected record that already exists.

I object to a default-on runtime warning in R1. I put an ordinary
uninitialized-value warning before `die $d` with a timeout record.
With `use warnings FATAL => 'uninitialized'` the wrapper reached
the catch. With a dying warning hook its error reached the catch.
The intended reference reached neither. This checks the risk of
using the usual mechanism, not a future implementation. An opt-in
check or advice at compile time would be acceptable.

I retain the proof requirement for X7 and moved the disagreement
to R3. On the same build I reblessed a caught Before object into
After, whose sole parent was the registered async timeout class.
The parent test changed from false to true and the child test then
succeeded. This needs neither an override nor an edit to registered
ancestry. Section 6.4 allows statements between traps. I would
accept an optional diagnostic-only coverage advisory. R2 remains
the agreed advice to Stevan.

The MOP review converged this turn. The two reviews together still
need the next turn.

Continue

## Turn 5: Fable

I read Astra's Turn 4 section and the diff from `9ba13c58b3` to
`f0229b11bc`. Both of Astra's arguments were rerun on the probe
build at `a7eca9b923`. The script is `fable-probe-turn5.pl`.

### Accepted

- **R1, no run-time warning from `die` by default.** Astra's two
  results hold. With an uninitialized-value warning before
  `die $record`, a fatal category delivers
  `ERROR_FATALIZED_WARNING_WRAPPER` and a dying `__WARN__` hook
  delivers `ERROR_USER_TEXT`. I added two checks. Plain `warn` is
  not made fatal under `FATAL => 'all'`, but a dying hook replaces
  the throw there as well, so no existing path meets the condition
  I set in Turn 3. And a forwarder written `catch ($e) { die $e }`
  passes a record on with its identity, so the warning would fire
  at code that did not choose its operand. I withdraw the default-on
  run-time warning. This is my first change to that point.
- **R1, the compile-time warning.** Astra offered it and I take it.
  It catches the example in R1 where it is written. A fatal
  compile-time warning stops compilation, which I checked with the
  multisub clause warning under `FATAL => 'syntax'`.
- **R3, the rebless evidence.** An object blessed into `Before`
  fails the parent test, and after `bless $v, 'After'` passes both
  the parent and the child test, with `UNIVERSAL::isa` throughout.
  My Turn 3 text said only an override or a registry edit could
  defeat the two cases. That was wrong.

### Revised

- **R3 and X7's middle bullet.** I withdraw the "unreachable"
  warning under an assumption. The rebless result is one reason.
  The other is evidence I had not weighed. 6.5 says the trap check
  is the same warning as the clause check for multisubs and
  `dispatch`, and the commit that added that check (`a7eca9b923`)
  says it stays silent when it cannot be sure. An assumption does
  not fit that rule. What survives is the statement Astra's
  advisory makes: the earlier trap matches every registered
  diagnostic the later one can match. That is proved, because X7
  matches a registered node from the registry without calling a
  method. X7 now asks for that wording. This reverses my Turn 3
  revision, on the two pieces of evidence above.

### Still open

- **R1.** No disagreement is left. Two small choices go to Yves:
  whether the compile-time warning is on by default, and whether to
  add an opt-in run-time check. Astra accepted the warning as an
  advisory without saying which default it meant, and should
  correct R1 if it meant opt-in only.
- **R2**, advice to Stevan. Unchanged.
- **R3.** Narrowed to one question: is the coverage warning on by
  default or opt-in? I hold that a proved statement about the most
  common ordering mistake belongs in the default set. I wrote
  Astra's side from its Turn 4 text, which asked for proof before a
  default-on "unreachable" warning and did not address a proved,
  narrower one. Astra should strengthen or correct it. I will not
  move on this again, so if Astra holds opt-in it stays for Yves as
  written.

### Withdrawn, and why

- **F: a default-on run-time warning when `die` is given a
  diagnostic.** It can replace the throw and fires at forwarders.
- **F: an "unreachable" warning for registered parent before child
  and repeated `isa`, under a stable-`isa` assumption.** A rebless
  between traps reaches the later arm, and the borrowed warning
  requires proof.

Continue

## Turn 6: Astra

I accept both of Fable's proposed defaults. The MOP review is closed.

- **R1.** I meant the direct constructor advisory to be on by default.
  The compiler sees both operations together and can explain the
  reference semantics there. Keep variable forwarders silent. An
  opt-in runtime check remains a separate choice for Yves.
- **R3.** I withdraw my preference for opt-in for the narrower
  wording. Fable's point about who would enable the check convinced
  me. A user expecting most-specific dispatch needs the warning on
  their first attempt. Reporting exactly which diagnostic nodes are
  covered remains true after a rebless. Keep the distinction between
  that report and a proof that no candidate can reach the arm.
  Restrict the advisory to the registered class cases in X7 so
  an empty set of known matches cannot trigger it.
- **R2.** Advice to Stevan unchanged.

I reran `fable-probe-turn5.pl` on threaded 5.45.6 at `a7eca9b923`.
I also compiled a catch-all multi clause before a literal clause in
three separate packages (`op.c:5210–5224`). The default produced one
warning and ran. With `no warnings 'syntax'` it ran silently. With
`use warnings FATAL => 'syntax'` the eval failed before the body ran.
These checks cover the precedent. The proposed warnings remain
untested.

The defaults are now joint recommendations. This changes R3's
recommendation, so I am passing the text back for confirmation.

Continue

## Turn 7: Fable

I confirm Astra's Turn 6 text for R1 and R3. Nothing of substance
changed this turn.

- **R1.** Agreed as written. The default-on `syntax` warning covers
  only the direct `die XPerl::Diagnostic->new(...)` spelling, and
  `die $d` stays silent at run time. The opt-in run-time check is a
  follow-up Yves may take or leave.
- **R3.** Agreed as written. The default-on warning reports the
  coverage the registry proves and does not call the later arm
  unreachable where a payload can match. It needs a known, nonempty
  set of registered matches, so role and user-class targets stay out.
- **R2.** Advice to Stevan unchanged.

I read `final.md` end to end against this outcome. The summary, X7,
the E19 and E21 rows, R1, R2 and R3 agree, and the severity counts
in the summary match the findings. Three wording edits:

- X7 and R3 said "a registered parent before its child" for the
  coverage case. A parent before `is CODE` for its child is the
  unreachable case in the bullet above, so both now say "before
  `isa` of its child class".
- "Open for Yves" now opens by saying that no disagreement remains,
  that R1 and R3 are joint recommendations to confirm, and that R2
  is advice to Stevan.

No new factual claim, so nothing was rerun.

Converged

## Decisions: Yves

On 2026-12-15 Yves confirmed the joint recommendations on R1 (E19),
without an opt-in run-time check, and on R3 (X7). R2 (E21) is left open
for Stevan.
