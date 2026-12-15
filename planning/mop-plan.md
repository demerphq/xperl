# A meta-object protocol for XPerl: plan

Status: proposal, written 2026-12-15 on `xperl/mop` from `xperl/main` at
`9e398b8e72` and revised the same day after a review. Nothing here is
implemented. The decisions near the end need answers before the first
branch starts, and [Review notes](#review-notes) lists what the review
changed.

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
small read-only objects that we call mirrors. `use xperl` imports both
lexically, as it does every builtin. There are seven mirror classes
under `XPerl::Meta`. A mirror holds references to the things it
describes and nothing else. Every answer is read from the interpreter's
own structures when the question is asked, so there is no second copy of
the symbol table to keep in step.

One mirror class, `XPerl::Meta::Package`, covers a plain package, a
`class` and a `role`, because in Perl all three are a stash. Whether a
package is a class is reported as evidence, with one defined predicate on
top. Mutation is a separate, experimental class that comes last, if it
comes at all.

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
3. **Mirrors are views.** A mirror is a few SV references and at most
   one small index. It is created when asked for and thrown away
   afterwards. It caches no answers. It does pin the stash or CV it was
   made for, and the program can replace either, so
   [When the program changes](#when-the-program-changes) says what each
   mirror then reports.
4. **Report facts. Name any judgement.** `kind` reports what was
   declared. `class_evidence` lists what the interpreter knows.
   `looks_like_class` is the one judgement and its rule is one sentence.
5. **Looking changes nothing.** No call creates a stash, a variable or
   a method-cache entry, runs `AUTOLOAD`, an overridden `can` or a
   default expression, or builds an overload table. The one exception
   is stated where it applies: asking for a `Sub` mirror of a constant
   or a forward declaration turns its compact stash entry into a glob,
   as `\&name` does.
6. **Inspection first.** The read-only layer has no way to change the
   program. Changing it needs a different object from a different entry
   point, with its own experimental warning.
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
   layout order.
10. **Errors are structured diagnostics.** Misuse throws a canonical
   `XPerl::Exception` with a catalog entry. Asking about something that
   is absent is not misuse and returns `undef` or an empty list.

## What exists today

Probed on the built tree at `a7eca9b923`
(`topic/multi-unreachable-clause`), which has the same code as the base
of this branch.

| Need | Reachable from Perl today | Missing |
| --- | --- | --- |
| Symbols in a package | `%Pkg::` and glob slots, under `no strict 'refs'` | A safe walk that does not autovivify and that skips method-cache entries |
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
| Sub file and line | `B::svref_2object($cv)->FILE`, `->START->line` | A line for async subs, declared-only subs, multisubs, and methods without a signature, whose first op is not a COP |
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
  is a second CV that only `B::CV::ASYNC_BODY` reaches. A mirror has to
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
  stash walk has to skip them, and an inspection call must not add more.
  `gv_fetchmeth` with level -1 looks up without caching.
- `use overload` stores its handlers in the stash as subs named `((`,
  `(""`, `(+` and so on.
- A `use constant` entry is a scalar or array reference in the stash,
  and `sub name;` leaves the string `-1`. Neither has a CV until
  something asks for one. `K->can('PI')` turns the entry into a glob.
- Redefining a sub at run time makes a new CV. A reference taken before
  still calls the old one.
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

All of this is proposed. The names are the subject of M1 to M5.

### Packages and namespaces

```perl
use xperl;      # the builtins are imported lexically

my $pkg = meta_package('My::App');      # undef when there is no stash
my $cls = meta_package($object);        # the package the object is blessed into

say $pkg->name;                         # My::App
say $pkg->kind;                         # 'package', 'class' or 'role'
say $pkg->version // 'none';            # $My::App::VERSION

say for $pkg->symbols;                  # '$VERSION', '%CONFIG', '&run', '@ISA'
say for $pkg->symbols('&');             # code symbols only
my $ref = $pkg->symbol('%CONFIG');      # \%My::App::CONFIG, or undef
                                        # never creates the variable
say for $pkg->overloads;                # '""', '+': operators overloaded here

say for $pkg->packages;                 # 'My::App::Model', 'My::App::View'
say for $pkg->all_packages;             # the whole tree below, depth first

for my $sub ($pkg->subs) {              # XPerl::Meta::Sub, every code symbol
    printf "%s at %s line %d\n", $sub->name, $sub->file, $sub->line;
}
my $run = $pkg->sub('run');             # or undef
```

Symbol names carry their sigil, as in Package::Stash and Paul Evans's
`meta`. A symbol's value is an ordinary reference. We add no mirror class
for variables, because a reference already says everything about one.

`symbols` lists the slots that are filled. It leaves out three kinds of
stash entry that are not symbols of the package: nested stashes, which
`packages` lists, method-cache globs, and overload handlers, which
`overloads` lists by operator. `overload::Method` returns the handler
for one operator, and `meta_sub` describes it. `subs` follows `symbols`,
so it has neither cache entries nor overload handlers.

`meta_package` takes a package name, a blessed reference or a stash
reference. It never creates a stash. A nested walk starts at
`meta_package('main')`, and `all_packages` skips the `main::main::` cycle.

### Is it a class?

```perl
my $pkg = meta_package('XPerl::Diagnostic::Error');

say $pkg->kind;                         # 'package': not declared with class
say join ' ', $pkg->class_evidence;     # isa subclassed blessed
say $pkg->looks_like_class ? 'yes' : 'no';   # yes
say $pkg->has_evidence('blessed');      # true

say for $pkg->superclasses;             # 'XPerl::Diagnostic'  (its @ISA)
say for $pkg->mro;                      # itself first, as mro::get_linear_isa
say for $pkg->subclasses;               # direct subclasses only
say for $pkg->all_subclasses;           # every descendant
```

`class_evidence` returns tags in a fixed order. Each tag is a fact the
interpreter holds or can find with a lookup that changes nothing.
`blessed` is the one tag that needs new bookkeeping.

| Tag | Meaning | Source | Cost |
| --- | --- | --- | --- |
| `declared` | Declared with `class` | `HvSTASH_IS_CLASS` | Flag test |
| `isa` | Its `@ISA` has elements | The array | One glob lookup |
| `subclassed` | Named in a live `@ISA` elsewhere | `PL_isarev` | One hash lookup |
| `blessed` | Something was blessed into it | New flag, see M6 | Flag test |
| `constructor` | Method resolution finds `new` | `gv_fetchmeth`, level -1 | A walk of `mro` |
| `overload` | Method resolution finds `((` | `gv_fetchmeth`, level -1 | A walk of `mro` |
| `destructor` | Method resolution finds `DESTROY` | `gv_fetchmeth`, level -1 | A walk of `mro` |

![Where the evidence comes from](mop/evidence.svg)

The three method lookups use level -1 so that they leave no cache entry
behind. The `overload` test is the one `overload::Overloaded` makes. We
do not use `HvAMAGIC`, which only means that the overload table may need
rebuilding and is set by every `@ISA` or method change. We do not use
`Gv_AMG` either. It rebuilds the table, attaches magic to the stash, and
can throw when an overload entry does not resolve.

`looks_like_class` is false for a role. For anything else it is true
when `class_evidence` is not empty. That is the whole rule. A role is
left out because it cannot be instantiated or inherited from, whatever
methods it has. `kind` already says that it is a role, so there is no
tag for that.

The rule is generous, as the request was. `Carp` has `@ISA =
('Exporter')`, so it answers yes with `isa`, and `Exporter` answers yes
with `subclassed`. Both are true statements about inheritance. A caller
who wants "something makes instances of this" asks for
`has_evidence('declared')` or `has_evidence('blessed')`.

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
`meta_package` returns `undef` otherwise. `mro::get_isarev` stays
available for the name-only case.

### Subs

```perl
my $sub = meta_sub(\&My::App::fetch);

say $sub->name;             # 'fetch'
say $sub->package;          # 'My::App'
say $sub->fullname;         # 'My::App::fetch'
say $sub->file, ':', $sub->line;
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
say for $sub->attributes;   # 'predicate', 'lvalue', ...
```

`name` and `package` are the sub's own, the ones `caller` and
`Sub::Util::subname` report. They do not change when the sub is imported
somewhere else. For `sub Other::f { }` written in package `main`,
`package` is `Other`, where the name lives, and not `main`, where the
code was compiled. An anonymous sub is named `__ANON__`.

For an async sub, `file`, `line` and `signature` describe the Perl body
and `is_xs` is false, although the CV that callers hold is an XS
factory. `is_xs` is true for a generated accessor, which really is C.
`line` is the line of the declaration. For a multisub that is the line
of its first clause. It is `undef` for XS.

`is_lexical` reports how the sub was declared. A package sub that
`builtin::export_lexically` made visible in some scope is still a
package sub, and its mirror cannot know about the scope.

`attributes` lists what `attributes::get` lists. The core keeps only its
own attributes on a CV. A module that defines custom attributes has to
publish them through `FETCH_CODE_ATTRIBUTES`, as today.

### Signatures

```perl
sub resize ($self, $width, $height = $width, :$unit = 'px', %rest) { ... }

my $sig = meta_sub(\&resize)->signature;    # undef when there is none

say $sig->min_args;                 # 2
say $sig->max_args // 'unbounded';  # unbounded, because of %rest
say $sig->text;                     # ($self, $width, $height = ..., :$unit = ..., %rest)

for my $p ($sig->params) {
    printf "%-8s %-10s %s\n",
        $p->name,                   # '$self', '$width', '$height', '$unit', '%rest'
        $p->kind,                   # 'positional', 'named' or 'slurpy'
        $p->is_required ? 'required' : 'optional';
}
say +($sig->params)[2]->default_mode;  # '=', '//=', '||=' or undef
```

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
    printf "%d line %d: %s%s binds %s\n",
        $c->index,                  # 0, 1, 2 in source order
        $c->line,
        $c->pattern_text,           # (['rect', $w, $h] if $w > 0)
        $c->has_guard ? ' guarded' : '',
        join ', ', $c->bindings;    # '$w', '$h'
}
$c->min_args; $c->max_args;         # argument counts the clause accepts
```

The first version describes a clause with a few facts and its text. A
mirror for the pattern tree is a larger piece of work and is M8. The
generated no-match clause is not listed. A multisub is closed when its
scope ends, so the list of clauses never changes.

`pattern_text` is for people to read. A pattern is a retained op tree
that can hold any expression, and the only code that prints one is
`B::Deparse`. The method loads `B::Deparse` on first use and asks it for
the clause header. Its exact spelling is not promised. A second
deparser in C is not worth writing for this.

Whether a clause can ever be chosen is not here. The compiler works
that out in order to warn, and then discards it with the rest of its
per-group state. If a client wants `is_reachable`, the compiler can
keep one bit for each clause.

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
    printf "%-8s in %-6s param=%s%s%s\n",
        $f->name,                       # '$legs', '$secret', '$name', '$breed'
        $f->origin,                     # the declaring class or role
        $f->param_name // '-',
        $f->is_private ? ' private' : '',
        $f->has_default ? ' default ' . $f->default_mode : '';
}
say for map { $_->name } $dog->field(q{$name})->accessors;    # name

say for map { $_->name } meta_package('Named')->required_methods;   # speak
say scalar meta_package('Animal')->adjust_blocks;                   # 1
```

A `Method` is a binding, and it has five facts. `name` is the name it is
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
`origin ne owner` marks an import.

For a `class` or `role`, `methods` lists the declared, composed and
generated methods. For a plain package it lists the code symbols whose
own package is this one, which leaves out imported functions. That is
the rule Class::MOP and Stevan's later MOP use, and it is M5. `subs`
lists every code symbol, imports included. Lexical methods
(`my method`) are not bound in the stash and are not listed.

`all_methods` walks `mro` and keeps the first binding of each name.
`find_method` follows real method resolution, so it also finds
`UNIVERSAL` methods and imported functions.

Three things about `find_method` need saying, because `can` gets them
wrong today. It does not call `AUTOLOAD` or an overridden `can`, so a
method that only `AUTOLOAD` provides is not found.
`find_method('AUTOLOAD')` says whether the class has one. It finds a
role's requirement and reports it with `is_required`, where `can`
returns a code reference that dies when called. And it leaves no cache
entry in the stash.

`roles` and `all_roles` are the declared relationship, the one the
`does` operator and `builtin::package_does` test. A user's own `DOES`
method can claim anything, and the mirror does not ask it.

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
meta_package('No::Such')            # undef
meta_package(undef)                 # throws ERROR_META_PACKAGE_NAME_REQUIRED
meta_sub('not code')                # throws ERROR_META_CODE_REFERENCE_REQUIRED
$pkg->symbol('CONFIG')              # throws ERROR_META_SYMBOL_SIGIL_REQUIRED
$pkg->symbol('%CONFIG')             # undef when there is no such hash
```

The codes are placeholders. Each gets a `diag_conf.pl` entry with named,
typed parameters, and its class and tags are chosen with the
`xperl-diagnostic-classification` skill. A caller tests for them with
`find_diagnostic`. We add no exception classes outside
`XPerl::Diagnostic`.

### Mirror identity

Two mirrors for the same thing are different objects. `==` is overloaded
to compare what they reflect, so `meta_sub($a) == meta_sub($b)` asks
whether both are the same sub. Mirrors stringify to a short description
for debugging, such as `XPerl::Meta::Sub(My::App::fetch)`.

`eq` is not overloaded. It compares the descriptions, and two anonymous
subs have the same one, so use `==`. To key a hash by a sub, use
`refaddr $sub->code`.

### When the program changes

A mirror holds what it found, and Perl lets a program replace any of
it. Every other MOP has the same property. A Ruby `Method`, a Java
`Method` and a `Class::MOP::Method` all keep describing the code they
were made from.

| Mirror | Holds | What can change | Then |
| --- | --- | --- | --- |
| `Package` | The stash | The package is deleted, or deleted and declared again | It describes the old stash. `is_current` is false |
| `Sub` | The CV | The name is given a new sub. A forward declaration gets its body | It describes the old sub, which old references still call. A stub that is filled in is the same CV, and the mirror shows the body |
| `Method` | The stash, the name and the CV | The name is rebound or deleted | It describes the binding it found. `is_current` is false |
| `Field` | The declaring stash and the field's name | Nothing, once the class is sealed | |
| `Signature`, `Parameter` | The CV, and an index | Nothing. A body is not replaced while a reference to its CV exists | |
| `Clause` | The CV and an index | Nothing. A multisub is closed at the end of its scope | |

A `Package` mirror holds the stash, not the name (M14). The class
storage code already treats a same-named replacement as a different
class, and the mirror agrees with it. A `Method` holds the CV it found
(M15), so its `sub`, `origin` and `is_required` cannot change between
two calls. The contents of a live package are read fresh each time.
`methods` called twice returns two lists, and the second shows whatever
was added in between, including anything a `local` has in force.

A mirror of an unsealed class, taken from a `BEGIN` block inside the
class body, shows what has been declared so far.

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
| `Package`, namespace | `name` `kind` `version` `is_current` `symbols` `symbol` `overloads` `packages` `all_packages` `subs` `sub` |
| `Package`, class view | `class_evidence` `has_evidence` `looks_like_class` `is_sealed` `superclasses` `mro` `subclasses` `all_subclasses` `roles` `all_roles` `methods` `all_methods` `method` `find_method` `required_methods` `fields` `all_fields` `field` `adjust_blocks` |
| `Sub` | `name` `package` `fullname` `file` `line` `code` `prototype` `attributes` `signature` `clauses` `is_async` `is_multi` `is_method` `is_predicate` `is_lexical` `is_anon` `is_xs` `is_constant` `is_lvalue` `has_body` |
| `Method` | `name` `owner` `origin` `sub` `field` `is_required` `is_generated` `is_current` |
| `Field` | `name` `origin` `param_name` `is_private` `is_inherited` `has_default` `default_mode` `accessors` |
| `Signature` | `params` `min_args` `max_args` `text` |
| `Parameter` | `name` `sigil` `kind` `index` `is_required` `default_mode` |
| `Clause` | `index` `sub` `file` `line` `pattern_text` `bindings` `has_guard` `min_args` `max_args` |
| every mirror | `==`, `!=` and a description when used as a string |

The class view answers for any package. A plain package has no fields,
roles, requirements or ADJUST blocks, so those lists are empty. Its
`superclasses` is its `@ISA`.

Left out on purpose, because something else already does the job:
`can`, `isa`, `DOES` and the `does` operator for yes-or-no questions,
`builtin::package_does`, `mro::get_mro` and `set_mro`,
`overload::Method` for the handler of one operator,
`Sub::Util::set_subname` and `set_prototype`, `B` for op trees, and
`builtin::class_object_to_hash` for field values.

## Mapping onto internals

![Which interpreter structure each mirror reads](mop/internals.svg)

Amber boxes hold data with no stable route to Perl today.

| Mirror call | Reads |
| --- | --- |
| `Package->symbols`, `symbol`, `packages` | Stash entries and glob slots. Entries that are not full globs (constants, sub references and `sub name;` placeholders) are read without upgrading them. Globs with `GvCVGEN` set are method-cache entries and are skipped |
| `Package->sub`, `subs` | The same entries. A constant or placeholder is turned into a glob to get a CV for the mirror |
| `overloads` | Stash keys that begin with `(`, less the `((` and `()` markers |
| `kind`, `is_sealed` | `HvAUXf_IS_CLASS`, `HvAUXf_IS_ROLE`, `HvAUXf_IS_CLASS_SEALED` |
| `superclasses`, `mro` | `@ISA` and `mro_get_linear_isa`. For a `class`, `@ISA` already mirrors `xhv_class_superclass` |
| `subclasses`, `all_subclasses` | `PL_isarev` |
| `roles`, `all_roles` | `xhv_class_pending_roles` holds the roles named in `:does`, and `xhv_class_roles` the closure. Parents' roles come from walking `mro`. See gap 5 |
| `methods` on a class or role | The stash. `origin` is `CvSTASH`, or the glob's stash for an accessor. `field` comes from the origin's `proto_role` |
| `methods` on a plain package | Stash code slots, filtered by the stash of each CV's name |
| `find_method`, evidence lookups | `gv_fetchmeth` at level -1, which neither caches nor autoloads |
| `fields` | `xhv_class_fields`, a `PADNAMELIST`, and each `padname_fieldinfo` |
| `adjust_blocks` | `xhv_class_adjust_blocks` |
| `Sub` flags | `CvFLAGS`: `CVf_IsMETHOD`, `PERL_CVf_ASYNC`, `PERL_CVf_MULTISUB`, `PERL_CVf_PREDICATE`, `PERL_CVf_FORWARD_DECL`, `CVf_LEXICAL`, `CVf_ANON`, `CVf_ISXSUB`, `CVf_CONST`, `CVf_LVALUE` |
| `Sub->name`, `package` | `CvGV` or the name HEK |
| `Sub->file`, `line` | `CvFILE` and the first COP in the body. For async, the body CV. For a multisub, the first clause's `header_cop` |
| `Signature`, `Parameter` | `struct op_multiparam_aux`: `min_args`, `n_positional`, `n_named`, `slurpy`, pad offsets, and the named entries with `is_required`. Names come from the pad. Default modes come from the `paramtest` ops |
| `Clause` | The multisub body's `dispatch_on_aux`, and each clause's `dispatch_pattern_aux` with its `header_cop` and retained `pattern` |

How mirrors are stored follows from principle 3, and the table under
[When the program changes](#when-the-program-changes) lists what each
one holds. No mirror holds a raw pointer into a pad or an op tree.
Normal SV cloning therefore carries mirrors across threads, and a mirror
keeps what it describes alive. Each interpreter has its own stashes, so
a mirror cloned into a thread describes that thread's copy.

Making a mirror allocates one small blessed SV. `methods` on a class
with a hundred methods makes a hundred of them. A caller that only wants
names should ask for `symbols('&')`, which returns strings.

## Gaps in the core

These have to be filled. Each is a small C accessor, written once and
shared with whatever else needs the answer.

1. **Signature records.** Nothing finds a CV's `OP_MULTIPARAM` except an
   op walk. Add an internal function that returns the aux structure for a
   CV, looks through the async factory and skips the method prologue. The
   same function can fix `B::Deparse`, which today prints named
   parameters of the probe sub as if they were not there.
2. **Default modes.** Whether a positional default came from `=`, `//=`
   or `||=` lives in the `paramtest` ops. The accessor above should
   return it for each parameter.
3. **Clause records.** `B::CV::MULTISUB_SCOPES` and `aux_list` say their
   layout is not a stable interface. Add accessors for the clause count
   and for each clause's header COP, pattern aux, guard presence and
   bindings. A clause's argument counts are worked out by
   `S_multisub_head_arity` for the unreachable-clause warning and then
   dropped. The accessor can call it again on the retained pattern. It
   gives up on a head it does not understand, and `min_args` is `undef`
   then.
4. **Pattern text.** `B::Deparse` rebuilds it from the retained pattern
   ops. Give `B::Deparse` a documented call that returns one clause's
   header, and have `pattern_text` use it.
5. **Direct roles.** `xhv_class_pending_roles` is the only record of
   which roles a class named in `:does`. Sealing leaves it in place, but
   `sv.c` sets it to NULL when the stash is cloned for a thread, under a
   comment that says sealing consumes it. `roles` would be empty in
   every child thread. Rename the member to say what it now is, and
   duplicate it. Method origin needs nothing new. Composition already
   takes `CvSTASH`, or the glob's stash for an accessor, as the
   provider, and the mirror should call the same helper.
6. **Lines.** The first op of a method without a signature is
   `methstart`, not a COP. A forward declaration and an async factory
   have no ops. A multisub's first `nextstate` carries the line where
   its scope ended, because `S_multisub_finish_scope` builds the body
   there. One accessor should return the declaration line for each of
   these: the first COP for a method, the body CV's for async, the first
   clause's `header_cop` for a multisub, and `undef` when there is no
   body.
7. **Blessed-into flag**, if M6 says yes.
8. **Role consumers.** Nothing records which classes consume a role.
   There is no `PL_isarev` for roles. M10 decides whether to add one.
9. **Lexical scope.** Lexical subs and lexical imports live in pads.
   Nothing lists what a scope can see. M11.
10. **Class-level attributes.** `:accept_blessed` is a field of the aux
    structure with no reader. It is not in the first API. Add
    `referent_type` to `Package` when someone needs it.

## Layers

![Layers of the proposal and their clients](mop/layers.svg)

The C accessors are the real interface to the internals. The mirrors are
thin XS over them. `B`, `B::Deparse`, the dispatch matcher and the REPL
should move to the same accessors over time, so that there is one answer
to "what are this sub's parameters" in the tree.

`XPerl::REPL::Complete` is the first client. It walks stashes under
`no strict 'refs'` today to complete package, sub and method names, and
its filter for stash keys is a regex. It moves to `symbols`, `packages`
and `all_methods` in the first branches.

### The mutation layer

This is not needed for anything in the request, and the plan works
without it. If we build it, it is an `XPerl::Meta::Editor` with
`add_sub`, `remove_sub`, `add_symbol` and `set_superclasses`, behind an
experimental warning.

It is a separate class with a separate way in, so that holding a mirror
never gives the power to change anything. It starts with plain packages,
where it replaces glob assignment under `no strict 'refs'` and nothing
more. A sealed `class` refuses every edit with a diagnostic. Building a
`class` at run time would need the composition pipeline to accept
programmatic input, which is a project of its own and is not planned
here. We define no metaclasses and no hooks into dispatch or
construction.

## Comparison with precedent

Sources are listed at the end. Each paragraph says what we take and where
we differ.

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
class in a global cache, and our mirrors are created on demand and hold
no state. Class::MOP is a "class builder builder" with four sub-protocols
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
`is_required`, and provenance as `is_generated` and `field` are his.
His section on queries separates the declared relationship, `does`,
from the structural one, `DOES`. `roles` and `all_roles` are the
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
package. We take that model whole. We also take `methods`, `roles`,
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

The diagnostic class hierarchy is a likely first client. Its classes are
plain packages with `@ISA`, so `all_subclasses`, `mro` and
`class_evidence` apply to them as they stand. A tool that checks a
`catch` type or a `Diagnostic(...)` predicate against the known classes
could use `meta_package('XPerl::Diagnostic')->all_subclasses` in place of
the generated registry.

A separate proposal on exceptions is being written on another branch,
and D14 in [TODO.md](TODO.md) is open. This plan does not design that
interface. Two constraints run between the two. The MOP's own errors go
through the diagnostic catalog. And if the exception proposal turns
diagnostic classes into `class` declarations or roles, the mirrors
already describe them, so it should not add an introspection interface
of its own.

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
builtins live in `builtin::` and `use xperl` imports them lexically. As
with every builtin, a file that has its own `sub meta_sub` and says
`use xperl` gets the builtin inside that scope.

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
absence is an ordinary answer.

**M5. Which subs of a plain package are methods.**
(a) Code symbols whose own package is this package, the Class::MOP and
MOP rule.
(b) Every code symbol, since method resolution would find them all.
Recommend (a) for `methods`, with `subs` giving (b). `find_method` always
follows real resolution, so it can return an imported function. That
difference has to be documented. Under either option, overload handlers
and method-cache entries are not methods.

**M6. Evidence of blessing.**
(a) A sticky flag on the stash, set by `bless`.
(b) No tracking, and no `blessed` tag.
(c) A live instance count.
Recommend (a). It costs one flag write in `sv_bless`. XS code that sets
`SvSTASH` directly would not set it, and the flag says "was blessed
into", not "has instances now". Option (c) would touch every object
free. Without (a), a hand-written base class with no `@ISA` and no
children shows only the `constructor` tag. This is the only state the
plan adds to the interpreter for the sake of reflection, and it is
history, not a view, so it deserves a deliberate yes. It is also what
separates `Carp` from a class that makes objects.

**M7. The `looks_like_class` rule.**
In every option a role answers no.
(a) Any evidence at all.
(b) Only `declared`, `isa`, `subclassed` and `blessed`, so that a `new`
or `DESTROY` alone does not count.
(c) Only `declared` and `blessed`, which asks whether anything makes
instances.
Recommend (a). The request named `@ISA` and being the target of an
`@ISA` as the examples, which rules out (c) as the meaning of this
method. A class that is loaded and not yet used has only `constructor`
to show, which (b) would miss. The cost of (a) is that every module
that inherits from Exporter answers yes. `has_evidence` gives (c) to
the caller who wants it.

**M8. Clause patterns.**
(a) Text and summary facts now. A pattern tree mirror later, if a client
needs one.
(b) A `Pattern` mirror in the first version, shared with `dispatch`
statements.
Recommend (a). The pattern language is still changing, and D14 is one
open example. A tree API would freeze it early. The text comes from
`B::Deparse`, loaded on first use.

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
consumers by walking `all_packages`.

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
Recommend (a). The accessors need static internals from `class.c`,
`op.c` and `pp_ctl.c`, and lazy registration keeps startup cost at two
`newXS` calls. The documentation goes in a new `pod/perlmeta.pod`.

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
replacements, and it costs one `is_current` method.

**M15. What a method mirror holds.**
(a) The stash, the name and the CV found there, so that a mirror is one
binding as it was.
(b) The stash and the name, read again on every call.
Recommend (a). With (b), `sub` and `origin` can change between two
calls, and there is no good answer once the name is deleted. Every
method metaobject we looked at holds its code. The cost is `is_current`
on `Method`.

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
can already be had from `B`, badly. Each branch also moves a client
onto what it adds, so that the surface is tested by use from the start.

1. **`meta-package`.** `meta_package` and the namespace half of
   `Package`, with `overloads`. TODO tests: listing symbols by sigil in
   a package with every kind of slot, constants and `sub name;`
   placeholders, nested packages, the `main` cycle, a missing package
   returning `undef`, a stash that method resolution has left cache
   entries in, and a check that no call adds a key to any stash. This
   branch also adds the lazy registration and the first diagnostics.
   Client: `XPerl::REPL::Complete` completes package and symbol names
   through the mirror.
2. **`meta-sub`.** `meta_sub` and the `Sub` facts. TODO tests: one sub
   of each kind from the probe (plain, method, async, multi, predicate,
   lexical, anonymous, constant, XS, forward declaration, requirement,
   generated accessor, imported, defined under another package's name),
   with name, package, file and line checked for each, and a redefined
   sub seen through an old mirror. Fills gap 6. Client: a REPL command
   that describes a sub.
3. **`meta-class-evidence`.** `kind`, `superclasses`, `mro`, the two
   subclass lists, `class_evidence`, `has_evidence` and
   `looks_like_class`, with the blessed flag if M6 is accepted. TODO
   tests: a plain package, a hand-written class, a `class`, a `role`
   with a `DESTROY`, a package with `use overload`, a module that
   inherits from Exporter, the `XPerl::Diagnostic` classes, evidence
   appearing and disappearing as `@ISA` changes, and a package deleted
   and declared again.
4. **`meta-methods`.** `Method`, `methods`, `all_methods`, `method` and
   `find_method`, for plain packages and classes. TODO tests: imports
   left out of `methods` and present in `subs`, `new` and `CONSTRUCT` as
   two bindings of one sub, an overridden method's `owner`, a class
   with `AUTOLOAD`, a rebound method seen through an old mirror, and
   `find_method` against `can` over a class tree. Client: the REPL
   completes method names through `all_methods`.
5. **`meta-fields-roles`.** `Field`, `fields`, `roles`,
   `required_methods`, `adjust_blocks`, and `origin`, `field` and
   `is_generated` on `Method`. Fills gap 5. TODO tests: the role example
   above, a diamond of roles, a role that consumes a role, a role's
   field in a consumer, private and inherited fields, generated
   accessors pointing back at their field, and `roles` read in a child
   thread. Client: a REPL command that describes a class.
6. **`meta-signature`.** Gaps 1 and 2, then `Signature` and `Parameter`.
   TODO tests: positional, optional with each default operator, named
   required and optional, both slurpy kinds, unnamed placeholders,
   method and async signatures, and `undef` for XS and multisubs. The
   same branch makes `B::Deparse` print named parameters.
7. **`meta-clauses`.** Gaps 3 and 4, then `Clause`. TODO tests: literal,
   array, hash and class-shape patterns, guards, a clause whose head
   the arity code does not understand, an async multi method, and
   `pattern_text` compared with what `B::Deparse` prints.
8. **`meta-clients`.** Whatever is left: the diagnostic tooling the
   exception proposal wants, and `perlmeta.pod` read through as a whole
   against the finished surface.
9. **`meta-edit`.** Only if M13 says so.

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
- No recent talk or article by Stevan on a core MOP was found. Of his
  2026 repositories, `ROLE_ALGEBRA.md` in `p5-Roles-Algebra` was read.
  `p5-mop-again-seriously-wtf` and the MOP in `grey-static`, which
  presents a package's symbols and MRO as streams, were seen by
  description only. He should review this plan directly.
- `xhv_class_pending_roles` and the class's own `proto_role` survive
  sealing. Every use in `class.c`, `hv.c` and `sv.c` was read. They are
  freed only when a definition fails and when the stash dies. No test
  can show it from Perl until the accessor exists.
- The cost of the blessed flag in `sv_bless` is an estimate. Measure it
  before M6 is final.
- Nothing was built. What the plan says about `gv_fetchmeth` at level
  -1, `S_multisub_head_arity` on a retained pattern, and turning a
  constant's stash entry into a glob comes from reading the code and
  from probes of today's behaviour.
- Field-level `:shape` is a design note and is not implemented, so
  `in_shape` is a placeholder.

## Review notes

A second pass on 2026-12-15 checked the plan against the code and the
sources, with probes on the tree at `a7eca9b923`. It changed these
things.

- **Stevan's role algebra is now the first precedent.** `class.h` is his
  model and the first draft described his thinking from the 2017 `MOP`
  alone. `Method` and `Field` use the algebra's words, and
  `Field->package` became `origin` to match.
- **Looking changes nothing** is a new principle. Method resolution at
  the default level leaves cache globs in the stash it was asked about,
  which the first draft's evidence lookups and `find_method` would have
  done. They now use level -1, and `symbols` skips cache entries.
- **The `overload` evidence** no longer reads `HvAMAGIC`, which is set
  by every `@ISA` or method change, or calls `Gv_AMG`, which rebuilds a
  table and can throw. It looks up `((`.
- **`looks_like_class`** answered yes for a role with a `DESTROY`. A
  role now answers no, and the `role` tag is gone because `kind` says
  the same. `has_evidence` was added. The Exporter case is written
  down.
- **Overloading** had no answer, and handlers would have appeared as
  subs named `(+`. `overloads` is new (M16).
- **"Nothing can go stale" was not true.** The plan now says what each
  mirror holds and what it reports after a change. A `Method` holds the
  CV it found (M15), as every other method metaobject does.
- **Roles in threads.** The only record of a class's direct roles is
  not cloned into a new interpreter. This is gap 5. The old gap 5, an
  origin field in the method slot, was dropped, because composition
  already has a record of origin and the mirror can read the same one.
- **Clauses were cut back.** `always_matches` and `is_reachable` relied
  on an answer the compiler does not keep. `pattern_text` now comes from
  `B::Deparse`, because a pattern is a general op tree and the plan
  itself says printing source is `B::Deparse`'s job.
- **Lines.** The late line of a multisub is explained, and gap 6 covers
  methods and multisubs as well.
- **The order of the branches.** Classes, roles and fields moved ahead
  of signatures and clauses, and each branch moves a client over.
  `XPerl::REPL::Complete` is the first.
- **Smaller corrections.** The example method list lacked `CONSTRUCT`.
  `all_fields` is in layout order, with role fields before the class's
  own. `Field->sigil` was dropped as a repeat of the first character of
  `name`. The reason PPC 0022 gives for leaving out lexicals was
  misquoted. MOP's `all_methods` is not inherited methods. The mutation
  sketch was shortened.

Left for Yves, beyond M1 to M17:

- **`eq` on mirrors.** `==` compares what two mirrors reflect, and `eq`
  compares their descriptions. Overloading `eq` to match would be
  consistent, but a mirror would then be equal to no string, which
  surprises in a different way. The plan leaves `eq` alone.
- **`sub` and `method` as method names.** `$pkg->sub('run')` is legal
  and reads oddly. `meta` avoids it with `get_symbol('&run')`. The plan
  keeps the short names for the sake of the naming scheme.
- **Whether `Method->sub` for a requirement is worth the uniformity.** The
  first draft returned `undef` for a required method's `sub`. A
  requirement is a real stub CV, so the plan now returns its mirror with
  a false `has_body`. Code that calls `$m->sub->code->()` without
  checking `is_required` dies either way.
- **`is_reachable`.** It costs one stored bit for each clause if a
  client wants it. No client does yet.

## Sources

In this tree: `cv.h`, `hv.h`, `pad.h`, `class.h`, `class.c`, `op.h`
(`dispatch_pattern_aux`, `op_multiparam_aux`), `builtin.c`,
`universal.c`, `ext/B/B.xs`, `lib/xperl.pm`, `regen/diag_classes.pm`,
`pod/perlclass.pod`, `pod/perlclassguts.pod`, `pod/perlsub.pod`
(Multisubs), `pod/perldispatchon.pod`, `pod/perlgenerator.pod`, and the
notes [review-language-features.md](review-language-features.md) and
[conceptual-integrity-plan.md](conceptual-integrity-plan.md).

Outside, fetched 2026-12-15:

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
