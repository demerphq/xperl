# XPerl differences from mainline Perl

XPerl adds experimental language features, a different hash implementation,
and bundled tools for everyday programming. This document introduces the
main differences between `xperl/main` and mainline Perl (`blead`).
The linked manuals explain the individual APIs and their limits.

For the exact source changes, use:

```text
git diff perl5/blead...HEAD
```

## AI contributions

XPerl permits AI-assisted contributions. The mainline `AI-POLICY` document
has been removed.

## Language features

### Enabling XPerl

`use xperl` enables the current XPerl language and its supporting functions.
It turns on strictness and warnings, silences experimental warnings, and
imports builtins and standard pattern predicates into the current lexical
scope. Older syntax such as `switch` and indirect method calls stays disabled.

The pragma follows the interpreter's current feature set. Programs that need
a fixed selection can continue to import individual features and functions.
See [xperl](lib/xperl.pm).

### Generators, producers and iterators

A producer is a code reference that returns the next batch of a sequence
each time it is called. It also records when the sequence has ended.
Because the end is recorded as state rather than signalled by a return
value, `undef` and an empty list can be ordinary items.

`producer->new` turns a closure into a producer. The closure marks itself
completed when it returns its last batch:

```perl
use xperl;

my @items = (0, undef, '');
my $p = producer->new(sub {
    state $i = 0;
    __SUB__->set_state(producer::COMPLETED) if $i == $#items;
    return $items[$i++];
});
```

An iterator hands out the items of a producer one at a time. `iter()`
creates one. It splits each batch into items, and `more` says whether
another item exists without taking it, so this loop is right for any
producer:

```perl
my $it = iter($p);
my @seen;
push @seen, $it->() while $it->more;    # all three items
```

`peek` returns the next item without taking it, and `skip` discards items.

A generator is a producer written as code that pauses. A `gen` block
creates one. `yield` hands values to the caller, and the next call resumes
the body just after the `yield`. The generator completes when its body
returns. `use xperl` enables generators, as does the `generator` pragma.

```perl
use xperl;

my $letters = gen { yield $_ for "A" .. "E"; return };
my $numbers = gen { yield $_ for 1 .. 5; return };

for (iter($letters)) {
    print $_, scalar($numbers->()), " ";
}
say "done" if $letters->exhausted;

# A1 B2 C3 D4 E5 done
```

Generators are cooperative. They run only when called, and they create no
threads or scheduler. A call can send a value back into the suspended
`yield`, and `running`, `completed`, `failed` and `exhausted` report where
the generator is. Producer classes can also support `restart`, and
`restartable` says whether one does.

#### Consuming sequences with `iter`

Calling a producer gives its next batch, so `for ($gen->())` loops over
one yield. Write `iter(...)` instead. `iter()` stands for the items of its
source, and replacing it with those items never changes the result. Like
`@$aref`, it is a list written as an expression, but its items are
computed as they are needed:

```perl
use xperl;

my $naturals = gen { my $n = 0; yield ++$n while 1; return };

for my $n (iter($naturals)) {         # endless, but pulled lazily
    last if $n > 5;
    print "$n ";                      # 1 2 3 4 5
}

my $squares = gen { yield $_ * $_ for 1..10; return };
my @even = grep { $_ % 2 == 0 } iter($squares);   # 4 16 36 64 100

my $words = gen { yield $_ for qw(apple banana cherry); return };
my ($first, $second) = iter($words);              # pulls two items
```

A `for` loop pulls each item when it reaches it, wherever `iter()` stands
in its list, as in `for ($header, iter($rows), $footer)`. The rows of a
multi-variable loop such as `for my ($key, $value) (iter($pairs))` may span
`iter()` items and plain values. `map` and `grep` pull lazily when an
`iter()` is their only input, though they still collect their results as
usual. A list assignment to a fixed number of scalars pulls only as many
items as it has slots. Any other list context drains the source. In scalar
context `iter()` returns the iterator, and a stored iterator is an
ordinary value: to loop over it, write `iter($it)` again. Pulling an item
consumes it: after `last`, the item that triggered it is gone from the
source.

`iter($callable, $stop)` does the same for a plain closure or callable
object that has no completion state. It calls the code once per item and
stops at the first result that matches `$stop` under `equ`, which is string
equality with `undef` matching only `undef`. The matching value is consumed
but not passed on. An undef sentinel reads a filehandle lazily:

```perl
for my $line (iter(sub { scalar readline $fh }, undef)) { ... }

my @queue = (3, 1, 4, 0, 5);
my @tens = map { $_ * 10 } iter(sub { shift @queue }, 0);   # 30 10 40
```

#### What a generator keeps while suspended

Each generator keeps its own lexical variables, `$_`, `@_` and error
variables across suspension. Supported localizations of package variables
are put aside when it yields and reinstated when it resumes. These include
ordinary scalars, whole arrays and hashes, and individual signal handlers.
While the generator is suspended, the caller sees its own values. Generators
also keep selected interpreter settings, such as the input record separator.

A generator or task starts with undefined regex captures. Captures it makes
later survive suspension independently of other executions, and the caller
gets its own match variables back when control returns. Some regex states
cannot be suspended.

A generator cannot yield while other localizations are in scope, such as
those of array or hash elements, whole globs or tied variables. They can be
used in scopes that end before the next `yield`. The check reports an
exception before any bindings are put aside.

See [perlgenerator](pod/perlgenerator.pod) for calling rules, cleanup and
the suspension limits, [perliterator](pod/perliterator.pod),
[producer](lib/producer.pm) and [iterator](lib/iterator.pm) for the
protocols, and [iter](lib/builtin.pm#iter).

### Async tasks

`async sub` declares a function that returns an `XPerl::Task`. `await` takes
a task's result, or rethrows its exception, pausing the current execution
until the task has finished. Ordinary Perl functions called from a task can
also await, without being declared async. The built-in `run` drives tasks,
I/O readiness and timers until the given task finishes. The `async` pragma
enables the syntax and imports `run`.

Scheduling is cooperative. Task bodies run on the interpreter thread, and
ordinary opcode dispatch makes no scheduling checks. A bare `yield;` in a
task lets other ready tasks run without setting a timer, and returns at once
when nothing else is ready. In a generator body, `yield` sends values to the
caller instead. An ordinary function called from a generator can give the
scheduler a turn through the task's generator adapter.

The async forms follow their synchronous counterparts:

- `my async sub` and `state async sub` declare lexical async functions with
  the usual closure and state behavior.
- `async method` and `async multi method` work with role composition,
  inheritance and private lexical methods. A pending call keeps its object
  alive. Destructors and other automatic hooks stay synchronous.
- `async multi sub` combines pattern dispatch with tasks. Every clause of
  the group must be async. Dispatch happens when the task starts, guards and
  bodies can await, and a failed match reports the original call site.
- A reference taken to a named async function or method before its
  definition, or through a forward declaration, calls the async version.

`XPerl::Task->deferred` gives a library a task together with a separate
resolver for settling it. A task settles only once, and dropping an
unfinished resolver fails the task, so its observers are not left waiting.

`owned_by` ties a task or a task group to an object without keeping the
object alive. When the last other reference to the object goes, the task, or
the group with all its members, is cancelled. This happens even while the
driver stays busy with other work.

A task cannot suspend inside an active native C callback. A generator that
awaits needs an explicit adapter in this prototype. See
[XPerl::Task](lib/XPerl/Task.pm) for scheduling, cleanup and the current
limits.

### Async I/O

`XPerl::Async::IO` performs I/O as tasks on ordinary Perl filehandles.
`read`, `write`, `write_all`, `readline`, `slurp`, `getc`, `eof`, `print`,
`say`, `printf`, `flush`, `finish` and `close` work on sockets, pipes and
regular files, and `accept` and `connect` set up stream connections. An
operation that would block waits while other tasks run. Ordinary blocking
I/O is unchanged.

The operations go through the handle's PerlIO layers rather than around
them. Reads use buffered input before waiting, and writes drain through the
buffers. Text handles accept and return character strings, so `:crlf` and
`:encoding(...)` convert exactly as they do for blocking I/O. Encoding
layers support all of Encode's native codecs: UTF-8, table-driven codecs
such as ISO-8859-1, cp1252, Shift_JIS and EUC-JP, and UTF-16 and UTF-32. A
character split between two reads is kept for the next one. `:via` and
`:stdio` layers are refused because they would block every task, and so are
codecs written in Perl, which could run arbitrary code in the middle of an
operation.

Underneath is an experimental nonblocking interface in core PerlIO. The
`PerlIO_nbio_*` functions read, write, flush, finish and reposition a stream
through its whole layer stack without blocking, and report which descriptor
and direction to wait for. A layer takes part by registering a query for its
function table with `PerlIO_define_nbio_layer`, and a bottom layer can
supply its own transport. The core `:unix`, `:perlio` and `:crlf` layers,
`PerlIO::encoding` and the async file layers take part. See
[perliol](pod/perliol.pod).

A regular file always reports ready, so readiness cannot tell when a disk
read would block. `XPerl::Async::IO->open` and `sysopen` therefore put a
native worker thread beneath the file's PerlIO layers. The result is a real
filehandle with the usual layers, `seek` and `tell`. `adopt` takes over a
file already open on an ordinary handle, such as standard input redirected
from a file. It starts where that handle had read to, and the original
handle keeps its own position. Duplicating an async file with `open`'s `<&`
or `>&` modes gives an ordinary synchronous handle at the same position.

More specialized modules build on these operations:

- `XPerl::Async::IO::BufferedReader` assembles fixed-length, delimited and
  length-prefixed messages across reads, and
  `XPerl::Async::IO::QueuedWriter` serializes output with backpressure.
- `XPerl::Async::IO::UDP` sends and receives datagrams.
- `XPerl::Async::IO::TLS` adds TLS handshakes, encrypted I/O and graceful
  shutdown on connected sockets. Clients verify the server's certificate and
  hostname.
- `XPerl::Async::IO::DNS` resolves hostnames through the system resolver
  without blocking tasks.
- `XPerl::Async::IO::Disk` reads and writes whole files and byte ranges on a
  native worker, and provides `stat`, `sync` and directory listing.
- `XPerl::Async::IO::Process` runs a child process, feeding its input and
  capturing its output and exit status.

See [perlasync](pod/perlasync.pod) for an overview and
[XPerl::Async::IO](lib/XPerl/Async/IO.pm) for the details and limits.

The source distribution bundles libuv. Supported Linux builds use it to wait
for sockets, pipes and worker notifications, while the reads and writes
themselves run in the task on the interpreter thread. Other platforms
currently use a polling fallback. Subprocess capture requires the Linux
backend.

### Classes and roles

Roles let classes share fields, methods, field initializers, and `ADJUST`
blocks. A role can also require methods from its consumers. Classes and
other roles consume them with the experimental `:does` attribute.

```perl
use feature 'class';

role Named {
    method name() { "a named object" }
}

class Person :does(Named) {
    field $name :param;
    method name() { $name }
}
```

A role included through several paths is composed once. Conflicting fields
or methods are reported during composition. Programs can test declared role
membership, including roles inherited from a superclass; `DOES` recognizes
these roles too.

Native classes can define custom constructors. Every class has a `CONSTRUCT`
method that allocates an object, initializes its fields, and runs `ADJUST`.
By default, `new` is an alias for it. A custom `new` can prepare arguments
first:

```perl
use v5.36;
use feature 'class';

class Point {
    field $x :param :reader;
    field $y :param :reader;

    sub new ($class, $x, $y = 0) {
        return $class->CONSTRUCT(x => $x, y => $y);
    }
}

my $point = Point->new(10, 20);
```

Each native subclass gets its own default `new`. A subclass that wants a
parent's custom constructor must forward to it explicitly.

Classes can also work with conventional blessed objects. Calling `CONSTRUCT`
on an existing object adds class fields without changing its identity,
blessing, or ordinary contents. This lets a conventional parent constructor
create the object first. Subclasses can explicitly share inherited fields;
private fields remain private.

Serialization helpers expose class fields to tools such as `Data::Dumper`.
`TEARDOWN` runs before fields are released during destruction or reblessing.
If `DESTROY` resurrects the object, its fields remain live.

See [perlclass](pod/perlclass.pod) for roles, constructors, field ownership,
serialization, and lifecycle rules.

### Structured exceptions

Errors and warnings carry information that programs can inspect: a diagnostic
identifier, arguments, source locations, and context. Default rendering keeps
familiar Perl messages. Applications can also request annotated text, JSON,
or Dumper output.

A structured exception hook runs before the existing warning and die hooks.
A two-variable `catch` can retain both the compatibility value and the
structured exception. After `eval`, `${^ERROR_OBJ}` provides the exception
object even when `$@` preserves an application's thrown reference.

Async I/O failures use the same framework. Their diagnostics keep the
operation, the numeric OS or resolver error, and how much of a write
completed, where that is known. TLS failures add the public operation as
context and keep the underlying cause with its stack trace.

See [the exception guide](pod/perlexcept.pod),
[XPerl::Exception](lib/XPerl/Exception.pm), and
[XPerl::Diagnostic](lib/XPerl/Diagnostic.pm).

### Translated diagnostics

Loadable language packs translate catalogued errors and warnings, with
English as the fallback. Programs can choose a language for a lexical scope
or at runtime. Application text passed to `die` or `warn` is not translated
automatically.

Alongside English, translations are available in Arabic, Chinese
(Simplified), Dutch, Finnish, French, German, Hebrew, Hungarian, Icelandic,
Italian, Persian, Polish, Portuguese, Russian, Serbian, Spanish, Turkish,
Ukrainian, and Welsh. Klingon is included separately as a constructed-language
test case. The translations are machine drafts awaiting native-speaker review.

Diagnostic rendering handles language-specific plural forms. The
`cardinal_plural_form` and `ordinal_plural_form` builtins make those rules
available to programs too.

See [diagpack](lib/diagpack.pm) for language selection and pack loading.

### Dispatch/on matching

The experimental `dispatch_on` feature selects code according to a value's
shape. A `dispatch` evaluates its subject once and tries ordered `on`
clauses. The first match runs. `on (_)` provides a default clause. If no
clause matches, `dispatch` throws a structured no-match exception, reported
at the dispatch statement.

Patterns can describe literals, arrays, hashes, nested structures, class
objects, regular expressions, and numeric or reference criteria. Scalar
names capture values for use within a clause, while `^` pins an existing
value. An optional `if` guard runs after the shape matches.

Class patterns accept subclasses and inspect fields without constructing
objects or calling field accessors. Matching can still run application code
through predicates, ties, overloads, or an overridden `isa` method.
This feature is independent of `given`/`when`.

See [the tutorial](pod/perldispatchontut.pod) and
[the reference](pod/perldispatchon.pod).

### Multi subroutines and methods

The experimental `multisub` feature lets a subroutine or method have several
clauses selected by argument patterns. Perl tries clauses in source order
and runs the first whose pattern and optional guard succeed:

```perl
use feature 'multisub';
no warnings 'experimental::multisub';

multi sub magnitude($value if $value < 0) { -$value }
multi sub magnitude($value)               { $value }

print magnitude(-42), "\n"; # 42
```

These declarations use the dispatch/on pattern language. Their parameters
are patterns rather than signatures: scalar captures receive copies, while
`@_` retains the original argument aliases. Clause bodies share the public
subroutine's identity and calling context. A multi method matches explicit
arguments after its normal method setup.

A call with no matching clause throws an exception at the call site. Clauses
for one name must be declared in the same lexical scope and
compilation unit. Ordinary and multi declarations cannot share a name.

See [perlmultitut](pod/perlmultitut.pod), [perlsub](pod/perlsub.pod#multisubs),
and [perlclass](pod/perlclass.pod#multi-method).

### Builtins and one-liners

The `-E` switch enables `feature ':all'` and imports `builtin ':all'`, making
XPerl's experimental keywords and builtins available in one-liners. Their
normal experimental warnings apply. The behavior of `-e` is unchanged.

New builtins include SipHash hashing, jump consistent hashing, diagnostic
catalog lookup, plural-form selection, role tests, and class serialization.
SipHash accepts byte strings and optional keys. Jump consistent hash assigns
integer or string keys to numbered buckets while minimizing reassignment
when the bucket count grows. Its mapping does not depend on Perl's hash seed.

See [builtin](lib/builtin.pm) and [perlrun](pod/perlrun.pod).

## Hash storage and iteration

### Insertion order

Ordinary, unrestricted hashes preserve insertion order. `keys`, `values`,
and `each` traverse entries in the order their keys were first inserted.
Updating a value keeps its position. Deleting a key and inserting it again
moves it to the end. Growth and compaction preserve the order of surviving
entries.
Key-restricted hashes can keep a deleted key's old position. Tied hashes
control their own iteration order.

Hash-function seeding remains enabled, but it does not control iteration
order. Bucket-order perturbation, `PERL_PERTURB_KEYS`, and
`Hash::Util::hash_traversal_mask` are removed. Inserting a new key while
`each` is in progress invalidates its iterator.

### Compact storage

Ordinary hashes keep their entries in a compact array. Small hashes avoid
the overhead of a separate lookup index. Larger hashes add one. The default
uses compact integer chains, with open addressing available as a build option.
Both implementations preserve the same Perl-facing ordering and operations.

The shared-key table, which lets hashes reuse key strings, has a separate
implementation. Shared key addresses remain stable while referenced, even
when that table grows. Thread cloning gives each interpreter its own table.

`Hash::Util` provides storage inspection, capacity reservation, and shared-key
inspection tools. The changes can reduce memory use and improve traversal,
but performance depends on the workload. Some smaller indexed hashes remain
slower than `blead` for insertion and repeated deletion/reinsertion.

See [the design and benchmark report](Porting/hash-oa-design.pod) for storage
options, capacity limits, measurements, and pointer-lifetime rules.

## Bundled distributions and tools

### Added CPAN distributions

These distributions are bundled in addition to those supplied by `blead`,
with their supporting modules, documentation, and tests.

| Distribution | Purpose |
| --- | --- |
| `Cpanel::JSON::XS` | JSON encoding and decoding |
| `DBI` | Database interface |
| `DBD::SQLite` | SQLite database driver |
| `IO::Socket::SSL` | TLS sockets |
| `Net::SSLeay` | OpenSSL/LibreSSL bindings |
| `Perl::Tidy` | Perl source formatting |
| `TOML::Tiny` | TOML parsing and writing |
| `Text::CSV_XS` | CSV parsing and writing |
| `YAML::XS` | YAML parsing and writing |

### RNG

The experimental [RNG](dist/RNG/lib/RNG.pm) distribution provides selectable
random-number generators and reusable random distributions. `${^RNG}` selects
the provider used by `rand`, `srand`, and `builtin::rand_bytes`. Localizing it
selects a different provider for that scope. Each provider owns its state.
Changing the selection does not copy or rewind it.

Bundled providers include Drand48, HMAC_DRBG, PCG, Wyrand, and Xoshiro.
These providers expose `state` and `set_state` for snapshots and restoration.
Bundled XS providers use a native path for `rand`. This bypasses subclass
`rand_bytes` overrides. Pure-Perl providers use the byte protocol instead.
See [perlrng](pod/perlrng.pod).

### Tensor-XS

The experimental `Tensor-XS` distribution provides `Tensor::XS` and the Perl
`Tensor`, `Matrix`, `Vector`, and `Scalar` classes backed by contiguous XS
storage. It supports integer and floating-point data, indexed access, bulk
operations, and native access bridges. `MNIST` supplies helpers for reading
the MNIST dataset format.

The numerical API and binary representation are experimental. See
[Changes](dist/Tensor-XS/Changes) and [the XS design](dist/Tensor-XS/XS_DESIGN.md).

### XStats, XBench, and XGraph

These distributions provide statistics, benchmarking, and graph tools:

| Distribution | Purpose |
| --- | --- |
| [XStats](dist/XStats/lib/XStats.pm) | Statistics with retained observations or bounded summaries, plus resampling and probability functions |
| [XBench](dist/XBench/lib/XBench.pm) | Calibrated benchmarks with retained samples and confidence intervals |
| [XGraph](dist/XGraph/lib/XGraph.pm) | Compact directed graphs and graph algorithms, with DOT import/export |

The statistics objects are `XStats::Full` and `XStats::Sparse`, constructed
with `Full` or `Sparse`. `XStats::Functions` provides standalone functions.

### Core support modules

The language features add the `xperl`, `generator`, and `iterator` modules,
along with standard pattern predicates in `dispatch::Predicates`.
`XPerl::Exception`, `XPerl::Diagnostic`, and related modules provide diagnostic
inspection, module-owned diagnostic catalogs, and language-pack loading.

`XPerl::Heapify` keeps Perl arrays in heap order. It is the CPAN module
Algorithm::Heapify::XS, renamed and built on the interpreter's heap functions.
See [XPerl::Heapify](ext/XPerl-Heapify/lib/XPerl/Heapify.pm).

`XPerl::Heap` is a priority queue of keyed values whose handles can remove an
entry or change its key. Equal keys come out in insertion order. See
[XPerl::Heap](ext/XPerl-Heap/lib/XPerl/Heap.pm).

Their references are linked from the language sections above. Each shipped
diagnostic language pack has its own loadable extension.

### Interactive shell and utilities

`xperl-repl` starts an interactive Perl shell. It keeps lexical variables,
the current package, and compile-time hints between inputs. It recognizes
incomplete input, so expressions can span several lines.

On Unix-like terminals, `Term::ReadLine::XPerl` provides history, completion,
key bindings, and UTF-8 editing without an external library. Other systems
use the `Term::ReadLine` stub. See [XPerl::REPL](lib/XPerl/REPL.pm).

The utility list also adds `xbench`, `perltidy`, and `perltidy-auto`.
The JSON distribution supplies `cpanel_json_xs`.

### Changes to existing modules

`Data::Dumper` preserves native class fields, shared references, and ordinary
object contents. It adds opt-in `Useutf8` and `PreserveUnicode` settings for
Unicode output and round trips. `Storable` requires explicit freeze/thaw
hooks for native class objects so hidden fields cannot be silently discarded.

The bundled `Perl::Tidy` fork understands role declarations, async functions,
generator expressions, `await`, `yield`, and `defer`. It handles multi
patterns, guards, and repeated subroutine or method clauses.

Exception-related modules and tools adapt to structured diagnostics, while
introspection and source tools account for the new language operations.

`PerlIO::encoding` supports the nonblocking PerlIO interface for Encode's
native codecs. The bundled `Encode::Unicode` no longer warns about a
UTF-16 or UTF-32 code unit split across reads when its caller asks to
stop at a partial character. The SQLite engine bundled with `DBD::SQLite`
is compiled with optimization even in a debugging build of Perl.

`utf8::repeat_decode` removes repeated UTF-8 encoding from input known to have
that problem. It modifies the input in place and can force a final UTF-8
representation. It does not guess the intended encoding of arbitrary text.
See [utf8](lib/utf8.pm).

## Compatibility and builds

The language features and runtime interfaces are experimental and may change.
Existing Perl behavior is preserved where practical, including when features
are disabled. C and XS extensions can identify XPerl with `#ifdef XPERL`.

The hash representation changes the XS ABI: extensions must be rebuilt.
Code that accesses hash internals also needs adaptation. Hash entry pointers
can become invalid when storage moves or compacts, and the shared-key table
can no longer be treated as an ordinary Perl hash. See
[perlguts](pod/perlguts.pod) and [the hash design report](Porting/hash-oa-design.pod).

Parser, opcode, diagnostic, and documentation changes include their generated
files and platform build integration. Regenerate those outputs when changing
their source definitions.
