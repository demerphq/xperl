::: {.report-intro}

# Does XPerl's language hang together? {#does-xperls-language-hang-together .unlisted}

What would a Perl programmer expect if this were an ordinary subroutine
call, signature or method lookup? In an async call, that question starts
with the context the caller supplies. In a multisub it starts with what
the signature accepts. Where a feature introduces a new choice, such as
which fields a pattern can inspect, the caller needs to be able to see
where that choice is made. The examples below use `use xperl;`.

::: {.review-meta}

Class storage and snapshot examples verified on `xperl/accept-blessed` at
`44b55c8982`. Other examples verified on `xperl/async-return-context` at
`0019b9c78c`. Both branches are based on `xperl/main` at `ff3ae4a218`.
December 13, 2026.

:::

:::

## What can a pattern ask of an object? {#objects-and-roles}

A shape is useful when the clause needs
to bind parts of a value. Its `if` guard runs after those bindings exist.
For example, the shape below asks for exactly two coordinates. The guard
can then compare them. A false guard lets dispatch try the next clause.
Moving the same `if` into the clause body changes that behaviour: by
then dispatch has selected the clause.

```perl
dispatch ([3, 5]) {
    on ([$x, $y] if $x < $y) { say "$x precedes $y" }
    on (_)                   { say "other" }
}
# prints: 3 precedes 5
```

For an object, the caller often wants the answer to a public query. A
guard can call the reader or test role membership directly. Here the
subject is known to be an XPerl object with a `does` method. Both
forms print `ready`, but only the second depends on the field name.

```perl
role Job {}
class Upload :does(Job) {
    field $pending :private = 0;
    method ready () { return !$pending }
}
my $upload = Upload->new;

dispatch ($upload) {
    on ($j if $j->does('Job') && $j->ready) { say "ready" }
}
dispatch ($upload) {
    on (Upload { '$pending' => 0 }) { say "ready" }
}
```

Renaming `$pending` and updating the reader preserves the first caller.
The second caller also needs an edit. The guard already answers “does this
job say it is ready?” The language question concerns the second spelling:
should a class-qualified shape let outside code inspect a private field?
A role-membership check alone gives no reason to introduce a role shape.
[Class fields and roles](../pod/perlclass.pod) · [Shapes and guards](../pod/perldispatchon.pod)

### What referent does a class expect? {#class-referent}

On `xperl/accept-blessed` at `1c2c0aca33`, a class opts into construction on an existing
blessed reference. Use `:accept_blessed` or `:accept_blessed()` when a
legacy parent can return several referent types. Use `:accept_blessed(HASH)`
when its constructor promises a blessed hash. For example:

```perl
package LegacyPoint {
    sub new ($class, $x, $y) { return bless { x => $x, y => $y }, $class }
}
class RGBPoint :isa(LegacyPoint) :accept_blessed(HASH) {
    field $red :param;
    sub new ($class, $x, $y, $red) {
        my $self = $class->SUPER::new($x, $y);
        return $self->CONSTRUCT(red => $red);
    }
}
class BrightPoint :isa(RGBPoint) {}  # inherits permission and HASH constraint
```

Object-invoked `CONSTRUCT` checks the actual referent before initializing
fields or running `ADJUST`. A class with no permission in its ancestry
rejects this form. Class-name construction still allocates a reference to
an undef scalar, including for `RGBPoint->CONSTRUCT(...)`. The attribute
controls which references callers may supply.

### Which storage does a class shape select? {#class-shape-storage}

The class named in the pattern determines what its keys mean. For a
declared `class Point`, `Point { '$x' => ... }` asks for the native field.
`Point { '$self' => ... }` matches the original blessed reference. The
latter spelling works on `xperl/accept-blessed` even before `CONSTRUCT`
attaches native storage. A conventional package qualifier continues to
match the public referent directly.

Here is the distinction on a single hash whose key has the same spelling
as a field. The comments give the output on that branch.

```perl
class Point :accept_blessed(HASH) { field $x :param = 3; }
sub read_x ($p) {
    dispatch ($p) {
        on (Point { '$x' => $v, ... }) { return $v }
        on (_) { return 'miss' }
    }
}
sub payload_x ($p) {
    dispatch ($p) {
        on (Point { '$self' => { '$x' => $v, ... }, ... }) { return $v }
        on (_) { return 'miss' }
    }
}

my $h = bless { '$x' => 7 }, 'Point';
say join '/', read_x($h), payload_x($h);  # miss/7
$h->CONSTRUCT(x => 9);
say join '/', read_x($h), payload_x($h);  # 9/7
```

The matcher reads the named class's slots directly. Under `'$self'` it
passes the original blessed reference to the nested pattern. A closed
shape checks that all visible native fields are accounted for. A rest
capture such as `Point { '$self' => $p, %rest }` puts the public reference
in `$p` and the remaining native fields in `%rest`.

A method calls another method on the same object with
`$self->other_method()`. XPerl reserves scalar `field $self` in classes
and roles so the invocant and the explicit selector agree. A public hash
can itself contain a key named `'$self'`. The first key in
`Point { '$self' => { '$self' => $value, ... }, ... }` selects the public
reference and the second reads the hash key.

Inheritance affects the choice of slot. With the `Point` and `read_x`
above, these two children give different answers:

```perl
class Shared :isa(Point) { field $x :inherited; method change () { ++$x } }
class Shadow :isa(Point) { field $x = 11; }

my $s = Shared->new(x => 4);
$s->change;
dispatch ($s) {
    on (Shared { '$x' => $x }) { say read_x($s), "/", $x }  # 5/5
}
my $other = Shadow->new(x => 4);
dispatch ($other) {
    on (Shadow { '$x' => $x }) { say read_x($other), "/", $x }  # 4/11
}
```

An explicit `:inherited` alias addresses the ancestor's original slot.
A fresh declaration with the same spelling owns a separate slot.
A parent-qualified shape still selects the parent declaration on a child.
A child view exposes its own fields, composed role fields and explicit
inherited aliases. Direct lookup resolves the storage owner by stash
identity within the object's layout, including the consuming class's
offset for a role field.

For a single payload query, ordinary hash access in a guard also works
when the referent is known to be a hash. Whether the pattern's lexical
package may see a private native field remains open. The same visibility
rule must apply to named fields, exact matching and rest captures.

### What must the serialization view preserve? {#class-snapshot}

For the hybrid `$h` above, the current builtin exposes both values:

```perl
my $snapshot = builtin::class_object_to_hash($h);
say $snapshot->{'$self'}{'$x'};  # 7, through the original blessed hash
say $snapshot->{Point}{'$x'};    # 9, through the native field bucket
```

This is a shallow, live description. A serializer that follows `'$self'`
is back at the original object and needs to preserve its identity and
cycles. Original native slots are grouped by storage owner. Parent and
child declarations with the same field name get separate entries; an
inherited alias adds no entry. The current format rejects layouts with
two storage-owning class generations of the same name because a string
key cannot distinguish those owners.

Restoring an owner bucket with an omitted scalar gives that field its
own writable `undef`. Supplied field entries preserve their aliases,
including references shared with the public hash and cycles back to the
object. The open format question is whether serializers need to represent
same-named storage owners. A class-qualified matcher can already
distinguish them through the object's layout.
[Builtin conversion contract](../lib/builtin.pm)

## When does a declaration bind, and when does it match? {#patterns-and-declarations}

A guard already lets a multisub put a condition on an argument. Compare
the three declarations below. The zero-argument clause makes it visible
which call the matcher selected.

```perl
sub ordinary ($x = 42) { return $x }
multi sub current ($x = 42) { return $x }
multi sub current ()        { return "empty" }
multi sub guarded ($x if $x == 42) { return $x }
multi sub guarded ()               { return "empty" }

say ordinary();     # 42
say current();      # empty
say current(42);    # 42
say guarded(42);    # 42
```

The guard expresses the numeric test explicitly. A default answers a
different question: what value should the sub bind when the caller
omits the argument? The guard in `guarded` needs a supplied argument.
That leaves a real signature decision about the meaning of `$x = 42`.
[Multisub tutorial](../pod/perlmultitut.pod)

Clause order matters for either spelling. Here the broad clause wins
before dispatch can reach the literal. A warning could identify this
specific case without trying to predict the result of an arbitrary guard.

```perl
multi sub choose ($x) { return "first" }
multi sub choose (42) { return "literal" }
say choose(42);       # first
```

An ordinary helper in a guard takes an explicit argument. Renaming its
parameter has no effect on the call. A predicate used *inside a shape*
has a separate calling convention: the first parameter named
`$subject` receives the subject implicitly.

```perl
sub positive ($n) { return $n > 0 }
sub Positive ($subject) { return $subject > 0 }

dispatch (3) {
    on ($n if positive($n)) { say "positive" }
}
dispatch ([3, "accepted"]) {
    on ([Positive(), $label]) { say $label }
}
```

Use the guard for an ordinary computation. The predicate form earns
its place in the second example by testing an element inside a larger
shape while the shape binds its neighbour. If that convention stays,
should an attribute declare it so a parameter rename preserves the
interface? [Predicate conventions](../pod/perldispatchon.pod)

## Which parent does a role method call? {#role-methods}

```perl
class Base { method label () { return "base" } }
role Labelled { method label () { return $self->SUPER::label() } }
class Child :isa(Base) :does(Labelled) {}

my $label = eval { Child->new->label };
say defined($label) ? $label : "lookup failed";  # lookup failed
```

The method is composed into `Child`, but `SUPER::` starts its lookup
from `Labelled`, which has no parent. The decision is where to start
lookup when a role method delegates. If it starts at the composing
class's parent, the example returns `base`. A subclass inheriting
`Child::label` would still start there, avoiding a call back into the
same method. A dispatch guard cannot change method lookup.
[Role composition](../pod/perlclass.pod)

## What should tasks and iterators have in common? {#sequences-and-tasks}

A generator can produce more values while its Perl body is suspended.
A pending task can likewise have work left, but its `running` method
asks whether the body is executing at that instant.

```perl
my $it = gen { yield 1 };
$it->();
async sub answer () { return 42 }
my $task = answer();
say $it->running   ? "running" : "idle";   # running
say $task->running ? "running" : "idle";   # idle
```

Code that needs a common completion test can already ask
`$work->completed || $work->failed` of either object. A shared
`finished` method would be a convenience for that expression.
[Iterator methods](../lib/iterator.pm) · [Task methods](../lib/XPerl/Task.pm)

### Calling context and saved task results {#async-return-context}

An async call creates one task. The context of the call determines what
the body sees in `wantarray`, including after it suspends. A direct
`await` or `run` passes its caller's context through to the async sub.

```perl
async sub letters () { my @v = qw(a b c); return @v }

async sub report () {
    my @letters = await letters();  # ('a', 'b', 'c')
    my $count   = await letters();  # 3
    await letters();                # void context, exceptions still propagate
    say "@letters / $count";
}
run(report());                      # prints: a b c / 3
```

Saving the handle also supplies a context. With `my $t = letters()`, the
task saves the count. With `my ($t) = letters()`, it saves the three
letters. Later, `await $t`, `run($t)` and `$t->result` deliver those
saved values. A list reader gets all of them. A scalar reader gets the
last, or `undef` for an empty list. Reading the result again never
repeats the work. A timeout observer preserves the source's saved values.

Positional `collect` and `XPerl::Task->all` concatenate the saved values
in input order, even when the tasks finish in a different order.

```perl
my $items = run(collect(letters(), scalar letters(), letters()));
# ['a', 'b', 'c', 3, 'a', 'b', 'c']
```

An empty list contributes zero elements. An explicit `undef` or an array
reference contributes one. A named collection uses scalar context for each
hash value. [Async guide at the reviewed revision](https://github.com/demerphq/xperl/blob/0019b9c78c/pod/perlasync.pod)

### How does an async sub call itself?

A named recursive call creates another task. Calling `__SUB__` from
the same body runs the body directly and returns its value to that call.

```perl
async sub depth ($n) {
    return 0 unless $n;
    return 1 + __SUB__->($n - 1);
}
say run(depth(2));   # 2
```

Writing `return 1 + await depth($n - 1)` instead gives each recursive
step its own task. An anonymous async sub can use the first spelling;
should it also have a way to refer to its task factory?
[Async declarations](../pod/perlasync.pod)

## What should an exception pattern match? {#conditions-and-matching}

A catch body already has an ordinary `if`. Here the handler recognizes
a diagnostic by its stable code and propagates other failures.

```perl
my $denominator = 0;
try { my $ratio = 1 / $denominator }
catch ($cause, $error) {
    if ($error->has_diagnostic('ERROR_NUMERIC_DOMAIN_DIVISION_BY_ZERO')) {
        say "zero denominator";
    } else {
        die $error;
    }
}
```

This prints `zero denominator`. The query searches the diagnostic graph,
so a nested diagnostic with that code also qualifies. Code that cares
which diagnostic matched can use `find_diagnostic` and inspect the
returned object. This handler needs no exception shape or special
`catch` pattern. [Exception guide](../pod/perlexcept.pod) · [Diagnostic queries](../lib/XPerl/DiagGroup.pm)
