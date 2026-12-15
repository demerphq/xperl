# Apply check of the MOP plan: Fable

Checked `planning/mop-plan.md` and the five diagrams at `1e7495f001`
against [final.md](final.md), with `git diff d28ab58806 1e7495f001`.
Probes ran on `topic/multi-unreachable-clause` at `a7eca9b923`,
threaded 5.45.6. Finding IDs are those of `final.md`. "Decision M7" is
the plan's.

Three findings are incompletely applied, two are misapplied and the
revision goes beyond the review in four places. There are four nits.
M2 to M6, M10 to M12 and M14 to M18 are applied as agreed. The table
order for M16 is right: XPerl today, XPerl proposed, Python, Ruby.
Decision M7 leads with (a) and keeps (b).

## Missed

### 1. M8: the viewing class and the storage owner cannot be read

**Section:** "Classes, roles, methods and fields", "The whole surface".

**Evidence.** The text says a Field "distinguishes the viewing class,
the declaring class or role (`origin`) and the storage owner". The
surface table gives `Field` only `name` `origin` `param_name`
`is_private` `is_inherited` `has_default` `default_mode` `accessors`,
and that section says anything absent from the table is not in the
plan. Two of the three facts M8 asked for are used by `==` and can
not be asked for. A caller of `all_fields` cannot tell which class
owns the slot behind an alias.

**Fix.** Name the two accessors in the surface table and the example,
or say that both facts take part in identity only and why a caller
never needs them. The first is what M8 says.

### 2. M1 item 6 and M7: MRO queries on an unnamed or stale stash

**Section:** "When the program changes", "Static resolution",
"Packages and namespaces".

**Evidence.** The plan rejects "descendant queries and evidence using
the reverse index" on a stale or unnamed stash. It does not say what
`mro`, `find_method`, `all_methods` and the `constructor`, `overload`
and `destructor` evidence do there. The resolver walks
`mro_get_linear_isa`, which throws for a stash with no name
(`mro_core.c:255`, `422`), and M7 notes that method lookup needs a
named stash (`gv.c:903–907`). An unnamed stash "can be inspected by
identity", so these calls will be made.

**Fix.** State the answer for the MRO-based calls on an unnamed
stash: the specific stale-or-unnamed diagnostic, or a walk of the
stash's own entries only. Add the case to the tests before branch 1.

### 3. M13: no test named for `is_sealed` on a plain package

**Section:** Plan of attack, branch 3.

**Evidence.** M13 asks for a TODO test in the branch that adds each
method. Branch 3 adds `is_sealed` and its test list has no plain
package. The other M13 answers have their tests in branches 1 and 5.

**Fix.** Add "a plain package" to the branch 3 list. The old list had
it.

## Misapplied

### 4. M19, error codes: the hierarchy is called agreed

**Section:** "Errors".

**Evidence.** The plan says "a subject from the closed list in the
agreed diagnostic hierarchy". M19 says the list is that "of the
hierarchy design" and that `has_condition` applies "if that proposal
lands". The design is a proposal on another branch. Nothing in this
tree defines the list or `has_condition`.

**Fix.** Write "the proposed diagnostic hierarchy" and say where it
lives. Keep "proposed" on `has_condition`, which is already there.

### 5. Decision M7: the condition is narrowed and (b) is thinner than agreed

**Section:** "Open decisions", M7.

**Evidence.** Yves chose (a) "if it can be made to work" and is open
to being persuaded. The plan says "subject to the static lookup
tests", which turns an open condition into one specific test. Option
(b) keeps one of Astra's arguments, the literal reading of the brief.
It drops the other, that a judgement should rest on relationships
the interpreter maintains, and it does not show the wider question a
caller can ask under (b). R1 agreed that (b) would show it as a
nonempty `class_evidence` list after excluding roles. Option (c),
`declared` alone, is removed without a note.

**Fix.** Quote the condition as Yves gave it. Give (b) its second
argument and the one-line wider test. Say in one sentence that (c)
was dropped and why.

## Exceeded

### 6. M9: a slurpy hash now closes `max_args`

**Section:** "Signatures".

**Evidence.** The example changed from `max_args // 'unbounded'`,
"because of %rest", to `3`, and the text now says a slurpy array
leaves the maximum open while "the remaining pairs for a slurpy hash
do not add positional slots". M9 asked for the bounds to be labelled
positional, to exclude the invocant and to report required names
apart. It did not ask for `%rest` and `@rest` to differ. On the probe
build `sub sh ($a, %rest)` accepts `sh(1, k => 1, k2 => 2)`, five
arguments with no named parameter in the signature, and the new rule
reports a maximum of one. The precedent section still says
`min_args` and `max_args` "map one to one" onto `meta`'s, where a
slurpy of either kind leaves the maximum undefined.

**Fix.** Either keep `max_args` undefined for both slurpy kinds, as
before, or keep the new rule as an explicit choice: state the answer
for `($a, %rest)`, give the reason, and qualify the `meta` sentence.
The rest of the paragraph holds on the probe build: `named()` fails,
`named(key => 1, key => 2)` returns 2 and an odd tail fails.

### 7. "Not verified" lost the bullet on unread sources

**Section:** "Not verified".

**Evidence.** The old bullet said that no recent talk or article on a
core MOP was found, that `p5-mop-again-seriously-wtf` and the MOP in
`grey-static` were seen by description only, and that their author
should review the plan. No finding asked for its removal, and
`final.md`'s own list does not cover those two repositories. The plan
now reads as if the prior art by Stevan had been read in full.

**Fix.** Restore the bullet, reworded with they/them.

### 8. The brief says editing is outside the plan

**Section:** "The proposal in brief", "The mutation layer", M13.

**Evidence.** "Mutation is a separate, experimental class that comes
last, if it comes at all" became "Editing is outside this plan". M15
asked only to leave phase 9 out of the delivery commitment. The
mutation layer section is still there, and M13 still recommends "(a),
then (b) as the last phase if asked for".

**Fix.** Say in the brief that editing is not in the delivery order
and point at the mutation layer section and M13.

### 9. The review notes were replaced, not amended

**Section:** "Review notes".

**Evidence.** M19 asked for one note, "Clauses were cut back", to say
why `always_matches` stays cut. The whole record of the second pass
is gone. Most of it is history that Git keeps. Two reasons are now
stated nowhere: the old gap 5, an origin field in the method slot,
was dropped because composition already records origin, and
`Field->sigil` was dropped as a repeat of the first character of
`name`.

**Fix.** Accept the shorter section, and keep those two reasons in
one sentence each, or restore the list. Low priority.

## Nits

- **`IO::OUT` and `FORMAT::REPORT`** ("Packages and namespaces"). M13
  asked for "slot kind and glob name". The plan picks a spelling that
  reads as a package name. Mark it as a placeholder for branch 1.
- **`evidence.dot`.** The cluster label became "Evidence from existing
  bindings". The class flag, `@ISA` and `PL_isarev` are not bindings.
  "Facts read without changing anything" was accurate.
- **MOP paragraph** in "Comparison with precedent". "We take that
  model whole" was replaced, so "We also take `methods`, ..." has
  nothing before it to add to.
- **Status line.** "This revision accounts for changes on
  `xperl/main` through `4e51f0f0c6`" is true for the cited lines. Of
  the files the plan cites, only `pp_ctl.c` differs between
  `9e398b8e72` and that commit, by one line at 15498, after every
  citation. The only change the plan uses is `b6682bd7a3`.

## Checked and holding

- `mro::get_isarev('Ghost::Parent')` returns the child and leaves
  `Ghost::Parent` without a stash. The `perlmeta` example works.
- `prototype("K::PI")` turns the compact entry into a glob.
- `always_matches` is declared at `op.h:293`, read at
  `pp_ctl.c:13715` and written nowhere.
- `S_dispatch_pattern_predicate_kind` (`pp_ctl.c:11392–11416`)
  separates `CvPREDICATE` from the `$subject` name test, so
  `is_predicate` as a flag test is right.
- `class.c:3658–3678` skips inherited aliases when it allocates
  indices. `sv.c:16442` sets `xhv_class_pending_roles` to NULL on
  cloning. `hv.c:1990–2001` saves and restores the iterator.
- Redefining a named sub with `eval` and rebinding the glob both
  leave an old reference calling the old body, and `undef &name`
  clears the body under a held reference.
- `HvSTASH_IS_CLASS` and `HvSTASH_IS_ROLE` exist in `hv.h`.
- Each `.svg` has the same text as a fresh `dot -Tsvg` of its `.dot`.
- `final.md` gained only the "Applied" section.

## Not verified

- The table's Python and Ruby cells, and the Class::Load and
  Class::Inspector paragraph, against the live documentation. They
  match what I know of those interfaces.
- That `XPerl::Kind::Timeout` "has kind `role`". It depends on
  creating a role from C at bootstrap, which `final.md` lists as
  unverified and the plan's own list covers as "the registry
  bootstrap path".
- The `gv.c`, `run.c` and `ext/attributes` line ranges, which were
  taken from `final.md` unchanged.
- The SVG layout as rendered. Only the text was compared.
