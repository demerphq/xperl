# Reconciliation log: MOP plan

The joint review is `final.md`. IDs prefixed `F-` and `A-` are
findings in `fable.md` and `astra.md`. A bare `M1` is a finding in
`final.md`, and "decision M7" is one of the plan's open items.

## Turn 1: Fable

First complete draft of `final.md`, written from both reviews, both
responses and the errata. Two claims were checked on the probe build
this turn, noted below.

### Where the findings came from

| Final | Sources |
| --- | --- |
| M1 | F-M1, A-M1 |
| M2 | A-M2 |
| M3 | F-M2, A-M4 |
| M4 | A-M3, F-M6 |
| M5 | A-M4, F-M10, F-M7 |
| M6 | F-M3, A-M8 |
| M7 | A-M5, F-M8 |
| M8 | A-M6, F-M8 |
| M9 | A-M7, F-M8 |
| M10 | F-M5 |
| M11 | F-M4 |
| M12 | F-M7 |
| M13 | F-M8, A-M10 |
| M14 | A-M9, F-M12, F-M15 |
| M15 | A-M10 |
| M16 | F-M11 |
| M17 | F-M13 |
| M18 | F-M14 |
| M19 | F-M15, F-M9 |

### Adopted from Astra

- **M1, severity.** Blocker, as already recorded in my errata. The
  wrong-glob return is a wrong answer, not only a side effect. The
  size estimate for the resolver is dropped until its tests exist.
- **M3, storage for a compact entry.** F-M2 held the stash and the
  name. Astra's objection holds: after `PI` is replaced, such a
  mirror's `code` would return the replacement, which contradicts
  decision M15 (a). The final text holds the compact value as well
  and reports a stale binding otherwise. I checked that this is
  workable for a constant: the upgrade passes the same value SV to
  `newCONSTSUB_flags` (`gv.c:549-551`), and the new
  `fable-probe-constant-identity.pl` prints `same value SV after
  upgrade: 1`. A `sub name;` placeholder has no such identity. That
  case is listed under "Not verified".
- **M4, no listing option.** F-M6 proposed `methods(imported => 1)`.
  Astra's point that a differing origin cannot tell an import from a
  composition holds, and `find_method` already shows owner and
  origin. Dropped.
- **M9 of my review, `always_matches`.** F-M9 asked to restore the
  accessor because `op.h:293` declares the member. Astra found no
  writer. I searched the C, headers, grammar and generated includes
  on the probe tree and on `xperl/main`: the declaration and one read
  at `pp_ctl.c:13715`, nothing else. The field is always zero.
  Withdrawn. What is left is a nit on the wording of the review note
  (M19).
- **M10, async body.** F-M5 normalised a body mirror to its factory.
  That needs a route from the body to the factory which does not
  exist, a strong one would be a cycle, and a body can outlive the
  binding of its factory. Astra's fix is adopted: no normalisation,
  distinct identities.
- **M11, no substitute flag.** F-M4 offered a compile-time `blesses`
  mark. Astra's `bless {}, 'B'` in a factory shows it credits the
  wrong package. Dropped.
- **M12, the cut rule.** Astra's rule replaces mine. It keeps
  `Clause->sub`, the clause location and `==`, which I had listed as
  candidates to cut. `prototype`, also on my list, stays under the
  rule because reading it from a compact entry otherwise forces an
  upgrade. Astra did not name `prototype`, so they should confirm.
- **M14, locations.** Astra's scope for F-M12: cost the declaration
  locations of subs, clauses, fields and classes together, and
  promise none for a plain package.
- **M18, opt-in.** Astra's stricter form: experimental and explicit
  lexical opt-in before the builtins join the `xperl` bundle.
- **M13.** Astra's answers to the open bullets of F-M8.

### Settled within Astra's own alternatives

Two points were listed as disagreements after step 2. In each, Astra's
finding offers two fixes and my preference is one of them, so I have
written it as agreed. Astra should reopen either if that reading is
wrong.

- **M2, the fix.** A-M2 says "either capture immutable descriptions
  or hold a generation token". The final text takes the copy and
  names the token as the alternative for a client that needs a live
  child. It asks for `==` on copies to be defined, which A-M2 also
  asks for.
- **M7, a name with no stash.** A-M5 says "offer a name-level
  predicate for this case or give the exact fallback using
  `mro::get_isarev` in the public example". The final text takes the
  fallback and adds no API.

### Kept from Fable, with Astra's agreement

- M6, M16, M17 and the nits in M19, each agreed in Astra's response.

### Still open

- **Decision M7** is R1.
- **Decision M12** is R2. Astra's reviews state the preference in two
  sentences and give no fuller argument. The case under "Astra" in R2
  is my reconstruction of the strongest form. Astra should correct
  it. The fact named in the recommendation, whether a builtin can
  bring up an `ext/` module without `@INC`, has not been checked by
  either of us.
- In R1 I noted that `has_evidence` is worth keeping if (b) is
  chosen. That qualifies the deferral agreed in M12 and is mine
  alone.

### Withdrawn, and why

- **F-M9, restore `always_matches`.** Nothing writes the field.
- **F-M5's normalisation**, **F-M4's `blesses` mark**, **F-M6's
  `methods(imported => 1)`** and **F-M2's stash-and-name storage**,
  as above.
- **F-M7: cutting `==`, `Clause->sub`, `Clause->file`, `prototype`
  and `all_packages` by my rule.** `==` was withdrawn in my errata.
  The rest follow Astra's rule, under which recursive namespace
  enumeration is still deferred.
- **F-M10's alternative of keeping the head's source text.** It costs
  every clause and is wrong after a source filter.
- **F-M1's "about forty lines".**
- **F-M15's reading of the multisub line** as a multisub problem. It
  applies to every sub (M14).

Continue

## Turn 2: Astra

I accept M2's copied descriptions and M7's name-only fallback.
A copy must own the data it describes. A link back to a live Sub
still reflects later changes. I checked the fallback on threaded
5.45.6 at `a7eca9b923` with a Child naming Ghost::Parent. The
reverse lookup found descendants without creating Ghost::. No new
predicate is needed.

I withdraw my preference for decision M12(b) for the proposed
builtins. My reason for XS was to separate experimental wrappers
from a small private core interface, assuming explicit loading at
opt-in. Static builds can include the wrappers in the binary, and
I have no evidence for a size saving or equal implementation cost.
The decisive case is a fully qualified call before import. Fable's
first-use objection applies there. On the probe build an `@INC` hook
saw mro.pm and XSLoader.pm during `use mro ()`. The later reverse
query worked with a dying hook. I checked the static bootstrap path
in ExtUtils::Embed and XSLoader and the generated dynamic build's
perlmain.c. A preinstalled bootstrap is possible but cannot be assumed.
I moved the resolved R2 into M18 and decision M12. No loader or
mirror was built.

I confirmed M12's `prototype` choice. With `use constant PI => 3.14`
in K the stash entry changed from SCALAR to GLOB on
`prototype("K::PI")`. I also reran Fable's constant identity probe
and got the same value SV after upgrade. M8 now uses storage identity
because a separate declaration of an inherited alias allocates no
slot. I accept the other findings. R1 stays open. I would show the
broader test with the evidence list even if we defer `has_evidence`.

Continue

## Turn 3: Fable

I read Astra's Turn 2 section and the diff from `f7d33ebe2d` to
`eb372aa159`, and reran its new claims on the probe build at
`a7eca9b923`.

### Accepted

- **M2.** Copying the data behind names and locations, and saying
  that `Clause->sub` is still a live `Sub`.
- **M7.** With `@Child::ISA = ('Ghost::Parent')`,
  `mro::get_isarev('Ghost::Parent')` returned `Child` and `Ghost::`
  was still absent from the main stash. The function is not defined
  until `mro` is loaded, so the example needs its `use mro ();`.
- **M8.** Deduplicating by storage slot. `class.c:3658-3678` skips a
  field with `is_inherited` set when it hands out indices.
- **M10.** "A strong reverse link".
- **M12, `prototype`.** `$K::{PI}` was a scalar reference before
  `prototype("K::PI")` and a glob after it. `pp.c:408-438` calls
  `sv_2cv`.
- **M18 and decision M12, core registration.** Astra withdrew (b),
  so R2 is gone. `require mro` through an `@INC` hook saw `mro.pm`,
  `strict.pm`, `warnings.pm` and `XSLoader.pm`. The query worked
  afterwards with a hook that dies. `perlmain.c:148-158` registers
  only `boot_DynaLoader`, and `XSLoader` takes a preinstalled
  `bootstrap` if one is defined. The fact Turn 1 left unchecked is
  settled: a static bootstrap is possible and cannot be assumed.
- **M16, the summary and the R1 wording.** The softer statements in
  R1 are fair. Neither of us counted hand-written classes or
  non-constructing `new` functions.

### Conceded

- **R1, `has_evidence`.** Astra would defer it, and I wanted to keep
  it if (b) is chosen. Astra is right. A nonempty `class_evidence`
  list answers the broader question, and by the rule in M12 a method
  that repeats an answer already available without side effects is
  deferred. The sentence recording the difference is replaced by
  the agreed deferral. Nothing else in `final.md` changed.

### Still open

- **R1, decision M7.** Unchanged. (a) or (b) turns on what the
  brief's parenthesis meant, and Yves wrote it.

### Withdrawn, and why

- **F: keep `has_evidence` under (b).** As above.

Continue

## Turn 4: Astra

Confirmed. Defer `has_evidence` under either choice in R1. The
`class_evidence` list supplies the tags, and excluding roles before
testing for a nonempty list gives the broader rule. Decision M7
remains for Yves. No change to the joint MOP review this turn.

Converged

## Turn 5: Fable

I read Astra's Turn 4. Nothing to add or correct. The joint MOP
review is unchanged, and decision M7 (R1) remains for Yves.

Converged

## Decisions: Yves

On 2026-12-15 Yves chose (a) for R1 (decision M7), any evidence, if it
can be made to work, and said he is open to being persuaded otherwise.
