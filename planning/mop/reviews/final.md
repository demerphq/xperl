# Joint review of the MOP plan

Reviewed: `planning/mop-plan.md` and the diagrams in `planning/mop/` on
`xperl/mop` at `340f9db8f5`. Sources: `fable.md`, `astra.md`, both
responses and the probe scripts beside this file. `log.md` records how
each point was settled.

The plan numbers its open decisions M1 to M17, and this review numbers
its findings M1 onward as well. Here a bare `M3` is a finding of this
document. A decision item of the plan is written "decision M7".
"Fable M2" and "Astra M2" name findings in the two reviews.

## Summary

Keep the two entry points, one `Package` mirror and the distinction
between a binding and its code. Test passive lookup and lifetime
before choosing mirror storage. We found two blockers and seven
major issues.

1. **Write a passive resolver (M1).** `gv_fetchmeth` at level -1
   upgrades entries, writes cache entries, warns, and can return the
   wrong glob.
2. **Define what a mirror reports after its subject changes (M2,
   M3).** A CV reference does not keep a body, and a compact stash
   entry has no CV to hold.
3. **Separate local declarations from effective resolution (M4).** An
   import can hide an inherited method.
4. **Promise only what holds (M5).** Some inspection calls run user
   code or hand out writable state.
5. **Share one role enumeration with the exception work (M6).**

Defer the `blessed` flag, pattern text, general attributes and
editing. Use core registration for the builtins and mirrors. The
remaining choice is the `looks_like_class` rule (R1).

## Agreed findings

### M1. blocker. `gv_fetchmeth` at level -1 is not a read-only lookup

**Section:** principle 5, "Is it a class?", `find_method`, the
internals table, `evidence.dot`, phases 1 to 4. From Fable M1 and
Astra M1.

**Problem.** The plan uses level -1 for `find_method` and for the
`constructor`, `overload` and `destructor` evidence, and principle 5
promises that no call changes a stash. Level -1 only stops the lookup
creating a missing entry in the starting stash. It still:

1. turns a compact entry into a glob, in the starting stash and in
   every ancestor it visits;
2. writes a positive cache entry into an existing glob of that name,
   and a negative one on a miss;
3. discards a stale cache entry;
4. warns when a package in `@ISA` has no stash;
5. on a valid cache hit returns the starting stash's cache glob, not
   the owner's, so a `Method` built from it names the wrong `owner`;
6. throws for a stash with no name.

The mapping table's rule of skipping a whole glob that has `GvCVGEN`
set also loses the glob's real slots.

**Evidence.** `gv.c:889-952`, `974-988`, `1011-1025`, `1047-1050`,
`903-907`. `astra-probe-mirrors.pl`: a miss changes `Kid::cached` from
`CVGEN` 0 to nonzero with the scalar still 42, and a hit on
`Caller::greet` caches `Base::greet` beside a scalar. The level -1
path was read in C and not called. The warning was seen through `can`.

**Fix.** Write one static resolver for the mirrors. It walks
`mro_get_linear_isa` and then `UNIVERSAL`, reads each entry in place,
and returns the defining stash, the key and the slot. It ignores only
the cached code slot of a glob, including a negative entry, and
recognises compact definitions without upgrading them. It never warns.
Evidence, `find_method`, `all_methods` and completion share it. State
its boundary for `CORE::` subs and `AUTOLOAD`. Prove it before branch
1: test cold, warm and stale globs, a scalar that shares the method
name, `our $new` across a hit, a miss and a change of parent, a
missing ancestor under fatal warnings, and a compact `new`. Compare
slot types, `CVGEN`, owners and warnings before and after each query.
Update `evidence.dot`.

### M2. blocker. A CV and an index do not keep a signature, clause or field valid

**Section:** "When the program changes", the internals table,
`internals.dot`, gaps 1 to 5. From Astra M2.

**Problem.** The plan says "a body is not replaced while a reference
to its CV exists". That is false. `undef &name` frees the body
whatever references exist, and a later definition can put a different
parameter at the same index. A `Signature`, `Parameter` or `Clause`
that holds a CV and an index then points at nothing, or at the wrong
thing. A `Field` taken in `BEGIN` inside a class body has the same
problem if the definition fails and the class storage is cleared.

**Evidence.** `astra-probe-mirrors.pl` prints `held after 0 same CV 1`.
`pp.c:1099`, `pad.c:327-374`, `class.c:2432-2464`, `hv.c:2670-2673`.

**Fix.** `Sub` stays a live view of its CV. A child mirror
(`Signature`, `Parameter`, `Clause`, `Field`) copies its description
when it is made, so it describes the declaration as it was and cannot
go stale. Copy the data behind names and locations too. A saved
index into a freed pad or optree would defeat the copy. A link such
as `Clause->sub` still returns a live Sub. Document that distinction.
This needs no generation counter on `CV` for reading the copy.
If a later client needs a live child, check a generation token on
each access and report stale children. An index check alone fails. State what `==` means for two copies taken before and after a
redefinition. Before choosing storage, test undefining a signed
sub, refilling a stub, a failed class definition and a cloned mirror.

### M3. major. Compact stash entries make `subs` mutate and `methods` unstable

**Section:** principle 5, "Packages and namespaces", decisions M5 and
M15, internals table. From Fable M2, revised by Astra's response, with
the `symbol('&PI')` case from Astra M4.

**Problem.** Principle 5 has one exception: a `Sub` mirror of a
constant or forward declaration upgrades the entry. `subs` returns a
`Sub` for every code symbol, so one call upgrades every constant in a
package. `methods` on a plain package filters by the stash of each CV,
and a compact constant has no CV, so the same constant is listed or
not according to what ran earlier.

**Evidence.** `fable-probe-today.pl`: `PI` is a scalar reference in
the stash, `LIST` an array reference and `later` the string `-1`.
After `K->can('PI')` the entry is a glob.

**Fix.** A constant or a declaration in a package is its own, before
and after an upgrade, in both `subs` and `methods`. A mirror of a
compact entry holds the stash, the key and the compact value itself,
and answers `name`, `package`, `is_constant` and `has_body` from them
without upgrading. Holding only the stash and the key is not enough:
if `PI` is replaced, the saved mirror's `code` must never return the
replacement. `code` materialises the sub only while the entry is still
the one the mirror saw, and otherwise reports a stale binding. An
upgrade keeps the same value SV
(`fable-probe-constant-identity.pl`, `gv.c:549-551`), so a constant
can be recognised after an intervening upgrade. A `sub name;`
placeholder has no such identity, and the plan must say what its
mirror reports then. The stash write at `code` is the one documented
exception to principle 5. Test an intervening upgrade alone,
separately from a replacement.

### M4. major. `all_methods` must resolve names as method resolution does

**Section:** "Classes, roles, methods and fields", decision M5, the
REPL migration. From Astra M3 and Fable M6.

**Problem.** `methods`, `all_methods` and `find_method` answer three
different questions, and one answer is wrong. If `Kid` imports
`Source::f` over `Parent::f`, `Kid->f` runs the import. A walk that
filters imports and then visits parents reports `Parent::f`.
`find_method('can')` returns a method that `all_methods` does not
list, since `mro` does not include `UNIVERSAL`. On a plain package the
ownership rule also leaves out methods installed from another package
by Role::Tiny, Moo or a mixin, so "`origin ne owner` marks an import"
cannot be observed through `methods`. And once a stash entry is an
alias, `Sub->name` reports the sub's own name, not the key.

**Evidence.** `astra-probe-mirrors.pl` (`Kid->f` returns "source").
`lib/XPerl/REPL/Complete.pm:136-144` scans defined code slots today.

**Fix.** `methods` keeps decision M5 (a) for a package's own
declarations, with its false negatives for installed methods written
down. `all_methods` collects the visible names and resolves each as
`find_method` would, imports and `UNIVERSAL` included. Resolve before
filtering. A `Method` keeps the key it was found under. Say how a
requirement appears. Show `find_method` giving owner and origin for a
mixin, and `symbols('&')` with `sub($name)` for every local spelling.
Do not add a listing option yet: a differing origin cannot tell an
import from a composition. The completer must list the same winner a
user can then inspect.

### M5. major. Some inspection calls run user code or hand out writable state

**Section:** principles 5 and 6, `symbols`, `attributes`, `version`,
`pattern_text`, gap 4, decision M8. From Astra M4, Fable M10 and the
`attributes` part of Fable M7.

**Problem.**

- `attributes` goes through `attributes::get`, which calls the
  package's `FETCH_CODE_ATTRIBUTES`
  (`ext/attributes/attributes.pm:94-105`, and `attributes custom
  callbacks 1` in the probe).
- `pattern_text` loads `B::Deparse` on first use, which can run an
  `@INC` hook and puts a large optional module behind a core class,
  for text whose spelling is not promised.
- `symbol('$VERSION')` returns a reference the caller can assign
  through, and principle 6 says the read layer "has no way to change
  the program". `$VERSION` can be tied.
- Enumerating with `hv_iterinit` resets the stash's iterator, which
  restarts a program's own `each %Pkg::` loop (`hv.c:1990-2001`).

**Fix.** Promise that enumeration and static metadata never invoke
user code. Return core attributes only. Leave `pattern_text` out of
the first version: keep the structured clause facts, and let a tool
call `B::Deparse` itself. A header COP locates a clause and cannot
recover its tokens after a source filter or a string eval, and keeping
the source text costs every clause. Reword principle 6 to say that a
returned reference keeps its normal powers. Document which requests
for a code handle materialise an entry (M3). Say whether `version`
runs `FETCH`. Save and restore the iterator, or walk the buckets, and
test an active `each` during enumeration.

### M6. major. The plan and the exception design disagree about roles

**Section:** "Interplay with the exception work", `roles`,
`all_roles`. From Fable M3 and Astra M8.

**Problem.** The plan expects the exception work either to make
diagnostic classes into roles or to be replaced by a descendant scan.
The exception design does neither. Diagnostic classes stay plain
packages, and a kind such as `XPerl::Kind::Timeout` is recorded in a
generated registry that `does` consults. `roles` and `all_roles` read
the class aux structure, so for a diagnostic class they are empty
while `does` is true. A package can also inherit from a registered
class without being registered. The section still describes D14 as
open and a `Diagnostic(...)` predicate as a client. D14 was withdrawn
in `b6682bd7a3`.

**Fix.** Define `roles` and `all_roles` by the answer `does` gives,
not by the storage. One core iterator enumerates direct native
compositions and direct registry assignments, and `roles` uses it.
`all_roles` is built with the inheritance and composition rules of
nominal `does`, so a transitive match need not be a direct
assignment. The registry stays authoritative for code and role
validation. A kind is a role, and a diagnostic class keeps its
declared kind: membership gives it no native layout. Rewrite the
section against the proposal as it stands and remove the predicate
from the clients. Test a core timeout, a module catalog class, and an
unregistered subclass that has the ancestry without the role. Keep
this dependency out of phase 1. The joint exception review has the
other half as its X11.

### M7. major. A name with no stash cannot be asked, and a stale `Package` answers for its successor

**Section:** "Is it a class?", decisions M7 and M14, `subclasses`,
`all_packages`. From Astra M5 and two bullets of Fable M8.

**Problem.** `mro::get_isarev('Ghost::Parent')` knows a child while
`Ghost::Parent` has no stash, so `meta_package` returns `undef` and
the predicate the brief asks for cannot be put to that name. In the
other direction, `subclasses` reads `PL_isarev`, which is keyed by
name (`mro_core.c:520-544`). A mirror pinned to a replaced stash
would report the descendants of whatever package now has the name.
Method lookup also needs a named stash (`gv.c:903-907`).

**Fix.** A missing package still returns `undef`. Add no name-level
predicate. Put the exact `mro::get_isarev` fallback in the public
example in `perlmeta`. With `use mro ();` and a missing package,
`!!@{mro::get_isarev($name)}` tests for descendants. The probe
returned true for Ghost::Parent and left Ghost:: absent.

For a mirror that is no longer current,
distinguish answers read from its own slots from live queries by
name, and reject the second kind with a specific diagnostic. An
identifiable stash with no name can be inspected by identity and has
no name or current binding. An unblessed reference that is not a
stash is rejected. If recursive enumeration stays, visit each stash
once by identity and record other names as aliases. Test a cycle and
a diamond with two names for one stash.

### M8. major. Field identity depends on the class it is viewed from

**Section:** `fields`, `all_fields`, `Field`, gap 5. From Astra M6 and
a bullet of Fable M8.

**Problem.** A declaring stash and a field name cannot say whether a
field is inherited in the view being asked. One storage slot can have
several declarations, each with its own accessors: an inherited alias
with a reader and a writer, and an inherited role field
(`t/class/inherited_fields.t:27-40,91`). Layout is relative to a
consumer (`class.c:869-928,3645-3654`).

**Fix.** A `Field` records the viewing class, the declaring class and
the storage owner as separate facts. `fields` returns a local
`:inherited` declaration as an alias with its local accessors.
`all_fields` lists each physical slot once, in layout order,
deduplicated by storage slot in the viewed layout. Sealing skips
inherited aliases when allocating indices (`class.c:3658–3678`).
Two declarations of one slot must collapse, while distinct private
fields of the same name stay separate.
Say whether `is_inherited` means an explicit
alias or a parent's slot seen from a child. Report whether a
generated accessor is a reader, a writer or both. Test those examples
and a role diamond in a child thread. Copying the pending roles when
a stash is cloned (gap 5, `sv.c:16442-16445`) is needed and does not
settle this.

### M9. major. `min_args` and `max_args` are positional, and clause arity has two unknowns

**Section:** "Signatures", "Multisub clauses". From Astra M7 and a
bullet of Fable M8.

**Problem.** `min_args` counts mandatory positionals
(`op.c:19316-19320`). `sub named (:$key)` rejects zero arguments,
accepts two and accepts four, with no slurpy parameter. Named pairs
are handled apart (`pp.c:9356-9410,9466-9478`). The plan does not say
whether a `method`'s invocant counts. For a clause,
`S_multisub_head_arity` gives a structural bound, not whether a guard
succeeds.

**Fix.** Name or document the bounds as positional, counting
caller-supplied arguments and excluding the invocant. Expose the
required names separately, so a finite positional maximum keeps its
meaning beside named arguments. Give the example of one required
named pair and no positionals. For a clause, distinguish an unknown
arity from an open upper bound. Distinguish a declared predicate from
the deprecated implicit `$subject` convention
(`pp_ctl.c:11427-11445`). Reuse the signature walk at
`pp_ctl.c:11448-11465` after testing prologues and async bodies. Test
a method on a consumed role and an async multi method through both
the binding and the factory.

### M10. minor. An async body and its factory are two CVs

**Section:** "Subs", "Mirror identity", gap 1. From Fable M5, with
Astra's fix.

**Problem.** `meta_sub(\&fetcher)` receives the XS factory and looks
through it. Inside the body `__SUB__` is the body CV. The plan does
not say what `meta_sub(__SUB__)` returns.

**Evidence.** `fable-probe-async-body.pl`. The factory owns the body
(`run.c:1502-1517,1644-1649`) and nothing points back.

**Fix.** Do not normalise. `code` is the CV that was supplied, and
the two mirrors are not `==`. A mirror of the factory follows it to
the body for source and signature facts. A mirror of the body answers
for itself, and the plan says how a caller tells the two apart and
that a body reference is not the public task factory. A strong reverse link
would be a reference cycle, and a lookup by name can find a later
definition and fails for anonymous code. Test a retained body after
the public name is rebound.

### M11. minor. The `blessed` flag is the weakest evidence and the only new state

**Section:** "Is it a class?", decision M6. From Fable M4 and Astra's
decision M6.

**Problem.** The flag records history, so a tool that asks before the
program has built an object gets a different answer from one that
asks after. XS code that sets `SvSTASH` directly never sets it. It
adds a write to `sv_bless` for every object.

**Fix.** Decision M6 (b): no flag and no `blessed` tag in the first
version. Do not substitute a compile-time mark on the package where a
`bless` op is compiled. A factory in `A` can `bless {}, 'B'`, and the
mark would credit `A` whether or not the op ran.

### M12. minor. The surface is larger than "minimal", and the cut rule is uneven

**Section:** "The whole surface", principle 7. From Fable M7, revised
by Astra's response.

**Problem.** The surface is two builtins and 85 methods. The plan
leaves out `can`, `isa` and `mro::get_mro` "because something else
already does the job" and then includes `version`, `attributes` and
others that also repeat an existing answer.

**Fix.** State one rule. The mirrors include a link from one mirror
to the next, and a fact whose existing equivalent would run user
code, change a representation or lose the identity of a binding. By
that rule defer `version`, general `attributes` (M5), `has_evidence`
and recursive namespace enumeration. Keep `prototype`. On the probe
build, `prototype("K::PI")` turned a compact scalar reference into a
glob (`pp.c:408–438` calls `sv_2cv`). Read it in place instead.
Keep `Clause->sub` and the clause location for source tools.
Keep `==` because comparing `code` can
force an upgrade and cannot tell two `Method` bindings of one CV
apart, as `new` and `CONSTRUCT` in a class are. Specify `==` for each
mirror kind, including owner and key for a `Method`. Leave `eq`
textual.

### M13. minor. Unspecified answers

**Section:** API sketch. From Fable M8, with Astra's answers, and the
scalar-context point of Astra M10.

**Fix.** State each of these, with a TODO test in the branch that
adds the method.

- `adjust_blocks` returns `Sub` mirrors in declaration order. Say
  whether composed blocks are included.
- Every plural has a defined scalar-context answer. The ADJUST example
  assumes a count.
- `symbols` identifies an IO handle or a format by slot kind and glob
  name.
- `is_sealed` is false for a plain package.
- `symbols` says which slots of the class stash's `__ANON__` entry
  count as a user declaration.
- Field, argument-count, unnamed-stash and alias answers are in M7,
  M8 and M9.

### M14. minor. Declaration lines are not kept, for any sub

**Section:** "Subs", gap 6, "The whole surface". From Astra M9, Fable
M12 and a nit in Fable M15.

**Problem.** The plan promises "the line of the declaration". A CV
keeps a file and no line. The first COP of `where`, declared on line
43, says 45, and a multisub's says a line after its last clause.
`Field` and `Package` have no location at all.

**Fix.** For the first version promise the first executable
statement, or `undef` when there is none. Widen gap 6 to cost
declaration locations for subs, clauses, fields and classes together.
An ADJUST block's location is its `Sub`'s. Do not promise one
declaration position for a plain package, which can be reopened in
many files. Test multi-line declarations, empty bodies and `#line`
directives.

### M15. minor. Delivery order, a diagram and an example

**Section:** plan of attack, `mirrors.dot`, "Multisub clauses". From
Astra M10.

**Problem.** Branch 1 delivers `sub` and `subs`, which return `Sub`
mirrors that branch 2 adds. `mirrors.dot` omits the stash reference
from `meta_package`'s inputs. The clause example uses `$c` after the
`for my $c` loop that declares it.

**Fix.** Move `sub` and `subs` to phase 2 and the counts into the
loop, and correct the diagram. Put the resolver tests of M1 before
the REPL conversion. Leave phase 9 out of the delivery commitment.

### M16. minor. Prior art: no table, and the Perl precedents for the evidence rule are missing

**Section:** "Comparison with precedent". From Fable M11, with Astra's
scope.

**Problem.** The comparison is prose with Python ninth. The brief
asks for tables that run XPerl today, XPerl proposed, Python, then
the rest. `Class::Load::is_class_loaded` and `Class::Inspector` are
relevant Perl precedents for discovery and are missing.

**Fix.** Add one short table in the brief's order on discovery,
ownership and passive inspection, not a feature inventory. Add a
paragraph on the two modules. `is_class_loaded` asks whether a module
looks loaded, which a versioned utility package satisfies, and that
is the difference to draw. Adopt Python's qualification for
`inspect.getmembers_static`, that a static lookup can return a
different set from a dynamic one.

### M17. minor. The natural way to name a sub for `meta_sub` creates it

**Section:** "Subs", "Errors". From Fable M13.

**Problem.** `meta_sub(\&No::Such::f)` creates the stash and a stub
before the builtin runs (`fable-probe-today.pl`).

**Fix.** Say so beside the first `meta_sub` example and show the
guarded lookup:

```perl
my $pkg = meta_package('My::App');
my $sub = $pkg && $pkg->sub('fetch');
```

### M18. minor. Decide how experimental builtins become available

**Section:** decisions M1 and M12, plan of attack. From Fable M14 and
Astra's response.

**Problem.** The two builtins enter every `use xperl` scope, where
they shadow a file's own `sub meta_sub`. The read layer has no
experimental status. Seven classes and 85 names are a large promise
to make in one step.

**Fix.** Ship the read layer as experimental, with explicit lexical
opt-in at first. Test a file-local `meta_sub` before the builtins
join the `xperl` bundle. A warning does not undo the change in
resolution. Record this under decision M1.

For decision M12 take (a). Register the two entry points in core
and register mirror methods on first use, without requiring a module.
Factor the helpers in `class.c`, `op.c` and `pp_ctl.c` behind a private
interface. Core files can share helpers without promising an API to
extensions. Test the first fully qualified builtin call with an
`@INC` hook that dies, before any lexical import.

An XS extension could load at explicit opt-in, keeping its wrapper
code separate from the interpreter. That leaves a fully qualified
builtin called before import without its classes. A statically linked
extension can have a preinstalled bootstrap
(`lib/ExtUtils/Embed.pm:111–118`, `dist/XSLoader/XSLoader_pm.PL:40–44`).
The probe build's `perlmain.c:148–158` registers only DynaLoader
there. Requiring an extension at first inspection can run user code,
as M5 explains. The builtin contract should work in both builds.

### M19. nit. Smaller points

From Fable M15 and Astra's response.

- **Status.** The plan is based on `9e398b8e72`. `xperl/main` has
  moved.
- **Error codes.** The `ERROR_META_*` codes need a subject from the
  closed list of the hierarchy design. Callers will test them with
  `has_condition` if that proposal lands.
- **Principle 5** says "no call creates". `mro_get_linear_isa` caches
  MRO data on the stash. Distinguish private caches from observable
  slot writes, warnings and iterator changes.
- **Lazy registration.** `XPerl::Meta::Package->can('name')` is false
  until the first mirror is made. One sentence in `perlmeta`.
- **Review notes, "Clauses were cut back".** `always_matches` stays
  cut. The note should say why: `dispatch_pattern_aux` has the member
  (`op.h:293`) and nothing writes it. The answer a tool wants is
  computed in `S_multisub_shadowing_clause` and not stored.

## Decision items

| Item | Joint recommendation |
| --- | --- |
| M1 | (a), builtins and `XPerl::Meta::*`. Experimental, opt-in first (M18). |
| M2 | (a), one `Package`. |
| M3 | (a), names. |
| M4 | (a), `undef` for absence. A stale mirror or a malformed request is an error (M2, M7). |
| M5 | (a) for `methods`. `all_methods` resolves effective names (M4). Constants as in M3. |
| M6 | (b), no flag (M11). |
| M7 | R1. |
| M8 | (a), facts only. No `pattern_text` and no `always_matches` in the first version (M5, M19). |
| M9 | (a), declarations only. |
| M10 | (a), no reverse index. |
| M11 | (a), defer. A lexical sub can be inspected through a reference. |
| M12 | (a), core accessors and mirror registration. No module load at first inspection (M18). |
| M13 | (a), not now. |
| M14 | (a), hold the stash, and reject live name queries on a stale mirror (M7). |
| M15 | (a), hold the binding. A compact entry holds its value (M3). Children copy (M2). |
| M16 | (a), `overloads` as a list. Test named, inherited and fallback handlers. |
| M17 | (a), no hook. |
| `eq` | Leave it textual. Keep `==`, specified per mirror kind (M12). |
| `sub`, `method` | Keep the names. |
| `Method->sub` for a requirement | Return the stub's mirror. |
| `is_reachable` | Not without a client. |

## Open for Yves

### R1. Decision M7: does a `new` method alone make a package look like a class?

**Yves, 2026-12-15:** (a), any evidence, if it can be made to work, though he is open to being persuaded otherwise. Stevan's view is welcome here.

**Agreed.** A role answers no. The `blessed` tag is gone (M11), so
option (b) is `declared`, `isa` and `subclassed`, and option (c) is
`declared` alone. `class_evidence` reports every fact under either
rule.

**Fable: (a), any evidence.** A simple hand-written class can have
none of the three tags (b) keeps:

```perl
package Counter;
sub new { bless { n => 0 }, shift }
sub inc { $_[0]{n}++ }
```

Under (b) it is not a class until something inherits from it, and a
class that is loaded and not yet used is exactly what a REPL or a
documentation tool is asked about. Fable expects few false positives from
functions called `new` that do not construct. `overload` and `destructor`
are strong evidence that (b) also discards. The `Exporter` false
positive is common to both rules.

**Astra: (b), declared or live inheritance evidence.** It is the
brief's rule as written: the package "has an `@ISA` or is the target
of one". A function named `new` is weak evidence, and a utility
module that exports or defines `new` is enough to make (a) answer
yes for a package nobody uses as a class. A judgement should rest on
relationships the interpreter maintains. The other facts are
reported separately, and a caller who wants the broader test can ask
for it.

**What each would accept.** Astra accepts the broader test being
available to callers. Fable accepts (b) if the documentation shows
the `Counter` case answering no and how to ask the wider question.
Under (b), show the broader test with a nonempty `class_evidence`
list after excluding roles. `has_evidence` stays deferred under
either rule (M12), because the list answers the same question.

**Recommendation.** None joint. It turns on what the brief's
parenthesis meant: the definition, which gives (b), or two examples,
which gives (a). Yves wrote it.

## Not verified

- Nothing proposed is built. The resolver, the lifetime rules and the
  mirror answers above are design recommendations. Cloned mirrors
  were not tested.
- `gv_fetchmeth` at level -1 was not called. M1 rests on the source
  and on the same path at level 0 through `can`.
- Whether `S_multisub_head_arity` works at run time on a retained
  pattern.
- That `xhv_class_pending_roles` survives sealing, and the layout
  order of `all_fields`.
- The cost of the `sv_bless` flag, and every other cost.
- What a mirror of a `sub name;` placeholder can report after the
  placeholder is replaced (M3).
- Whether a role can be created from C at bootstrap (M6, and X11 of
  the exception review).
- The prior-art prose was read against memory by Fable. Astra cites
  the Python `inspect`, Ruby `Method`, Class::Load and
  Class::Inspector documentation. The details of `MOP` 0.14, of
  `meta` 0.015's signature object and of `p5-Roles-Algebra` were not
  confirmed, nor every historical MOP attribution.
- The `internals` and `layers` diagrams were not compared with the
  text.

## Applied

The following IDs are findings in this review. Section names and
decision numbers refer to the [revised plan](../../mop-plan.md).

| Finding | Sections changed |
| --- | --- |
| M1 | Principles 5–6, What exists today, Static resolution, Mapping onto internals, gap 4 and tests before branch 1 |
| M2 | Principle 3, Mirror identity, When the program changes, Mapping onto internals and lifetime tests |
| M3 | Packages and namespaces, Subs, When the program changes, gap 4 and decisions M5 and M15 |
| M4 | Static resolution, Classes, roles, methods and fields, decision M5 and branch 4 |
| M5 | Principles 5–6, Packages and namespaces, Subs, Multisub clauses, The whole surface and Layers |
| M6 | Classes, roles, methods and fields, gap 5, Interplay with the exception work and branch 5 |
| M7 | Packages and namespaces, Is it a class?, When the program changes, decisions M4 and M14 and branches 1 and 3 |
| M8 | Classes, roles, methods and fields, Mirror identity, The whole surface and branch 5 |
| M9 | Signatures, Multisub clauses, Subs, gaps 1–3 and branches 6–7 |
| M10 | What exists today, Subs, Mirror identity and branch 2 |
| M11 | Is it a class?, decisions M6 and M7, branch 3 and the evidence diagram. M7 follows Yves's preference for (a) and keeps (b) for discussion |
| M12 | The whole surface, Mirror identity, decisions M8 and M10 and Review notes |
| M13 | Principle 9, Packages and namespaces, Classes, roles, methods and fields and branches 1, 3 and 5 |
| M14 | Subs, Multisub clauses, Mapping onto internals, gap 6 and branch 2 |
| M15 | Multisub clauses, Plan of attack and the mirrors and phases diagrams |
| M16 | Comparison with precedent and Sources |
| M17 | Subs and Packages and namespaces |
| M18 | The proposal in brief, API sketch, Layers, decisions M1 and M12 and branch 1 |
| M19 | Status, Principles, Errors, Interplay with the exception work, decision M12 and Review notes |

The evidence, internals, layers, mirrors and phases diagrams have
matching Graphviz sources and SVGs. This applies the review to the
plan only. The proposed interfaces still need implementation tests.

### Fixes from Fable's check

The numbers below refer to [the check of 1e7495f001](apply-check-fable.md).
All thirteen points are accepted.

1. **M8.** The field example and surface table expose `viewing_class`
   and `storage_owner` alongside `origin`. Branch 5 tests all three.
2. **M1, M7.** Static resolution and When the program changes specify
   a diagnostic for MRO and reverse index queries on stale or unnamed
   stashes. Test both before branch 1. Local reads remain available.
3. **M13.** Branch 3 tests `is_sealed` on a plain package.
4. **M19.** Errors identifies the proposed hierarchy and its branch.
5. **Decision M7.** Restored Yves's condition, the case for relying
   on interpreter-maintained relationships, the broader test under
   (b) and the reason for dropping (c).
6. **M9.** Signatures and branch 6 leave both slurpy maxima open.
   On threaded 5.45.6 at `a7eca9b923`, `sh(1, k => 1, k2 => 2)`
   bound both pairs in `sub sh ($a, %rest)`. An even tail is still
   required.
7. **Not verified.** Restored the limits of the prior-art search.
8. **M15.** The brief points to the optional editor and decision M13.
   Editing stays outside the delivery order.
9. **Review notes.** Restored the reasons for omitting an extra
   method origin field and `Field->sigil`.

The four smaller corrections mark the IO and FORMAT spellings as
provisional, restore the evidence diagram's label, fix the MOP
comparison's opening transition and identify the specific change
on main in the status paragraph.
