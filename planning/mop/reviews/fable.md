# Review of the MOP plan: Fable

Reviewed: `planning/mop-plan.md` and the diagrams in `planning/mop/` on
`xperl/mop` at `340f9db8f5`. Facts were checked against the source and
the probe build at `a7eca9b923` (`topic/multi-unreachable-clause`).
Written independently, without reading Astra's review or the earlier
review notes.

## 1. Summary

The shape is right: mirrors over the interpreter's own structures, one
`Package` class, evidence in place of a guess, and no `->meta`. It meets
the brief, and nearly every claim about today held when probed. Its weak
point is "looking changes nothing", which the chosen lookup does not
keep. No blockers, three major findings. The three main changes:

1. **Use a read-only resolver, not `gv_fetchmeth` at level -1 (M1).**
   That call turns compact stash entries into globs, can write a cache
   entry and can warn.
2. **Say what a compact entry is to `subs` and `methods` (M2).** `subs`
   upgrades every constant in a package, and whether `methods` lists a
   constant depends on what ran earlier.
3. **Agree with the exception design on roles (M3).** Kinds attach to
   plain diagnostic classes through a registry that `roles` does not
   read.

## 2. Findings

### M1. major. `gv_fetchmeth` at level -1 is not side-effect free

**Section:** principle 5, "Is it a class?", `find_method`, the
internals table, review notes.

**Problem.** The plan uses level -1 for `find_method` and for the
`constructor`, `overload` and `destructor` evidence, "so that they
leave no cache entry behind", and principle 5 promises that no call
changes a stash. Level -1 only stops the lookup creating a new entry in
the starting stash. It still does four things.

1. It turns an entry that is not a glob into one, in the starting stash
   and in every ancestor it visits. That covers a `use constant` entry,
   a `sub name;` placeholder and the CV references a role's consumer
   holds.
2. If the starting stash already has a glob of that name, for example
   from `our $new`, it stores the inherited CV there as a cache entry.
3. It discards a stale cache entry.
4. It warns under `syntax` when a package named in `@ISA` has no stash.

**Evidence.** `gv.c:889` (`create` is the only thing `level` changes),
`gv.c:935-940` and `1011-1012` (`gv_init_pvn` on a non-glob entry),
`946-952` (stale entry junked), `1019-1025` (cache written when `topgv`
exists), `974-988` (the warning). The plan lists this under "Not
verified". For the warning, `@Kid2::ISA = ('NoSuch::Parent');
Kid2->can('x')` prints "can not locate package" on the probe build.

**Fix.** Write a small resolver for the mirrors: walk
`mro_get_linear_isa` and then `UNIVERSAL`, fetch each entry with
`HV_FETCH_JUST_SV`, and classify it without upgrading it. A glob with a
CV and no `GvCVGEN` is a method, a CV reference is a method, and a
constant or placeholder is found as such. It is about forty lines, it
never warns, and it gives the evidence lookups and `find_method` one
implementation. Prove it before branch 1, because M15's storage model
depends on what it returns for a compact entry.

### M2. major. Compact stash entries make `subs` mutate and `methods` unstable

**Section:** principle 5, "Packages and namespaces", M5, internals
table.

**Problem.** Principle 5 has one exception: a `Sub` mirror of a
constant or forward declaration upgrades the entry. `subs` returns a
`Sub` mirror for every code symbol, so one call upgrades every constant
in the package. For a package of constants that is the opposite of a
walk that changes nothing. `methods` on a plain package is "stash code
slots, filtered by the stash of each CV's name". A compact constant has
no CV. Either `methods` upgrades it too, or it leaves it out. If it
leaves it out, the same constant appears once something has upgraded
it, so `methods` gives different answers before and after
`K->can('PI')`.

**Evidence.** `fable-probe-today.pl`: `PI` is a scalar reference in the
stash, `LIST` an array reference and `later` the string `-1`. After
`K->can('PI')` the entry is a glob and the sub is named `K::PI`.
Class::MOP special-cases constants in its ownership test for the same
reason (from memory of `_code_is_mine`, not re-read).

**Fix.** Let a `Sub` mirror, and so a `Method`, hold the stash and the
name for a compact entry and answer `name`, `package`, `is_constant`
and `has_body` from the entry. Upgrade only when `code` is called. Then
principle 5 needs no exception, and `methods` can state one rule: a
constant or a declaration in the package is its own.

### M3. major. The plan and the exception design disagree about roles

**Section:** "Interplay with the exception work", `roles`, `all_roles`;
the exception proposal's 5.4 and its hierarchy design, Q3 and Q7.

**Problem.** The plan says that if the exception work makes diagnostic
classes into roles, "the mirrors already describe them, so it should
not add an introspection interface of its own". The exception design
does neither thing the plan expects. Diagnostic classes stay plain
packages, and a kind such as `XPerl::Kind::Timeout` is recorded in a
generated registry that `sv_does_role_sv` consults. `roles` and
`all_roles` read `xhv_class_pending_roles` and `xhv_class_roles`, so
for `XPerl::Diagnostic::Error::Async::Timeout` they would be empty
while `does` is true. The plan defines `roles` as "the one the `does`
operator and `builtin::package_does` test", and that would stop being
so. Module catalogs get `does` on a class the same way.

The section is also out of date. It mentions a `Diagnostic(...)`
predicate and says D14 is open. D14 was withdrawn on `xperl/main` in
`b6682bd7a3`.

**Fix.** Define `roles` by the answer and not by the storage: the roles
for which `does` is true, direct first. Both documents should name one
C function that returns a package's direct roles, backed by the class
aux structure or the diagnostic registry. Say what `kind` reports for
`XPerl::Kind::Timeout` and for a diagnostic class. Rewrite the section
against the proposal as it stands.

### M4. minor. The `blessed` flag is the weakest evidence and the only new state

**Section:** "Is it a class?", M6, M7.

**Problem.** The flag records history. A tool that asks before the
program has built an object gets a different answer from one that asks
after, and a REPL or a documentation generator usually asks before.
XS code that sets `SvSTASH` directly never sets it. It adds a write to
`sv_bless` for every bless. The case M6 gives for it, a hand-written
base class with no `@ISA` and no children, is already caught by
`constructor`.

**Evidence.** `sv.c:12578-12604` is the one place that would set it.
Class instances do go through `sv_bless` (`class.c:1158`).

**Fix.** Leave the flag out of the first version. If the distinction
between `Carp` and a class that makes objects is wanted, a compile-time
fact is cheaper and does not depend on what has run: mark the current
package when a `bless` op is compiled in it. Tag it `blesses`. It
misses classes whose constructor is in XS, and says so.

### M5. minor. An async body and its factory are two CVs, and the plan covers one

**Section:** "Subs", "Mirror identity", gap 1.

**Problem.** `meta_sub(\&fetcher)` receives the XS factory and looks
through it. Inside the body, `__SUB__` is the body CV, not the factory.
The plan does not say what `meta_sub(__SUB__)` returns, what its `code`
is, or whether it is `==` to the mirror made from the name.

**Evidence.** `fable-probe-async-body.pl`: `__SUB__` is not the
factory, is not XS, is named `main::fetcher`, and is the factory's
`ASYNC_BODY`.

**Fix.** Normalise in `meta_sub`: a body CV with `PERL_CVf_ASYNC`
yields the mirror of its factory, so there is one mirror per async sub
and `code` is always the callable one. That needs a route from the body
to the factory, which gap 1 should list.

### M6. minor. `methods`, `all_methods` and `find_method` answer three different questions

**Section:** "Classes, roles, methods and fields", M5.

**Problem.**

- `find_method` "also finds `UNIVERSAL` methods and imported
  functions". `all_methods` "walks `mro`", which does not include
  `UNIVERSAL`, and for a plain package it filters imports. So
  `find_method('can')` returns a method that `all_methods` does not
  list.
- For a `class`, `methods` includes methods composed from a role, with
  `origin` naming the role. For a plain package the M5 rule drops
  every sub whose own package differs, which is how Role::Tiny, Moo
  and mixin modules install methods. The text says "`origin ne owner`
  marks an import", but those bindings are never returned by `methods`
  on a plain package, so the test can only be made through `subs`.
- A sub installed by glob assignment from another package without
  `set_subname` is a real method and is left out.

**Fix.** Keep M5 (a), since no rule is right for every plain package.
State these three consequences where `methods` is defined, give
`all_methods` a documented position on `UNIVERSAL`, and let a `Method`
come from `subs`-style listing too, for example
`methods(imported => 1)`, so that `origin ne owner` is usable.

### M7. minor. The surface is larger than "minimal", and the cut rule is uneven

**Section:** "The whole surface", principle 7.

**Problem.** The surface is two builtins and 85 methods. The plan
leaves out `can`, `isa`, `mro::get_mro` and others "because something
else already does the job", and then includes `version`
(`$Pkg::VERSION`), `prototype` (`prototype`), `attributes`
(`attributes::get`), `mro` (`mro::get_linear_isa`), `all_subclasses`
(`mro::get_isarev`) and `superclasses` (`@ISA`). Either rule is
defensible. Both at once is not a rule.

**Fix.** State one rule: the mirror repeats an existing answer only
when it is needed to walk from one mirror to the next. By that rule
`superclasses` and `mro` stay, since `all_methods` and `all_fields` are
defined by them. Candidates to cut or defer: `version`, `prototype`,
`attributes`, `has_evidence` (a `grep` over `class_evidence`),
`all_packages`, `Clause->sub`, `Clause->file`, and the `==` overload,
which `$a->code == $b->code` covers for subs. That is about ten
methods with no loss of reach.

### M8. minor. Unspecified answers

**Section:** API sketch.

**Problem.** These have no stated answer.

- What `adjust_blocks` returns. The `mirrors` diagram draws it as
  `Sub` mirrors. The text shows only `scalar`.
- How `symbols` names an IO handle or a format, which have no sigil.
- What `fields` lists for a `field $count :inherited` declaration,
  which allocates no storage, and what its `origin` is. `all_fields`
  must not list the storage twice.
- Whether a generated accessor is a reader or a writer. `Field` has
  `accessors` and `Method` has `field`, and neither says which.
- Whether `min_args` and `max_args` count the invocant of a `method`,
  and what `max_args` is when there are named parameters and no
  slurpy.
- What `meta_package` does with an unblessed reference that is not a
  stash, and with a stash that has no name.
- How `all_packages` treats a stash reachable under two names, beyond
  the `main::main::` case.
- `is_sealed` for a plain package.

**Fix.** One line each in the plan, and a TODO test each in the branch
that adds the method.

### M9. minor. `always_matches` is kept by the compiler

**Section:** "Multisub clauses", review notes ("Clauses were cut
back").

**Problem.** The review notes say `always_matches` and `is_reachable`
"relied on an answer the compiler does not keep". That is true of
reachability. `always_matches` is a member of `dispatch_pattern_aux`,
which the clause mirror already reads.

**Evidence.** `op.h:293`: `bool always_matches; /* wildcard or identity
pattern */`.

**Fix.** Restore `Clause->always_matches`, or leave it out for a stated
reason. It is the fact a tool needs to explain the unreachable-clause
warning.

### M10. minor. `pattern_text` makes a core class depend on `B::Deparse`

**Section:** "Multisub clauses", gap 4, M8.

**Problem.** `pattern_text` loads `B::Deparse` on first use. That puts
a large optional module and its failure modes behind a method of a
core class, for text whose "exact spelling is not promised". The plan
elsewhere avoids exactly this: `Signature->text` has its own printer
and writes `...` for defaults.

**Fix.** Consider keeping the head's source text. The compiler already
keeps a `header_cop` per clause "for deparsing" (`op.h:285`), and the
lexer has the text of the head when it builds it. One string per clause
is exact and needs no deparser. If that is too much memory, leave
`pattern_text` out of the first version and let a tool call
`B::Deparse` itself.

### M11. minor. Prior art: no table, and the nearest Perl precedents for the evidence rule are missing

**Section:** "Comparison with precedent".

**Problem.** The comparison is prose in an order that puts Python
ninth, and there is no table. The brief asks for tables that run XPerl
today, XPerl proposed, Python, then the rest. The individual
comparisons are accurate as far as I can tell from memory. What is
missing is the existing Perl answer to "is this package a class":
`Class::Load::is_class_loaded`, which Class::MOP also exposes, treats a
package as loaded when it has a `$VERSION`, a non-empty `@ISA` or any
sub, and `Class::Inspector` offers `loaded`, `methods` and
`subclasses` over plain packages. Those are the heuristics the evidence list replaces,
and Stevan will know them.

**Fix.** Add one table, rows in the brief's order, with columns for
entry point, package and class split, direct against inherited naming,
missing lookups, method ownership rule, signature and multiple-dispatch
introspection, and mutation. Add a paragraph on `is_class_loaded` and
`Class::Inspector`.

### M12. minor. Fields, classes and packages have no location

**Section:** "The whole surface", gaps.

**Problem.** `Sub` and `Clause` have `file` and `line`. `Field`,
`Package` and an ADJUST block's owner do not. The plan's own clients, a
REPL command that describes a class and the diagnostic tooling, will
want to say where a field or a class was declared.

**Fix.** Add it to the gap list with its cost, since a pad name holds
no line today, and decide whether it is in the first version.

### M13. minor. The only way to name a sub for `meta_sub` creates it

**Section:** "Subs", "Errors".

**Problem.** `meta_sub` takes a code reference, and `meta_sub('name')`
throws. The natural spelling, `meta_sub(\&No::Such::f)`, creates the
stash and a stub before the builtin is called, which is the side effect
principle 5 exists to prevent.

**Evidence.** `fable-probe-today.pl`: taking `\&No::Such::Pkg::f`
creates the stash.

**Fix.** Say so beside the first `meta_sub` example and point to
`meta_package('My::App')->sub('fetch')` for lookups by name.

### M14. minor. Nothing is said about stability

**Section:** M1, M12, plan of attack.

**Problem.** The two builtins enter every `use xperl` scope, and M1
notes that a file's own `sub meta_sub` is then shadowed there. The read
layer has no experimental status, while only the mutation layer gets a
warning. Seven classes and 85 method names are a large surface to
promise in one step.

**Fix.** Ship the read layer as experimental for one release, in the
way other builtins are, and record that in M1.

### M15. nit. Smaller points

- **Status.** The plan is based on `9e398b8e72`. `xperl/main` has
  moved, and D14 is withdrawn.
- **Error codes.** The hierarchy design closes the subject list, so the
  `ERROR_META_*` codes need one of its subjects, probably `Value`.
  "A caller tests for them with `find_diagnostic`" will become
  `has_condition` if that proposal lands.
- **`mro_get_linear_isa`** allocates and caches MRO data on the stash
  it is asked about. It is invisible from Perl, but principle 5 says
  "no call creates".
- **The Dog example** omits the `__ANON__` entry that the stash of a
  class holds. `symbols` should say whether it skips it.
- **Lazy registration (M12).** `XPerl::Meta::Package->can('name')` is
  false until the first mirror is made. One sentence in `perlmeta`.
- **Line of a multisub.** On the probe build the first `nextstate` of
  a file-scope multisub reports a line well after its last clause,
  which confirms gap 6.

## 3. Recommendations on the open decisions

| Item | Recommendation |
| --- | --- |
| M1 | (a). Builtins and `XPerl::Meta::*`. Mark experimental (M14). |
| M2 | (a). One `Package` mirror. The constructor should not have to guess. |
| M3 | (a). Names. A parent need not have a stash. |
| M4 | (a). One lookup that returns `undef`. |
| M5 | (a), with the consequences in M6 written down and constants handled as in M2. |
| M6 | (b) for the first version, or the compile-time `blesses` tag in M4. Not the run-time flag. |
| M7 | (a). Any evidence, roles excluded. `Carp` answering yes is what the brief's own rule gives. |
| M8 | (a). Text and facts only. Restore `always_matches` (M9) and reconsider where the text comes from (M10). |
| M9 | (a). Declarations only. |
| M10 | (a). No reverse index. |
| M11 | (a). Defer. |
| M12 | (a). Core C. The accessors need statics in `op.c` and `class.c`. |
| M13 | (a). Not now. |
| M14 | (a). Hold the stash. |
| M15 | (a). Hold the CV, or the stash and name for a compact entry (M2). |
| M16 | (a). `overloads` as a list. |
| M17 | (a). No hook. |

On the items left for Yves: leave `eq` alone, and consider dropping the
`==` overload too (M7). Keep `sub` and `method` as method names. Keep
`Method->sub` for a requirement, since a stub is a real CV. Do not add
`is_reachable` without a client.

## 4. Verification

### Verified against the probe build or the source

- A class stash holds `CONSTRUCT`, `does`, `new` and its methods. `new`
  and `CONSTRUCT` are one CV named `Dog::CONSTRUCT`. A composed method
  is named for its role (`Named::greet`), and so is a reader, which is
  XS.
- A required method makes `Named->can('speak')` true, and calling it
  dies with "Undefined subroutine".
- `builtin::is_class_object` is false for a diagnostic, and
  `builtin::package_does` exists.
- `Kid->can('hello')` and `Kid->new` add `AUTOLOAD`, `can`, `hello` and
  `new` to `%Kid::`, and a failed call adds its name.
- Compact entries for constants and `sub name;`, and the upgrade on
  `can`.
- `mro::get_isarev` lists a child of a parent that has no stash, drops
  it when `@ISA` is cleared, lists every descendant, and is empty for
  `UNIVERSAL`.
- `bless` into a missing package creates an empty stash.
- `use overload` leaves `((`, `(""` and `(+` in the stash.
- A multisub is not XS and its first line is not its first clause's. A
  later clause in another scope is refused. An async sub is an XS
  factory with an `ASYNC_BODY`.
- `B::Deparse` drops a named parameter from a signature.
- `use xperl` imports lexically: `refaddr` is not in `%main::`.
- The names the plan cites exist: `HvAUXf_IS_CLASS`, `HvAUXf_IS_ROLE`,
  `HvAUXf_IS_CLASS_SEALED` (`hv.h:156-158`), the `CvFLAGS` bits
  (`cv.h:177-190`), `op_multiparam_aux` and its named entries with
  `is_required` (`op.h:1457-1482`), `paramtest`, `header_cop`,
  `S_multisub_head_arity` and `S_multisub_finish_scope`
  (`op.c:4864, 5241`), and `xhv_class_accept_blessed`.
- `sv.c:16441-16442` sets `xhv_class_pending_roles` to NULL when a
  stash is cloned, under the comment the plan quotes. Gap 5 is real.
- `XPerl::REPL::Complete` walks stashes under `no strict 'refs'` and
  filters keys with a regex.
- There is no `pod/perlmeta.pod` to collide with.
- The labels of the `mirrors`, `phases` and `evidence` diagrams agree
  with the text, apart from `adjust_blocks` (M8). `internals` and
  `layers` were not compared.

### Refuted or corrected

- `gv_fetchmeth` at level -1 changing nothing (M1).
- The compiler not keeping `always_matches` (M9).
- The interplay section's account of the exception work (M3).

### Not verified

- Nothing proposed is built.
- The prior-art paragraphs were read against memory only. I fetched no
  source. I found no error in the Class::MOP, Object::Pad, Raku,
  Python, Ruby or Smalltalk comparisons. The details of `MOP` 0.14, of
  `meta` 0.015's signature object and of `p5-Roles-Algebra` I could not
  confirm.
- That `xhv_class_pending_roles` survives sealing, and the layout order
  of `all_fields`.
- Whether `S_multisub_head_arity` works at run time on a retained
  pattern.
- The cost of the `sv_bless` flag.
- I could not call `gv_fetchmeth` at level -1 from Perl, so M1 rests on
  the source and on the same code path at level 0.

### Probe scripts

Beside this file, run as `./perl -Ilib FILE` from the probe build:

- `fable-probe-today.pl`: the "What exists today" claims.
- `fable-probe-async-body.pl`: which CV an async body sees as itself.

## 5. Errata

Added in the cross-review. Astra's review and probe showed the
following in this review to be wrong or incomplete. The text above is
left as written. `fable-response.md` has the detail.

1. **M1, severity and list.** I rated this major and listed four side
   effects. Astra found three more. A miss writes a negative cache
   entry into an existing glob (`gv.c:1047-1050`). A valid cache hit
   returns the starting stash's cache glob and not the owner's
   (`gv.c:941-945`), so a `Method` built from it would name the wrong
   `owner`. And the call throws for a stash with no name
   (`gv.c:903-907`). The second is a wrong answer, not only a side
   effect, so blocker is the right severity. The mapping table's rule
   of skipping a whole glob that has `GvCVGEN` set also loses the
   glob's other slots, which I did not notice.
2. **M6, the fix.** I proposed to keep the plan's rules and document
   that `methods`, `all_methods` and `find_method` answer different
   questions. That is not enough. Astra's probe shows an import
   shadowing an inherited method, where a walk that filters imports
   first names the wrong winner. `all_methods` has to resolve each
   visible name as method resolution does.
3. **M7, cutting `==`.** I listed the `==` overload as a candidate to
   cut because `$a->code == $b->code` covers it. That holds for a
   `Sub` only. A `Package` or `Method` mirror has no other identity
   test once a mirror can be stale. Withdrawn.
4. **Section 1, "no blockers", and section 4.** I read past the
   plan's sentence "a body is not replaced while a reference to its CV
   exists". It is false: `undef &name` frees the body while references
   to the CV remain, so a `Signature`, `Parameter` or `Clause` mirror
   that holds a CV and an index can go stale (Astra's M2). A failed
   class definition clears the class storage in the same way.
5. **M15, the multisub line nit.** I treated the first-statement line
   as a multisub problem that confirmed gap 6. It applies to every
   sub: a plain sub's declaration line is not kept either (Astra's
   M9).
6. **M8, incomplete bullets.** The bullets on `:inherited` fields and
   on argument counts were right as far as they went. Astra's M6 and
   M7 give the full cases: one storage slot with several declarations
   and accessors, and `min_args` counting positionals only, with
   required names outside it.
