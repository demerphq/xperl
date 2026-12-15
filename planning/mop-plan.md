# A meta-object protocol for XPerl: plan

Status: proposal, written 2026-12-15 on `xperl/mop` from `xperl/main` at
`9e398b8e72`. Nothing here is implemented. The decisions in the last
section need answers before the first branch starts.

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

Two builtins, `meta_package` and `meta_sub`, return small read-only
objects that we call mirrors. There are seven mirror classes under
`XPerl::Meta`. A mirror holds a reference to the thing it describes and
nothing else. Every answer is read from the interpreter's own structures
when the question is asked, so there is no second copy of the symbol table
to keep in step.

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
3. **Mirrors are views.** A mirror is one SV reference plus at most one
   small index. It is created when asked for and thrown away afterwards.
   Nothing is cached and nothing can go stale.
4. **Report facts. Name any judgement.** `kind` reports what was
   declared. `class_evidence` lists what the interpreter knows.
   `looks_like_class` is the one judgement and its rule is one sentence.
5. **Inspection first.** The read-only layer has no way to change the
   program. Changing it needs a different object from a different entry
   point, with its own experimental warning.
6. **One naming scheme.** A bare plural is what the package itself
   declares (`methods`, `fields`, `roles`). An `all_` prefix adds what
   is inherited or composed (`all_methods`). A singular with a name looks
   one up and returns `undef` when it is absent (`method('speak')`).
   Booleans start with `is_` or `has_`.
7. **Packages are named by strings.** Calls that answer with packages
   return names, as `mro` and `@ISA` do. Everything that has no native
   handle in Perl comes back as a mirror.
8. **Deterministic order.** Lists that come from a hash are sorted by
   name. Fields, clauses and parameters come in declaration order.
9. **Errors are structured diagnostics.** Misuse throws a canonical
   `XPerl::Exception` with a catalog entry. Asking about something that
   is absent is not misuse and returns `undef` or an empty list.

## What exists today

Probed on the built tree at `a7eca9b923`
(`topic/multi-unreachable-clause`), which has the same code as the base
of this branch.

| Need | Reachable from Perl today | Missing |
| --- | --- | --- |
| Symbols in a package | `%Pkg::` and glob slots, under `no strict 'refs'` | A safe walk that does not autovivify |
| Nested packages | Stash keys ending in `::` | Nothing but convenience |
| Linear `@ISA` | `mro::get_linear_isa` | |
| Subclasses | `mro::get_isarev`, all descendants | Direct subclasses only |
| Declared class or role | `builtin::is_class_object` works on objects only | A test for a package. `B` has no accessor for `HvSTASH_IS_CLASS` |
| Roles of a class | `builtin::package_does(PKG, ROLE)`, yes or no | The list, direct or complete |
| Fields | `builtin::class_object_to_hash` on an instance | Fields of a class without an instance, and their attributes |
| Required methods | Composition errors only | The list |
| ADJUST blocks | Nothing | The list |
| Sub name, prototype | `Sub::Util::subname`, `prototype` | |
| Sub file and line | `B::svref_2object($cv)->FILE`, `->START->line` | A line for async subs and declared-only subs |
| Sub kind | `B` and `CvFLAGS` bit tests. `attributes::get` reports `predicate`, `lvalue`, `method` | Named accessors for async, multi, method, lexical |
| Signature | The `B` op walk finds `multiparam`, and `->string` prints `$a,$b,:n,:m,%rest` | Structured parameters and defaults |
| Multisub clauses | `B::Deparse` prints them. `B::CV::MULTISUB_SCOPES` and `aux_list` are marked unstable | Clause records |

Some things the probes showed that shape the design:

- A multisub is one CV with `PERL_CVf_MULTISUB`. Its body is a `dispatch`
  over `\@_` with one `on` clause for each `multi` declaration, plus a
  final catch-all that throws the no-match diagnostic. `B::Deparse`
  prints it in that form. The clause lists are patterns, not signatures,
  and `CVf_SIGNATURE` is not set on the CV.
- An async sub is an XS factory CV with `PERL_CVf_ASYNC`. The Perl body
  is a second CV that only `B::CV::ASYNC_BODY` reaches. A mirror has to
  look through the factory, or every async sub would report as XS with
  no line number and no signature.
- A class's `new` is the same CV as its `CONSTRUCT`, and
  `Sub::Util::subname` reports `Pkg::CONSTRUCT` for both. A sub has one
  name of its own and can be bound under several.
- A method composed from a role reports the role in its name
  (`Named::greet` found in `%Dog::`). Generated readers and writers are
  XS with `CvIsMETHOD` set. Every class and role stash also gets a
  generated `does`.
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
  entry at once.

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

`meta_package` takes a package name, a blessed reference or a stash
reference. It never creates a stash. A nested walk starts at
`meta_package('main')`, and `all_packages` skips the `main::main::` cycle.

### Is it a class?

```perl
my $pkg = meta_package('XPerl::Diagnostic::Error');

say $pkg->kind;                         # 'package': not declared with class
say join ' ', $pkg->class_evidence;     # isa subclassed blessed
say $pkg->looks_like_class ? 'yes' : 'no';   # yes

say for $pkg->superclasses;             # 'XPerl::Diagnostic'  (its @ISA)
say for $pkg->mro;                      # itself first, as mro::get_linear_isa
say for $pkg->subclasses;               # direct subclasses only
say for $pkg->all_subclasses;           # every descendant
```

`class_evidence` returns tags in a fixed order. Each tag is a fact the
interpreter already holds or can find with one lookup.

| Tag | Meaning | Source | Cost |
| --- | --- | --- | --- |
| `declared` | Declared with `class` | `HvSTASH_IS_CLASS` | Flag test |
| `role` | Declared with `role` | `HvSTASH_IS_ROLE` | Flag test |
| `isa` | Its `@ISA` has elements | The array | One glob lookup |
| `subclassed` | Named in a live `@ISA` elsewhere | `PL_isarev` | One hash lookup |
| `blessed` | Something was blessed into it | New flag, see M6 | Flag test |
| `constructor` | Method resolution finds `new` | `gv_fetchmeth` | Cached lookup |
| `overload` | Has an overload table | `HvAMAGIC`, `Gv_AMG` | Flag test |
| `destructor` | Method resolution finds `DESTROY` | `gv_fetchmeth` | Cached lookup |

![Where the evidence comes from](mop/evidence.svg)

`looks_like_class` is true when the list holds any tag other than `role`.
That is the whole rule. A caller who wants a stricter test writes it
against the tags.

What is knowable about "the target of another `@ISA`" deserves a precise
answer. The interpreter keeps a reverse index, `PL_isarev`, so that it
can invalidate method caches. `@ISA` magic updates it on every
assignment, including the ones made by `use parent`, `use base` and
`:isa`. Reading it is one hash lookup and needs no scan of the symbol
table. It records every descendant, so direct subclasses are found by
checking each descendant's own `@ISA`. Its limits are these. It only
knows `@ISA` arrays that exist now, so a child class that has not been
loaded yet is invisible. The `mro` documentation describes it as internal
bookkeeping and promises nothing about packages that are deleted. And it
is keyed by name, so the parent need not exist. The last point means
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
$sub->is_lexical;           # declared with my, state or export_lexically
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
somewhere else. For an async sub, `file`, `line` and `signature` describe
the Perl body and `is_xs` is false, although the CV that callers hold is
an XS factory. `is_xs` is true for a generated accessor, which really is
C.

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
is `B::Deparse`'s job.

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
$c->always_matches;                 # a catch-all for its argument count
$c->is_reachable;                   # false when an earlier clause shadows it
```

The first version describes a clause with text and a few facts. A mirror
for the pattern tree is a larger piece of work and is M8. The generated
no-match clause is not listed.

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
say for $dog->all_roles;                # Named plus roles of roles and of parents

for my $m ($dog->methods) {             # XPerl::Meta::Method, sorted by name
    printf "%-6s from %-6s %s\n",
        $m->name,                       # the name it is bound under
        $m->origin,                     # the class or role that declared it
        $m->is_required ? 'required' : $m->sub->is_async ? 'async' : '';
}
# does   from Dog
# fetch  from Dog    async
# greet  from Named
# name   from Named
# new    from Dog
# speak  from Dog

my $m = $dog->find_method('legs');      # resolved along the MRO
say $m->owner;                          # Animal: the package that holds it
say $m->sub->fullname;                  # Animal::legs

my $name = $dog->method('name');
say $name->field->name;                 # '$name': a generated accessor
say $name->is_generated;                # true: the core wrote it

for my $f ($dog->all_fields) {          # XPerl::Meta::Field, parents first
    printf "%-8s in %-6s param=%s%s%s\n",
        $f->name,                       # '$legs', '$secret', '$breed', '$name'
        $f->package,                    # the declaring class or role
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
class or role that declared it. `sub` is the mirror for its code, or
`undef` for a requirement. `field` is set for a generated accessor. This
is the `method_slot_t` that role composition already uses, shown to Perl
code. Keeping the binding apart from the sub is what lets `new` and
`CONSTRUCT` be two methods with one sub, and lets a requirement be a
method with no sub.

For a `class` or `role`, `methods` lists the declared, composed and
generated methods. For a plain package it lists the code symbols whose
own package is this one, which leaves out imported functions. That is
the rule Class::MOP and Stevan's later MOP use, and it is M5. `subs`
always lists every code symbol, so nothing is hidden. Lexical methods
(`my method`) are not bound in the stash and are not listed.

`all_methods` walks `mro` and keeps the first binding of each name.
`find_method` follows real method resolution, so it also finds
`UNIVERSAL` methods. It does not call `AUTOLOAD` or an overridden `can`.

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

A `Package` mirror holds the stash, not the name (M14). If the package is
deleted and declared again, an old mirror still describes the old stash,
and `is_current` reports whether the name still leads to it. The class
storage code already treats a same-named replacement as a different
class, and the mirror should agree with it.

## The whole surface

This is the complete proposed API. If something is not here, the plan
does not include it.

| Class | Methods |
| --- | --- |
| builtins | `meta_package`, `meta_sub` |
| `Package`, namespace | `name` `kind` `version` `is_current` `symbols` `symbol` `packages` `all_packages` `subs` `sub` |
| `Package`, class view | `class_evidence` `looks_like_class` `is_sealed` `superclasses` `mro` `subclasses` `all_subclasses` `roles` `all_roles` `methods` `all_methods` `method` `find_method` `required_methods` `fields` `all_fields` `field` `adjust_blocks` |
| `Sub` | `name` `package` `fullname` `file` `line` `code` `prototype` `attributes` `signature` `clauses` `is_async` `is_multi` `is_method` `is_predicate` `is_lexical` `is_anon` `is_xs` `is_constant` `is_lvalue` `has_body` |
| `Method` | `name` `owner` `origin` `sub` `field` `is_required` `is_generated` |
| `Field` | `name` `sigil` `package` `param_name` `is_private` `is_inherited` `has_default` `default_mode` `accessors` |
| `Signature` | `params` `min_args` `max_args` `text` |
| `Parameter` | `name` `sigil` `kind` `index` `is_required` `default_mode` |
| `Clause` | `index` `sub` `file` `line` `pattern_text` `bindings` `has_guard` `min_args` `max_args` `always_matches` `is_reachable` |

The class view answers for any package. A plain package has no fields,
roles, requirements or ADJUST blocks, so those lists are empty. Its
`superclasses` is its `@ISA`.

Left out on purpose, because something else already does the job:
`can`, `isa`, `DOES` and the `does` operator for yes-or-no questions,
`builtin::package_does`, `mro::get_mro` and `set_mro`,
`Sub::Util::set_subname` and `set_prototype`, `B` for op trees, and
`builtin::class_object_to_hash` for field values.

## Mapping onto internals

![Which interpreter structure each mirror reads](mop/internals.svg)

Amber boxes hold data with no stable route to Perl today.

| Mirror call | Reads |
| --- | --- |
| `Package->symbols`, `symbol`, `packages` | Stash entries and glob slots. Entries that are not full globs (constant and sub-reference shortcuts) are read without upgrading them |
| `kind`, `is_sealed` | `HvAUXf_IS_CLASS`, `HvAUXf_IS_ROLE`, `HvAUXf_IS_CLASS_SEALED` |
| `superclasses`, `mro` | `@ISA` and `mro_get_linear_isa`. For a `class`, `@ISA` already mirrors `xhv_class_superclass` |
| `subclasses`, `all_subclasses` | `PL_isarev` |
| `roles`, `all_roles` | `xhv_class_pending_roles` holds the roles named in `:does`, and `xhv_class_roles` the closure. Parents' roles come from walking `mro` |
| `methods` on a class or role | The stash, joined with the class's own `proto_role` for `origin`, `field` and requirements |
| `methods` on a plain package | Stash code slots, filtered by the stash of each CV's name |
| `find_method` | `gv_fetchmeth` without autoload |
| `fields` | `xhv_class_fields`, a `PADNAMELIST`, and each `padname_fieldinfo` |
| `adjust_blocks` | `xhv_class_adjust_blocks` |
| `Sub` flags | `CvFLAGS`: `CVf_IsMETHOD`, `PERL_CVf_ASYNC`, `PERL_CVf_MULTISUB`, `PERL_CVf_PREDICATE`, `PERL_CVf_FORWARD_DECL`, `CVf_LEXICAL`, `CVf_ANON`, `CVf_ISXSUB`, `CVf_CONST`, `CVf_LVALUE` |
| `Sub->name`, `package` | `CvGV` or the name HEK |
| `Sub->file`, `line` | `CvFILE` and the first `nextstate`. For async, the body CV |
| `Signature`, `Parameter` | `struct op_multiparam_aux`: `min_args`, `n_positional`, `n_named`, `slurpy`, pad offsets, and the named entries with `is_required`. Names come from the pad. Default modes come from the `paramtest` ops |
| `Clause` | The multisub body's `dispatch_on_aux`, and each clause's `dispatch_pattern_aux` with its `header_cop`, `binding_capacity` and `always_matches` |

How mirrors are stored follows from principle 3. A `Package` holds the
stash. A `Sub` holds the CV. A `Method` holds the stash and the name. A
`Field` holds the class stash and the field's position in its list. A
`Signature` holds the CV, a `Parameter` the CV and an index, a `Clause`
the CV and an index. No mirror holds a raw pointer into a pad or an op
tree. Normal SV cloning therefore carries mirrors across threads, and a
mirror keeps what it describes alive.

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
   bindings.
4. **Pattern text.** `B::Deparse` rebuilds it from the retained pattern
   ops. The mirror needs a C routine for the same text, or it would have
   to load `B::Deparse`. The unreachable-clause warning added in
   `a7eca9b923` already walks these patterns, and `is_reachable` should
   reuse its answer, not compute a second one.
5. **Method origin.** The class's own `proto_role` survives sealing, but
   the composed result that maps a slot back to its providing role is
   freed. Today the origin can be recovered from the composed CV's name.
   That is a convention, not a record. Keep the origin stash in the slot.
6. **Declared-only and async lines.** A forward declaration and an async
   factory have no `nextstate` to read a line from. Record the
   declaration line, or define `line` as `undef` for them. The probe
   also showed a multisub reporting a line far from its first clause,
   which needs explaining before `line` is trusted for multisubs.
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

### The mutation layer

This is not needed for anything in the request, and the plan works
without it. If we build it, it looks like this.

```perl
use experimental 'meta_edit';

my $edit = XPerl::Meta::Editor->for('My::Plugin');   # creates the package if needed
$edit->add_sub(run => sub { ... });
$edit->remove_sub('old_run');
$edit->add_symbol('@QUEUE', []);
$edit->set_superclasses('My::Base');
```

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

**p5-mop-redux and MOP (Stevan Little).** p5-mop-redux aimed for a
smaller MOP "compatible with old-style Perl 5 objects" that would "lean
on existing Perl conventions", with `mop::role` as the base and
`mop::class` extending it. Its README now marks it deprecated. The later
`MOP` distribution is the closest precedent for this plan. Its
metaobjects are stateless wrappers over ordinary packages,
`MOP::Method` is a blessed reference to the CV, and all state stays in
the package. We take that model whole. We also take `methods` and
`all_methods`, `roles`, `required_methods`, `is_required` and the idea
that a method records where it came from (`origin_stash`, our `origin`).
We differ in four places. MOP has `MOP::Role` and `MOP::Class` and
chooses between them by whether `@ISA` is empty, and we have one
`Package` and report the evidence (M2). MOP stores roles and slots in
`@DOES` and `%HAS`, which XPerl's `class` keeps in the stash's aux
structure. MOP calls them slots, and we say fields because the keyword
is `field`. And MOP's method mirror is the CV, where ours is the binding,
because a core class binds one CV under two names and generates
accessors that belong to a field.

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
most of what we need. PPC 0022 rejects PadWalker-style access to
lexicals, and M11 agrees for now. Using the `meta::` namespace itself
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
name.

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
and `XPerl::MOP` are both free. `Meta` reads better in class names.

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
difference has to be documented.

**M6. Evidence of blessing.**
(a) A sticky flag on the stash, set by `bless`.
(b) No tracking, and no `blessed` tag.
(c) A live instance count.
Recommend (a). It costs one flag write in `sv_bless`. XS code that sets
`SvSTASH` directly would not set it, and the flag says "was blessed
into", not "has instances now". Option (c) would touch every object
free. Without (a), a hand-written base class with no `@ISA` and no
children shows only the `constructor` tag.

**M7. The `looks_like_class` rule.**
(a) Any tag other than `role`.
(b) Only `declared`, `isa`, `subclassed` and `blessed`, so that a `new`
or `DESTROY` alone does not count.
Recommend (a) if M6 is accepted, because a class in use will carry
`blessed` anyway and (a) is the simpler sentence. Recommend (b) if it is
not.

**M8. Clause patterns.**
(a) Text and summary facts now. A pattern tree mirror later, if a client
needs one.
(b) A `Pattern` mirror in the first version, shared with `dispatch`
statements.
Recommend (a). The pattern language is still changing, and D14 is one
open example. A tree API would freeze it early.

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
Recommend (a). PPC 0022 rejected PadWalker-style access for the same
reason: it exposes what the author chose to hide. The cost is that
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

## Plan of attack

One branch for each item, named `xperl/<name>`, landed in this order.
Each branch starts with a commit of TODO tests that state the behaviour,
then the implementation, then the documentation in the same series.
Tests go under `t/op/` and `t/class/` beside the existing class and
multisub tests. Every branch that adds an error path adds its catalog
entries and tests canonical delivery through `${^ERROR_OBJ}`.

![Branch order](mop/phases.svg)

1. **`meta-package`.** `meta_package` and the namespace half of
   `Package`. TODO tests: listing symbols by sigil in a package with
   every kind of slot, nested packages, the `main` cycle, a missing
   package returning `undef`, and a check that no call creates a stash
   or a variable. This branch also adds the lazy registration and the
   first diagnostics.
2. **`meta-sub`.** `meta_sub` and the `Sub` facts. TODO tests: one sub
   of each kind from the probe (plain, method, async, multi, predicate,
   lexical, constant, XS, forward declaration, generated accessor,
   imported), with name, package, file and line checked for each. Fills
   gap 6.
3. **`meta-signature`.** Gaps 1 and 2, then `Signature` and `Parameter`.
   TODO tests: positional, optional with each default operator, named
   required and optional, both slurpy kinds, unnamed placeholders,
   method and async signatures, and `undef` for XS and multisubs.
4. **`meta-class-evidence`.** `kind`, `superclasses`, `mro`, the two
   subclass lists, `class_evidence` and `looks_like_class`, with the
   blessed flag if M6 is accepted. TODO tests: a plain package, a
   hand-written class, a `class`, a `role`, a package with `use
   overload`, the `XPerl::Diagnostic` classes, and evidence appearing
   and disappearing as `@ISA` changes.
5. **`meta-methods`.** `Method`, `methods`, `all_methods`, `method` and
   `find_method`, for plain packages and classes. TODO tests: imports
   left out of `methods` and present in `subs`, `new` and `CONSTRUCT` as
   two bindings of one sub, an overridden method's `owner`, and
   `find_method` against `can` over a class tree.
6. **`meta-fields-roles`.** `Field`, `fields`, `roles`,
   `required_methods`, `adjust_blocks`, and `origin`, `field` and
   `is_generated` on `Method`. Fills gap 5. TODO tests: the role example
   above, a diamond of roles, a role's field in a consumer, private and
   inherited fields, and generated accessors pointing back at their
   field.
7. **`meta-clauses`.** Gaps 3 and 4, then `Clause`. TODO tests: literal,
   array, hash and class-shape patterns, guards, an unreachable clause,
   an async multi method, and `pattern_text` compared with the source.
8. **`meta-clients`.** Use it. REPL commands that describe a package or
   a sub, and whichever diagnostic tooling the exception proposal wants.
   A real client is the test of whether the surface is complete, and this
   branch is where missing accessors should show up.
9. **`meta-edit`.** Only if M13 says so.

Before 1 starts, M1 to M5, M12 and M14 must be settled, because they fix
names and the storage model. M6 and M7 are needed by 4, M9 and M10 by 6,
M8 by 7.

Each branch runs the class, dispatch and multisub suites and the Porting
suite. Run the complete core harness after 3, after 6 and after 8, and
record the date, revision and configuration in the work report.

## Not verified

- The AMOP text itself was not read. The CLOS names come from the online
  MOP specification. The usual pair of terms, introspection and
  intercession, does not occur in the chapters fetched, so where this
  note says "intercession" it is using the common term, not quoting the
  book.
- The `meta` POD names only `meta::package` and `meta::glob` as classes.
  The names of its other metaobject classes were not confirmed.
- No recent talk or article by Stevan on a core MOP was found. His 2026
  repositories (`p5-mop-again-seriously-wtf`, `p5-Roles-Algebra`,
  `grey-static`) were seen by name and description only. He should
  review this plan directly, and his current thinking may differ from
  the 2017 `MOP` distribution that this plan leans on.
- The claim that `xhv_class_pending_roles` and the class's own
  `proto_role` survive sealing comes from reading where `class.c` frees
  them, not from a test.
- The reason a multisub's first `nextstate` reports a late line was not
  investigated.
- The cost of the blessed flag in `sv_bless` is an estimate. Measure it
  before M6 is final.
- Field-level `:shape` is a design note and is not implemented, so
  `in_shape` is a placeholder.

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
