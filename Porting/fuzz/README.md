# fuzz

A fuzz tester for the interpreter. It writes many small programs from a
grammar, runs each one in a child process and judges what it did.

The tool is a framework and a set of *plugins*. The framework knows how
to make choices from a seed, run programs under limits, recognise a crash,
compare builds, save a failure and shrink it. A plugin knows one feature
of the language: what programs to write for it, and which programs ought
to behave alike. `Fuzz/Plugin/README.md` describes the plugins which are
here. This file describes the framework and how to write a plugin. The
reference for the interface is the POD in `Fuzz.pm`:

    ./perl -Ilib -MPod::Text -e 'Pod::Text->new->parse_from_file(shift)' Porting/fuzz/Fuzz.pm

It is a developer tool. The build does not run it, and the test suite only
runs a few seeds of each plugin, in `t/porting/fuzz.t`.

## Running it

From the top of a built tree:

    ./perl -Ilib Porting/fuzz/fuzz.pl --count 2000 --jobs 4

This generates the programs for seeds 1 to 2000, giving the seeds to the
plugins in turn, runs them under the perl which is running the tool,
prints a summary and leaves the results in a directory it names. `--help`
lists the options. The ones which matter most:

* `--list-plugins` describes each plugin and the options it understands.
* `--plugin NAME` chooses a plugin, and can be repeated. Without it every
  plugin takes part.
* `--option NAME=VALUE` passes a setting to the plugins' grammars. It is
  an error if none of the plugins in use has an option of that name.
* `--seed N --count N` choose the programs. A plugin, a seed, `--size`
  and the options always give the same program.
* `--perl SPEC` names an interpreter to test, and can be repeated. A SPEC
  is a path, or a list of fields for a build which needs more:

      --perl name=asan,path=/b/asan/perl,inc=/b/asan/lib,env=ASAN_OPTIONS=detect_leaks=0,mem=none,rss=3000

  `inc` is the library directory given to that perl with `-I`, `env` sets
  a variable for its children and can be repeated, `mem` is the limit on
  address space in megabytes, and `rss` a limit on resident memory.
  AddressSanitizer reserves more address space than any useful limit
  allows, so such a build takes `mem=none` and an `rss` limit instead.
  With several interpreters, the first is the one the others are compared
  with.
* `--keep DIR` says where results go. Keep it out of the source tree.
* `--show` prints the variants of the program for `--plugin` and `--seed`
  and stops.
* `--exhaustive` replaces the seeds with every program of each plugin's
  tiny grammar, in a fixed order, up to `--count` of them for each plugin.
  The first choices a grammar makes change last, so a run which is cut
  short has only varied the end of the program.

Every child runs under `--timeout` seconds and under a memory limit, with
its output in files.

## What a program looks like

Every program records what it sees as *events*, with `T($actor, $event,
@values)`, and prints nothing until the end, when it prints the events,
then any broken invariants, then `== END`. The events are the *trace*. An
actor is the plugin's name for the part of the program an event happened
in. Exceptions are recorded by diagnostic code, or by their text when the
program threw them. `T` never throws: a call which reaches it without an
actor and an event was given a list other than the one written, and that
is a broken invariant.

A plugin writes one program out as several *variants*, which should all
print the same trace, or traces which differ only in ways the plugin says
are legitimate. The first variant is the reference.

## The oracles

**Crash.** A child fails if it dies from a signal (`crash-signal`), runs
out of time (`timeout`) or memory (`memory`), stops before `== END`
(`truncated`), exits with a failure (`exit`), or writes to standard
error. Output from AddressSanitizer or UBSan, `panic:`, `Bizarre`,
`Attempt to free unreferenced scalar`, `semi-panic`, a failed assertion,
and the interpreter's `Unbalanced` and `leaked` warnings are named in the
kind of the failure (`crash-asan`, `crash-panic` and so on). Any other
text on standard error is kind `stderr`, unless the plugin has said that
it expects such a line. Kind `grammar` means the program did not compile,
which is always a mistake in the plugin.

**Invariants.** The skeleton every program shares has checks a plugin can
use, and a broken check is a `BAD` line and a failure of kind
`invariant`:

* `chk('id', 'before', EXPR, 'after')` puts values on the stack around an
  expression and checks they are still there when it has finished.
* Every `Obj` must be destroyed exactly once by the end of the program.
* `ck_local` checks a localised variable, and `$L1`, `$L2` and `$L3` must
  be back to their first value at the end.
* `ck_topic` checks `$_`, and `ck_err` checks `$@`.
* `ck_same('what', $got, $want)` compares a value with the one the
  program knows it should have, and `recorded(qr/.../)` says whether
  anything in the trace matches a pattern.

The comparisons below only say that two runs agree. Two runs of a faulty
interpreter can agree, so a plugin should have its programs check what
they can work out for themselves. "What a program can check for itself"
in the POD says how, and `Fuzz/Plugin/README.md` what the plugins here
check.

**Variants must agree** (`differs-VARIANT`). Each variant's trace is
compared with the reference's, after the plugin has reduced both to what
it says must be the same.

**Builds must agree** (`build-NAME`). The same text must print the same
trace, line for line, under every `--perl`.

A program which records more than 4000 events stops with `== FUEL` and
counts as neither a pass nor a failure.

## Reading a failure

A failing program is saved under `failures/PLUGIN-seed-N` in the results
directory: one `.pl` file for each variant, `report.txt`, and `case.json`.
Each file is a complete program, and its first lines say how to regenerate
it. `report.txt` lists the failures:

    differs-fused: map / grep
        variants: chain fused
        builds:   xperl
        detail:   chain and fused differ at line 3 of group 'p1.s2': ...

The first line is the *signature*: the kind of failure and a line with
numbers, addresses and file names taken out. Programs which fail in the
same way share a signature, and the summary counts them together. For a
difference, run the two variants named and compare what they print. For
anything else, run the one file.

`builds` names every build which showed the signature. The variants and
the detail are those of the first one which did, and the reducer works
from that one.

The number of signatures is an upper bound on the number of faults, and
can be well above it. The signature of a difference names the event on
each side of the first line which differs. When a fault makes an event
come late, or not at all, the other side has whatever came next, and that
changes from one program to the next. The same fault can also be a
difference between variants in one program and between builds in
another, and each plugin's failures are counted apart. A single fault of
one build has been fifteen signatures in one campaign.

Nothing coarser is worked out from the events. The first event which
differs says where two traces part and not why, so two unrelated faults
which both first show at a `yield` would be counted as one. What the
summary adds, when there are several builds, is a line which counts the
signatures by the build they point at:

    signatures by build: 15 rcstack, 1 asan

A difference between builds points at the build which disagreed with
the first one. Any other failure points at the builds which showed it,
joined with `+`, or at `every build`. Signatures which point at one build
are the first to look at for a common cause, and the line claims no more
than that. If the first build is the one at fault, every other build is
pointed at alike.

To shrink a saved case:

    ./perl -Ilib Porting/fuzz/fuzz.pl --reduce DIR/failures/PLUGIN-seed-N

Give the same `--perl` options as the campaign if the failure involves
another build, and `--signature TEXT` to choose among several failures.
The reducer removes statements from the model and unwraps blocks for as
long as the same variants still fail in the same way, then writes the
result to a `reduced` directory beside the case. A difference only has to
remain a difference between the same two variants or builds; any other
failure has to keep its signature.

Before reporting a difference as a bug, check it against the
documentation of the feature. If the documentation allows it, the plugin
is wrong: its `normalise` should accept the difference, or its grammar
should not write the construct in programs which are compared.

## Writing a plugin

`Fuzz/Plugin/Pipeline.pm` is a complete plugin in under two hundred lines,
and this section follows it. It tests closures in `sort`, `map` and `grep`
pipelines. A plugin for something else has the same seven parts.

**1. A name and a file.** Plugin `pipeline` is the class
`Fuzz::Plugin::Pipeline` in `Fuzz/Plugin/Pipeline.pm`. That is all the
registration there is: `--plugin pipeline` and `--list-plugins` find it by
the name of the file.

    sub name ($class) { return 'pipeline' }
    sub summary ($class) { return 'closures in sort, map and grep pipelines, against explicit loops' }

**2. A model.** `generate` is given a source of choices and a size, and
returns the program as data. The pipeline plugin returns a list of
pipelines, each with its data and a list of stages:

    { pipes => [ { k => 'pipe', id => 1, data => '4, 3, 7',
                   stages => [ { k => 'grep', n => 1, code => 'return $x % 2;' }, ... ] } ] }

Every choice comes from `$rand`: `$rand->int(10)`, `$rand->range(1, 4)`,
`$rand->chance(8)`, `$rand->weighted([4, ...], [2, ...])`. The data comes
from `$rand->split`, a sequence of its own, so that a seed keeps its lists
when the grammar of the stages is changed. The model is plain data, with
no code references.

The hashes with a `k` key are what make the model reducible. The reducer
treats any array of such hashes as a list of statements, so it can drop a
whole pipeline or a single stage and render what is left. A plugin whose
programs are statements and blocks can use `raw` and `blk` from
`Fuzz::Build` for its nodes, and `block` and the scope helpers to
generate them. A block whose statements check something its scope
decides is made with `held`, which the reducer shortens and never
unwraps.

**3. Variants.** `variants` names the texts to run. The pipeline plugin
has three:

* `chain`, the reference: `map { ... } grep { ... } sort { ... } @data`
* `loops`: a `for` loop for each stage, over the output of the one before
* `fused`: one loop which takes each element through every stage

**4. Text.** `render` turns the model into source for one variant. Each
stage is a closure which records the element it is given:

    my $s1 = sub ($x) { T('p1.s1', 'grep', $x); return $x % 2; };

and the variants differ only in how the closures are called. The text
uses the skeleton's `T`, `XO` and `chk` freely; the framework adds their
definitions, the end marker and the final checks.

**5. Legitimate differences.** `normalise` is where the plugin says what
"the same" means. `loops` does the same work in the same order as `chain`,
so its trace must match line for line:

    return { all => $trace };

`fused` runs the stages in turns, so the events of two stages interleave
differently. Each stage still sees the same elements in the same order,
so for that variant the plugin returns the events of each actor
separately:

    return Fuzz::by_actor($trace) if $variant->{name} eq 'fused';

Deciding this is most of the work of a plugin, and the decisions belong
in the code and its comments. The pipeline plugin had three to make. A
comparison closure records nothing, because how often `sort` calls it is
not defined. A pipeline with a `sort` or `reverse` cannot be fused at all.
And one with a stage which can die is not fused either, because the
chain runs an earlier stage over the whole list before a later stage
dies, and the fused loop does not.

**6. Expected errors.** Anything on standard error is a failure unless
the plugin expects it. Some of the pipeline plugin's data is `undef`, on
purpose, and arithmetic on it warns:

    sub expected_errors ($class, $model) { return (qr/^Use of uninitialized value/) }

**7. A tiny grammar.** `generate_tiny` is optional. For `--exhaustive`
the framework calls it once for every path through its choices, so it
must be small: here, one pipeline of one or two stages, each one of three
kinds, over a fixed list. That is twelve programs.

Then run it, and look at every failure before trusting it:

    ./perl -Ilib Porting/fuzz/fuzz.pl --plugin pipeline --seed 1 --show
    ./perl -Ilib Porting/fuzz/fuzz.pl --plugin pipeline --count 2000 --jobs 4

What a plugin must guarantee is short, and is spelled out in the POD: the
same seed gives the same model; the programs terminate; they record with
`T` and print nothing; and their standard error is empty apart from what
`expected_errors` allows.

A plugin can build on another by loading its module and calling it. The
framework takes no part in that. `Fuzz/Plugin/README.md` describes the
pair of plugins here which work that way.

## Files

* `fuzz.pl`: the command, campaigns, saving and reducing cases
* `Fuzz.pm`: finding plugins, assembling programs, and the POD which
  defines the plugin interface
* `Fuzz/Rand.pm`: seeded choices, and the enumerator behind `--exhaustive`
* `Fuzz/Build.pm`: statement nodes, scopes and rendering, for grammars
* `Fuzz/Skeleton.pm`: the trace, the invariant checks and the end marker
* `Fuzz/Oracle.pm`: runs children under limits, judges runs and compares
  traces
* `Fuzz/Reduce.pm`: shrinks a failing model
* `Fuzz/Plugin/`: the plugins, and a README about them
