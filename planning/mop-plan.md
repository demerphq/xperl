# A meta-object protocol for XPerl: plan

Proposal dated 2026-12-15 on `xperl/mop`, based on `9e398b8e72`.
The [joint review](mop/reviews/final.md) covers the earlier draft.
This revision accounts for the withdrawal of the `Diagnostic`
predicate on `xperl/main` in `b6682bd7a3`.
The review branch now includes experimental mirrors. See
[perlmeta](../pod/perlmeta.pod) for the implemented interface.
M1 to M17 below are design decisions. The review numbers its findings separately.

## What was asked for

A clean way to ask the running program about itself. Walk namespaces. Find
subs and methods. Say whether a package looks like a class, from evidence
such as an `@ISA` of its own or being named in another package's `@ISA`.
It has to work on ordinary packages and it has to know about the things
XPerl added: `class`, roles, fields, signatures, async subs, multisubs and
predicates. It should be small, complete, consistent in its naming, and it
should follow precedent where precedent exists.

The language review already lists the gap. "No introspection. Nothing
lists a class's roles, fields or methods"
([review-language-features.md](review-language-features.md), section on
classes), and `perlclass` has carried "Metaprogramming" in its TODO since
the feature was added.

## The proposal in brief

Two builtins, `builtin::meta_package` and `builtin::meta_sub`, return
objects called mirrors. Start with experimental builtins and explicit
lexical imports. The seven mirror classes live under `XPerl::Meta`.
A package mirror reads a live stash. A method remembers a binding.
A Sub follows the code it was given. Fields, parameters, signatures
and clauses keep descriptions copied when requested.

One mirror class, `XPerl::Meta::Package`, covers a plain package, a
`class` and a `role`, because in Perl all three are a stash. Whether a
package is a class is reported as evidence, with one defined predicate on
top. The delivery order leaves editing out. See
[The mutation layer](#the-mutation-layer) and decision M13.

![The mirror classes and how to get from one to another](mop/mirrors.svg)

## Principles

1. **Reflection is separate from the objects reflected.** We add no
   `->meta` method and nothing to `UNIVERSAL`. A plain package cannot be
   given a method without changing it, and a `meta` method collides with
   Moose and Moo classes, which already have one. This is the
   stratification rule from Bracha and Ungar's mirrors paper.
2. **The mirrors match the language.** A class is a package in Perl, so
   one mirror covers both. A method is a name bound in a package, which
   is what `class.h` already calls a method slot. Where the language has
   no concept, such as a metaclass, the API has none either.
3. **State what each mirror keeps.** Hold the stash or code behind a
   live view. Copy a declaration that could disappear while its owner
   survives. See [When the program changes](#when-the-program-changes).
4. **Report facts. Name any judgement.** `kind` reports what was
   declared. `class_evidence` lists what the interpreter knows.
   `looks_like_class` is the one judgement and its rule is one sentence.
5. **Inspection is passive.** Enumeration and static metadata never
   call user code. Leave the inspected stash's keys, slot types,
   method caches and iterator alone. Skip `AUTOLOAD`, overridden
   `can`, attribute hooks, defaults and overload table construction.
   The interpreter can cache a private MRO. Explicitly requesting a
   code reference can materialise a compact entry (see Subs).
6. **Keep editing separate.** A mirror has no editing operations.
   References returned by `symbol` and `code` retain their usual
   powers. Assigning through a variable reference changes the variable.
7. **One naming scheme.** A bare plural is what the package itself
   holds (`methods`, `fields`, `roles`). An `all_` prefix adds what is
   inherited (`all_methods`). A singular with a name looks one up and
   returns `undef` when it is absent (`method('speak')`). Booleans start
   with `is_` or `has_`. `looks_like_class` is the exception, named
   after `looks_like_number` because it is a judgement and not a fact.
   `origin` always means the class or role that declared a thing.
8. **Packages are named by strings.** Calls that answer with packages
   return names, as `mro` and `@ISA` do. Everything that has no native
   handle in Perl comes back as a mirror.
9. **Deterministic order.** Lists that come from a hash are sorted by
   name. Clauses and parameters come in declaration order, and fields in
   layout order for `all_fields`. List queries return a count in
   scalar context.
10. **Errors are structured diagnostics.** Misuse throws a canonical
   `XPerl::Exception` with a catalog entry. Asking about something that
   is absent is not misuse and returns `undef` or an empty list.

## What exists today

The [probes](mop/reviews/astra.md#verification-and-limits) ran on
threaded 5.45.6 at `a7eca9b923`. They exercise current behaviour.

| Need | Reachable from Perl today | Missing |
| --- | --- | --- |
| Symbols in a package | `%Pkg::` and glob slots, under `no strict 'refs'` | A passive walk that ignores cached code slots |
| Nested packages | Stash keys ending in `::` | Nothing but convenience |
| Linear `@ISA` | `mro::get_linear_isa` | |
| Subclasses | `mro::get_isarev`, all descendants, after `use mro` | Direct subclasses only |
| Overloaded operators | `overload::Overloaded` and `overload::Method`, one operator at a time | The list |
| Declared class or role | `builtin::is_class_object` works on objects only | A test for a package. `B` has no accessor for `HvSTASH_IS_CLASS` |
| Roles of a class | `builtin::package_does(PKG, ROLE)`, yes or no | The list, direct or complete |
| Fields | `builtin::class_object_to_hash` on an instance | Fields of a class without an instance, and their attributes |
| Required methods | Composition errors only | The list |
| ADJUST blocks | Nothing | The list |
| Sub name, prototype | `Sub::Util::subname`, `prototype` | |
| Sub file and line | `B::svref_2object($cv)->FILE`, `->START->line` | A declaration line even for a plain sub. The first statement can be later |
| Sub kind | `B` and `CvFLAGS` bit tests. `attributes::get` reports `predicate`, `lvalue`, `method` | Named accessors for async, multi, method, lexical |
| Signature | The `B` op walk finds `multiparam`, and `->string` prints `$a,$b,:n,:m,%rest` | Structured parameters and defaults |
| Multisub clauses | `B::Deparse` prints them. `B::CV::MULTISUB_SCOPES` and `aux_list` are marked unstable | Clause records |

Some things the probes showed that shape the design:

- A multisub is one CV with `PERL_CVf_MULTISUB`. Its body is a `dispatch`
  over `\@_` with one `on` clause for each `multi` declaration, plus a
  final catch-all that throws the no-match diagnostic. `B::Deparse`
  prints it in that form. The clause lists are patterns, not signatures,
  and `CVf_SIGNATURE` is not set on the CV. The body is assembled when
  the enclosing scope ends, so its first `nextstate` carries that line
  and not the line of the first clause. Clauses cannot be added
  afterwards. A later `multi sub` of the same name is refused.
- An async sub is an XS factory CV with `PERL_CVf_ASYNC`. The Perl body
  is a second CV reached by `B::CV::ASYNC_BODY` and by `__SUB__`
  inside the body. A mirror has to
  look through the factory, or every async sub would report as XS with
  no line number and no signature.
- A class's `new` is the same CV as its `CONSTRUCT`, and
  `Sub::Util::subname` reports `Pkg::CONSTRUCT` for both. A sub has one
  name of its own and can be bound under several.
- A method composed from a role reports the role in its name
  (`Named::greet` found in `%Dog::`). Composition reads the same thing.
  It takes `CvSTASH` of a method, or the stash of an accessor's glob, as
  the provider when it looks for diamonds. Generated readers and writers
  are XS with `CvIsMETHOD` set. Every class and role stash also gets a
  generated `does`.
- A required method is a stub CV with `CvIsMETHOD` and no body, bound in
  the role's stash. `Named->can('speak')` is therefore true, and calling
  what it returns dies with "Undefined subroutine". A role that consumes
  a role holds the composed methods as references to CVs, not as globs.
- Method resolution writes into stashes. After `Kid->can('hello')` and
  `Kid->new`, `keys %Kid::` has gained `AUTOLOAD`, `can` and `new`.
  These are cache globs with `GvCVGEN` set and no sub of their own. A
  cache glob can still hold a real scalar. Skip only its cached code
  slot. At level -1, `gv_fetchmeth` avoids creating a missing top glob
  but can upgrade compact entries, cache a hit or miss in an existing
  glob, discard stale entries and warn about a missing parent. A hit
  can return the cache glob in the child, losing the owner's identity
  (`gv.c:889–1050`).
- `use overload` stores its handlers in the stash as subs named `((`,
  `(""`, `(+` and so on.
- A `use constant` entry is a scalar or array reference in the stash,
  and `sub name;` leaves the string `-1`. Neither has a CV until
  something asks for one. `K->can('PI')` turns the entry into a glob.
- Rebinding a name can leave the old CV callable. In contrast,
  `undef &held` clears the body even with another reference to that
  CV (`pp.c:1099`). A failed class definition clears storage too
  (`class.c:2432–2464`).
- There are no generator subs. `gen BLOCK` is an expression, and a sub
  that returns one is an ordinary sub. The mirror has no `is_generator`
  for that reason.
- The classes under `XPerl::Diagnostic` are plain packages with `@ISA`,
  set up from generated C tables. `builtin::is_class_object` is false for
  them. They are the nearest example of why the MOP must work on plain
  packages.
- `use xperl` imports its builtins and predicates lexically, with
  `builtin::export_lexically`. They never appear in a stash.
- Blessing into a package that does not exist creates an empty stash and
  leaves no other trace.
- `mro::get_isarev('Ghost::Parent')` lists a child even when
  `Ghost::Parent` has no stash. Clearing the child's `@ISA` removes the
  entry at once. So do `undef %Kid::`, deleting the child's stash, and
  leaving the scope of a `local @ISA`.
- `Carp` and `List::Util` have `@ISA = ('Exporter')`. Inheritance is how
  they get `import`, and by any `@ISA` test they are classes.

## API sketch

All examples assume the proposed experimental imports below and
`use xperl` for the language features.

### Packages and namespaces

```perl
use xperl;
use builtin qw(meta_package meta_sub);

my $pkg = meta_package('My::App');      # undef when there is no stash
my $cls = meta_package($object);        # the package the object is blessed into

say $pkg->name;                         # My::App
say $pkg->kind;                         # 'package', 'class' or 'role'

say for $pkg->symbols;                  # '$VERSION', '%CONFIG', '&run', '@ISA'
say for $pkg->symbols('&');             # code symbols only
my $ref = $pkg->symbol('%CONFIG');      # \%My::App::CONFIG, or undef
                                        # never creates the variable
say for $pkg->overloads;                # '""', '+': operators overloaded here

say for $pkg->packages;                 # 'My::App::Model', 'My::App::View'

for my $sub ($pkg->subs) {              # XPerl::Meta::Sub, every code symbol
    say $sub->name, ' at ', $sub->file // '?', ':', $sub->line // '?';
}
my $run = $pkg->sub('run');             # or undef
```

Where a slot has a sigil, its name carries it, as in Package::Stash and Paul Evans's
`meta`. A symbol's value is an ordinary reference. We add no mirror class
for variables, because a reference already says everything about one.

List filled slots only. For IO and FORMAT use the slot kind and
glob name. The spellings `IO::OUT` and `FORMAT::REPORT` are
placeholders until branch 1. A glob with
`GvCVGEN` set can contribute a variable even when its code is cached.
Omit nested stashes, overload handlers and compiler bookkeeping
such as an anonymous sub's internal `__ANON__` slot. Keep real slots
sharing those names. `packages` gives immediate children. A recursive
client starts at `main`, visits each stash once by identity and
records aliases without following them again, including `main::main::`.

`overloads` lists locally installed operators. Use `overload::Method`
for one handler. `subs` follows the code names in `symbols('&')`,
including imports, aliases, constants and forward declarations.
Enumeration preserves an active `each %Pkg::` iterator. Save and restore
it as in `hv.c:1990–2001` or walk the buckets directly.

`meta_package` accepts a name, a blessed reference or a stash
reference. An absent name returns `undef` without creating a stash.
An identifiable unnamed stash can be inspected by identity. Its
`name` is undefined and `is_current` false. Local slots remain
readable. See [When the program changes](#when-the-program-changes)
for queries that need a current name. Reject other unblessed
references.

### Is it a class?

```perl
my $pkg = meta_package('XPerl::Diagnostic::Error');

say $pkg->kind;                         # 'package': not declared with class
say join ' ', $pkg->class_evidence;     # includes isa and subclassed
say $pkg->looks_like_class ? 'yes' : 'no';   # yes
say 'has children' if grep { $_ eq 'subclassed' } $pkg->class_evidence;

say for $pkg->superclasses;             # 'XPerl::Diagnostic'  (its @ISA)
say for $pkg->mro;                      # itself first, as mro::get_linear_isa
say for $pkg->subclasses;               # direct subclasses only
say for $pkg->all_subclasses;           # every descendant
```

`class_evidence` returns tags in a fixed order. Each tag is a fact the
interpreter holds or can find with a lookup that changes nothing.

| Tag | Meaning | Source | Cost |
| --- | --- | --- | --- |
| `declared` | Declared with `class` | `HvSTASH_IS_CLASS` | Flag test |
| `isa` | Its `@ISA` has elements | The array | One glob lookup |
| `subclassed` | Named in a live `@ISA` elsewhere | `PL_isarev` | One hash lookup |
| `constructor` | Finds `new` | Static resolver | MRO walk |
| `overload` | Finds `((` | Static resolver | MRO walk |
| `destructor` | Finds `DESTROY` | Static resolver | MRO walk |

![Where the evidence comes from](mop/evidence.svg)

The three lookups share the [static resolver](#static-resolution).
Looking for `((` avoids rebuilding the overload table. `HvAMAGIC`
can indicate an invalidated table, and `Gv_AMG` can rebuild it,
attach magic or throw.

`looks_like_class` is false for a role. For anything else it is true
when `class_evidence` is not empty. That is the whole rule. A role is
left out because it cannot be instantiated or inherited from, whatever
methods it has. `kind` already says that it is a role, so there is no
tag for that.

A hand-written class with only a `new` method qualifies. So does
a utility that exports a function named `new`. Both `Carp` and
`Exporter` qualify through inheritance. M7 explains the alternative
and asks for Stevan's view.

What is knowable about "the target of another `@ISA`" deserves a precise
answer. The interpreter keeps a reverse index, `PL_isarev`, so that it
can invalidate method caches. `@ISA` magic updates it on every
assignment, including the ones made by `use parent`, `use base` and
`:isa`. Reading it is one hash lookup and needs no scan of the symbol
table. It records every descendant, so direct subclasses are found by
checking each descendant's own `@ISA`. Its limits are these. It only
knows `@ISA` arrays that exist now, so a child class that has not been
loaded yet is invisible. The `mro` documentation describes it as internal
bookkeeping and promises nothing about packages that are deleted, though
the probes show a deleted or emptied child leaving the index at once.
`UNIVERSAL` has no entry for the packages that inherit from it
implicitly. And the index is keyed by name, so the parent need not
exist. The last point means
`subclassed` can only be asked of a package that has a stash, because
`meta_package` returns `undef` otherwise. For a missing name the
reverse index still answers the question without creating the parent.

```perl
use mro ();
my $name = 'Ghost::Parent';
my $parent = meta_package($name);
say 'has descendants' if !$parent && @{mro::get_isarev($name)};
```

### Static resolution

Check that the stash still has a current name before starting the
walk. Linearization can throw for an unnamed stash
(`mro_core.c:255,422`), as can method lookup (`gv.c:903–907`).
Walk `mro_get_linear_isa`, then `UNIVERSAL` and its ancestors. Read
existing entries in place. Skip missing ancestors without warning.
Ignore a cached code slot, recognise a CV reference, constant or
declaration in compact form, and return the defining stash, key and
slot for the first binding. Never use a cache glob as the owner.
`find_method`, `all_methods`, evidence and completion share this walk.

Only existing bindings count. A synthetic `CORE::` sub that would
have to be created and a name supplied solely by `AUTOLOAD` are
outside the walk. An installed `AUTOLOAD` itself can be found.
An overridden `can` cannot affect the result.

### Subs

Taking `\&No::Such::f` can create both a stash and a stub before
`meta_sub` runs. For a lookup by name, guard both steps.

```perl
my $pkg = meta_package('My::App');
my $found = $pkg && $pkg->sub('fetch');
```

For a known sub or a reference already in hand, use `meta_sub`.

```perl
my $sub = meta_sub(\&My::App::fetch);

say $sub->name;             # 'fetch'
say $sub->package;          # 'My::App'
say $sub->fullname;         # 'My::App::fetch'
say $sub->file // '?', ':', $sub->line // '?';
my $code = $sub->code;      # the code reference

$sub->is_async;             # declared with async
$sub->is_multi;             # a multisub or multi method
$sub->is_method;            # declared with method
$sub->is_predicate;         # has :predicate
$sub->is_lexical;           # declared with my or state
$sub->is_anon;
$sub->is_xs;                # implemented in C
$sub->is_constant;          # inlinable constant
$sub->is_lvalue;
$sub->has_body;             # false for a forward declaration

say $sub->prototype // 'none';
say for $sub->attributes;   # core attributes only
```

`name` and `package` are the sub's own, the ones `caller` and
`Sub::Util::subname` report. They do not change when the sub is imported
somewhere else. For `sub Other::f { }` written in package `main`,
`package` is `Other`, where the name lives, and not `main`, where the
code was compiled. An anonymous sub is named `__ANON__`.

For an async factory, follow the body CV for source, signature and
declaration flags. `is_xs` describes the implementation of the sub,
so it is false here and true for a generated XS accessor. `code`
returns the supplied CV. Inside the body, `meta_sub(__SUB__)` describes
the body itself. Compare its `code` by reference identity with the
public factory to tell them apart. They share a name and compare
unequal as mirrors. Calling the body reference does not give the
factory's interface. The factory owns the body (`run.c:1502–1517`).
A strong reverse link would cycle, and resolving by name can find
a replacement or miss an anonymous sub.

`line` reports the first executable statement when available, otherwise
`undef`. A sub declared on line 43 in the probe had its first COP on
line 45. A multisub's generated body can point to the end of the
enclosing scope. Individual clauses have their own locations.

`is_lexical` describes the declaration. Exporting a package sub
lexically leaves it a package sub. `is_predicate` tests the declaration
flag. The legacy implicit `$subject` convention recognised by dispatch
does not set that flag. `attributes` reports core attributes only.
`attributes::get` can invoke `FETCH_CODE_ATTRIBUTES`
(`ext/attributes/attributes.pm:94–105`).

A compact entry supplies its name, package, prototype, constant
status and body status without conversion. Only an explicit request
for a handle (`code` or `symbol('&PI')`) may upgrade it to a glob.
Even ordinary `prototype("K::PI")` can force this upgrade today.

### Signatures

```perl
sub resize ($self, $width, $height = $width, :$unit = 'px', %rest) { ... }

my $sig = meta_sub(\&resize)->signature;    # undef when there is none

say $sig->min_args;                 # 2
say $sig->max_args // 'unbounded';  # %rest leaves the maximum open
say $sig->text;                     # ($self, $width, $height = ..., :$unit = ..., %rest)

for my $p ($sig->params) {
    printf "%-8s %-10s %s\n",
        $p->name,                   # '$self', '$width', '$height', '$unit', '%rest'
        $p->kind,                   # 'positional', 'named' or 'slurpy'
        $p->is_required ? 'required' : 'optional';
}
say +($sig->params)[2]->default_mode;  # '=', '//=', '||=' or undef
```

Bounds count caller-supplied positional arguments. Exclude the implicit
method invocant. Either kind of slurpy parameter leaves `max_args`
undefined. A slurpy hash still requires an even tail. For example,
`sub sh ($a, %rest)` accepts `sh(1, k => 1, k2 => 2)` and has a
minimum of one. Named parameters add no positional slots.
For `sub named (:$key)`, both bounds are zero, yet
`named()` fails. A named parameter with `is_required` needs a pair.
`named(key => 1, key => 2)` succeeds with the last value and an odd
tail fails. Describe named requirements separately from the bounds.

A default is code, not a value, so the mirror reports that a default
exists and which operator introduced it. It does not run the default and
it does not print it. `text` writes `...` in its place. Printing source
is `B::Deparse`'s job. An unnamed placeholder such as `$` has a `sigil`
and an `undef` name.

`signature` is `undef` for a sub without a signature, for XS and for a
multisub. A multisub has clauses instead.

### Multisub clauses

```perl
multi sub area (['circle', $r])               { 3.14159 * $r ** 2 }
multi sub area (['rect', $w, $h] if $w > 0)   { $w * $h }
multi sub area ($other)                       { die "unknown shape" }

my $sub = meta_sub(\&area);
say $sub->is_multi;                 # true

for my $c ($sub->clauses) {
    my ($min, $max) = ($c->min_args, $c->max_args);
    my $range = !defined $min ? 'unknown'
              : defined $max ? "$min..$max" : "$min or more";
    printf "%d line %s: %s%s binds %s\n",
        $c->index, $c->line // '?', $range,
        $c->has_guard ? ' guarded' : '',
        join ', ', $c->bindings;
}
```

List source clauses in declaration order, indexed from zero. Omit
the generated no-match clause. The bounds describe the head's
structural arity, excluding the method invocant. They cannot say
whether a guard succeeds. An unknown head has undefined bounds.
A known minimum and undefined maximum mean an open upper bound.

Keep the structured facts. A tool wanting text can load `B::Deparse`
itself. A header COP locates code but cannot recover the original
tokens after source filtering. Keeping source would cost space for
every clause. See M8 and the [review notes](#review-notes).

### Classes, roles, methods and fields

```perl
role Named {
    field $name :param :reader;
    method greet { "hi $name" }
    method speak;                               # required
}
class Animal {
    field $legs :param = 4;
    field $secret :private = 1;
    ADJUST { ... }
    method legs { $legs }
}
class Dog :isa(Animal) :does(Named) {
    field $breed :param //= 'mutt';
    method speak ($loud = 0) { 'woof' }
    async method fetch ($what) { $what }
}

my $dog = meta_package('Dog');

say $dog->kind;                         # class
say $dog->is_sealed;                    # true once the class block is complete
say for $dog->superclasses;             # Animal
say for $dog->roles;                    # Named      (named in :does)
say for $dog->all_roles;                # every role $dog does: roles of roles,
                                        # and roles of parent classes

for my $m ($dog->methods) {             # XPerl::Meta::Method, sorted by name
    printf "%-6s from %-6s %s\n",
        $m->name,                       # the name it is bound under
        $m->origin,                     # the class or role that declared it
        $m->is_required ? 'required' : $m->sub->is_async ? 'async' : '';
}
# CONSTRUCT from Dog
# does      from Dog
# fetch     from Dog    async
# greet     from Named
# name      from Named
# new       from Dog
# speak     from Dog

my $m = $dog->find_method('legs');      # resolved along the MRO
say $m->owner;                          # Animal: the package that holds it
say $m->sub->fullname;                  # Animal::legs

my $name = $dog->method('name');
say $name->field->name;                 # '$name': a generated accessor
say $name->is_generated;                # true: the core wrote it

for my $f ($dog->all_fields) {          # XPerl::Meta::Field, in layout order:
                                        # parents, then roles, then its own
    printf "%-8s view=%s origin=%s storage=%s param=%s%s%s\n",
        $f->name,                       # '$legs', '$secret', '$name', '$breed'
        $f->viewing_class,              # Dog
        $f->origin,                     # the declaring class or role
        $f->storage_owner,              # class that allocated the slot
        $f->param_name // '-',
        $f->is_private ? ' private' : '',
        $f->has_default ? ' default ' . $f->default_mode : '';
}
say for map { $_->name } $dog->field(q{$name})->accessors;    # name

say for map { $_->name } meta_package('Named')->required_methods;   # speak
say scalar meta_package('Animal')->adjust_blocks;                   # 1
```

A `Method` describes a binding. `name` is the key it is
found under. `owner` is the package whose stash holds it. `origin` is the
class or role that declared it. `sub` is the mirror for its code.
`field` is set for a generated accessor. Keeping the binding apart from
the sub is what lets `new` and `CONSTRUCT` be two methods with one sub.

The words are those of the role algebra in `class.h`, which Stevan wrote
up in `p5-Roles-Algebra`. There a method slot is Required, Defined with
one origin, or Conflicted with several. A conflict is a composition
error, so after sealing only the first two exist, and `is_required`
tells them apart. A requirement is a stub with no body, so its `sub` has
a false `has_body`. The algebra calls the difference between a declared
method and one a field attribute generated its provenance. That is
`is_generated` and `field`. `origin` reads what composition reads: the
stash a method was compiled in, or for a generated accessor the stash
its glob lives in. For a plain package it is the sub's own package, so
a different origin can suggest an import. It can also indicate a
mixin or composition. For generated accessors, report whether the
binding reads, writes or does both through `accessor_kind`. Other
bindings return `undef` for this query.

For native classes and roles, `methods` lists declared, composed
and generated methods, including requirements. `required_methods`
lists the requirements. A plain package's `methods` uses the sub's
own package as a heuristic for ownership. Count a local constant or
forward declaration before and after a glob upgrade. The heuristic
can miss a genuine method installed by glob assignment, Role::Tiny
or Moo. `method($name)` uses the same local rule. Lexical methods
have no stash binding.

`find_method` uses [static resolution](#static-resolution).
`all_methods` collects visible names, including imports and
`UNIVERSAL`, and resolves each with the same rule. A requirement
remains visible as a binding with a bodyless stub. Both lookups
preserve the key under which a sub was found. For example, suppose
`Kid` installs `Source::f` over an inherited `Parent::f`.

```perl
my $kid = meta_package('Kid');
my $winner = $kid->find_method('f');
say $winner->owner;                     # Kid
say $winner->origin;                    # Source
my @names = $kid->symbols('&');         # includes &f
my $code = $kid->sub('f');              # Sub for Source::f
```

Filtering imports first would incorrectly expose `Parent::f`.
Completion must show the winner that `find_method` reports.

`roles` lists direct native compositions and direct diagnostic
registry assignments. `all_roles` gives the nominal closure through
composition and inheritance, using the same rules as infix `does`
and `builtin::package_does`. Neither query invokes a user's `DOES`.
See [Interplay with the exception work](#interplay-with-the-exception-work).

`adjust_blocks` gives Sub mirrors for this class's ADJUST blocks
in declaration order, including blocks installed by composition in
their installation order. Parent blocks belong to the parent.
A plain package answers false to `is_sealed`.

`viewing_class` names the class whose layout the caller asked for.
`origin` names the class or role that declared the field.
`storage_owner` names the class that allocated the slot, so an
inherited alias keeps the parent's storage owner. `fields` includes a
local `:inherited` declaration as an alias with its local accessors.
`is_inherited` marks that explicit alias. `field($name)` looks up the
local declaration, including composed fields. `all_fields` lists
each storage slot once in the viewed layout, with the original
declaration for an aliased slot. Two distinct private fields of the
same name stay separate. An inherited alias allocates no new index
(`class.c:3658–3678`).

The mirror reports that a private field exists. `perlclass` already says
`:private` does not hide a field from debugging interfaces. A field
mirror describes the declaration and does not read values, which is M9.
When the field-level `:shape` from the
[conceptual-integrity plan](conceptual-integrity-plan.md#design-note-a-declared-public-shape)
lands, `Field` gains `in_shape`, and the dispatch matcher and the mirror
must ask the same C function which fields an outside pattern may see.

### Errors

Wrong arguments throw. A missing answer does not.

```perl
meta_package('No::Such');           # undef
meta_package(undef);                # throws ERROR_META_PACKAGE_NAME_REQUIRED
meta_sub('not code');               # throws ERROR_META_CODE_REFERENCE_REQUIRED
$pkg->symbol('CONFIG');             # throws ERROR_META_SYMBOL_SIGIL_REQUIRED
$pkg->symbol('%CONFIG');            # undef when there is no such hash
```

The codes are placeholders. Give each a `diag_conf.pl` entry with
typed parameters and a subject from the closed list in the proposed
diagnostic hierarchy (`planning/exception-model-proposal.md` on
`xperl/exception-proposal`).
Use `find_diagnostic` today and `has_condition` for the proposed
ordinary condition test. A stale binding and a malformed request
need distinct diagnostics. A missing lookup returns `undef`.

### Mirror identity

`==` compares what the mirrors describe. Different mirror kinds
compare unequal. `!=` negates that comparison. `eq` compares the
short descriptions, such as `XPerl::Meta::Sub(My::App::fetch)`.
Two anonymous subs can print alike.

| Mirror | Identity for `==` |
| --- | --- |
| Package | Stash identity, even after deletion |
| Sub | CV identity or the same retained compact binding (M15) |
| Method | Owner stash, binding key and bound Sub. Dog's `new` and `CONSTRUCT` are distinct bindings |
| Signature | Same Sub and same copied signature description |
| Parameter | Same signature and parameter index |
| Clause | Same Sub, clause index and copied clause description |
| Field | Same viewing stash, declaring stash, declaration and storage slot where assigned |

Compare copied facts, including names and locations, without asking
the current body. A replacement with different facts compares unequal
even at the same index. Identical descriptions of the same subject
compare equal. A copy does not identify a compilation event.

### When the program changes

A Package pins the stash. Read its own slots afresh on each call,
including a binding temporarily installed by `local`. After deletion
or replacement, `is_current` is false. On a stale or unnamed stash,
throw a diagnostic identifying that condition for queries that need
the reverse index or the MRO. These include `subclasses`,
`all_subclasses`, `mro`, `find_method` and `all_methods`. Reject
`class_evidence` as a whole. It needs the index for `subclassed` and
the walk for `constructor`, `overload` and `destructor`. The same
diagnostic applies to `looks_like_class` when it needs evidence.
Otherwise the old mirror could report the new package's children
or inherited methods.

A Sub pins its CV. Rebinding the name leaves the mirror with the
old CV. Filling in a stub on that CV makes its body visible, and
`undef &name` can clear the body in place. A Method keeps the
binding and its origin. Replacing the binding makes `is_current`
false. Its Sub continues to describe the retained CV.

For a compact entry retain the stash, key, value and declaration
facts. `code` may materialise the original binding only if its
identity can still be established. An intervening upgrade of a
scalar constant preserves the value SV (`gv.c:549–551` and the
[identity probe](mop/reviews/fable-probe-constant-identity.pl)).
Check the binding as well as the value. A placeholder such as
`sub later;` has no comparable value identity after replacement.
Report a stale binding whenever continuity cannot be established.
Never hand out the replacement by looking up the name again.

Signature, Parameter, Clause and Field mirrors own copies of their
descriptions, including strings and locations. A retained index into
a freed pad or op tree would be unsafe. `Clause->sub` still returns
a live Sub. A Field taken during a class-body `BEGIN` describes what
was known then, even if sealing fails and the class data is cleared.
A future live child would need a generation check on every access.

### Other object systems

A Moose, Moo or Object::Pad class is a plain package to these mirrors.
Its methods, `@ISA` and evidence are reported. Its attributes are not,
because they live in that system's own metaobjects. `$class->meta`
remains the way to ask Moose about a Moose class. We add no hook by
which a package could substitute its own describer (M17).

## The whole surface

This is the complete proposed API. If something is not here, the plan
does not include it.

| Class | Methods |
| --- | --- |
| builtins | `meta_package`, `meta_sub` |
| `Package`, namespace | `name` `kind` `is_current` `symbols` `symbol` `overloads` `packages` `subs` `sub` |
| `Package`, class view | `class_evidence` `looks_like_class` `is_sealed` `superclasses` `mro` `subclasses` `all_subclasses` `roles` `all_roles` `methods` `all_methods` `method` `find_method` `required_methods` `fields` `all_fields` `field` `adjust_blocks` |
| `Sub` | `name` `package` `fullname` `file` `line` `code` `prototype` `attributes` `signature` `clauses` `is_async` `is_multi` `is_method` `is_predicate` `is_lexical` `is_anon` `is_xs` `is_constant` `is_lvalue` `has_body` |
| `Method` | `name` `owner` `origin` `sub` `field` `accessor_kind` `is_required` `is_generated` `is_current` |
| `Field` | `name` `viewing_class` `origin` `storage_owner` `param_name` `is_private` `is_inherited` `has_default` `default_mode` `accessors` |
| `Signature` | `params` `min_args` `max_args` `text` |
| `Parameter` | `name` `sigil` `kind` `index` `is_required` `default_mode` |
| `Clause` | `index` `sub` `file` `line` `bindings` `has_guard` `min_args` `max_args` |
| every mirror | `==`, `!=` and a description when used as a string |

The class view works on any package. Plain packages have no native
fields, requirements or ADJUST blocks. Their `superclasses` come
from `@ISA`. Registered diagnostics can have nominal roles.

Keep links between mirrors and facts whose existing equivalents
would run user code, change representation or lose binding identity.
Keep `prototype`, clause location and `Clause->sub` on those grounds.
Defer `version` (a tied `$VERSION` could run `FETCH`), general
attributes, `has_evidence`, `all_packages` and `pattern_text`.
Use the existing operations for invocation, MRO selection, setting
names and prototypes, inspecting op trees and reading field values.

## Mapping onto internals

![Which interpreter structure each mirror reads](mop/internals.svg)

Amber boxes hold data with no stable route to Perl today.

| Mirror call | Reads |
| --- | --- |
| `Package->symbols`, `symbol`, `packages` | Stash entries and glob slots. Entries that are not full globs (constants, sub references and `sub name;` placeholders) are read without upgrading them. For `GvCVGEN`, skip only the cached code slot |
| `Package->sub`, `subs` | Retain the compact binding until an explicit handle request |
| `overloads` | Stash keys that begin with `(`, less the `((` and `()` markers |
| `kind`, `is_sealed` | `HvAUXf_IS_CLASS`, `HvAUXf_IS_ROLE`, `HvAUXf_IS_CLASS_SEALED` |
| `superclasses`, `mro` | `@ISA` and `mro_get_linear_isa`. For a `class`, `@ISA` already mirrors `xhv_class_superclass` |
| `subclasses`, `all_subclasses` | `PL_isarev` |
| `roles`, `all_roles` | Shared direct-role iterator over `xhv_class_pending_roles` and registered assignments. Use `xhv_class_roles` and nominal inheritance rules for the closure (gap 5) |
| `methods` on a class or role | The stash. `origin` is `CvSTASH`, or the glob's stash for an accessor. `field` comes from the origin's `proto_role` |
| `methods` on a plain package | Local compact declarations and code slots filtered by the sub's own package |
| `find_method`, `all_methods`, evidence | Static resolver over existing entries and the linear MRO, including `UNIVERSAL` |
| `fields` | `xhv_class_fields`, a `PADNAMELIST`, and each `padname_fieldinfo` |
| `adjust_blocks` | `xhv_class_adjust_blocks` |
| `Sub` flags | `CvFLAGS`: `CVf_IsMETHOD`, `PERL_CVf_ASYNC`, `PERL_CVf_MULTISUB`, `PERL_CVf_PREDICATE`, `PERL_CVf_FORWARD_DECL`, `CVf_LEXICAL`, `CVf_ANON`, `CVf_ISXSUB`, `CVf_CONST`, `CVf_LVALUE` |
| `Sub->name`, `package` | `CvGV` or the name HEK |
| `Sub->file`, `line` | `CvFILE` and the first executable statement's COP when available. Follow the async body. Use the clause header COP for `Clause->line` |
| `Signature`, `Parameter` | `struct op_multiparam_aux`: `min_args`, `n_positional`, `n_named`, `slurpy`, pad offsets, and the named entries with `is_required`. Names come from the pad. Default modes come from the `paramtest` ops |
| `Clause` | The multisub body's `dispatch_on_aux`, and each clause's `dispatch_pattern_aux` with its `header_cop` and retained `pattern` |

[When the program changes](#when-the-program-changes) lists the
retained identities and the copied descriptions. Hold no raw pointer
into a pad or op tree. Check that interpreter cloning carries both
kinds of mirror to the child's own data. Measure the cost of copying
descriptions. Callers wanting only names can ask for `symbols('&')`.

## Gaps in the core

The first six items affect the read layer. The rest can wait.

1. **Signature records.** Factor the signature walk in
   `pp_ctl.c:11448–11465` into a private accessor. Test method
   prologues and following an async factory to its body. The
   predicate check nearby distinguishes declared predicates from
   the implicit convention. Share the parameter facts with
   `B::Deparse`, which drops named parameters in the probe.
2. **Default modes.** Whether a positional default came from `=`, `//=`
   or `||=` lives in the `paramtest` ops. The accessor above should
   return it for each parameter.
3. **Clause records.** `B::CV::MULTISUB_SCOPES` and `aux_list` say their
   layout is not a stable interface. Add accessors for the clause count
   and for each clause's header COP, pattern aux, guard presence and
   bindings. A clause's argument counts are worked out by
   `S_multisub_head_arity` for the unreachable-clause warning and then
   dropped. Verify that it works on a retained pattern before
   reusing it. Preserve the difference between unknown and open
   bounds.
4. **Static resolver and compact bindings.** Share the walk described
   above. Verify which compact forms can be recognised after an
   upgrade. A placeholder's spelling alone cannot prove identity.
5. **Direct roles.** `xhv_class_pending_roles` records the roles named
   in `:does`. Verify that it survives sealing. Today
   `sv.c` sets it to NULL when the stash is cloned for a thread, under a
   comment that says sealing consumes it. The child would lose the direct native
   assignments. Rename the member to say what it now is, and
   duplicate it. Method origin needs nothing new. Composition already
   takes `CvSTASH`, or the glob's stash for an accessor, as the
   provider, and the mirror should call the same helper.
   Include the registry iterator when the exception work supplies
   it. Keep role and field metadata valid in child interpreters.
6. **Lines.** Skip a method's `methstart` prologue and inspect the
   async body. Return the first executable statement's line or
   `undef`. Check individual clause header COPs separately.
   Cost exact declaration locations together for subs, clauses,
   classes and fields. A package can reopen across many files.
   An ADJUST block uses its Sub's location.
7. **Role consumers.** Nothing records which classes consume a role.
   There is no `PL_isarev` for roles. M10 decides whether to add one.
8. **Lexical scope.** Lexical subs and lexical imports live in pads.
   Nothing lists what a scope can see. M11.
9. **Class-level attributes.** `:accept_blessed` is a field of the aux
    structure with no reader. It is not in the first API. Add
    `referent_type` to `Package` when someone needs it.

## Layers

![Layers of the proposal and their clients](mop/layers.svg)

The builtins and mirror methods live in core C over private
accessors. Share those accessors with `B`, `B::Deparse` and the
dispatch matcher where they need the same answer. The REPL uses
the mirrors. Inspection never loads a deparser.

`XPerl::REPL::Complete` is the first client. It walks stashes under
`no strict 'refs'` today to complete package, sub and method names, and
its filter for stash keys is a regex. It moves to `symbols`, `packages`
and `all_methods` in the first branches.

### The mutation layer

This is not needed for anything in the request, and the plan works
without it. If we build it, it is an `XPerl::Meta::Editor` with
`add_sub`, `remove_sub`, `add_symbol` and `set_superclasses`, behind an
experimental warning.

The editor would have its own entry point. References obtained from
mirrors would retain their usual powers. The editor would start
with plain packages, where it replaces glob assignment under `no strict 'refs'` and nothing
more. A sealed `class` refuses every edit with a diagnostic. Building a
`class` at run time would need the composition pipeline to accept
programmatic input, which is a project of its own and is not planned
here. We define no metaclasses and no hooks into dispatch or
construction.

## Comparison with precedent

| System | Discovery | Ownership | Passive inspection |
| --- | --- | --- | --- |
| XPerl today | Stash keys and `mro::get_isarev` | `Sub::Util::subname` gives the sub's name | `can` can upgrade entries and cache a result |
| XPerl proposed | `packages`, `subclasses`, `class_evidence` | Method records key, owner and origin | Resolve existing slots without dispatch |
| Python | [`inspect.getmembers_static`](https://docs.python.org/3/library/inspect.html#inspect.getmembers_static) | Inspect each class namespace along the MRO | Skips dynamic attribute lookup and can return a different set of members |
| Ruby | `instance_methods(false)` for local methods | [`Method#owner` and `original_name`](https://docs.ruby-lang.org/en/master/Method.html) distinguish owner and original spelling | Listing method names needs no call to their bodies |

Static discovery can miss a dynamic member and reveal a binding
that ordinary lookup hides. The same qualification applies here.

**Plain Perl packages.** [Class::Load](https://metacpan.org/pod/Class::Load#is_class_loaded)
asks whether a package looks loaded. A versioned utility package can
pass that test without inheritance or a constructor.
[Class::Inspector](https://metacpan.org/pod/Class::Inspector#subclasses)
offers discovery of loaded subclasses and methods. The evidence
list exposes which facts led to a class judgement.

**Class::MOP and Moose (Stevan Little).** Class::MOP's documentation says
it "makes no attempt to change the behavior or characteristics of the
Perl 5 object system, only to create a protocol for its manipulation and
introspection". We keep that aim for the introspection half. We take its
vocabulary (`superclasses`, `subclasses`, `get_all_methods` becoming
`all_methods`) and its rule for what belongs to a package: a sub is a
method of a package when `get_code_info` says its own package is that
package. Its documentation is candid that this "requires some heuristics
(aka guessing)", which is why we also offer `subs`, which does not guess.
We differ in three ways. Class::MOP keeps a metaclass instance for each
class in a global cache, and our mirrors retain only their subject or
copied descriptions. Class::MOP is a "class builder builder" with
four sub-protocols
meant to be subclassed, and we have no intercession because `class`
fixes the semantics in core. And its `subclasses` includes indirect
ones, where ours is direct and `all_subclasses` is the complete list, to
match the rest of our naming.

**The role algebra (Stevan Little).** This is the precedent closest to
home, because it is already in the tree. `class.h` implements the model
that `p5-Roles-Algebra` writes down: every class and role is built from
a proto-role, a method slot is Required, Defined or Conflicted, and two
things are the same when they have the same origin stash. We take its
vocabulary for `Method` and `Field` unchanged, so that the mirror
describes composition in the words its author uses. `origin`,
`is_required`, and provenance as `is_generated` and `field` come
from that model. The section on queries separates the declared
relationship, `does`, from the structural one, `DOES`. `roles` and `all_roles` are the
declared one. The algebra's aliasing and exclusion transforms are not
implemented in XPerl. When they are, a `Method` already has what it
needs, a `name` that can differ from its sub's name.

**p5-mop-redux and MOP (Stevan Little).** p5-mop-redux aimed for a
smaller MOP "compatible with old-style Perl 5 objects" that would "lean
on existing Perl conventions", with `mop::role` as the base and
`mop::class` extending it. Its README now marks it deprecated. The later
`MOP` distribution is the closest precedent for this plan. Its
metaobjects are stateless wrappers over ordinary packages,
`MOP::Method` wraps the code reference, and all state stays in the
package. Our child mirrors keep copied descriptions. We take `methods`, `roles`,
`required_methods`, `is_required` and the idea that a method records
where it came from (`origin_stash`, our `origin`). We differ in five
places. MOP's `all_methods` is every code slot in the stash, which we
call `subs`, and our `all_` means inherited, as in Object::Pad and
Smalltalk. MOP has `MOP::Role` and `MOP::Class`, and
`MOP::Util::get_meta` chooses between them by whether `@ISA` is empty,
after asking the package for a `METACLASS` method. We have one
`Package`, report the evidence (M2), and have no such hook (M17). MOP
stores roles and slots in `@DOES` and `%HAS`, which XPerl's `class`
keeps in the stash's aux structure. MOP calls them slots, and we say
fields because the keyword is `field`. And MOP's method mirror is the
code, where ours is the binding, because a core class binds one CV
under two names and generates accessors that belong to a field.

**`meta` and PPC 0022 (Paul Evans).** This is the nearest thing to a
core Perl proposal, and the `perlclass` TODO points at it. It is a CPAN
module at 0.015 and is not in blead. We follow its sigiled symbol names,
its split between a literal view and a filtered view (`list_globs`
against `list_symbols`, our `subs` against `methods`), and its
metasignature: `min_args`, `max_args`, and named parameters with
`is_required`, map one to one onto ours. We differ in naming and in
scope. `meta` has `get_`, which throws, and `try_get_`, which returns
`undef`, with `can_` deprecated. We have one lookup that returns `undef`
(M4). `meta` mixes inspection and mutation on the same object
(`add_symbol`, `remove_symbol`, `set_subname`), and we separate them.
`meta` has glob and variable metaobjects, and we return references. Its
own TODO says it does not yet cover classes, methods and fields, which is
most of what we need. `meta::package` does have `is_class`, which is
our `kind`. PPC 0022 lists PadWalker-style access to lexicals under
rejected ideas, as not useful at the time, and M11 defers it too. Using
the `meta::` namespace itself
would clash with the CPAN module, so M1 recommends our own.

**Object::Pad::MOP (Paul Evans).** The working MOP for the syntax that
`class` grew from. Its documentation says it is "designed to be
compatible with MOP::Class" where possible. We take `direct` against
`all` as the main distinction, though we spell direct as the bare noun,
and we take `required_method_names`, which it calls temporary "pending a
metatype for required methods". Our `Method` with `is_required` is that
metatype. We differ in that its lookups return metaobjects for
superclasses and roles where ours return names (M3), its `get_` methods
throw, its method mirror exposes neither body nor signature, and it
builds classes (`begin_class`, `add_field`, `seal`), which we leave out.

**Corinna.** The MVP document lists "MOP: The metaobject protocol,
similar to `Class::MOP`" as stage 6 and never specifies it. The only
API-like names are pseudocode in the construction RFC. There is nothing
to follow beyond the intent, which this plan serves.

**Package::Stash, mro, Sub::Util, Sub::Identify.** These stay. The
mirrors do not wrap them and do not replace them. We take
Package::Stash's sigiled arguments, `mro`'s convention of returning
names, and Sub::Identify's rule that an aliased sub reports its original
name. `overload::Overloaded` and `overload::Method` stay as well, and
`overloads` adds only the list they lack. Class::MOP has a larger
overload interface with its own metaobject, which we do not need.

**CLOS and The Art of the Metaobject Protocol.** We take the reader
vocabulary: direct against effective (`class-direct-slots` and
`class-slots`, `class-direct-subclasses`, `class-precedence-list`), and
method metaobjects that can be listed and inspected
(`generic-function-methods`, `method-specializers`). A multisub with its
clauses is our nearest thing to a generic function with its methods,
though clauses are ordered by source position and not by specificity. We
do not take the other half of AMOP, which exists so that users can
extend the object system by "defining specialized subclasses of existing
metaobject classes". XPerl has no metaclasses, and `class`, composition
and dispatch are fixed in C.

**Raku.** `.^methods(:local, :all)`, `.^mro`, `.^parents`,
`.^attributes`, `.^lookup` and `.^find_method` are the same questions we
answer. Raku separates `lookup` for introspection from `find_method` for
invocation, and our `method` and `find_method` differ along a nearby
line. Its `Signature` and `Parameter` are the model for ours, cut down
to what Perl signatures have. Its `.candidates` is our `clauses`. We
take no `.HOW` or `.^` syntax, because a builtin is enough and AGENTS.md
asks for builtins over syntax.

**Python `inspect`.** It is a module of functions over ordinary objects,
with no metaclass required, and that shape fits Perl. `iscoroutinefunction`
and its relatives are our `is_async` flags. `Parameter.kind` with five
kinds is our `kind` with three. `getmembers_static` exists so that
inspection does not trigger descriptors, and it is the same concern as
our rule that lookups never autovivify, never run `AUTOLOAD` and never
run defaults. `singledispatch`'s read-only `registry` is a precedent for
listing clauses.

**Ruby.** `Method#owner`, `name` and `original_name` are our `owner`,
`Method->name` and `Sub->name`. Ruby needed `original_name` for the same
reason we separate the binding from the sub. `instance_methods(false)`
against the default is our `methods` against `all_methods`.
`Class#subclasses`, added in 3.1, returns direct subclasses, as ours
does.

**Smalltalk.** `selectors` and `allSelectors`, `subclasses` and
`allSubclasses`, are the bare and `all` pairs once more.
`whichClassIncludesSelector:` is `find_method(...)->owner`. We do not
take metaclasses.

**Mirrors (Bracha and Ungar).** The three principles are encapsulation,
stratification and ontological correspondence. They are principles 1 to
3 of this plan. The paper criticises systems where base and meta-level
operations "coexist side-by-side", which is what `->meta` would be.

## Interplay with the exception work

Diagnostic classes are plain packages with `@ISA`. A descendant
scan answers an inheritance question. It cannot validate a trap
target or establish catalog membership. D14's `Diagnostic(...)`
predicate was withdrawn on main in `b6682bd7a3`.

The exception proposal keeps code and kind validation in the
registry. A shared private iterator enumerates direct native
compositions and direct registry assignments. Build `all_roles`
with the same nominal rules used by `does` and `builtin::package_does`.
`XPerl::Kind::Timeout` has kind `role`. A registered timeout
diagnostic still has kind `package` and gains no native layout.

Test a core timeout, a registered module diagnostic and an
unregistered plain subclass that inherits from a timeout class
without acquiring its registry membership. Phase 1 needs only
ordinary package inspection. Integrate with the registry when the
exception work provides it.

## Open decisions

**M1. Namespace and entry points.**
(a) `XPerl::Meta::*` classes, reached through the builtins `meta_package`
and `meta_sub`.
(b) Adopt `meta::` from PPC 0022 and extend it.
(c) A `->meta` method or new syntax.
Recommend (a). Option (b) would clash with the CPAN module, mixes
mutation into the same objects, and AGENTS.md says not to patch CPAN
modules in core. Option (c) breaks principle 1. The names `XPerl::Meta`
and `XPerl::MOP` are both free. `Meta` reads better in class names. The
builtins start experimental with explicit lexical opt-in. Test
a file's own `sub meta_sub` for shadowing before considering automatic
imports in `use xperl`.

**M2. One package mirror or three.**
(a) One `Package` class for packages, classes and roles.
(b) `Package`, with `Class` and `Role` subclasses, as MOP and
Class::MOP have.
Recommend (a). With (b) the constructor has to decide which one a plain
package is, and that is the guess this API exists to avoid. The cost of
(a) is that `fields` on a plain package returns an empty list instead of
being an unknown method.

**M3. Names or mirrors for related packages.**
(a) `superclasses`, `mro`, `subclasses`, `roles` and `packages` return
names.
(b) They return `Package` mirrors, as Object::Pad does.
Recommend (a). A parent named in `@ISA` may not exist, and then there is
nothing to mirror. Names also match `mro` and Class::MOP, and
`meta_package` is one call away.

**M4. Missing lookups.**
(a) One lookup that returns `undef`.
(b) `get_x` throws and `try_get_x` returns `undef`, as in `meta`.
Recommend (a). It halves the lookup surface, and in an inspection API
absence is an ordinary answer. Reject malformed requests and stale
name-dependent queries separately.

**M5. Which subs of a plain package are methods.**
(a) Code symbols whose own package is this package, the Class::MOP and
MOP rule.
(b) Every code symbol, since method resolution would find them all.
Recommend (a) locally, counting compact declarations as local.
`subs` gives (b). `all_methods` and `find_method` resolve effective
names together, including imports and `UNIVERSAL`. Omit overload
handlers and cached code slots.

**M6. Evidence of blessing.**
(a) A sticky flag on the stash, set by `bless`.
(b) No tracking, and no `blessed` tag.
(c) A live instance count.
Recommend (b). A sticky bit depends on execution history, adds a
write to `sv_bless` and misses XS that sets `SvSTASH` directly.
Counting live instances also touches destruction. Marking the
package that compiles a `bless` would credit a factory in A for
objects it creates in B, even for an op that never runs.

**M7. The `looks_like_class` rule.**
Roles answer no under either rule. Yves favours (a) “if it can be
made to work”. They are open to persuasion and welcome Stevan's view.

(a) Count any evidence. A hand-written class need never have a
parent or child, and a tool may inspect it before the first call.

```perl
package Counter;
sub new { bless { n => 0 }, shift }
sub inc { $_[0]{n}++ }
```

Here `constructor` alone is enough. An overload marker or destructor
also qualifies. A utility function called `new` can give a false
positive.

(b) Count only `declared`, `isa` and `subclassed`. This takes the
inheritance criterion literally and avoids guessing from a method
name. It bases the judgement on declarations and inheritance
relationships the interpreter maintains. It misses Counter until
another package inherits from it. Under (b), a caller who wants the
wider test can still ask for it.

```perl
my $any = $pkg->kind ne 'role' && $pkg->class_evidence > 0;
```

Both rules count packages that inherit only to import from Exporter.
Either judgement can be reconstructed from `kind` and the evidence
list. No blessing history or extra predicate is needed.
We dropped (c), `declared` alone, because it misses both inheritance
cases the brief asks us to recognise.

**M8. Clause patterns.**
(a) Structural summaries only.
(b) A pattern tree mirror shared with `dispatch`.
Recommend (a). Defer the tree API. Tools can request deparsing
separately without running a module loader inside a mirror call.

**M9. Field values.**
(a) Field mirrors describe declarations only. Values come from
`builtin::class_object_to_hash`.
(b) `$field->value($object)`, as Object::Pad has.
Recommend (a). One sanctioned way to read private state is enough, and
the snapshot function already handles shadowed and inherited fields.

**M10. Role consumers.**
(a) No reverse index. `consumers` is not offered.
(b) Keep a reverse index for roles, as `PL_isarev` does for classes.
Recommend (a) for now. Nothing in core needs it for cache invalidation,
so it would be bookkeeping for reflection alone. A tool can find
consumers by walking `packages` and checking `all_roles`.

**M11. Lexical scopes.**
(a) Defer. A lexical sub can be inspected when you have a reference to
it, and that is all.
(b) Add a scope mirror that lists the lexical subs and variables visible
at a point.
Recommend (a). A lexical is something its author chose to hide, and
PPC 0022 also left PadWalker-style access out. The cost is that
`use xperl`'s lexical imports cannot be listed.

**M12. Where the code lives.**
(a) In core C, with the two builtins registered at startup and the
mirror methods registered on first use.
(b) An XS module under `ext/`.
Recommend (a). Factor private helpers in `class.c`, `op.c` and
`pp_ctl.c`. A fully qualified builtin must work before imports
without consulting `@INC`. A static XS bootstrap can be preinstalled
but a dynamic build cannot assume one. Document in `perlmeta` that
mirror methods become visible to `can` only at first registration.

**M13. Mutation.**
(a) Not now. Revisit when a client needs it.
(b) `XPerl::Meta::Editor` for plain packages only, experimental.
(c) Also building classes at run time.
Recommend (a), then (b) as the last phase if asked for. Not (c) under
this plan.

**M14. What a package mirror holds.**
(a) The stash, so that a mirror describes one generation of a package.
(b) The name, resolved again on every call.
Recommend (a). It agrees with the class storage code about same-named
replacements. Check `is_current` before live name queries.

**M15. What a method mirror holds.**
(a) Pin the owner, key and CV or compact binding.
(b) Resolve the name again on each call.
Recommend (a). Rebinding under (b) would silently replace the
method being inspected. See [When the program changes](#when-the-program-changes)
for the stale case and copied children.

**M16. Overloading.**
(a) `overloads` lists the operators a package overloads. Handlers are
left out of `symbols`, `subs` and `methods`.
(b) Nothing. Handlers show up as subs with names such as `(+`.
(c) An overload mirror, as Class::MOP has.
Recommend (a). With (b), every stash walk has to know the naming trick.
`overload::Method` already returns a handler, so (c) adds a class for no
new answer.

**M17. Other object systems.**
(a) No hook. Moose and Object::Pad classes are plain packages here.
(b) A package may name its own describer, as MOP's `METACLASS` method
does.
Recommend (a). A describer hook lets code in the reflected package
decide what reflection says, which is the intercession that principle 1
keeps out. Revisit if a CPAN object system asks for it.

## Plan of attack

One branch for each item, named `xperl/<name>`, landed in this order.
Each branch starts with a commit of TODO tests that state the behaviour,
then the implementation, then the documentation in the same series.
Tests go under `t/op/` and `t/class/` beside the existing class and
multisub tests. Every branch that adds an error path adds its catalog
entries and tests canonical delivery through `${^ERROR_OBJ}`.

![Branch order](mop/phases.svg)

The order puts classes before signatures and clauses. Listing a class's
roles, fields and methods is the gap the language review named, and
nothing else in the tree can answer it today. Signatures and clauses
are partly visible through `B`. Move clients over as the operations
and their tests become available.

Before branch 1 and any client changes, test the static resolver on cold,
warm and stale globs. Compare keys, slot types, owners, `GvCVGEN`
and warnings before and after each query. Cover `our $new` across
a hit, a miss and a parent change, a compact constructor, a missing
ancestor under fatal warnings and a live stash iterator. Test an
unnamed stash and a retained stash whose name has been reused.
Check that local reads still work and the resolver and reverse
index queries throw the stale or unnamed stash diagnostic. Before
choosing storage, exercise CV undefinition, stub refill, failed
sealing, binding replacement and cloning with retained descriptions.

1. **`meta-package`.** Implement `meta_package`, namespace queries
   and local `overloads`. Leave `sub` and `subs` to phase 2. Test
   lazy registration with a dying `@INC` hook before any import,
   lexical name collisions, malformed and unnamed references,
   `__ANON__`, IO and format slots, cached globs sharing variables,
   nested packages, aliases, a cycle and a diamond. Check named,
   inherited and fallback overloads. Move REPL symbol and package
   completion after these tests.
2. **`meta-sub`.** Add `meta_sub`, `sub`, `subs` and Sub facts.
   Cover plain, method, async, multi, predicate, lexical, anonymous,
   constant, XS, stub, requirement, generated and imported code.
   Check the body against its async factory after rebinding, compact
   upgrade against replacement and absence of custom attribute calls.
   Test multiline declarations, empty subs and `#line` (gap 6).
   Add a REPL command describing a sub.
3. **`meta-class-evidence`.** Add `kind`, `is_sealed`, `superclasses`,
   `mro`, both subclass lists, `class_evidence` and `looks_like_class`.
   Check that `is_sealed` is false for a plain package.
   Test Counter, a utility exporting `new`, a native class, a role
   with `DESTROY`, overload, Exporter, diagnostics, live changes to
   `@ISA`, a missing parent and a deleted then recreated package.
4. **`meta-methods`.** Add Method and local and effective lookups.
   Check imports hiding parents, mixins, aliases, requirements,
   `UNIVERSAL`, `AUTOLOAD`, a custom `can`, `new` and `CONSTRUCT`,
   and retained bindings after replacement. Compare static winners
   with ordinary dispatch where applicable. Move REPL method
   completion to `all_methods`.
5. **`meta-fields-roles`.** Add Field, field and role lists,
   requirements, ADJUST blocks and accessor metadata. Test direct
   and composed roles, a role diamond in a child thread, field
   aliases with local accessors, distinct private slots, layout,
   the viewing class, origin and storage owner of an aliased field,
   composed blocks and scalar counts. Check the registry cases
   when available (gap 5). Let the REPL describe a class.
6. **`meta-signature`.** Add Signature and Parameter over gaps
   1 and 2. Cover required named pairs, duplicates, odd tails, both
   slurpy kinds, placeholders, defaults, method invocants, a consumed
   role method and async bodies. Check that both slurpy kinds leave
   `max_args` undefined, including the five-argument call to `sh`.
   Test XS and multi absence. Share
   named parameter handling with `B::Deparse`.
7. **`meta-clauses`.** Add Clause over gap 3. Test literal, array,
   hash and class patterns, guards, bindings, unknown and open
   bounds, and an async multi method through its binding and factory.
   Check copied metadata and equality across body changes without
   loading `B::Deparse`.
8. **`meta-clients`.** Check the diagnostic tooling against the
   registry and review `perlmeta.pod` against the whole surface.

Before 1 starts, M1 to M5, M12 and M14 to M17 must be settled, because
they fix names and the storage model. M6 and M7 are needed by 3, M9 and
M10 by 5, M8 by 7.

Each branch runs the class, dispatch and multisub suites and the Porting
suite. Run the complete core harness after 2, after 5 and after 7, and
record the date, revision and configuration in the work report.

## Not verified

- The AMOP text itself was not read. The CLOS names come from the online
  MOP specification. The usual pair of terms, introspection and
  intercession, does not occur in the chapters fetched, so where this
  note says "intercession" it is using the common term, not quoting the
  book.
- The `meta` POD names only `meta::package` and `meta::glob` as classes.
  Its other metaobjects are described under headings and given no class
  names.
- The prior-art search found no recent talk or article by Stevan
  on a core MOP. Of their 2026 work, the author read
  `ROLE_ALGEBRA.md` in `p5-Roles-Algebra` but saw only descriptions
  of `p5-mop-again-seriously-wtf` and the MOP in `grey-static`.
  Stevan should review this plan directly.
- The probe build predates this plan. No mirrors were built.
  Level -1 lookup was checked in C. The probes called normal
  lookup. Test the new resolver directly before moving clients.
- Verify retention of direct role storage after sealing, field
  layout, child-interpreter ownership and failed definitions.
  `sv.c:16442` clears the direct role array on cloning today.
- Measure copying costs. Validate compact binding identity for
  placeholders and list constants, retained clause arity and the
  registry bootstrap path. Field-level `:shape` remains a design note.
- The [joint review](mop/reviews/final.md#not-verified) records
  the limits of the prior-art checks.

## Review notes

The [joint review](mop/reviews/final.md) and its
[decision log](mop/reviews/log.md) record the probes, alternatives
and rationale. The main changes are the static resolver, copied
declarations, explicit lifetime rules and the shared role query.
M7 retains both readings of the evidence rule.

Composition already records method origin, so the method slot
needs no extra origin field. We dropped `Field->sigil` because
the first character of `name` gives the sigil.

Keep the short names `sub` and `method`, textual `eq`, and the Sub
mirror of a requirement's real stub. Defer reachability queries.
`dispatch_pattern_aux` declares `always_matches` (`op.h:293`), but
the source has a read at `pp_ctl.c:13715` and no writer. The compiler
uses `S_multisub_shadowing_clause` to check arity coverage and guards
and retains no general reachability answer.

## Sources

In this tree: `cv.h`, `hv.h`, `pad.h`, `class.h`, `class.c`, `op.h`
(`dispatch_pattern_aux`, `op_multiparam_aux`), `builtin.c`,
`universal.c`, `ext/B/B.xs`, `lib/xperl.pm`, `regen/diag_classes.pm`,
`pod/perlclass.pod`, `pod/perlclassguts.pod`, `pod/perlsub.pod`
(Multisubs), `pod/perldispatchon.pod`, `pod/perlgenerator.pod`, and the
notes [review-language-features.md](review-language-features.md) and
[conceptual-integrity-plan.md](conceptual-integrity-plan.md).

Outside, fetched 2026-12-15:

- [Class::Load](https://metacpan.org/pod/Class::Load#is_class_loaded)
  and [Class::Inspector](https://metacpan.org/pod/Class::Inspector#subclasses).
- Class::MOP and its `Package`, `Module`, `Class`, `Method` and
  `Attribute` documentation, <https://metacpan.org/pod/Class::MOP>, and
  `Class/MOP/Mixin/HasMethods.pm` in <https://github.com/moose/Moose>.
- p5-mop-redux, <https://github.com/stevan/p5-mop-redux>.
- `ROLE_ALGEBRA.md` in <https://github.com/stevan/p5-Roles-Algebra>.
- MOP 0.14 (`MOP::Role`, `MOP::Class`, `MOP::Method`, `MOP::Slot`,
  `MOP::Util`), <https://metacpan.org/pod/MOP>, with UNIVERSAL::Object
  and Moxie.
- `meta` 0.015, <https://metacpan.org/pod/meta>, and PPC 0022,
  <https://github.com/Perl/PPCs/blob/main/ppcs/ppc0022-metaprogramming.md>.
- Object::Pad::MOP::Class, Method, Field and FieldAttr,
  <https://metacpan.org/pod/Object::Pad::MOP::Class>.
- Corinna, `rfc/mvp.md` and `rfc/class-construction.md`,
  <https://github.com/Perl-Apollo/Corinna>.
- Package::Stash, mro, Sub::Util and Sub::Identify on MetaCPAN.
- The CLOS MOP specification, <https://clos-mop.hexstreamsoft.com/>.
- Raku documentation for `Metamodel::ClassHOW` and related roles,
  `Routine`, `Code`, `Signature`, `Parameter`, `Attribute`, and the MOP
  language page, <https://docs.raku.org/language/mop>.
- Python `inspect` and `functools`,
  <https://docs.python.org/3/library/inspect.html>.
- Ruby `Module`, `Class`, `Method` and the 3.1 NEWS,
  <https://docs.ruby-lang.org/en/master/Method.html>.
- GNU Smalltalk `Behavior`.
- Gilad Bracha and David Ungar, "Mirrors: Design Principles for
  Meta-level Facilities of Object-Oriented Programming Languages",
  <https://bracha.org/mirrors.pdf>.
