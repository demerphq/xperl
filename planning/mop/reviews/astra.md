# Independent review of the XPerl MOP plan

## Summary

Keep the two entry points, one Package mirror and the distinction
between a binding and its code. That gives the REPL and ordinary Perl
programs a useful first release. I would settle three contracts first.

1. Make static lookup genuinely passive, including on an existing glob.
2. Give mirrors a defined answer when a CV loses its body or a class
   fails to seal. Holding a reference does not freeze either one.
3. Separate local declarations from effective resolution. An import
   can hide an inherited method even when omitted from the local list.

Defer editing, historical blessing evidence and deparsing. Prototype
the lookup and lifetime rules before promising the rest of the API.

## Findings

Line numbers refer to `planning/mop-plan.md` and core at `340f9db8f5`.
Finding IDs here are separate from the plan's decision numbers.

### M1 · blocker · Principles 5, evidence, mapping, phases 1–4

`gv_fetchmeth` at level -1 is not a read-only resolver. In `gv.c:889–930`
the level prevents creation of a missing local key. At 935–951 it can
still inflate an existing compact entry or evict a stale CV. At
1011–1025 and 1030–1049 it can populate an existing glob with a
positive or negative cache entry. A cache hit at 941–945 can even
return the local cache glob instead of the owner's glob. Missing
ancestors can warn (971–988). Comparing stash keys misses these changes.

The probe uses ordinary `can` to build realistic cache entries. A miss
changes `Kid::cached`'s CVGEN from zero to nonzero with the scalar still
42. A hit on `Caller::greet` caches `Base::greet` beside a scalar.
Skipping a whole glob as proposed at line 614 loses genuine symbols.
The level -1 finding comes from C, not from calling `can`.

Factor out a static lookup over the linearization and UNIVERSAL.
Return the defining stash, key and slot. Ignore only the cached code
slot, even for a negative entry. Recognize compact definitions in place.
Test cold, warm and stale globs, a scalar sharing the method name,
a missing ancestor under fatal warnings, and a compact `new`. Compare
slot types, CVGEN, owners and warnings before and after each query.
Use the same path for evidence and completion. Update `evidence.dot`.

### M2 · blocker · When the program changes, internals, gaps 1–5

Lines 549–566 and `internals.dot` assume that a CV plus an index keeps
a parameter or clause valid. The probe prints `held after 0 same CV 1`
after `undef &held`. See `pp.c:1099` and `pad.c:327–374`. An inactive
CV can lose its optree with live references. A later body might even
have a different parameter at the same index. The same issue applies
to a field seen in BEGIN if class construction fails and clears the
auxiliary storage (`class.c:2438–2464`, `hv.c:2670–2673`).

Keep Sub live. For children either capture immutable descriptions or
hold a generation token and reject stale access with a specific
diagnostic. Checking the index alone misses replacement at equal
arity. Revalidate after callbacks. Try undefining a signed sub,
refilling a stub, a failed class definition and a cloned mirror before
building the XS layer. Define equality for these generations too.

### M3 · major · Methods, M5 and REPL migration

Lines 478–496 leave a shadowing case unresolved. In the probe, Kid
imports Source::f over Parent::f. `Kid->f` returns "source". Filtering
imports before walking parents gives a convincing but wrong
`Parent::f`. The current completer scans defined code slots
(`lib/XPerl/REPL/Complete.pm:136–144`), so switching it blindly changes
what users see. Once a stash entry is an alias, `subs` also loses the
local spelling since Sub reports its own name (lines 310–315).

Use `methods` for direct declarations by the proposed heuristic.
For `all_methods`, collect visible names, then resolve each as
`find_method` would, including imports. Specify UNIVERSAL inclusion
and how requirements appear. Preserve the local key on Method.
A user should be able to complete a name and inspect the same winner.
For all local spellings use `symbols('&')` and `sub($name)` together.

### M4 · major · Principles 5–6, symbols, attributes and pattern text

The inspection promise covers several calls that run code or expose
writable state. The probe's `attributes::get` invokes a user hook once
(`ext/attributes/attributes.pm:94–105`). Loading B::Deparse can run
an @INC hook. A reference from `symbol('$VERSION')` permits assignment
through it. `symbol('&PI')` cannot return an actual code reference to
a compact constant while guaranteeing the entry stays compact
(lines 63–70, 185–214, 327–329, 386–393, 614–615, 705–717).

Promise that enumeration and static metadata never invoke user code.
Return core attributes only. Leave custom attributes and pattern
rendering to explicit opt-in helpers. Document materialization for
every code-handle request and that returned references retain normal
Perl powers. Specify tied VERSION handling. Exercise an active `each`
during enumeration too. `hv_iterinit` resets the iterator, and
`hv.c:1990–2001` shows why a caller may need to preserve it.

### M5 · major · Class evidence, M7 and M14

A graph vertex can be a name with no stash. The probe has no Ghost
stash, but `mro::get_isarev('Ghost::Parent')` knows Child. The plan
acknowledges this at 264–283, yet the requested predicate cannot be
asked of that target. The opposite problem occurs after replacement.
A mirror pinned to the old stash must not report descendants acquired
by the new package. The reverse index uses effective names
(`mro_core.c:520–544`), and method lookup requires a named stash
(`gv.c:903–907`).

Keep absent package lookup returning undef. Offer a name-level
predicate for this case or give the exact fallback using
`mro::get_isarev` in the public example. For a stale package distinguish
local slots from live name queries. Reject the latter explicitly.
Visit stashes by identity when recursing, including aliases other than
`main::main::`. Test a cycle and a diamond with two names for one stash.

### M6 · major · Field identity, layout and role origin

A declaring stash and field name cannot say whether the field is
inherited in the view being queried (lines 444–458, 553, 588).
`t/class/inherited_fields.t:27–40,91` includes inherited aliases with
their own accessors and a role field. `class.c:869–928,3645–3654`
resolves aliases and assigns layout relative to a consumer. The parent
and child can describe the same storage through different declarations.

Record the viewing class and declaration separately. Enumerate physical
slots once in layout order. Let local `field` return an alias with
its local accessors and original storage owner. Specify whether
`is_inherited` refers to an explicit alias or merely viewing a parent
slot. Test those examples and role diamonds in a child thread.
Duplicating pending roles at `sv.c:16442–16445` is necessary but does
not settle field identity.

### M7 · major · Signatures, clauses and predicates

`min_args` in `op.c:19316–19320` counts mandatory positionals.
For `sub named (:$key)` the probe rejects zero arguments, accepts
two and accepts four with the last value winning. An odd tail fails.
There is no slurpy parameter. `pp.c:9356–9410,9466–9478` handles
named pairs separately. The predicate checker already declines a
simple count test for named parameters (`pp_ctl.c:11469–11483`).

Specify positional bounds as such, expose required keys and say
whether counts exclude the invocant. For clauses distinguish unknown
arity from an open upper bound. `op.c:4864–4891` computes a structural
bound, not whether a guard succeeds. Reuse the signature walk in
`pp_ctl.c:11448–11465` after testing prologues and async bodies.
Distinguish a declared predicate from the deprecated implicit
`$subject` convention (11427–11445). Test a method on a consumed role
and an async multi method through both the binding and factory.

### M8 · major · Exception client and roles

Lines 869–884 suggest replacing the diagnostic registry with a
descendant scan. The exception proposal at `e8b6087a29`, §§5.4 and
6.5, instead gives ordinary registered packages nominal roles and
checks targets against a registry. A package can inherit without
registering a code. Conversely `all_roles` as mapped at line 620 reads
native class storage and misses those registry memberships.

Keep the registry authoritative for code and role validation. Make
the nominal membership queries and the mirror share the enumeration
behind `does`. Test a registered timeout and an unregistered subclass
that has only ancestry. Keep this dependency out of phase 1.

### M9 · minor · Source lines, gap 6

`where` starts at probe line 43. The first COP says 45. The multi
starts at 64 and its first state says 66. Gap 6 handles the latter
but the same first-COP approximation cannot deliver the declaration
line promised at 317–321 for plain subs. Either retain the parser's
location or promise a first executable location and allow undef.
Test multiline declarations, empty bodies and #line directives.

### M10 · minor · Surface, diagrams and delivery order

`mirrors.dot` omits stash references from the input list at line 212.
The namespace phase promises Sub results before phase 2 supplies Sub.
The clause example uses lexical `$c` outside its loop at line 378.
Move the counts into the loop, move `sub` and `subs` to phase 2,
and settle scalar context for plurals (the ADJUST example assumes a
count). Say whether `adjust_blocks` includes composed blocks. Put
the static resolver tests before REPL conversion. Leave phase 9 out
of the delivery commitment.

## Decisions

Numbers below refer to the plan's open items.

| Item | Recommendation and reason |
| --- | --- |
| M1 | (a) Two builtins and XPerl::Meta. Test lexical name collisions before automatic export. |
| M2 | (a) One Package. Declaration kind can change during compilation. |
| M3 | (a) Return names. Some parents have no stash. |
| M4 | (a) Undef for absence. Reject malformed requests and stale children distinctly. |
| M5 | (a) for local methods. Resolve effective names including imports to avoid false winners. |
| M6 | (b) Defer history. A sticky bit misses direct XS blessing and adds a write for every object. |
| M7 | (b) Start with declared and live inheritance evidence, excluding roles. A function named new alone is weak evidence. Expose the other facts separately. |
| M8 | (a) Structural summaries first. Make text an optional deparser operation. |
| M9 | (a) Declarations only. Keep the existing instance snapshot for values. |
| M10 | (a) Defer the reverse role index until a client needs it. |
| M11 | (a) Accept lexical coderefs. Scope enumeration is a different facility. |
| M12 | Core accessors, (b) XS mirrors unless a measured bootstrap need favours (a). Static helpers need factoring either way. |
| M13 | (a) Defer edits. The inspection clients need no editor. |
| M14 | (a) Pin the stash. Detect stale name queries as in finding M5. |
| M15 | (a) Pin the binding. Define what survives undefinition separately. |
| M16 | (a) List local operators. Test named, inherited and fallback handlers. |
| M17 | (a) No describer hook. It would execute package code during inspection. |

For the four extra questions at 1190–1205, leave `eq` textual and
specify `==` by mirror kind and identity, including owner and key for
methods. Keep `sub` and `method` for symmetry. Return the actual stub
for requirements so source tools can inspect it. Defer reachability
until a client can use the compiler's necessarily partial answer.

## Verification and limits

I ran [the probe](astra-probe-mirrors.pl) from
`topic/multi-unreachable-clause` at `a7eca9b923` with threaded 5.45.6.

```sh
(ulimit -Sv 1572864 && ulimit -St 900 &&
 timeout 15 ./perl -Ilib ../mop/planning/mop/reviews/astra-probe-mirrors.pl)
```

Confirmed the missing parent, alias and cache cases above. The composed
method reports R::supplied, a role requirement is visible to can,
new and CONSTRUCT share a CV, and an async method has an XS factory
with a B::CV body. The probe refutes the lifetime and line guarantees
inferred from today's structures. I inspected the class, MRO, glob,
pad, signature and cloning paths. I did not build mirrors, call the
level -1 path from XS, measure costs or test cloned mirrors.

[Python's static inspection](https://docs.python.org/3/library/inspect.html#inspect.getmembers_static)
explicitly allows a different result set when dynamic lookup is
skipped. Adopt that qualification. [Ruby's original_name](https://docs.ruby-lang.org/en/master/Method.html#method-i-original_name)
supports distinguishing a binding from its source. I did not verify
every historical MOP attribution. The comparison is prose. If made
tabular, put XPerl today and proposed first, followed by Python.

## Errata

M8 needs a branch qualification. The plan still describes D14 as
open, but `b6682bd7a3` withdrew the Diagnostic predicate on
`xperl/main` (checked at `4e51f0f0c6`). Remove it from the list of
prospective clients. Keep the registry check for trap targets.
My reference to sharing enumeration with `does` means direct
memberships for `roles` and the nominal closure for `all_roles`.
