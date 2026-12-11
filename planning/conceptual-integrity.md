::: {.report-intro}

# Does XPerl's language hang together? {#does-xperls-language-hang-together .unlisted}

The iterator protocol gives XPerl a solid answer for how values, completion,
and failure travel through a lazy sequence. The weakest points are where
two features meet. Importing the standard prelude can prevent a declared
method from being installed. Adding a capture can change which branch
`dispatch` takes.

::: {.review-meta}

`xperl/main` at `fece418090` · December 11, 2026

:::

:::

## What I would fix first {#assessment}

I would fix method declarations and capture patterns before adding more
syntax. In both cases the programmer has already said what should happen.
Task ownership and role composition come next. They need a decision about
who reports a failure or which method a role can call. The rest can wait
until a concrete use case puts pressure on the existing contracts.

## A prelude import can break a method declaration {#the-prelude-and-method-names}

```perl
use xperl;

class Job {
    method run { return 'ready'; }
}

say Job->can('run') ? 'method installed' : 'method missing';
```

::: {.finding}

**Observed.** The compiler warns about redefining `run` and the program
prints `method missing`. With only the class feature enabled, the same
declaration installs the method.

:::

`use xperl` imports the interpreter's builtins and the standard predicates
lexically. Adding a builtin can therefore change the meaning of an existing
class. The compiler should honor `method`, even when it finds a lexical with
the same name. An explicit compile-time diagnostic would be a useful
fallback if the names cannot coexist. The regression check should verify
that both the built-in `run` and the class's `run` can still be called.
[Prelude](../lib/xperl.pm)

## Capturing a class shape changes the match {#patterns-and-declarations}

```perl
use xperl;

class Point { field $x :param; }
my $point = Point->new(x => 1);

dispatch ($point) {
    on (Point { '$x' => 1 }) { say 'matched'; }
    on (_)                   { say 'fallback'; }
}

dispatch ($point) {
    on ($object = Point { '$x' => 1 }) { say 'captured'; }
    on (_)                             { say 'fallback'; }
}
```

::: {.finding}

**Observed.** The first dispatch prints `matched`. The second warns about a
constant in void context and prints `fallback`.

:::

A capture should bind the same value the underlying shape already matches.
If the grammar cannot express that combination yet, reject it at compile
time. A regression should cover the same input with and without the capture
and confirm that a nonmatching input still reaches the fallback.
[Class-qualified shapes](../pod/perldispatchon.pod)

There is a larger question behind this bug. `$x = 42` permits omission in
a signature and requires a supplied value of 42 in a multisub clause. I
would decide how binding and matching compose before extending the type
syntax. Keep dispatch ordered. Guards and predicates can run code, and
changing which clause is tried first changes behavior. I verified that
`multi sub choose($x)` wins over a later `multi sub choose(42)`. An
unguarded catch-all gives the compiler enough evidence to warn about a
later clause without trying to reason about arbitrary predicates.
[Multisub tutorial](../pod/perlmultitut.pod) · [Type design notes](types.md)

Two smaller changes would help readers predict what code does. A diagnostic
for `my multi sub` should name the unsupported lexical declaration. The
current one says “No such class multi.” A subject predicate should also
opt in explicitly. Today renaming its first parameter from `$subject` can
change whether a separate pattern passes the subject implicitly.
[Multisub declarations](../pod/perlmultitut.pod) · [Predicate conventions](../pod/perldispatchon.pod)

## Sequences and tasks need different result contracts {#sequences-and-tasks}

A generator and a hand-written iterator keep the items they yield separate
from the value returned at completion. In the probe, the generator's final
result held all three values from `return (7, 8, 9)`. An async body runs in
scalar context. Even in list context, `await` gave me only `9` for the
same return expression. I would keep the single-result task contract.
Returning an array reference already handles collections. Changing the
body to list context would also affect calls inside it that use `wantarray`.
[Iterator guide](../pod/perliterator.pod) · [Async guide](../pod/perlasync.pod)

| Question | Iterator or generator | Task |
|---|---|---|
| What does `running` mean? | It can still produce values | Its body is executing now |
| What does `state` return? | A numeric protocol state | A name such as `pending` or `waiting` |
| What makes it `failed`? | A pull threw or the iterator set its state to failed | An exception ended the task or the task was cancelled |
| What does `result` do before completion? | Returns an empty list or `undef` | Throws |
| Where does a failure surface? | The pull that failed throws. `result` is empty. | `await` and `result` throw the stored exception. |

I would give both protocols a terminal-state query such as `finished` and
retain `exhausted` for iterators. They already compose in useful ways.
An iterator stepped inside a task can await another task, and a generator
can delegate to another sequence with `yield_from`. Direct calls are a
special case. A hand-written iterator returns its final value directly
and tracks its own failure state. A generator retains its final result
from a direct call, with the caller supplying the return context. Use
`step` or `iter` when you need the full iterator protocol. A plain callable
has no lifecycle state, so `iter` stops it on an empty return or an
explicit stop value.
[Iterator methods](../lib/iterator.pm) · [Generator guide](../pod/perlgenerator.pod) · [Task methods](../lib/XPerl/Task.pm)

### Who sees a failed task?

```perl
use xperl;

async sub child { die "child failed\n"; }

async sub root {
    my $task = child();
    cede for 1 .. 3;
    say $task->state;
    return 'root succeeded';
}

say run(root());
```

::: {.finding}

**Observed.** The child is `failed` and the root returns `root succeeded`.
The driver's return carries no sign of the child's failure.

:::

I would have the driver or task group track failures of its scheduled
children. Clear a failure from that record when a caller receives it through
`await` or `result`. Report what's left when the owner exits. Reading
`state` tells the caller the task ended, but it does not deliver the error.
An unstarted task created outside a driver can be deliberately deferred.
A blanket warning when it is discarded would penalize that use. The same
ownership rule would cover an async multisub whose arguments match no clause.
[Driver and task ownership](../pod/perlasync.pod)

Two smaller inconsistencies are worth documenting. A bare generator
reports false for `isa('iterator')` until `generator.pm` loads. The core
already registers the shared methods, so I would establish the inheritance
when the core creates the type. And `__SUB__` names the callable in a
hand-written iterator, but names the raw body in an async sub. Calling it
bypasses task creation. If anonymous async recursion needs a self-reference,
give it a way to name the task-producing callable.
[Generator pragma](../lib/generator.pm) · [Iterator XS registration](../run.c) · [Async declarations](../pod/perlasync.pod)

## Objects need an explicit public shape {#objects-and-roles}

An object in the probe reported that it did a role, but the role-named
shape failed to match. A class shape does an `isa` check before reading
fields. A role membership pattern has a clear job of its own. It can ask
whether the object does the role without promising that any particular
field is available.

The class shape also read a field marked `:private`. That attribute bars
a descendant from binding the field with `:inherited`. Pattern callers
can still depend on the field's name and layout. If we want a stable public
shape, classes should be able to declare one explicitly. Tying the shape to
`:reader` would force one declaration to serve both structural matching and
method access.
[Field attributes](../pod/perlclass.pod) · [Pattern field view](../pod/perldispatchon.pod)

Role requirements expose another inconsistency. A conventional `sub`
satisfied a role requirement when inherited from a parent, while the
equivalent `sub` failed when declared in the consuming class. I would use
the same rule for methods visible when the class is sealed. A composed
role's `SUPER::` call also failed to reach the consuming class's parent.
Keep the existing package-relative meaning of `SUPER::` and give role
composition an explicit operation for calling the next implementation.
[Role tests](../t/role/role_requires.t) · [Role composition](../class.c)

## Errors already have a matching interface {#conditions-and-matching}

```perl
use xperl;

my $zero = 0;
try {
    my $value = 1 / $zero;
}
catch ($error) {
    say $error->has_diagnostic('ERROR_NUMERIC_DOMAIN_DIVISION_BY_ZERO');
}
```

::: {.finding}

**Observed.** The catch receives an `XPerl::Exception` and the query prints
`1`. I also used the same query inside a `$subject` predicate in
`dispatch`.

:::

Keep the exception envelope. Its diagnostics carry the classification,
and `diagnostics` already exposes the flattened diagnostic list. A
standard predicate for diagnostic classes would let a catch body and
`dispatch` ask the same question. Pattern syntax in `catch` can wait
until we know whether the contract should match the thrown value, a root
diagnostic, or any descendant. Those answers diverge as soon as the
exception carries more than one condition.
[Exception guide](../pod/perlexcept.pod) · [Diagnostic queries](../lib/XPerl/DiagGroup.pm)

## Review basis

The examples were checked with a threaded `DEBUGGING` build based on
`fece418090` with unrelated local RNG fixes. Source, POD and existing
tests support the other observations. [Earlier feature inventory](review-language-features.md)
