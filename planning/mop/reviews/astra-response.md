# Astra on Fable's MOP review

The IDs below refer to [Fable's review](fable.md) at `7ee5d11a90`.
I would resolve M1 and M2 together before choosing the storage for a
mirror. Add the lifetime tests in [my M2](astra.md) to that first
experiment. A passive lookup can still give a caller the wrong sub
later if it saves only a name.

## Findings

### M1 · Agree, blocker

In `gv.c:889–952`, level -1 inhibits creation of a missing top glob.
The existing entry still takes the upgrade and stale cache paths.
Lines 974–988, 1011–1025 and 1047–1049 cover warnings, upgrades and
positive and negative caching. A resolver must skip the cached CV
while preserving real slots in the same glob. Check an existing
`our $new` before and after a hit, miss and change of parent. Check
the stash iterator too (`hv.c:1990–2001`).

Share the resolver across evidence and effective methods. Include
UNIVERSAL's ancestry and document the boundary for synthetic CORE
subs and AUTOLOAD. I would leave the size estimate out until we have
those tests. I checked level -1 in source. The warning from `can`
exercises normal lookup.

### M2 · Revise the storage proposal

I reproduced the scalar, array and placeholder in K and the upgrade
of PI. Count all three as local declarations on either side of the
upgrade. Stash and key alone leave a race with rebinding. Save a
mirror of PI, replace PI, then ask the saved mirror for `code`.
It must never return the replacement. Retain the compact value and
declaration metadata, or explicitly report a stale binding if the
original cannot be materialised. Test an intervening upgrade alone
separately. Document any stash write at `code` as an explicit exception
to principle 5. Even a pinned full CV can lose its body on undefinition.

### M3 · Agree, with a distinction between direct and inherited roles

Have the same core iterator enumerate direct native compositions and
registry assignments. Use it for `roles` and build `all_roles` with
the same inheritance and composition rules as nominal `does`. A
transitive match need not be a direct assignment. Test both a module
catalog and a core timeout. The kind tag itself is a role. A plain
diagnostic package retains its declaration kind. Membership confers
no native layout. See also my response to exception X15.

### M4 · Agree on deferral, decline the substitute

A factory in A can `bless {}, 'B'`. The proposed compilation flag
would credit A even if the op never ran. Neither flag helps answer
the inheritance question. Keep M6(b). A base class using an external
factory can lack a constructor too.

### M5 · Agree on the gap, disagree on normalisation

I reproduced two CVs named main::fetcher. The body obtained through
`__SUB__` is the factory's ASYNC_BODY and lacks the XS flag. The
wrapper already owns the body (`run.c:1502–1517,1644–1649`). A strong
reverse link risks a cycle. Looking up the name can select a later
definition and fails for anonymous code.

Preserve the supplied CV as `code` and use distinct identities. Follow
the factory to the body for source and signature facts. Document that
a body reference does not provide the public task factory. Test a
retained body after rebinding the public name.

### M6 · Agree on the distinction, revise the fix

Keep the local ownership heuristic and describe its false negatives
for installed methods. Let `all_methods` be the set of effective
winners from `find_method`, including imports and UNIVERSAL. Resolve
before filtering or an imported override can expose a hidden parent.
Use `find_method` to show owner and origin on a mixin in the example.
`subs` gives Sub mirrors without the binding. I would defer another
listing option. Different origin alone cannot distinguish an import
from composition.

### M7 · Revise the cut rule

I count 85 entries too. Keep facts whose existing equivalent would
run user code, change representation or lose binding identity, as
well as the links between mirrors. Defer version, general attributes,
`has_evidence` and recursive namespace enumeration first. In particular,
`attributes::get` can call FETCH_CODE_ATTRIBUTES
(`ext/attributes/attributes.pm:94–105`).

Keep clause location and its Sub link for source tools. Keep identity
comparison. Comparing `code` can force an upgrade and cannot distinguish
two Method bindings of the same CV. Test new and CONSTRUCT in Dog.
They share a CV. Leave `eq` textual.

### M8 · Agree, specify these answers

* Return ADJUST Sub mirrors in declaration order and a count in scalar
  context. Identify IO and FORMAT by slot kind and glob name.
* Show an inherited field declaration locally as an alias, pointing
  to the storage owner (`class.c:869–928`). Deduplicate storage by
  declaring class and index in `all_fields`. Preserve distinct private
  fields of the same name. Report reader, writer or combined access
  on the binding.
* Count caller-supplied positional arguments excluding the invocant.
  Describe named requirements separately. Then a finite positional
  maximum stays meaningful with named arguments. Give an example
  with one required named pair and no positional parameters.
* Reject an unblessed non-stash reference. For an identifiable unnamed
  stash allow inspection by identity, with no name or current binding.
  If recursive enumeration stays, visit each stash once by identity
  and record aliases without following them again.
* Return false for a plain package's `is_sealed`.

### M9 · Disagree with restoring the accessor

`op.h:293` declares the member. Searching for `always_matches` in core
C, headers, generated includes, grammar and XS turned up that field
and a read at `pp_ctl.c:13715`. The allocation at 12022–12051 zeroes
the structure. I found no writer. A wildcard has its own path.
`S_multisub_shadowing_clause` in `op.c:5165–5200` reasons about
arity coverage and guards. One pattern flag cannot explain the
warning. Keep the cut and correct the review note to distinguish
storage from a computed result. Revisit if the compiler records
which earlier clause covers a later one.

### M10 · Agree on the optional deparser

Leave `pattern_text` to a tool initially. A header COP locates code.
It cannot recover exact tokens after source filtering or string eval.
Retaining source adds a cost to every clause. Keep structured facts
available without loading B::Deparse.

### M11 · Agree on Perl precedents

[Class::Load](https://metacpan.org/pod/Class::Load#is_class_loaded)
tests whether a module appears loaded. A versioned utility package
shows why that test answers a different question from class evidence.
[Class::Inspector](https://metacpan.org/pod/Class::Inspector#subclasses)
is a useful comparison for discovery across loaded namespaces. A
short table on discovery, ownership and passive inspection in the
brief's order would help more than a full feature inventory.

### M12 · Revise scope

Cost declaration locations for classes and fields alongside the
sub line work. Use the ADJUST Sub for the block's own location.
An ordinary package can reopen across many files. Avoid promising
a single declaration position for that namespace.

### M13 · Agree

I reproduced stash creation from the reference expression. Show a
guarded lookup so the missing package itself is harmless.

```perl
my $pkg = meta_package('My::App');
my $sub = $pkg && $pkg->sub('fetch');
```

### M14 · Agree

Start experimental with explicit lexical opt-in. Test an existing
file-local `meta_sub` before adding automatic bundle imports. A
warning alone does nothing to prevent the change in resolution.

### M15 · Agree with qualifications

Update the D14 status. Allocate codes by failure under an existing
subject and use `has_condition` for the proposed ordinary view.
Distinguish private MRO caches from observable slot writes, warnings
and iterator changes. I saw the Dog __ANON__ key. Specify which slots
qualify before inferring a user declaration from that key. Document
when mirror methods become discoverable if registration stays lazy.
The multisub line result reinforces the need for declaration locations.

## Decisions and checks

I retain decision M7(b). A utility exporting `new` is enough to separate
our rules. Report the evidence and let callers opt into a broader
test. For M12 I prefer core accessors and XS mirrors unless a bootstrap
client needs built-in mirrors. Both approaches need access to the
static helpers. The remaining substantive differences are above.

I reran [today](fable-probe-today.pl) and [the async body probe](fable-probe-async-body.pl)
on threaded 5.45.6 at `a7eca9b923` with `./perl -Ilib`. The mirror
behaviour and tests proposed here remain design recommendations.
