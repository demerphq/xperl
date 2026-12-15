# Astra on Fable's exception review

The IDs below refer to [Fable's review](fable.md) at `0837e3874b`.
I would change my E7 recommendation. Sharing across awaiters makes
the common annotation idiom unsafe. The other main changes to carry
forward are the release gate in X3 and a narrower reachability check
than X12 proposes. F1–F4 remain settled.

## Findings

### X1 · Agree on showing both alternatives

Keep E21 open for Stevan and recommend (a). Show the same cancellation
handler under both rules with an unrelated ordinary failure, an
unmatched panic and a successful match. Under (b) the ordinary
failure disappears on fallthrough while the panic propagates.
For explicit forwarding use `catch ($value, $exception)` and
`$exception->rethrow`. A projected reference in a single variable
need not have that method and the canonical global has been cleared
([my X1](astra.md)). Include the protected default-only case in
the flow chart. Count examples by observable changes on a miss,
since some bodies already exit explicitly.

### X2 · Agree on dependencies

Land a private copy primitive before PROPAGATE. The public `derive`
API can wait. Give the exception-valued note a catalog code and test
ownership, cloning, cycles, annotated text and JSON before F1 uses
it. Reuse that machinery in §7.7. Exercise both an ordinary primary
and a protected primary in Group.pm:207–225. A victim must receive
its own cancellation while the joiner keeps the original failure.
An annotation must never promote the linked failure into the victim's
protected set.

### X3 · Agree, strengthen the release gate

Reject retired names with migration advice from the first public
release. Check the positive direction too. A new accepted parent
must already catch every code assigned to it. A retired-name table
alone cannot deliver that result while §6.4 uses the old ancestry.
Test the same cases through `isa`, code matching and reachability.

Make the runtime registry and regen inputs authoritative. Keep the
planning mapping as a comparison fixture during review. If the
projected ancestry, role memberships and producer ordering cannot
be delivered independently of the physical collapse, finish the
collapse before enabling public traps. Parser work can proceed earlier.

### X4 · Revise to a boolean query

For an eval adapter with a canonical exception, support
`$exception->rethrow if $exception->is_protected`. Reuse the protected
walk and specify that this queries the live graph. A trap uses the
entry snapshot even after mutation. Returning candidates exposes a
second ordering and binding API. I would wait for a client needing
that much information.

A plain catch can consume a failure. Merely observing it in a hook
does not consume it. Show how each adapter obtains the canonical
exception before another eval clears it. A projected object alone
cannot answer this question.

### X5 · Agree on the failure, revise the timing

Reject unknown names in an already registered, complete catalog at
compile time. A runtime `define` in the same file can occur after
CHECK or after entry to the enclosing sub. Neither boundary guarantees
registration. Offer a BEGIN example for static checks. For genuinely
late binding, check at registration where possible and diagnose an
unresolved target with its source location.

A warning and an ordinary miss can still reach a default that consumes
the failure. If unresolved at the point of use, preserve the original
exception and propagate it neutrally, with a separate diagnostic for
the bad target. Test a typo followed by a default, a late successful
registration and a fatal warnings policy.

### X6 · Agree on the mechanics, retain E22(c)

All sixteen type values are allocated (`cop.h:1229–1252`).
`pp_ctl.c:9805–9954` supplies an enclosing block and a catch target.
A nonlocal exit still needs a normal continuation. If CATCH ships,
give it its own defined gate, record that continuation and leave
`next` and `redo` free to find a user's loop. Also test `last CATCH`
against an existing loop of that name, a called sub, finally and
suspension. The conflict on `last` remains. Prefer the existing
labelled bare block for now. I see no use case for TRY here.

### X7 · Agree on copying, change the example

A waiter cannot infer exclusive ownership. I withdraw my suggestion
to mutate by default. Use a value-returning `with_note` and show
`die $exception->with_note("while loading config")` as a new throw.
Section 7.2 clears `thrown` on a derivative. Section 7.8 rejects
neutral rethrow on that object. The proposed chained `->rethrow`
therefore fails. Reserve neutral rethrow for forwarding the same
failure unchanged. Test that a second waiter sees neither the note
nor a changed delivery state.

### X8 · Agree

Use `new(CODE, params => {...}, location => ...)` for the diagnostic
constructor. Test a catalog with parameters literally named
`location`, `params` and `cause`. Keep the old finder compatible.
Use the same parameter bag on new interfaces that also take options.

### X9 · Agree, distinguish retention from rendering

A rendering depth limit leaves every strong edge alive. Bound retained
history at insertion, define what the truncation marker records and
avoid a second reference to the payload. Check both direct and
indirect cycles through note parameters before insertion. Include a
DESTROY counter on a payload in a long translation loop, repeated
references in JSON and cleanup throwing the primary itself. See my
X6 for the interaction with shared group failures.

### X10 · Agree

Include FATAL_ERROR and INTERNAL_ERROR. Apply the severity rule
to contexts and wrappers as well as leaves. Pass the wrapper flag
through intervening contexts and set it on descent through a
fatalizing wrapper. A shared node first seen as a free warning must
still qualify under that wrapper. An ordinary default handles an
empty ordinary list. It remains ineligible for a protected selection.
Test removal before entry separately from removal after the snapshot.

### X11 · Agree on scope, correct the count

I get **30** non-rendering hints. Of 49 tagged entries, 19 have
`emit.api` equal to `RENDER`. The remaining classes give 14 Error,
four Note and 12 Warning entries. To reproduce, use the row loop in
[the catalog probe](astra-probe-catalog.pl), select the exact
`role:context_hint` tag, group by emission API and split the survivors
by the first component below Diagnostic in `proposed_class`.
`regen/diag_classes.pm:144` checks the formatting-helper distinction.

Keep the narrower claim about the 14 errors. Audit all 12 warnings,
including the two APPEND_EXCEPTION entries, for standalone versus
attached use and fatalization. Check that the four notes stay excluded.

### X12 · Agree on the example, disagree with the general warning

The Error carrier shadows a later payload test when the only route
to that payload includes the carrier as an eligible candidate. Spell
out that common mistake. The proposed test on target registration
alone is unsound. For example, take these arms in order.

```perl
trap ($d isa XPerl::Diagnostic::Error::User) { ... }
trap ($d does XPerl::Kind::Timeout)         { ... }
```

A plain async timeout has no User carrier. The second arm matches a
registered diagnostic through a role, even though the role itself
is outside the diagnostic class registry. A package name also says
nothing about actual ancestry or an overridden `isa` (my X3).
Warn only for proven inclusion of eligible matches using the registry
and §6.4 eligibility. For a known carrier-only path give ordering advice. Test the
counterexample and a protected arm following a default.

### X13 · Agree

Mark D14 withdrawn and the allow-list and three documentation fixes
landed on main. Retain the repeat-die documentation item. See the
errata in my review for the difference between main and the probe.

### X14 · Agree

I reran [the dispatch probe](fable-probe-dispatch.pl) on threaded
5.45.6 at `a7eca9b923`. For a native class the bare key missed and
`'$code' => 404` matched. Use the sigilled key and distinguish a
blessed hash whose actual key is `code`. Show the fallback so a
dispatch miss cannot accidentally replace the original failure.

### X15 · Agree, qualify the bootstrap claim

`universal.c:481–483` requires a real role target. There is C setup
code in `class.c:3915,3968–3982`, but it involves parser state,
subparse setup and scope cleanup. Factor a bootstrap path that can
create and seal a role without a source declaration. Test the first
kind lookup before module loading, cloning, and registration of a
module class. Keep early error creation independent of role lookup.

Use `builtin::package_does`. Have the MOP enumerate direct registered
memberships and native roles through the same primitive, with
transitive answers in `all_roles`. This also addresses MOP M3.

### X16 · Agree with qualifications

* I reproduce 382 explicit classes, 107 singletons, 1,418 condition
  tags across 18 kinds and 73 role-tagged entries across the full
  catalog. Excluding renderers gives 364 explicit classes, 104
  singletons, 1,372 condition-tagged entries across 18 kinds and
  53 role-tagged entries. Applying defaults changes the singleton
  count again (my X12). Drop the unexplained 241.
* Use `MyApp::CONFIG_LOAD`. Keep `conditions` for the ordinary view.
  The protected candidates can differ. Define the terms side by side.
  Require one selector and apply any parameter filter to its match.
  Show `find_condition` for dynamic names.
* Clear the hidden subject and candidate references on every exit.
  Test suspension between arms and inside a matched block, including
  cancellation, nested handlers and release of the final reference.
* Test Test::Trap under the feature gate. Contextual recognition
  helps existing calls outside catch. Explicit qualification must
  still work inside it. Account for the loss of the proposed
  misplaced-keyword diagnostic outside catch if choosing that rule.
* Under E19(a) a Note or warning remains a reference payload. If (b)
  wins, specify a valid fatal carrier or reject invalid roots before
  delivery. A standalone Note cannot serve as the fatal root.
* [Dart rethrow](https://dart.dev/language/error-handling#catch)
  is useful for propagation inside a handler. Distinguish that
  scope restriction from calling a method on a saved exception.

## Remaining decisions

I retain E10's restriction on general construction of protected codes.
If a scheduler needs to originate cancellation outside the task API,
prefer a dedicated cancellation factory with the same invariants.
This is an API convention. It cannot prevent reuse of caught records.

I agree on E18 for completed delivery. A fresh rejected exception
still needs its first delivery. My X5 probe counted one hook call
in total across two awaits. I retain E19(a) for reference
compatibility and E22(c) for the label collision. E7 changes above.
The proposed paths have no implementation to run yet.
