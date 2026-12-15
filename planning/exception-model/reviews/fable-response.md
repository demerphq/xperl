# Response to Astra's review of the exception proposal: Fable

This answers `astra.md` at `0837e3874b`. My own review is `fable.md`,
and its Errata section records what this pass corrected in it. I reran
both of Astra's probes on the probe build at `a7eca9b923` and got the
output the review reports. One new probe is beside this file,
`fable-probe-await-hooks.pl`.

IDs are prefixed here, `A-X1` for Astra's and `F-X1` for mine, because
both reviews number from X1.

## 1. Summary

Astra's review is right on every finding. I agree with ten of the
thirteen as written and would revise three in detail. I disagree with
none. Three I had missed outright (A-X1, A-X11 and A-X13), and in four
more (A-X2, A-X5, A-X7 and A-X8) I had only a neighbouring point. Two
of these are the most important things either review found:

- **A-X1.** The explicit rethrow recipe in 7.8 cannot work, because
  `pp_catch` clears `${^ERROR_OBJ}`.
- **A-X2.** The proposal's wording of F1 drops the design's "reuse an
  already protected primary", so a panic in one member reaches its
  siblings as a cancellation.

Astra's probes also correct three things in my review: the catalog
counts in F-X16, the reason I gave for E18, and the one-line remedy in
F-X4. I have changed two recommendations, E10 and E22, to Astra's.

Two decision items remain in dispute, E7 and E19. Both are narrow.

## 2. Astra's findings

### A-X1. Saved delivery and the projected value: agree

Matches none of mine. I missed it.

Confirmed. `pp_catch` copies the catch variables and then runs
`CLEAR_ERRSV`, which ends in `PERL_CLEAR_ERROR_OBJ`
(`pp_ctl.c:9848-9861`, `perl.h:2377-2395`). My probe prints

```text
one-var object: v is the object 1, ERROR_OBJ undef
one-var text: v is XPerl::Exception, ERROR_OBJ undef
```

So 7.8's "`${^ERROR_OBJ}->rethrow` keeps the original stack" calls a
method on `undef` in exactly the case it is offered for, and 8.4's
"`trap` does not touch `${^ERROR_OBJ}`" describes a variable that is
already empty. Astra's `edited projection 1 same exception 1` line
also holds: appending a reference carrier to a caught exception changes
what the next `die` projects into `$@`, so "the same compatibility
value" in 6.6 is not determined by the exception alone.

I agree with the fix: the hidden slot of 6.3 saves both the exception
and the first value, an unmatched exit rethrows from that slot, and the
explicit examples use `catch ($value, $exception)`.

On severity I would have said major, since the fix is confined to the
specification. I do not object to blocker. It has to be settled before
`xperl/exception-rethrow` is written, and E21 (b) depends on it more
than (a) does: under (b) every selective catch writes the rethrow by
hand, and the one-variable form has nothing to call it on.

### A-X2. F1 and an already protected primary: agree

Partly matches F-X2, which covered only the order of the branches. I
missed the substance.

The design says "Reuse an already protected primary, including when
terminating a subgroup. This avoids nesting cancellations and keeps a
panic visible" (`design.md:324-326`). The proposal's 5.5 item 6 and 8.3
say only that each victim gets "a cancellation instead". Both walks
skip the note, so a panic primary would vanish from every sibling's
waiter. `Group.pm:207-223` passes `$primary` on both the `cancel` and
the `_retire_private` path, as Astra says, so both need the same
decision.

Agree with the fix, and with the point about 5.5's closing paragraph:
"for the producers above `$@` does not change" cannot cover item 6.

### A-X3. Matching can call user code: agree, would revise the fix

Partly matches F-X12, which asked for the name-prefix rule to be
limited to the registry.

Confirmed. `sv_isa_sv` calls an overridden `isa`
(`universal.c:218-259`), and Astra's `Pretend` object answers true for
an unrelated class. 6.4 says a trap "never calls a `DOES` method or any
other method of a thrown object", which is false for the `isa` form.

I would split the fix by candidate instead of offering a choice between
ordinary and nominal matching:

- For a registered diagnostic, `is`, `isa` and `does` all read the
  registry. No method runs, and the reachability warnings are sound.
- For a thrown object, `isa` is the infix operator with everything that
  implies. The text says so, and says that an `isa` override that dies
  replaces the exception being handled.
- Reachability is claimed only between targets that are both
  registered. Any trap whose target is a user class is treated as
  possibly matching and never as covering.

Astra's old-style subclass of a registered `Timeout` class is a good
test for the third rule: it is `isa` the class and does not `does` the
kind.

### A-X4. Separate visited state for the two walks: agree

Partly matches F-X10 (a context is emitted whatever its severity, and
`under_wrapper` through contexts).

I had not seen the shared-node cases. A node first reached under an
annotation and later as a live root must still be emitted, so "skip if
seen" is wrong for the ordinary walk, and the protected walk needs its
own set because it enters closed contents. `append` permits sharing, so
these are reachable. Agree with the fix. Astra's point that a wrapper
is also emitted unconditionally belongs beside my context case.

### A-X5. First delivery, forwarding and a new throw: agree

Partly matches F-X2 (`derive` must precede the rethrow branch). The
hook fact I missed, and I had repeated the proposal's version of it.

Astra's probe shows the first `await` of a task rejected with a fresh
exception running `$SIG{__DIE__}` once and the second not at all. My
probe adds the common case:

```text
body-died await 1 hooks +0
body-died await 2 hooks +0
rejected-fresh await 1 hooks +1
rejected-fresh await 2 hooks +0
cancelled await 1 hooks +1
cancelled await 2 hooks +0
```

A cancelled task's first waiter runs the hook too. So 2.4 and E18 are
wrong to say that awaiting a failed task "runs no hook". What is true
is narrower: `Perl_diag_propagate_exception` forwards an exception
whose delivery is already complete and delivers any other
(`util.c:4696-4717`). That is the state the neutral rethrow should
test, as Astra says. It does not change the E18 recommendation.

### A-X6. Cycles and sharing through notes: agree

Matches F-X9 (lifetime, and a cycle through a note parameter), F-X2
(the note needs its own branch) and F-X7 (mutating a shared
exception).

Astra adds two cases I did not have: a cleanup that throws the primary
itself, and attaching `NOTE_SUPPRESSED_FAILURE` to a primary that
other holders already have. The second is the 3.8 fault again, made by
the core this time. Agree that the cleanup information should stay in
the group report until the note's sharing rule exists.

### A-X7. `Timeout` promises no parameter: agree

Partly matches F-X15 (`builtin::does` does not exist, and the role
query should be shared with the MOP). The parameter point I missed.

Confirmed from `diag_conf.pl`: `ERROR_ASYNC_TASK_TIMEOUT` has
`seconds`, and `ERROR_ASYNC_IO_TIMEOUT` has `operation`, `message`,
`errno`, `transferred` and `progress_known`. The 6.7 example prints an
undefined value for the second and dies with "can't locate method" for
a user object that does the role. Agree with the fix. The
role-qualified hash shape in `dispatch` is worth its test:
`pp_ctl.c:12960-12978` sends a role target down the native field path,
and a diagnostic is a plain hash.

### A-X8. The named-parameter summary, and what may be thrown: agree

Matches the E19 bullet of F-X16 for one case. The rest I missed.

Confirmed. `ERROR_CALL_BINDING_NAMED_PARAMETER_SUMMARY` is a
render-only format (`"is_render" => 1`, tagged `delivery:format_only`),
so 5.5 item 4 proposes a parent that cannot be constructed. Sibling
roots are the fix. I also agree that 7.1's "any catalog code that
describes a condition" is too wide, and that construction and "is a
valid thing to throw" should be two checks.

### A-X9. `last TRY` needs two exits: agree

Matches F-X6.

Astra's analysis goes further than mine on one point that matters:
`S_unwind_loop` unwinds before `pp_last` looks at what it found, so a
rejected `next CATCH` has already left frames. I have changed my E22
recommendation to (c). See section 3.

### A-X10. `trap` and its own prerequisites: agree, would revise one part

Matches F-X2, F-X3 and F-X5.

Agree on the order, on freezing the target list before the feature is
enabled, and on a qualified identity for module codes, since
`AstraTest::EMPTY` has no number.

I would revise "defer genuinely unknown namespaces to first eligible
use". That still raises from inside a catch body, on the failure path,
and replaces the exception being handled. I would combine the two
reviews:

- a code in a namespace that is registered and sealed, and missing
  from it, is a compile error;
- a code in a namespace not yet registered draws a default-on warning
  at compile time and is checked when the compilation unit ends;
- at run time an unresolved code is a no-match, never an error, so the
  original exception continues.

### A-X11. `split` leaves cases undefined: agree

Matches none of mine. I missed it.

The all-match case is a real hole: with root annotations copied to
both sides, the remainder is an exception holding only notes. "Attach
annotations only to non-empty sides" fixes it. Agree it stays out of
the first release.

### A-X12. Counts and the trap-flow diagram: agree, would revise

Matches F-X16 and corrects it. See the Errata in `fable.md`.

Astra's denominators are right and mine were not. I recounted with the
generator's own model:

| Figure | Proposal | All entries | Ordinary (no formats) |
| --- | --- | --- | --- |
| Explicit classes used | 383 | 382 | 364 |
| Classes with one code | 104 | 107 | 104 |
| Entries with a `condition:*` tag | 1372 | 1418 | 1372 |
| Distinct `condition:*` tags | 17 | 18 | 18 |
| Entries with a `role:*` tag | 79 | 73 | 53 |

I would add two corrections to Astra's list. The proposal's "17 kinds"
is 18 on either denominator. And its "79 carry `role:*` tags" matches
neither count. The rest of 2.2 is right once it says "ordinary
entries".

Agree on `trap-flow.dot`, and that section 12's "the JSON document
does not change" holds for classification only.

### A-X13. Java and .NET do not keep the first failure by themselves: agree

Matches none of mine. I missed it, and my verification section said I
had found no error in those rows.

3.9 says "Python, Java and C# all keep the first failure somewhere".
Only Python does it without being asked. In Java and C# the author
passes the earlier exception as the cause, and an exception thrown
from a `catch` or `finally` otherwise replaces it. The 4.2 rows
("one cause", "`InnerException`") describe the facility correctly. The
sentence in 3.9 is the error.

### Astra's verification section

One note. The review lists "the Fork allow-list failure" as confirmed.
The probe build predates `72d1af6b01`, which put
`ERROR_FORK_SUB_RESULT_IO` on the list, so the failure is real there
and fixed on `xperl/main` (F-X13).

## 3. Decision items

| Item | Astra | Fable | Position now |
| --- | --- | --- | --- |
| E1 | `trap` feature, check Test::Trap | same | Agree |
| E2 | (b) | (b) | Agree |
| E3 | (a) | (a) | Agree |
| E4 | later | later | Agree |
| E5 | (a) | (a) | Agree |
| E6 | (d) | (d) | Agree, with Astra's three-way split of A-X5 |
| E7 | mutate | return a new exception | **Disagree**, below |
| E8, E9 | settled | settled | Agree |
| E10 | reserve protected codes for the core | allow `Interrupt::Cancelled` | Agree with Astra. I withdraw mine |
| E11 | (a) with cycle and ownership rules | (a) with limits | Agree |
| E12 | defer | not now | Agree |
| E13 | (a) | (a) | Agree |
| E14 | revert, with a migration example | done on `xperl/main` | Agree. It landed as `b6682bd7a3` |
| E15 | (d) | (d) | Agree |
| E16 | (c) | (c) | Agree |
| E17 | settled, with the F2 gate | settled | Agree |
| E18 | (a) | (a) | Agree. My stated reason was wrong (A-X5) |
| E19 | (a) for now | (b) | **Disagree** in part, below |
| E20 | settled | settled | Agree |
| E21 | (a) | (a) | Agree |
| E22 | (c) | (a) for `CATCH` only | Agree with Astra. I withdraw mine |

**E10.** I argued that a scheduler or channel library needs to produce
a cancellation. It does not need to construct one: `$task->cancel`
with no reason already publishes `ERROR_ASYNC_TASK_CANCELLED`, as
Astra's probe shows, and the design says a module asks for
cancellation through the task API. So `new` and `throw` can refuse
both protected families. A real caught record can still be forwarded,
appended or derived, and the documentation should say that the
reservation covers construction only.

**E22.** Under E21 (a) a default trap already finishes a catch, so
`last CATCH` is a convenience. Against that, A-X9 shows the transfer
must be validated before unwinding, and there is a silent
compatibility cost I had understated. A retry loop labelled `TRY` is a
natural thing to write, and `last TRY` inside its `try` block would
stop leaving the loop. Take (c) for the first release.

**E7, disagree.** Astra recommends that `add_note` mutate, with
`derive` shown first for shared objects. A handler cannot tell whether
its exception is shared: `await` gives every waiter the stored object.
Astra's own A-X6 objects to attaching cleanup notes to a primary
because that "changes the primary seen by independent holders". A
handler calling `add_note` does the same thing to the same object. The
safe form has to be the short one, so I would still have the method
return a derived exception.

**E19, disagree in part.** Astra keeps (a) until root-shape validation
exists, and I agree with that order: (b) belongs in the branch that
adds A-X8's validation, and a note or a lone warning must be refused
there. I disagree with (a) as the answer after that. Astra's probe
prints `diagnostic projection 1 ERROR_USER_REFERENCE`, so under (a)

```perl
try { die XPerl::Diagnostic->new('ERROR_ASYNC_TASK_TIMEOUT', seconds => 5) }
catch ($e) {
    trap ($d is ERROR_ASYNC_TASK_TIMEOUT) { ... }
}
```

never matches. The only root is the carrier, and `is CODE` never
matches a thrown object. People will write `die` with a diagnostic as
soon as `new` is public, so (a) cannot stay once it is.

## 4. What Astra's review does not have

These findings of mine have no counterpart in Astra's review. They
stand for reconciliation.

- **F-X4.** No way to apply the protected rule outside a trap.
- **F-X8.** A reserved `location` name in `new`.
- **F-X11.** The hint review list. See the Errata for the count.
- **F-X12.** A thrown object's carrier is under `Error`, so a trap for
  `Error` shadows every later trap for a user class.
- **F-X13.** Phase 0 is mostly done on `xperl/main`.
- **F-X14.** The 8.1 dispatch example does not match.
- **F-X1.** The document does not show E21 (b) anywhere. Astra reaches
  the same recommendation without flagging the incoherence.

## 5. Remaining disagreements

1. **E7.** Whether `add_note` mutates or returns a derived exception.
2. **E19.** Whether `die $diagnostic` builds an exception once
   construction is validated. We agree it must wait for the
   validation.
3. **Severity of A-X1 and A-X2.** Astra says blocker and I would say
   major. Nothing depends on the label.
