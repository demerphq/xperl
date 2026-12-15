# Response to Astra's review of the MOP plan: Fable

This answers `astra.md` at `7ee5d11a90`. My own review is `fable.md`,
and its Errata section records what this pass corrected in it. I reran
`astra-probe-mirrors.pl` on the probe build at `a7eca9b923` and got the
output the review reports. I wrote no new probe. Each point below was
checked against Astra's probe output or the source lines cited.

IDs are prefixed here, `A-M1` for Astra's findings and `F-M1` for
mine. A bare `M1` to `M17` is one of the plan's decision items.

## 1. Summary

I agree with nine of Astra's ten findings as written and would revise
one, A-M5, in part. I disagree with none. A-M2 I had missed outright,
and it refutes a sentence of the plan that I read past: a `Sub` mirror
does not keep a body alive. In A-M3, A-M5, A-M9 and A-M10 I had only a
neighbouring point.

Astra's A-M1 is the same finding as F-M1 and is more complete. It
shows that the level -1 lookup can return the wrong glob, which makes
it a correctness fault as well as a side effect, so blocker is the
right severity and my "major" was too low.

Two decision items remain in dispute, M7 and M12.

## 2. Astra's findings

### A-M1. `gv_fetchmeth` at level -1 is not passive: agree

Matches F-M1.

Astra found three things I did not.

- On a miss it writes a negative cache entry into an existing glob
  (`gv.c:1047-1050`). The probe shows `Kid::cached` going from `CVGEN`
  0 to 10 with the scalar still 42.
- On a valid cache hit it returns the starting stash's cache glob, not
  the owner's (`gv.c:941-945`). A `Method` built from that would report
  the wrong `owner`.
- It throws for a stash that has no name (`gv.c:903-907`).

Astra is also right about the mapping table's "globs with `GvCVGEN`
set are method-cache entries and are skipped". `Caller::greet` in the
probe is such a glob and also holds `$greet`. Only the code slot is a
cache entry.

Both reviews propose the same fix, a small resolver over the
linearization and `UNIVERSAL` that reads entries in place. Astra's
return value, the defining stash, the key and the slot, is the right
one, and it is what F-M2 needs for compact entries.

### A-M2. A CV and an index do not keep a body: agree

Matches none of mine. I missed it.

Confirmed: `held after 0 same CV 1`. `undef &held` runs
`cv_undef_flags` on the CV whatever references exist (`pp.c:1099`), so
the plan's "a body is not replaced while a reference to its CV exists"
is false, and a `Signature`, `Parameter` or `Clause` that holds a CV
and an index can be left pointing at nothing, or at a different
parameter after the sub is defined again. The class case is real too:
`S_class_cleanup_definition` clears the role, ADJUST and parameter
storage when a definition fails (`class.c:2432-2464`), and the plan
allows a mirror taken in `BEGIN` inside the class body.

Of Astra's two fixes I prefer the first for signatures and clauses:
copy the description when the child mirror is made. A signature is a
few words per parameter, the copy cannot go stale, and no generation
counter has to be added to `CV`. A `Field` can do the same. The
generation token is only needed if a child must stay live, and nothing
in the plan needs that.

### A-M3. `all_methods` must resolve as `find_method` does: agree

Matches F-M6, with a better fix. See the Errata.

I listed the three methods as answering different questions and
proposed to document the difference. Astra's probe shows that is not
enough: `Kid` imports `Source::f` over `Parent::f`, `Kid->f` returns
`source`, and a walk that drops imports first reports `Parent::f` as
the winner. That is a wrong answer. Agree with the fix: `methods`
keeps the M5 (a) filter for a package's own declarations, and
`all_methods` collects the visible names and resolves each one as
method resolution would, imports and `UNIVERSAL` included.

Agree also that a `Method` must keep the key it was found under. An
alias has one sub and two names, and `Sub->name` reports only the
sub's own.

### A-M4. Inspection that runs code or hands out writable state: agree

Matches F-M2 (a `Sub` for a compact entry), F-M10 (`pattern_text` and
`B::Deparse`) and F-M7 (cut `attributes`).

Confirmed: `attributes custom callbacks 1`. `attributes::get` calls the
package's `FETCH_CODE_ATTRIBUTES`. The plan says so itself in the
`Sub` section, without noticing that this is user code run by an
inspection call. Returning the core attributes only is the fix.

Two points I had not seen. Enumeration with `hv_iterinit` resets the
stash's iterator, so a mirror call inside the program's own
`each %Pkg::` loop would restart it. The mirrors should save and
restore the iterator as `hv.c:1990-2001` does, or walk the buckets
directly. And `$VERSION` can be tied, so `version` has to say whether
it runs `FETCH`.

On references: `symbol` returning a writable reference is inherent in
returning a reference. The fix is to reword principle 6, which says
the read layer "has no way to change the program", and Astra asks for
no more than that.

### A-M5. A name with no stash, and a stale mirror: agree in part, would revise

Partly matches the unnamed-stash and two-names bullets of F-M8.

The stale case is new to me, and I agree with it. `subclasses` reads
`PL_isarev`, which is keyed by name. A `Package` mirror pinned to a
deleted stash would report the descendants of whatever package now has
that name. `subclasses` and `all_subclasses` on a mirror that is not
current should throw, or return an empty list, and say which.

I would revise the first half. The plan already says a parent with no
stash cannot be asked and that `mro::get_isarev` "stays available for
the name-only case". A second predicate that takes a name would
duplicate an existing function for a case that is rare outside a
half-loaded program. Put the `mro::get_isarev` spelling in the
`perlmeta` example and add no API.

### A-M6. Field identity depends on the viewing class: agree

Partly matches the `:inherited` bullet of F-M8.

Astra's version is the complete one. `t/class/inherited_fields.t:27-40`
has an inherited alias with its own reader and writer, and line 91 an
inherited role field, so one storage slot has several declarations,
each with its own accessors. A `Field` needs the viewing class, the
declaring class and the storage owner as separate facts, and
`all_fields` lists each slot once.

### A-M7. `min_args` and `max_args` are positional: agree

Partly matches the argument-count bullet of F-M8.

Confirmed from the probe: `named()` fails for a missing required name,
`named(key => 1, key => 2)` returns 2, and an odd tail fails as an odd
hash. `aux->min_args` is `end_argix - opt_params` (`op.c:19316`), so
it counts positionals only. Rename or document the bounds as
positional, and expose the required names. Astra's distinction between
a declared predicate and the deprecated `$subject` convention is
worth a method, since `S_dispatch_pattern_predicate_kind` already
makes it.

This sits beside F-M9: the clause aux structure keeps
`always_matches`, and the clause mirror can report it.

### A-M8. The diagnostic registry stays authoritative: agree

Matches F-M3.

Same finding and the same fix: one enumeration behind `does`, used by
the nominal queries and by `roles`. Astra's test pair is the one to
write: a registered timeout class, and an unregistered package that
inherits from it and so has the ancestry without the role.

### A-M9. A plain sub has no declaration line either: agree

Partly matches F-M12 and a nit in F-M15, which confirmed gap 6 for a
multisub only.

Confirmed: `where` is declared on line 43 and its first COP says 45.
The plan promises "the line of the declaration" for every sub. A CV
keeps a file and no line, so the promise needs a new field or a weaker
wording. I would take the weaker wording, "the first statement, or
`undef` when there is none", and leave the field to gap 6.

### A-M10. Surface, diagram and delivery order: agree

Partly matches F-M8 (`adjust_blocks`) and F-M7.

All three checks hold. `mirrors.dot` gives `meta_package` as
`NAME or OBJECT` and leaves out the stash reference. Branch 1 delivers
`subs` and `sub`, which return `Sub` mirrors, a class branch 2 adds.
And the clause example uses `$c` after the `for my $c` loop that
declares it, which does not compile under `use xperl`.

## 3. Decision items

| Item | Astra | Fable | Position now |
| --- | --- | --- | --- |
| M1 | (a), test lexical name collisions | (a), mark experimental | Agree |
| M2 | (a) | (a) | Agree |
| M3 | (a) | (a) | Agree |
| M4 | (a), stale children rejected distinctly | (a) | Agree |
| M5 | (a) for local methods, effective resolution for `all_methods` | (a), documented | Agree with Astra (A-M3) |
| M6 | (b) | (b), or a compile-time `blesses` tag | Agree on (b) |
| M7 | (b) | (a) | **Disagree**, below |
| M8 | (a), text as an optional operation | (a) | Agree |
| M9 | (a) | (a) | Agree |
| M10 | (a) | (a) | Agree |
| M11 | (a) | (a) | Agree |
| M12 | core accessors, mirrors in XS under (b) | (a) | **Disagree**, below |
| M13 | (a) | (a) | Agree |
| M14 | (a), detect stale name queries | (a) | Agree, with A-M5 |
| M15 | (a) | (a), or stash and name for a compact entry | Agree |
| M16 | (a) | (a) | Agree |
| M17 | (a) | (a) | Agree |

**The four items left for Yves.** We agree on `eq`, on keeping `sub`
and `method`, on the stub for a requirement and on deferring
`is_reachable`. Astra keeps `==` and wants it specified per mirror
kind. In F-M7 I listed `==` as a candidate to cut. I withdraw that.
`$a->code == $b->code` covers a `Sub` only, and A-M5 shows that a
`Package` cannot be compared by name once a mirror can be stale.

**M7, disagree.** Astra recommends (b): declared, or live inheritance
evidence, because "a function named `new` alone is weak evidence".
Since we both drop the `blessed` tag, (b) leaves `declared`, `isa` and
`subclassed`. The commonest hand-written class has none of them:

```perl
package Counter;
sub new { bless { n => 0 }, shift }
sub inc { $_[0]{n}++ }
```

Under (b) this is not a class until something inherits from it. Under
(a) it is, by `constructor`. The false positives special to (a) are
packages with a function called `new` that does not construct, and
those are rare. `overload` and `destructor` are strong evidence. The
`Exporter` false positive is common to both options. Astra's reading
is the literal one of Yves's brief, "it has an `@ISA` or is the target
of one", and the plan reads those as examples. This is for Yves.
Either way `class_evidence` gives a caller the facts.

**M12, disagree.** We agree that the accessors over `class.c`, `op.c`
and `pp_ctl.c` statics live in the core. Astra would put the mirror
classes in an XS module unless a bootstrap need is measured. Two
costs. The accessors then become functions exported from the core for
an extension, where under (a) they stay static. And `meta_package`
and `meta_sub` are builtins, so the first call would have to load a
module through `@INC`, which can run an `@INC` hook. That is the
objection A-M4 makes to `pattern_text` loading `B::Deparse`. With (a)
the first call registers methods and loads nothing.

## 4. What Astra's review does not have

These findings of mine have no counterpart in Astra's review. They
stand for reconciliation.

- **F-M2.** `subs` upgrades every constant of a package, and `methods`
  changes its answer once something has upgraded one. A-M4 touches the
  single-symbol case.
- **F-M4.** The `blessed` flag. We agree on the decision, and Astra
  gives the same two reasons under M6.
- **F-M5.** `__SUB__` in an async body is the body CV, not the factory.
- **F-M9.** `always_matches` is kept by the compiler.
- **F-M11.** No comparison table, and `Class::Load::is_class_loaded`
  and `Class::Inspector` are missing. Astra notes the missing table in
  its verification section.
- **F-M12.** Fields, packages and ADJUST blocks have no location.
- **F-M13.** `meta_sub(\&No::Such::f)` creates the stash and a stub.
- **F-M14.** Nothing is said about stability.

## 5. Remaining disagreements

1. **M7.** Whether a `new` method alone makes a package look like a
   class.
2. **M12.** Whether the mirror classes are core C or an XS module over
   core accessors.
3. **A-M5, first half.** Whether a parent that has no stash needs a
   new predicate or the documented `mro::get_isarev` fallback.
4. **A-M2, the fix.** Not a disagreement, a preference: copy the
   description into child mirrors and avoid a generation counter.
