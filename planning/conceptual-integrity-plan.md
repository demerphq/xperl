# Conceptual-integrity review: plan of attack

This plan answers `planning/conceptual-integrity.md`, which was written
against `xperl/main` at `fece418090`. I reran every claim with the
interpreter built at that revision (`./perl -Ilib`, threaded DEBUGGING)
and read the code behind each one. The diagnoses, proposals and line
numbers below refer to that revision unless a section names a later branch.

## Status on December 12, 2026

Phase 1 (A–E) and items F and G landed on `xperl/main` by `ff3ae4a218`.
The clean threaded `DEBUGGING` build and full harness passed there.
The branch-local revisions and earlier validation results below record
the work before integration.

For F (D10), a role requirement now uses the consuming class's method
lookup. For G (D7), a failed task reports an unobserved failure when its
last reference goes away. A caller can keep a task past the end of
`run` and observe it later. The end-of-run warning described below was
an earlier proposal. See the [updated review](conceptual-integrity.md)
for the remaining design choices.

## What to fix first

Every observation in the review reproduces. Three of them are worse than
the review says, and one probe turned up a crash it did not find.

1. **A named `sub` or `method` is not installed when a lexical sub of the
   same name is in scope.** The review shows this for `method run` under
   `use xperl`. It also happens for a plain `package Q { sub run {...} }`,
   and the declaration replaces the imported builtin for the rest of the
   scope, so a later `run($task)` calls the user's sub. `use xperl` puts
   about fifty lexical names in scope, including `run`, `iter`, `cede`,
   `collect`, `trim`, `true` and `false`. This is the one to fix first. It
   breaks ordinary code silently and it gets worse with every builtin we
   add. The parser behaviour is inherited from Perl, and blead has the same
   bug with `use v5.40; package Foo { sub trim {...} }`.
2. **A predicate call in a dispatch pattern inside an anonymous sub
   segfaults at compile time.** `my $c = sub { dispatch (3) { on (Int())
   {...} } }` is enough. This is new, and it is a one-line class of bug.
3. **A capture in front of a class shape never matches.** The cause is a
   context pass that destroys the class name. The fix is small.

These three are plain bugs with no design question that blocks them. After
them come two small corrections (the generator `@ISA`, the `my multi sub`
message) and the role requirement rule, which is an inconsistency with an
obvious repair. Unobserved task failures, `SUPER::` in roles and role
shapes need a decision from you first. A public shape for classes and the
binding-versus-matching question are design work and should not be started
as fixes.

## 1. A lexical sub of the same name swallows a declaration

### Status: reproduced, and broader than reported

```perl
use xperl;
class Job { method run { 'ready' } }
say Job->can('run') ? 'installed' : 'missing';     # missing

package Q { sub run { 'pkgsub' } }
say Q->can('run') ? 'installed' : 'missing';       # missing
async sub t { 5 }
say run(t());                                      # pkgsub
```

The warnings are `Prototype mismatch: sub run ($) vs none` and `Subroutine
run redefined`. `$job->run` then dies with `Can't locate object method
"run" via package "Job"`. `class L { method cede {...} method iter {...}
method true {...} }` loses all three methods. A user's own `my sub foo
{...}` followed by `method foo` or `sub foo` behaves the same way.

On blead (`cedb2a32e2`):

```perl
use v5.40;
package Foo { sub trim { "x" } }
say Foo->can("trim") ? "installed" : "missing";    # missing
say "[", trim("  a "), "]";                        # [x]
```

### Root cause

The name after `sub` or `method` goes through the ordinary word lexer.
`yyl_keylookup` checks every word for a lexical sub when an operator is not
expected (`toke.c:9857-9889`), finds the imported `&run` in the pad and
returns the name as `PRIVATEREF`. The grammar then takes the lexical branch
and calls `newMYSUB` instead of `newATTRSUB` (`perly.y:984-986` for
signature subs and methods, `perly.y:1016-1018` for traditional subs).
`newMYSUB` stores the new body in the existing pad slot (`op.c:12363`).
Nothing is put in the stash.

Perl does this on purpose for one case, which perlsub documents: `my sub
baz; sub baz {...}` defines the predeclared lexical. The lexer does not
check that the lexical it found is such a predeclaration. It takes any
visible lexical sub, including one with a body, an XS builtin, or one from
an enclosing scope.

`use xperl` makes the collision likely. `lib/xperl.pm:28` runs
`builtin->import(':all')`, and lines 32-37 add the predicates from
`dispatch::Predicates` with `export_lexically`. `S_import_sym`
(`builtin.c:1178-1198`) creates the pad entries.

### Proposed fix

A named `sub`, `method`, `async sub` or `multi` declaration binds to a
lexical sub only when that lexical is a predeclaration without a body.
Otherwise it declares a package sub or a method, as if the lexical were not
there. The lexical keeps its meaning for calls in the scope.

The check belongs where the declaration name is resolved. `yyl_sub` already
looks the name up in the pad (`toke.c:6234-6237`). It can decide there
whether the lexical is a bodiless predeclaration (the pad's proto-CV has
neither `CvROOT` nor `CvXSUB`) and make the lexer return the name as a
`BAREWORD` when it is not. The alternative is to decide in the two grammar
actions, converting the `PRIVATEREF` op to a constant before calling
`newATTRSUB`. The lexer is the better place because `PL_subname` is set
there too and must agree.

For `method` I would go one step further and never bind a statement-level
`method NAME` to a lexical, since `my method NAME` exists for the lexical
form and a predeclared lexical method has no use I can find. That needs a
check that nothing in `t/class` relies on it.

After the fix a package sub `run` and the builtin `run` coexist, but a bare
call `run(...)` in that scope still reaches the builtin. That is correct
and can still surprise. See the decision below about a warning.

### Tests (TODO first)

- `t/op/lexsub.t`: `my sub foo {...}; sub foo {...}` installs `main::foo`
  and leaves the lexical alone. The predeclaration form still defines the
  lexical. A lexical from an enclosing scope is not redefined by an inner
  `sub foo {...}`.
- `lib/builtin.t`: `use builtin 'trim'; package Foo { sub trim {...} }`
  installs `Foo::trim`, and `trim()` is still the builtin. No warnings.
- `t/class/method.t`: `use builtin 'reftype'; class C { method reftype
  {...} }`. The method is callable and so is the builtin.
- `lib/xperl.t`: a loop over every name `use xperl` imports, declaring
  each as a method and as a package sub, checking `can` and that the
  lexical is unchanged. This catches the next builtin we add.
- `t/op/async*.t` and `t/op/multisub.t`: `async sub run`, `multi sub iter`.

The first three are portable and go in a commit of their own.

### Risk, compatibility, size

Code that today "overrides" an imported builtin by declaring a package sub
of the same name would change: the bare call goes back to the builtin. That
code already gets two warnings and I doubt anyone relies on it. `my sub foo
{...}; sub foo {...}` in the same scope currently redefines the lexical
with a warning and would now create a package sub.

The inherited part is a candidate for blead. It changes documented-adjacent
behaviour, so it is `Blead-port: proposal`, in separate commits from the
`xperl.t` coverage.

Size: small. One lexer change, perhaps a grammar touch, a perlsub
paragraph, tests. `perly.y` changes need `make regen_perly`.

### Decisions

Decided by Yves on 2026-12-12. D1 and D2 are settled as follows, and they
replace the earlier "bind only to bodiless predeclarations" rule.

- D1. What a statement-level `sub NAME {...}` does depends on the visible
  lexical `&NAME`:
  1. A bodiless predeclaration (`my sub f;`, `state sub f;`) is defined by
     it, as perlsub documents. Unchanged.
  2. An imported lexical, one added by `export_lexical` (`use builtin`,
     `use v5.40`, `use xperl`, `builtin::export_lexically`), is left
     alone, and the declaration installs the package sub. `method NAME`
     does the same. This part is portable to blead.
  3. A `my` or `state` lexical the program wrote with a body makes `sub
     f`, `async sub f` and `multi sub f` a compile-time error, at compile
     time and in a string eval. The message asks for a rename, or `our sub
     f` if the package sub was meant. XPerl only. Blead's redefinition
     tests in `t/op/lexsub.t` became error tests.
  4. `our sub f {...}` keeps its meaning.

  Imports are told apart by a pad-name flag, `PADNAMEf_IMPORTED`, which
  `export_lexical` sets and closures and evals inherit, not by name or by
  the kind of CV. Two cases the decision did not name were settled the
  same way: `method NAME` under the program's own lexical with a body
  declares the method, since methods are not called as plain functions,
  and a `multi` declaration under a bodiless predeclaration is the
  lexical-multi error, since the predeclaration would make it lexical.
- D2. Warn for `sub` (in all its forms) declared under an import of the same
  name, default on, in the `shadow` category, once per package sub. No
  warning for `method`.
- D3. The `use xperl` import list stays as it is.

## 2. A capture in front of a class shape never matches

### Status: reproduced

```perl
use xperl;
class Point { field $x :param; }
my $point = Point->new(x => 1);
dispatch ($point) {
    on ($object = Point { '$x' => 1 }) { say 'captured' }
    on (_)                             { say 'fallback' }   # taken
}
```

It warns `Useless use of a constant ("Point") in void context`. The same
happens nested (`on ([$o = Point {...}])`) and in a multisub clause
(`multi sub g($o = Point { '$x' => 1 })`). A nonmatching subject also
reaches the fallback, so the pattern never matches anything. Without the
capture all three positions match.

### Root cause

The grammar builds a class shape as `OP_DISPATCHCOERCE` over a list of two
ops, the class-name constant and the shape (`perly.y:490-503`). A capture
is parsed as an ordinary scalar assignment, and `newASSIGNOP` puts its
right side in scalar context (`op.c:10258`). `Perl_scalar` (`op.c:2049`)
does not know `OP_DISPATCHCOERCE`. It walks into the list, treats it as a
comma expression, and applies void context to every element but the last.
`scalarvoid` warns about the class-name constant and nulls it
(`op.c:2457`). At run time the matcher requires that op to be an `OP_CONST`
(`pp_ctl.c:12986-12990`) and returns false.

Array and hash shapes do not go through `scalar()` on the way in, which is
why the uncaptured forms work.

### Proposed fix

Give the class-shape argument list an explicit list context when it is
built, in both `dispatch_pattern_object` productions. `Perl_scalar` leaves
alone an op that already has a context (`op.c:2060-2064`). If that proves
too subtle, add `OP_DISPATCHCOERCE` cases to `Perl_scalar` and
`Perl_scalarvoid` so neither descends into a pattern marker.

Then audit the other ways a pattern can reach a context pass: the right
side of a capture for every marker kind (pin, numeric, object), patterns
inside a concatenation, and predicate arguments. I checked captures over
predicates (`$n = Int()`), and they work at file scope.

### Tests (TODO first)

`t/comp/dispatch_on.t` or `dispatch_on_review.t`: for a top-level pattern,
an array element, a hash value and a multisub parameter, the same subject
with and without the capture. The capture holds the original object. A
subject of another class and a plain hash reach the fallback. No warning
is emitted. `t/op/multisub.t` gets the multisub case.

### Risk, compatibility, size

No compatibility risk, since the construct never worked. Small: a few
lines in `perly.y` or `op.c`, plus regen.

### Related crash: predicate call inside an anonymous sub

Found while probing this, not in the review.

```perl
use xperl;
my $c = sub { dispatch (3) { on (Int()) { say "int" } on (_) { } } };
```

This segfaults during compilation, with or without a capture:

```
S_dispatch_pattern_is_predicate_cv (cv=...) at pp_ctl.c:11341
S_dispatch_pattern_validate at pp_ctl.c:11521
Perl_dispatch_pattern_prepare at pp_ctl.c:10888
```

`S_dispatch_pattern_call_cv` reads a lexical sub with
`PAD_SV(target->op_targ)` (`pp_ctl.c:11297` and `11323`). Inside a closure
prototype the pad slot of an outer lexical sub does not hold the CV, so the
function returns something that is not a CV and `CvSIGNATURE` dereferences
it. The lexer uses `find_lexical_cv` for the same lookup (`toke.c:9883`),
and so should this code. Named subs and file scope work, which is why the
tests have not hit it. Every `dispatch::Predicates` name is a lexical
under `use xperl`, so any callback that dispatches on `Int()` crashes.

Tests: predicates, with and without captures, inside an anonymous sub, a
nested anonymous sub, a `my sub`, a generator body and an async sub.
Check the run-time predicate call path for the same `PAD_SV` assumption
while there. Size: tiny.

### Smaller items from the same section

- **`my multi sub`**: reproduced. The message is `No such class multi`,
  followed by a syntax error. After `my`, the lexer accepts `async`, `sub`
  and `method` and treats any other word as a class name
  (`toke.c:7930-7959`). Add a `multi` case that throws a catalogued
  diagnostic saying lexical multisubs are not supported. Tiny.
  Decided 2026-12-12, word order: exactly one order is legal,
  `[my|state|our] async multi (sub|method) NAME`. Every other order is a
  catalogued compile-time error naming that order. `async multi sub`
  stays legal, lexical multis stay unsupported in any order, and a class
  named `multi` or `async` can still type a lexical (`my multi $x`).
- **Subject predicates are detected by parameter name**: reproduced. A
  call is a predicate when the sub's first signature variable is named
  `$subject` (`pp_ctl.c:11331-11356`). Rename it and a zero-argument call
  silently becomes a computed scalar pattern. With one required parameter
  it dies at run time with `Too few arguments`. This is a design choice,
  documented in perldispatchon. See decision D6.
  Done on `xperl/dispatch-decisions`: a sub declared `:predicate` is a
  predicate whatever its parameters are called. The `$subject` name still
  works for one release, and the pattern that relies on it warns in
  `deprecated::dispatch_subject_predicate` when it is compiled. A
  predicate defined after the pattern that calls it is found only at run
  time, so that call site does not warn.
- **Clause order**: reproduced. `multi sub choose($x)` before `multi sub
  choose(42)` returns the first. Ordered dispatch is right. A compile-time
  warning when a clause is added after an unguarded catch-all with the
  same arity is cheap and catches the mistake.
- **`$x = 42` means two things**: reproduced. In a signature it is a
  default. In a multisub clause it requires the argument to be 42, and
  calling with no argument is `No matching clause`. This is the open
  "signatures versus patterns" question from the earlier review. It needs
  a design note before any type syntax lands and is not a fix.

### Decisions

- D4. Nothing blocks the capture fix or the crash fix.
- D5. Do you want the unreachable-clause warning?
- D6. Keep the `$subject` naming convention, or make predicates opt in
  with an attribute such as `sub Between :predicate ($value, $low, $high)`?
  I recommend the attribute, with the name convention kept for one release
  and a warning. A parameter name should not change what a call site
  means. Decided 2026-12-14 and landed 2026-12-15.

## 3. Sequences and tasks

### Status

All observations reproduce.

| Claim | Result |
|---|---|
| A generator keeps `return (7, 8, 9)` as its result | yes, `7,8,9` |
| Direct `await` of an async sub returning `(7, 8, 9)` in list context | all three values on `xperl/async-return-context` at `0019b9c78c` |
| `result` on an unfinished task throws, on an iterator is empty | yes |
| A bare generator is not `isa('iterator')` until `generator.pm` loads | yes |
| `__SUB__` in an async sub is the raw body | yes, and documented |
| A failed child that nobody awaits is silent | yes |

### D9. Async calling context

Landed on `xperl/main` on 2026-12-15 (`ee78a338af`). The async
call fixes the body's scalar, list or void context for its lifetime.
Direct `await` and `run` pass context through. A saved task executes once
and each waiter reads the saved result in its own context. Positional
collections concatenate all saved values in input order. See the
[review and worked example](conceptual-integrity.md#async-return-context).

### Unobserved failures: a real gap, needs a decision

```perl
use xperl;
async sub child { die "child failed\n" }
async sub root  { child(); cede for 1 .. 3; return 'root succeeded' }
say run(root());        # root succeeded, nothing on STDERR
```

The same happens when the root keeps the task and reads only `state`, and
for an `async multi sub` call that matches no clause.

`_finish_pp` stores the error and wakes waiters (`lib/XPerl/Task.pm:637`).
`_run` propagates only the root's error and cleanup failures
(`Task.pm:1580-1643`). Its closing loop skips registered tasks that have
already finished (`Task.pm:1590-1594`). Nothing records whether anyone
received a failure. `XPerl::Task::Group` already reports a member's
failure through `join`, so the gap is tasks started directly under the
driver.

Proposed fix, following the review: mark a failure as delivered when it is
handed to an observer. The observers are `await` (`pp_await`,
`pp_ctl.c:14850`), `result` (`Task.pm:396`), collections
(`Task.pm:283-300`), group publication and `run` for the root. A task that
fails with no waiter is added to a list on the scheduler. A later
observer removes it. When `_run` closes, whatever is left is reported.
Tasks cancelled by the driver at close are not failures in this sense and
are left out. An unstarted task created outside a run is never reported.

How to report is the decision. The options:

1. One warning per undelivered failure, in a new `async` warning category,
   carrying the original exception as a structured diagnostic. `run`
   still returns the root's value. This is my recommendation. It matches
   "an uncaught error is reported to STDERR" in the `XPerl::Task`
   documentation, and code that really wants fire-and-forget can say so.
2. `run` throws an aggregate exception when the root succeeded and
   failures are left. This is stricter, like a Trio nursery. It makes
   every existing fire-and-forget call a hard failure and couples
   unrelated work to the root's result.
3. Warn by default and add an explicit opt-out per task, such as
   `$task->detach`, for work whose failure the program accepts. This is
   option 1 plus a small API, and I would include it.

Tests (TODO first), in a new `t/op/async_unobserved.t`: a failure nobody
awaits warns once at the end of `run`, with the child's diagnostic and
origin. Awaiting it later, calling `result`, collecting it or owning it in
a group produces no warning. A cancelled straggler does not warn. An
unstarted task does not warn. A no-match async multisub warns. Reading
`state` or `failed` does not count as delivery.

Risk: existing tests that leave failed tasks behind will start to warn,
and test output must stay clean, so expect a sweep through `t/op/async*.t`.
The bookkeeping sits on the completion path, so measure it on an
unthreaded `-O3` build. Size: medium. New diagnostics go in `diag_conf.pl`
with a regen.

### `generator` does not inherit from `iterator` until the module loads

`Perl_boot_core_generator` registers the `iterator::` and `generator::`
XSUBs (`run.c:3894-3931`) but `@generator::ISA` is only set by
`lib/generator.pm:5`. A generator made with `use feature 'generator'`
alone answers false to `isa('iterator')` and has no `set_state` or `new`
through inheritance. Set `@generator::ISA` in the boot function. Test in
`t/op/generator.t`: `isa` is true without loading the module. Tiny. Check
`CLONE` and miniperl, since the boot code runs there too.

### A shared terminal-state query

Tasks have `completed`, `failed`, `running`, `state` and `result`.
Iterators have those plus `exhausted`. Neither has `finished`. Adding
`finished` (completed or failed) to both, and keeping `exhausted` for
iterators, is a small additive change. The differences in the review's
table (`state` is a number for one and a name for the other, `running`
means different things, `result` before completion) are real, and I would
not unify them without a use case. A terminal-state query remains meaningful for a
task that completes successfully with an empty list.

### `__SUB__` in an async sub

Documented as a prototype limit in `XPerl::Task` ("EXECUTION"). The fix is
to make `__SUB__` in an async body return the task factory. Low priority.
It needs a look at how the factory wraps the body (`class.c:100-113` and
the async code in `op.c`) and belongs with other async cleanup.

### Decisions

- D7. Unobserved failures: warn (1), throw (2), or warn with an explicit
  `detach` (3, recommended)?
- D8. Add `finished` to tasks and iterators?

## 4. Objects, shapes and roles

### Status

| Claim | Result |
|---|---|
| A role-named shape does not match an object that does the role | yes |
| A class shape reads a `:private` field | yes |
| A plain `sub` in the consuming class does not satisfy a requirement | yes |
| The same `sub` inherited from a parent class does | yes |
| `SUPER::` in a composed role method fails | yes |

Three more results from the probes:

- A plain `sub` inherited from a conventional package (`:isa(Conv)`) does
  not satisfy a requirement either. So there are three outcomes for the
  same sub, depending on where it lives.
- `next::method` in a role method fails too (`Can't locate object method
  "method" via package "next"`), so a role method has no way at all to
  reach the method it overrides.
- Adding any field to a class breaks every closed class shape written
  against it. `W { '$a' => 1 }` matches until the class gains `field
  $cache :private`, then falls through, because hash shapes are exact
  unless they end in `...` and the field view contains every field. A
  composed role's field has the same effect. This is the strongest
  argument for a declared public shape.

### Role requirements: one rule

`S_proto_role_finalize` collects the consumer's own methods and skips any
CV without `CvIsMETHOD` (`class.c:2460`), so a plain `sub` is invisible.
`S_class_inherits_method` accepts any CV with a body, but only looks in
each ancestor's own stash and stops at the first conventional package
(`class.c:2748-2774`). `S_proto_role_resolve` combines the two
(`class.c:2789-2801`).

Fix: a requirement is satisfied when, with the class's own subs and its
`@ISA` in place, ordinary method resolution finds a CV with a body for
that name. That is the question `can` answers, and it is what the role's
other methods will rely on when they call `$self->name`. It covers own
methods, own plain subs, and anything inherited through modern or
conventional ancestors. The check must run without `AUTOLOAD` fallback,
and a forward declaration without a body must not count.

perlclass already says the consumer "must provide `as_string`, either
directly or by inheritance", so this is a bug fix against the
documentation. Tests in `t/role/role_requires.t`: own plain sub, sub from
a conventional parent, sub from a grandparent behind a conventional
package, a bodiless forward declaration (still an error), and a sub
defined after the class block (still an error). Small.

### `SUPER::` from a role method

`pp_method_super` resolves against `CopSTASH(PL_curcop)`
(`pp_hot.c:7500-7513`). A composed role method is a clone that shares the
role's optree (`class.c:115-131`), so the package is the role, and a role
has no parents. A role cannot declare `:isa`, so `SUPER::` in a role
method can never succeed today.

Options:

1. Make `SUPER::` in a composed role method resolve from the parent of the
   class it was composed into. The clone already carries its owner, in
   pad slot `PADIX_FIELD_OWNER` and in magic on the CV (`class.c:124-131`),
   and the owner is the consuming class (`class.c:3049`, `3189`), so
   `pp_method_super` can find the right stash. Roles are flattened into
   the class, and this gives `SUPER::` the meaning it would have if the
   method had been written there. It breaks nothing because the construct
   never works now. This is my recommendation.
2. Keep `SUPER::` package-relative, as the review suggests, and add a new
   operation for "the next implementation after this composed method".
   This is a second way to do one thing, and people will still write
   `SUPER::` first and get today's confusing error.
3. Reject `SUPER::` in a role body at compile time with a clear message,
   and defer the feature.

Whatever is chosen, it must use the composing class and not the object's
class. Otherwise a subclass of the consumer recurses forever. The super
method cache is per stash and the optree is shared between consumers, so
option 1 must key its cache on the owner. Tests in a new
`t/role/role_super.t`: one role in two classes with different parents, a
subclass of a consumer, a role consumed by a role, `SUPER::new`, an async
role method. Medium, because of the cache.

### Role-named shapes

The class check in a shape is `sv_isa_sv` (`pp_ctl.c:10323-10327`), and
roles are not in `@ISA`. `planning/dispatch_on_todo.md` lists this as an
open decision. I would accept a role name with an empty or open shape
(`Shape {}`, `Shape { ... }`) as a membership test that uses `does`, and
give a role-qualified shape the role's own fields as its view, the way a
parent-class shape sees the parent's declaration. A role qualifier would
need to identify the consumer and select only the fields supplied by
that role from the consumer's storage.

Done on `xperl/dispatch-decisions` (D12). The view picks the most
derived class in the object's layout that composes the role, and reads
the role's slots at that class's offset. `Role {}` keeps the class
meaning: it matches only when the role supplies no fields, so
`Role { ... }` is the plain membership test. A string naming a class does
not match a role qualifier, although `does` accepts one.

### Public referent type

Implemented on `xperl/accept-blessed` at `1c2c0aca33`. Class-name construction allocates
a scalar referent. Object-invoked construction requires an inherited or
local opt-in. The bare or empty attribute accepts any supported reftype;
a named type constrains supplied referents. See the [constructor
example](conceptual-integrity.md#class-referent).

### `:private` and a public shape

Execution order on `xperl/accept-blessed`:

1. Reproduce the conflicting hash key and native field. Add regression
   tests for the matcher and independent checks of snapshot and restore.
2. Resolve a hash shape from its named class. Read the public reference
   or the requested slots directly. Exercise exact and open shapes, rest
   captures, inheritance and conventional blessed hashes.
3. Run the affected class and dispatch suites, document the observable
   behaviour, and record the results here and in the browser review.

- [x] Verify `builtin::class_object_to_hash` for serialization and
  debugging. In the [hybrid example](conceptual-integrity.md#class-snapshot),
  check that `$snapshot->{'$self'}` is the original blessed reference,
  its hash key still holds 7, and `$snapshot->{Point}{'$x'}` holds 9.
  Exercise the restore API with shadowed fields, inherited aliases,
  shared references and cycles.
- [x] Implement class-shape matching directly against the object, without
  calling `class_object_to_hash` or building an equivalent temporary hash.
  Use the snapshot in tests to compare what the pattern sees through
  `'$self'` and through the named class's fields. Resolve field owners
  and offsets as method access does, including composed role fields and
  explicit inherited aliases.
- [x] Reserve scalar `field $self` in classes and roles at compile time,
  including inherited declarations. Methods already bind `$self` to the
  invocant. Keep `@self`, `%self` and ordinary hash keys available.

Verified on December 13, 2026 at `44b55c8982` on `xperl/accept-blessed`.
The threaded DEBUGGING build passed the targeted class, dispatch, parser,
multisub and Data::Dumper suites (62 files, 4,409 tests) and the Porting
suite (59 files, 69,544 tests). The full core harness was outside this
validation run.

The [storage examples](conceptual-integrity.md#class-shape-storage)
exercise a plain blessed hash, native fields, and a hybrid with conflicting
values under the same name. Preserve parent-qualified access on children
with a shadowing declaration. Test these cases with open and closed
patterns and rest captures. Keep the conventional-package payload path,
including tied hash behaviour. A same-named replacement stash must never
authorize native slot access into the previous class generation.

Select the representation from the class named in the pattern. For a
modern class, match the public reference under `'$self'` before and after
construction. A named native field must miss when storage is absent, even
if the hash has a key with the same spelling.

Decide which lexical scopes may see a private native field. Exact
matching and rest captures must use the same visibility rule as named
field tests. If the serialization checks expose a format limitation,
evaluate any proposed change against the restore API and existing
snapshot readers.

Decided 2026-12-14 (D13) and landed 2026-12-15. The
visibility rule is lexical. A `:private` field is visible to a
class-qualified shape only when the pattern is compiled within the
lexical scope of the field's declaration, in the package that declared
it. That covers the rest of the class or role body, its methods, plain
subs, closures and string evals compiled there. Everywhere else the field
is hidden: a named test misses as if the field did not exist, a closed
shape does not require it and a rest capture leaves it out. A subclass
does not see its parent's private fields, the same package after the
class block does not see them, and a class does not see the private
fields of a role it composes, while the role's own methods do.

The rule is decided where the pattern is compiled, not from the class it
names, because that class may not exist yet. Pattern compilation asks
the pad for every private field declaration in scope that belongs to
`PL_curstash` (`pad_private_fields_in_scope`). A plain lexical of the
same name does not hide the field from this search, since the shape names
the field by a quoted key, not by the variable. The shape keeps the
package name and field names in shared memory, because the pattern aux is
shared by thread clones and pad names are not. Matching treats a private
field as visible only when its declaring package and name are in that
list. A redeclared class generation with the same package name and field
name would therefore share visibility. Slot access is still authorized by
layout identity, so that cannot reach the old generation's storage.

### Design note: a declared public shape

Hiding private fields fixes half of the problem the review found. Adding
an ordinary field still breaks every closed shape written outside the
class, and outside code still depends on field names that are not meant
to be an interface. A public shape would let a class say which fields
form its outside view.

The candidate spelling is a field attribute, `field $x :shape`. Once any
field of a class carries it, patterns outside the class see only the
shape fields plus `'$self'`. A class with no `:shape` field keeps today's
view of its non-private fields, so the attribute is opt-in and existing
patterns keep working. Inside the class's lexical scope a pattern still
sees every field. A role field can carry `:shape` and joins the shape of
each consuming class. An `:inherited` alias cannot change whether the
original field is in the shape. A parent-class shape on a child object
uses the parent's shape.

We rejected two other spellings. A class attribute listing names, such as
`:shape($x, $y)`, separates the declaration from the field and makes
renames easy to miss. A `SHAPE` method returning a computed hash would let
a class present derived values, but the matcher reads storage directly
and never runs user code during matching, and we want to keep that
property.

Serialization is a separate view. `builtin::class_object_to_hash` and its
restore function must see every slot, private and non-shape fields
included, or restore cannot rebuild the object, so neither `:private` nor
`:shape` changes them. perlclass already says `:private` does not hide a
field from explicit serialization or debugging APIs. If a public export is
wanted, it should be a new function that returns the shape fields only and
is documented as not restorable. Data::Dumper keeps the full view.

One question stays open: whether naming a hidden or non-shape field in a
pattern should warn at compile time when the class is already known. It
cannot be an error, because the class may be loaded later.

### Decisions

- D10. Role requirements: accept anything method resolution finds
  (recommended), or require a `method` everywhere and reject inherited
  plain subs too?
- D11. `SUPER::` in roles: option 1, 2 or 3?
- D12. Role-named shapes: accept as described, or keep class shapes to
  `isa` only and add a `Does('Role')` predicate instead?
- D13. `:private` and shapes: hide private fields from outside patterns
  now, wait for a public-shape design, or leave as is?

## 5. Errors

### Status: reproduced, nothing is broken

`1 / $zero` under `try`/`catch` gives an `XPerl::Exception`, and
`has_diagnostic('ERROR_NUMERIC_DOMAIN_DIVISION_BY_ZERO')` is true. The
same query works from a user predicate in `dispatch`, at file scope. Inside
an anonymous sub it would hit the crash in section 2.

### Proposed work

Add one standard predicate to `dispatch::Predicates`, so `use xperl` has a
single spelling for the question in a `catch` body and in `dispatch`:

```perl
dispatch ($error) {
    on (Diagnostic('ERROR_NUMERIC_DOMAIN_DIVISION_BY_ZERO')) { ... }
}
```

It calls `has_diagnostic` when the subject is an `XPerl::Exception` and is
false otherwise. Matching on a diagnostic class as well as a code is worth
deciding at the same time. I agree with the review that pattern syntax in
`catch` should wait. Small, pure Perl, tests in `t/comp/dispatch_on.t` and
`lib/xperl.t`. It adds a lexical name to the prelude, so it should land
after the fix in section 1.

### Decision

- D14. The predicate's name, and whether it also accepts a diagnostic
  class. Withdrawn 2026-12-15. `Diagnostic('CODE')` landed in
  `f4ea1c2d88` and was removed again, because it put error matching in
  the wrong layer. Dispatch matches the shape of data, and a thrown
  object can already be matched there by class and fields. Selecting
  errors by diagnostic belongs in `catch`, where the exception model
  proposal on `xperl/exception-proposal` adds a selective `trap` clause
  (its decision E14). Further work on matching caught errors follows
  that proposal.

## Plan of attack

Each item is one branch. Every branch starts with a commit that adds its
tests as TODO, and the fix commit removes the TODO markers. Branches that
touch inherited Perl behaviour keep the portable part in separate commits.

### Phase 1: bugs, no decisions needed

These can start now. A, B and D are independent of each other and can run
in parallel. C and E are tiny and share files with B and A, so each should
go to whoever does the larger branch, or land first.

| | Branch | Work | Files | Size |
|---|---|---|---|---|
| A | `xperl/sub-decl-lexical-shadow` | Section 1. D1 and D2 have defaults, so start on the recommended rule and adjust. | `toke.c`, `perly.y`, perlsub | small |
| B | `xperl/dispatch-capture-class-shape` | Section 2 capture fix and the context audit | `perly.y` or `op.c` | small |
| C | `xperl/dispatch-predicate-closure` | The compile-time segfault | `pp_ctl.c` | tiny |
| D | `xperl/generator-isa-core` | `@generator::ISA` at boot | `run.c` | tiny |
| E | `xperl/my-multi-diagnostic` | The `my multi sub` message | `toke.c`, `diag_conf.pl` | tiny |

A and B both change `perly.y` if B takes the grammar route. Land one, then
rebase the other and regenerate the parser. C should land before anything
else that tests predicates in callbacks.

#### Phase 1 status (2026-12-11, A and E reworked 2026-12-12)

All five items are done as one series on `xperl/wrap-up`, in the order C,
B, E, A, D, each a TODO test commit followed by its fix. Neither fix
touched `perly.y`. A and E were reworked on 2026-12-12 after the decisions
recorded under section 1. E moved ahead of A because A uses its error.
The previous series is kept as `backup/wrap-up-536dd4ad8d`.

- C, done: `e7dc4465ef` tests, `d626b0f4f6` fix. As diagnosed. Pattern
  validation now finds a lexical predicate with `find_lexical_cv` while
  compiling; run time still reads the running pad. Named lexical subs
  (`my sub`) crashed too, not only anonymous subs and generator bodies.
  A named async sub already worked.
- B, done: `8d02aa9301` tests, `058ede812d` class-shape fix, `f189520df9`
  concatenation fix. The class-shape fix took the plan's fallback:
  `Perl_scalar` stops at `OP_DISPATCHCOERCE`, which covers every marker
  without a grammar change. The context audit found one more bug, of a
  different kind: `$whole = 'a' . $rest` matched but left `$whole` undef,
  because `newBINOP`'s TARGMY optimisation folded the capture into the
  concatenation's target. It is now skipped inside a dispatch pattern.
  Pin, numeric, predicate, array and hash captures were already right.
- A, done: `5ec199b5a0` portable tests, `8f5d1e4d91` portable fix (D1
  case 2 and the D2 warning), `d51425dd47` test preparation, `6a73adb933`
  XPerl tests, `fe0a3848cd` XPerl fix (D1 case 3). The lexer decides in
  `yyl_sub`, where the declared name is resolved, and hands the grammar a
  bareword when the declaration must name the package sub. Imports carry
  a new pad-name flag, `PADNAMEf_IMPORTED`, set by `export_lexical` and
  copied into outer-name entries by `newPADNAMEouter`, so closures and
  string evals see it. That covers builtins, `use xperl`'s predicates and
  anything else imported through `export_lexically`, including stubs. The
  new error is "Cannot declare package subroutine %s beside lexical
  subroutine &%s; rename one, or use "our sub %s"". The D2 warning, "Lexical
  subroutine &%s masks package subroutine %s", is given only for imports
  now. Blead's `t/op/lexsub.t` redefinition tests, including the state
  sub recursion test, and the lexical prototype/redefinition warnings in
  `t/lib/warnings/op` expect the error in XPerl; the portable commits leave
  them as in blead. The two portable commits carry `Blead-port:
  proposal`; a port would emit the warning with `ck_warner_d`.
- D, done: `64f28b457f` tests, `d233f6135e` fix. As proposed. Checked
  under threads and in miniperl.
- E, done: `0e16fb5ef6` tests, `28a06f616d` fix. The only legal order is
  `[my|state|our] async multi (sub|method) NAME`. Any other order, such as
  `multi async sub`, `async my sub` or `my multi async sub`, throws
  "Declaration keywords out of order; expected [my|state|our] [async]
  [multi] sub|method NAME". A declarator in front of `multi`, with or
  without `async`, throws "Lexical multi declarations are not supported";
  `my async multi sub` used to report a class named `async`. A class named
  `multi` or `async` can still type a lexical.

Validation: the full core suite (`make test_harness`, threaded DEBUGGING
build, existing configuration) ran on 2026-12-12 at `93c90b1b88`, the
reworked series before one comment in `toke.c` was rewrapped. That commit
is not kept; the final tree differs from it only in that comment and this
file. The only failure was `ext/Pod-Functions/t/Functions.t` test 9: the
expected list lacks `gen`, `yield` and `yield_from`, and the series does
not touch perlfunc or Pod-Functions. The thread stress tests passed. The
run on the previous series, on 2026-12-11, had the same Pod-Functions
failure, and `dist/threads-shared/t/stress.t` and
`dist/threads/t/stress_cv.t` failed under load but passed alone. No
baseline run of `xperl/main` was made to confirm that the Pod-Functions
failure is pre-existing.


### Phase 2: after the decisions

| | Branch | Needs | Depends on | Size |
|---|---|---|---|---|
| F | `xperl/role-requirement-lookup` | D10 | none | small |
| G | `xperl/task-unobserved-failures` | D7 | none | medium |
| H | `xperl/role-super` | D11 | none, same file as F | medium |
| I | `xperl/dispatch-role-shape` | D12 | B, C | small to medium |
| J | `xperl/diagnostic-predicate` | D14 | A, C | small |
| K | `xperl/lifecycle-finished` | D8 | D | small |

F and H both edit `class.c` but in different functions. Do F first since
it is the smaller one. G is independent of everything else and can run
alongside the whole of phase 1 once D7 is settled. It is the one phase 2
item that needs a performance check, on an unthreaded `-O3` build.

### Phase 3: optional warnings

| | Branch | Needs | Size |
|---|---|---|---|
| L | `xperl/multi-unreachable-clause` | D5 | small |

### Phase 4: design notes before any code

- A declared public shape for classes, and what `:private` means for
  patterns and serialization (D13). The note is in section 4, and private
  fields are hidden on `xperl/dispatch-decisions`.
- Predicate opt-in (D6), landed 2026-12-15.
- How binding and matching compose, starting from `$x = 42`. This comes
  before more type syntax.
- `__SUB__` inside async bodies.

### Validation

Each branch runs its focused tests first. Before landing phase 1 as a
group, and again after G, run the full core suite on the threaded
DEBUGGING build. A, B and E change the parser, so run the porting tests
for regenerated files. The integrated result is recorded above.

## Decisions needed before work starts

Phase 1 can begin without any of these. The first two only tune branch A.

1. D1: decided 2026-12-12, see section 1. A predeclaration binds, an
   import yields to the package sub, a lexical with a body is an error.
2. D2: decided 2026-12-12. Warn for `sub` under an import, not for
   `method`.
3. D7: landed. Warn when the unobserved failed task is freed, with an
   explicit `detach` to opt out.
4. D10: a role requirement is satisfied by whatever method resolution
   finds with a body. This landed in F.
5. D11: decided 2026-12-14, landed 2026-12-15. `SUPER::` in a composed
   role method resolves from the parent of the composing class.
6. D12: decided 2026-12-14 and landed 2026-12-15. A
   role name tests membership as `does` does, and a role-qualified hash
   shape sees the fields the role supplies, including roles it composes.
7. D13: decided 2026-12-14 and landed 2026-12-15.
   Private fields are hidden from patterns outside the lexical scope of
   their declaration. The public-shape design note is in section 4.
8. D6: decided 2026-12-14 and landed 2026-12-15.
   Predicates opt in with `:predicate`. A `$subject` first parameter
   still works for one release and warns in
   `deprecated::dispatch_subject_predicate`.
9. D14: withdrawn 2026-12-15. The `Diagnostic('CODE')` predicate was
   removed from `dispatch::Predicates`. The `trap` clause in the
   exception model proposal on `xperl/exception-proposal` replaces it.
10. D8 and D5: decided 2026-12-15 and landed. Tasks, iterators and
    generators answer `finished`. A clause that an earlier unguarded
    catch-all always beats draws a default-on `syntax` warning, in multis
    and in `dispatch`.
11. D3: decided 2026-12-12: the `use xperl` import list stays.
