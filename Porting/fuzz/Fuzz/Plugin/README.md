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
yields of nought to three values, loops, conditions, calls of other
generators in list, scalar and void context, `yield_from`, `return`,
`die`, `eval` and `try`, `defer`, `local`, objects, and recursion to a
bounded depth. Tasks start other tasks, hand them generators, await them
and collect them with `XPerl::Task->all`.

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

To add a statement, write an `s_*` sub in `Suspend.pm` which takes the
context and returns nodes, and give it a weight in the table in
`statement()`. Write a wait as `%%W(N){LITERAL}%%`, or `%%F(N){TEXT}%%`
for one which fails. If what the statement prints depends on which task
runs first, allow it only when `$m->{wild}` is set.

## iter

`iter()`: its consumers and its sources. It builds on `suspend`: the
generators, tasks and waits of its programs come from that plugin's
grammar, called with a table of extra statements, and everything said
above applies. `--option light=1` keeps the generators and tasks to what
the sources and consumers need.

It adds sources of every kind `iter()` accepts (generators, hand-written
iterators which return nought to three values a call, plain subs with and
without a stop value, objects with `CALL`, objects with `ITER`, and
channels fed by another task) and consumers: `for` with one and several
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
  loop had not reached, and the body has no `last`.
* Calling a plain source or a `CALL` method by hand matches if the body
  does not draw on the same source. Receiving from a channel by hand
  always matches, because a channel hands over one item at a time.
* `for my ($a, $b) (iter($s))` is matched by `while (my ($a, $b) =
  iter($s))` only for an iterator or generator with no stop value. With
  one, an assignment which meets the stop value in the middle of a row
  ends, and the next assignment carries on past it.

One more difference is accepted. A loop which collects its items first
(`my @all = iter(...)`, or `iter()` as arguments) calls its source earlier
than a `for` loop does. When a variant swaps one for the other, only the
order of events within each body and each source is compared. The grammar
only makes that swap for a source which cannot throw and has no other
consumer, and a body which only records the item, because otherwise the
two really do differ: an exception arrives before any item has been
seen, and a `last` leaves different items behind.

And it avoids, in addition:

* The task at the far end of a channel records nothing. How far it gets
  before its consumer stops depends on the order the tasks run in.
* A source never leaves with `next`, `last` or `redo` for a loop outside
  itself.
* `iter()` called through a reference, which cannot wait for its source,
  is only in wild programs.

A new loop form goes in `consumer()` and in `%LAZY_FORMS`, with the
reason it is equivalent written here.
