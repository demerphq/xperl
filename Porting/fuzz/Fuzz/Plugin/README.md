# The plugins

`../../README.md` describes the framework and how to write a plugin. This
file says what each plugin here generates, which variants it compares,
and which differences between them it accepts and why.

## pipeline

Closures in `sort`, `map` and `grep` pipelines. It is the worked example
in the main README, which describes it in full.

## suspend

Generators and async tasks: `yield`, `yield_from`, `await` and `cede`,
in generators which call each other beneath tasks.

A program has generator factories (`mk_g1` ...), sometimes task functions
(`t1` ...), and a `root` sub which starts everything. Bodies are made of
yields of nought to three values, written with and without parentheses,
loops, conditions, calls of other generators in list, scalar and void
context, `yield_from`, `return`, `die`, `eval` and `try`, `defer`,
`local`, pattern matches, objects, recursion to a bounded depth, and
yields in the places where a yield is refused. Tasks start other tasks,
hand them generators, await them and collect them with
`XPerl::Task->all`.

An actor is a label such as `T0.2>g3.17`: task `T0.2` and a generator made
there. A task hands a generator to each task it starts. That generator
runs in both of them in turn, so it has a label of its own, such as
`MT0.1`, and counts as an actor apart from either.

A *wait* is a place where the program needs a value which a task could
supply. The variants differ in how each wait is written:

| variant | what changes |
| --- | --- |
| `task` | the reference: runs in a task, every wait written as its plain value |
| `sync` | no task at all; only for a program with one task |
| `ready` | every wait is an `await` of a task which has already finished |
| `later` | every wait is an `await` of a task which a helper task resolves afterwards |
| `delay` | every wait has `await XPerl::Task->delay(0)` in front of it |
| `mixed` | each wait takes one of those forms, or `cede`, or waits in a helper sub |

Suspension is not supposed to show, so these must print the same trace.
Two things are accepted as differences, because the documentation says
they are:

* With more than one task, a wait lets another task run, so only the
  order of events *within each task* is compared. An `await` of a task
  which has finished gives no other task a turn, so the `ready` variant
  is still held to the exact order.
* About a quarter of the programs are *wild*, and are not compared at
  all. They cancel tasks, race them, read their state, let two tasks go
  on using one generator, wait in a `sort` block, a `defer` block or
  under `local $H{x}`, start a run inside a run, and leave tasks for the
  run to cancel. What they print depends on which task ran first. The
  crash and invariant oracles and the comparison between builds still
  apply to them. `--option wild=1` generates nothing else, and
  `--option wild=0` none.

Everything else which would legitimately differ is kept out of every
program:

* A task's argument is always a copy. Arguments stay aliases until the
  task starts, so a variable which changed first would be seen changed.
* `XPerl::Task->all` records that it failed, and not which input failed
  first.
* The root waits for every task before it returns, so that none is
  cancelled part-way.
* `yield` is only written directly in a `gen` block, and a wait is never
  written where it could not suspend.
* Reference cycles: generators are made by named factories and never
  close over themselves, so an object which is never destroyed is a leak.

The invariants it uses are the sentinels around every call, yield and
wait, the objects which must be destroyed once, `local` values which
must survive whatever ran in between, the `$_` a body set for itself,
and the caller's `$@` across a generator call which returns.

### What a program checks for itself

The variants all run the same interpreter. A fault which changes what
every one of them does, in the same way, makes no difference between
them. So wherever a program knows what it should see, it checks, and a
check which fails is a broken invariant in that variant alone. The
helpers are in `parts()` in `Suspend.pm`, with the rule each one holds
the interpreter to. The rules are the ones `pod/perlgenerator.pod` and
`pod/perliterator.pod` state:

* **What a generator hands over.** Every yield and return is preceded
  by `giving($K, ...)`, which says what is about to go. Half the direct
  calls make a record of themselves with `calling()` and leave it in
  `$CALL` while the call lasts. The body finds it there and leaves what
  it said in it, and `given()` compares that with what the call
  returned: the whole list in list context, the first value of a yield
  and the last of a return in scalar context, and nothing at all if the
  body said nothing, because it ran off its end. It also asks for the
  state, which is running after a yield and completed otherwise, and for
  the result, which is what a return gave a call for a list. The other
  half of the calls are written plainly, so that the plain form is still
  tested.
* **What a call passes in.** The record holds the arguments. `taking()`
  compares them with what a yield evaluated to, or with `@_` at the
  start of the body: all of them in list context and the first in
  scalar.
* **The context of the call.** `ck_want()` compares `wantarray` in the
  body with the context the record names. It is not written in an `eval`
  block, where `wantarray` gives the context of the block, nor in a
  `try` block, which the grammar does not tell apart from one.
* **The state.** `state_of()` asks all four questions about a generator
  or an iterator, and their answers have to describe one state.
* **Delegation.** A generator which is about to `yield_from` calls
  `loose()`: from then on a call may be given what another body
  yielded, so a call which was told nothing concludes nothing. Half the
  delegations have a record of their own, made by `delegating()`, which
  gives the other body the context of the `yield_from` to check, and
  collects what it returns for `returned()` to compare with the value of
  the `yield_from`.
* **Refused yields.** A yield in a sort block, a code block in a
  pattern, a `defer` block or a `finally` block throws. It is written
  with a value `ghostN`, caught inside the block or outside it, and the
  program ends by looking for that value among everything it recorded.
* **Pattern matches.** A body matches in a block of its own and checks
  `$1` there after whatever the block went on to do. A generator or a
  task which has matched nothing checks that `$1` is undefined. The
  block is a `held` node, so the reducer does not move a check out of
  the scope its match belongs to.
* **Tasks.** A task returns a value which carries its label, and
  `from()` checks that waiting for a task, or for the first of several,
  gave the value of one which was asked. The result of
  `XPerl::Task->all` is compared with waiting for each of its inputs in
  turn, and its inputs are usually different tasks, the later ones
  first.

A body only acts on a record which names its own generator, by the key
the factory gives it in `$K`. That is what keeps these checks from
raising false alarms: a call which made no record, a loop, another task
and a generator handed from one task to another all leave a body with
nothing to compare, and it compares nothing.

### What is left out because it fails

`--option known=1` writes what the grammar otherwise leaves out because
it fails for a reason which is already known:

* A closure which makes another closure from its own factory loses the
  captures of a match it has in scope. Perl does that when the new
  closure is not kept, and XPerl also when it is kept in a lexical until
  the end of a block. A generator is such a closure, so without the
  option a body does not make a generator from its own factory inside a
  block which matched, nor match inside a block which made one.

To add a statement, write an `s_*` sub in `Suspend.pm` which takes the
context and returns nodes, and give it a weight in the table in
`statement()`. Write a wait as `%%W(N){LITERAL}%%`, or `%%F(N){TEXT}%%`
for one which fails. If what the statement prints depends on which task
runs first, allow it only when `$m->{wild}` is set. A statement which
yields or returns has to say so first with `giving()`, as the ones here
do, or a call which made a record will be given something its generator
never said.

## iter

`iter()`: its consumers and its sources. It builds on `suspend`: the
generators, tasks and waits of its programs come from that plugin's
grammar, called with a table of extra statements, and everything said
above applies. `--option light=1` keeps the generators and tasks to what
the sources and consumers need.

It adds sources of every kind `iter()` accepts (generators, hand-written
iterators which return nought to three values a call, plain subs with and
without a stop value, objects with `CALL`, objects with `ITER`, and
channels fed by another task). An item is undefined more often than a
value elsewhere is, because an undefined item is what the end of a
sequence is most easily mistaken for.

It adds consumers: `for` with one and several
variables, `map`, `grep`, list assignments, `iter()` among other items
and as arguments, `reverse`, `sort`, slices, the `step`, `items` and
`result` methods, `next`, `last` and `redo`, loops inside loops, and
several consumers of one source.

It adds these variants to the ones above:

| variant | what changes |
| --- | --- |
| `alt1`, `alt2` | each loop over `iter()` is written in another equivalent form |
| `mixed-alt3` | that, and each wait written as in `mixed` |

A loop is only replaced by a form which pulls the same items at the same
moments. The table is `%LAZY_FORMS` in `Iter.pm`, and these are the
reasons behind it:

* `for`, `for` with `$_`, `map` and `grep` are interchangeable for every
  source. `map` and `grep` are left out when the body has `next`, `last`
  or `redo`.
* `while (my ($v) = iter($s))` matches them for an iterator or generator,
  which keeps the items a list assignment did not take, and for a source
  with a stop value, which gives one item to a call. It does not match for
  a plain callable, which loses the rest of each batch, nor for an object
  with `ITER`, which would start again each time.
* `while ($s->step) { for ($s->items) ... }` matches for an iterator or
  generator if no other consumer can see the items of a batch which the
  loop had not reached, and the body has no `last`. It does not match
  for an iterator which had already failed: a loop over one is given
  nothing, and stepping one throws. So the source must be the loop's
  own, or one which cannot throw.
* Calling a plain source or a `CALL` method by hand matches if the body
  does not draw on the same source. Receiving from a channel by hand
  always matches, because a channel hands over one item at a time.
* `for my ($a, $b) (iter($s))` is matched by `while (my ($a, $b) =
  iter($s))` only for an iterator or generator with no stop value. With
  one, an assignment which meets the stop value in the middle of a row
  ends, and the next assignment carries on past it.

Two more differences are accepted. A loop which collects its items first
(`my @all = iter(...)`, or `iter()` as arguments) calls its source earlier
than a `for` loop does. When a variant swaps one for the other, only the
order of events within each body and each source is compared. The grammar
only makes that swap for a source which cannot throw and has no other
consumer, and a body which only records the item, because otherwise the
two really do differ: an exception arrives before any item has been
seen, and a `last` leaves different items behind.

The other is when a loop lets go of its source. The forms pull the same
items at the same moments, and no document promises more of them than
that. A loop which is left before its end, by an exception, by a
`return`, or because the generator it is in was dropped while suspended
there, holds its source for a time which depends on its form. A `for`
loop and `while (my ($v) = iter($s))` keep it until after the `defer`
blocks of the enclosing body have run, and sometimes until after the
call which that body was in has returned. `map` and `grep` can keep it
past an `eval` which caught the exception. Stepping the source by hand
keeps nothing, so the source goes when its variable does. A `defer` or
`finally` block in the source therefore runs before the consumer's own
in one form and after them in another.

So when a variant writes such a loop in another form than the reference
does, the `defer` and `finally` events of its source, and of generators
made inside that source, are taken out of both traces and compared on
their own: the same events must be there, the same number of times, and
where they came is not compared. The rest is compared as before, which
includes the items, the moments at which the source is called, and the
cleanup of everything else. A variant which keeps the reference's forms
is still held to the exact order, so the order of cleanup within one
form is still tested.

That is done only where it is needed. Only a generator records anything
as it is let go, so the source must be one, or an object whose `ITER`
makes one. And the loop must be one which can be left early: a loop in a
task or in the root sub, whose body only records its items, ends when its
source ends or dies, and is compared exactly in every form. The
generator a task was handed has a label which is made up as the program
runs, so when a loop over one is affected, the cleanup of every handed
generator is compared this way. The rule is in `floating_sources()` in
`Iter.pm`.

### What a program checks for itself

The loop forms agree with each other when all of them are wrong in the
same way, so this plugin has expectations too:

* **A loop which has its source to itself knows its items.** For a
  source which is not a generator they are written out beside it, with
  `expecting()`. For a generator, `watching()` has `giving()` put each
  yielded value in a queue. `item()` takes every item the loop is given
  from the front of that queue, in every form of the loop. If the loop
  cannot leave early, and its source neither throws nor stops at a
  value, `ended()` checks afterwards that nothing was left, that a
  source which keeps a state has completed, and that an iterator written
  by hand has what its last call returned as its result. A loop with
  `redo` is left alone, because it sees an item twice.
* **A list made from `iter()` is the list made from the items.** A third
  of the statements which use `iter()` outside a loop get a source of
  their own whose items are written out. The statement is then written
  a second time over those items as a plain array, which takes no part
  in iteration, and `ck_same` compares the two outcomes.
* **A state reads back as it was set.** A hand-written iterator checks
  that it is completed straight after saying so, and half of them that
  they are running when they have just been made.
* **Steps and direct calls of a generator** are checked against what
  its body said, as the calls of the `suspend` grammar are, half the
  time. A step compares only when the body said something, because a
  step can hand over items a loop left behind without running the body.
* Half the lists which `iter()` is part of have sentinels at each end.

A generator which a loop pulls from sees list context, which
`ck_want()` checks for a generator with a queue.

And it avoids, in addition:

* The task at the far end of a channel records nothing. How far it gets
  before its consumer stops depends on the order the tasks run in.
* A source never leaves with `next`, `last` or `redo` for a loop outside
  itself.
* `iter()` called through a reference, which cannot wait for its source,
  is only in wild programs.

A new loop form goes in `consumer()` and in `%LAZY_FORMS`, with the
reason it is equivalent written here.
