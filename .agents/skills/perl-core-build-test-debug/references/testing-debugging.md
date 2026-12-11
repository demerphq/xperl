# Build, Test, and Debug Reference

## Build Basics

Start with `README`, `INSTALL`, `Configure`, and `Makefile.SH`.

Common Unix flow:

```sh
./Configure -des -Dusedevel
make
make test
```

After building the tree, run project Perl scripts with the built interpreter and explicit core library path:

```sh
./perl -Ilib some_script.pl
```

Do not use bare `./perl some_script.pl` for project scripts that need core modules; without `-Ilib`, `@INC` may point at install paths that do not exist yet.

Do not assume this is correct for every platform; check `README.*`, `hints/`, and `Cross/` for platform-specific work.

Build output belongs to the revision that produced it. When an update moves
or renames an extension or library directory, the new build never visits the
old directory, so its output stays behind as untracked files. `make distclean`
misses it too once the tree has moved on. Run `make distclean` before
switching revisions, or `git clean -dfx` afterwards and then configure and
build again. The workspace ccache keeps the rebuild cheap. `git clean -dfx`
deletes every untracked file, so check `git status --ignored` first and stage
new source files before cleaning.

For the shared `perldev` workspace, keep disposable build and profiling data
under `./tmp/`, and use the workspace ccache at
`/home/demerphq/git_tree/perldev/.ccache` (or an equivalent absolute path when
working from another checkout).

When working under tmux, run slow `make`, regeneration, and broad-test
commands in a separate window so interactive diagnosis and status checks remain
available without interrupting the long-running job.

Use the canonical make targets in documentation and skills rather than local
shell aliases: `make test_harness` for the broad test suite and
`make test_porting` for the porting checks.  For a faster parallel harness run,
use the documented form `TEST_JOBS=N make -jN test_harness`; for porting checks,
use `TEST_JOBS=N make -jN test_porting`.

## Installing a Checkout with perlbrew

Use perlbrew to keep installed builds of a branch, for example one per
Configure variant, so tools and module installs can be tested against an
installed interpreter. `perlbrew help install` documents the options. The
useful ones here are `--as NAME`, `-j N`, `-n` to skip the test suite, and
`-D`, `-U` and `-A`, which pass through to Configure.

perlbrew builds a git checkout in place, and it only recognizes a checkout
whose `.git` is a directory. A `git worktree` has a `.git` file, so perlbrew
rejects it as an unknown installation target. Give each variant its own
shared clone at the wanted commit instead:

```sh
git clone -q --shared /path/to/perl /path/to/tmp/src-NAME
git -C /path/to/tmp/src-NAME checkout -q --detach COMMIT
CCACHE_DIR=/path/to/perldev/.ccache \
perlbrew install -j 8 -n -Dcc='ccache gcc' -Dusedevel -DDEBUGGING \
    --as NAME /path/to/tmp/src-NAME
```

perlbrew writes its build output to `~/perl5/perlbrew/build.log` and refuses
to install over an existing name. To rebuild an installed variant with the
same options, read them from the old install first. `$Config{config_args}`
holds the Configure arguments and `$Config{git_describe}` the revision:

```sh
~/perl5/perlbrew/perls/NAME/bin/perl -MConfig \
    -e 'print "$Config{config_args}\n$Config{git_describe}\n"'
```

Then remove or move the old install and build it again. Drop the
`-Dprefix` and `-Aeval:scriptdir` arguments, which perlbrew supplies.

## Running the Built Perl

Use `pod/perlrun.pod` for command-line switches and environment variables. In the core tree, pick the invocation that matches the target:

```sh
./perl -Ilib -e '...'
./perl -Ilib -MModule -e '...'
./perl -Ilib -c path/to/script.pl
./perl -Ilib path/to/script.pl
cd t && ./perl -I../lib op/foo.t
cd t && ./perl -I../lib harness op/foo.t
```

- Use `./perl -Ilib` from the repository root for built-perl scripts, one-liners, syntax checks, and porting tools.
- Use `cd t && ./perl -I../lib ...` when a core test expects the `t/` working directory.
- Use `miniperl` only for build/bootstrap paths or when a make target/script explicitly requires it; it has fewer extensions available.
- Prefer `make test_harness TEST_FILES='...'` when test setup matters more than direct invocation.
- Check environment-sensitive failures with the relevant `perlrun` variables and switches, such as `PERL5OPT`, `PERL5LIB`, `PERL_UNICODE`, locale variables, `PERL_HASH_SEED`, `PERL_HASH_SEED_DEBUG`, `PERL_PERTURB_KEYS`, and taint/debug switches.

## Targeted Tests

Useful patterns from the repo root:

```sh
make test_harness TEST_FILES='op/foo.t'
make test_harness TEST_FILES='re/*.t'
TEST_JOBS=4 make -j4 test_harness
make test-reonly
```

From `t/`:

```sh
./perl -I../lib harness op/foo.t
./perl -I../lib op/foo.t
```

Read `pod/perlhack.pod` for `TEST_ARGS`, `TEST_FILES`, `TEST_JOBS`, `PERL_TEST_HARNESS_ASAP`, and special targets.

Distinguish make parallelism from harness parallelism:

- `make -jN`: make-level parallelism, mainly compilation and target scheduling.
- `TEST_JOBS=N make test_harness`: Perl test harness parallelism through `TAP::Harness`.
- `TEST_JOBS=19 PERL_TEST_HARNESS_ASAP=1 make -j19 test_harness`: documented combined form from `pod/perlhack.pod`.
- `make test-reonly`: focused regex-engine target for `t/re/*.t` and `ext/re/t/*.t` after the required build prep.

Use parallel workers for broad preliminary validation when you want throughput more than deterministic ordering. Prefer the combined form `TEST_JOBS=N make -jN ...` when both make prerequisites and harness jobs can benefit.

When reproducing or debugging a failure, prefer a single worker so output order and timing are easier to reason about. Run the failing test directly, or use a serial form such as `TEST_JOBS=1 make test_harness TEST_FILES='op/foo.t'`.

Use `make test_harness TEST_ARGS='...'` when you need harness options, and `make test_harness TEST_FILES='...'` when you need a file subset.

To wait for a run started in the background, prefer waiting on its
process ID or its exit status. A loop that polls `pgrep -f PATTERN`
matches its own command line, which contains the pattern, and never ends.
If you must match by name, write the pattern so that it cannot match
itself, as in `pgrep -f '[a]sync_lexical.t'`.

### Tests for a bug fix

Reviewers want to see a new test fail before the fix. Put the new tests in
a commit before the fix and mark the ones that fail there as TODO, using
`local $::TODO = '...'` from `t/test.pl` in a `.t` file, or the `T` flag in
`t/re/re_tests`. Then each fix commit removes the TODO from the tests it
fixes. Tests that already pass go in as plain tests. Every commit must pass
on its own.

- Build the TODO commit and run each affected test file to confirm that
  the TODO tests fail and nothing else does. Do the same at each fix.
- Changing what an existing test expects because the fix changes behaviour
  belongs in the fix commit, not in the TODO commit.
- Sometimes an early commit in a series breaks a test that a later commit
  repairs. Fold the repair into the commit it repairs, or mark the test
  TODO there and say why in the message. Do not leave `fixup!` or
  `squash!` commits in a pull request. The perl5 check named "Block merge
  and autosquash commits" rejects them.

## Regeneration Targets

Prefer make targets over invoking generator scripts directly, because the targets encode ordering and prerequisites.

```sh
make regen
make regen_headers
make regen-headers
make regen_perly
make regen-perly
make manisort
```

- `make regen`: runs `regen.pl` and many, but not all, regenerators.
- `make regen_headers` / `make regen-headers`: header-focused regeneration; the underscore spelling is kept for compatibility, and both appear in `Makefile.SH`.
- `make regen_perly` / `make regen-perly`: parser regeneration for `perly` artifacts from `perly.y` via `regen_perly.pl`.
- `make manisort`: required after changing `MANIFEST`; use this make target rather than calling `Porting/manisort` directly.

After adding files to `MANIFEST`, run `make manisort` before running the
manifest and porting checks.  A manifest-order failure and a
`pod_rules.t`/MANIFEST failure often have the same cause and should be checked
together.  If a changed `Makefile.PL` causes the first `make` to regenerate
the Makefile and stop with a request to rerun, rerun the same make command;
that first pass is configuration refresh, not a final build result.

`make regen_invlist` is an exception to the usual environment-Perl rule.
Its `RUN_PERL` intentionally uses the interpreter and libraries being built,
so the inversion lists match the current tree's newest Unicode data. Do not
substitute an installed host Perl with its own Unicode library tables.

## Porting Tests

Use `t/porting/*.t` for checks around generated files, docs, metadata, exports, manifests, and policy.
`make test_porting` is a good broad validation target for changes in those areas.

Examples:

```sh
make test_porting
TEST_JOBS=8 make -j8 test_porting
./perl -Ilib t/porting/regen.t
./perl -Ilib t/porting/manifest.t
./perl -Ilib t/porting/podcheck.t
./perl -Ilib t/porting/args_assert.t
./perl -Ilib t/porting/globvar.t
```

Use the parallel `TEST_JOBS=N make -jN test_porting` form for screening runs. If a porting test fails and you need to reproduce or inspect it cleanly, rerun the individual test or drop back to one worker.

## Debugging and Profiling

Read `pod/perlhacktips.pod` before setting up deeper tooling.

Useful areas:

- gdb support and macros.
- `Devel::Peek` for inspecting scalar flags, storage, and magic.
- `PERL_DESTRUCT_LEVEL=2` for leak-sensitive checks.
- `Porting/bisect.pl` for automated `git bisect` workflows, old-commit build shims, and regression isolation across history.
- `Porting/valgrindpp.pl` for valgrind workflows.
- AddressSanitizer build notes.
- `Porting/bench.pl`, `t/perf/*.t`, and `pod/perlperf.pod` for performance work.

### Inspecting Perl scalars with `Devel::Peek`

Use `Devel::Peek::Dump()` when a question depends on an SV's internal flags,
PV bytes, reference state, or magic. For example, it shows whether a string
has the UTF-8 flag and how its bytes are stored:

```perl
use Devel::Peek;

my $byte_string = "\x{00E9}";
my $utf8_string = "\N{U+00E9}";

Dump($byte_string);
Dump($utf8_string);
```

The `FLAGS` and `PV` lines expose the distinction between an unflagged byte
string and a UTF-8 flagged string. `Devel::Peek` reports implementation
details, so use it to investigate behavior rather than treating its output as
a stable interface for ordinary tests.

## AddressSanitizer and LeakSanitizer

AddressSanitizer (ASan) includes LeakSanitizer (LSan) on the usual GCC and
Clang toolchains; there is normally no separate `lsan` package or executable.
Build an isolated tree with sanitizer instrumentation, for example:

```sh
mkdir -p /path/to/perldev/tmp
git worktree add --detach /path/to/perldev/tmp/perl-asan HEAD
cd /path/to/perldev/tmp/perl-asan
ASAN_OPTIONS=detect_leaks=0 \
CCACHE_DIR=/path/to/perldev/.ccache \
./Configure -des -Dusedevel -Dusethreads -DDEBUGGING \
  -Dcc='ccache gcc' \
  -Accflags=-fsanitize=address \
  -Aldflags=-fsanitize=address \
  -Doptimize='-g -O1'
ASAN_OPTIONS=detect_leaks=0 \
CCACHE_DIR=/path/to/perldev/.ccache \
make -j1 perl
```

Keep `detect_leaks=0` while configuring and building. Perl's bootstrap
programs and build-time compiler runs intentionally retain allocations, and
enabling LSan for those steps can abort the build before the target test runs.
Enable LSan only for the focused process being examined:

```sh
PERL_DESTRUCT_LEVEL=2 \
ASAN_OPTIONS=detect_leaks=1:abort_on_error=1 \
./perl -Ilib t/op/foo.t
```

Use `PERL_DESTRUCT_LEVEL=2` when interpreting leak reports. Perl normally
does not free everything at shutdown (`PL_perl_destruct_level` defaults to
0); level 1 performs full cleanup, while level 2 performs full cleanup with
additional checks. Reports obtained below level 2 can therefore be expected
shutdown retention rather than leaks in the code under test. A useful
workflow is to compare a minimal reproducer with plain Perl and an ordinary
subroutine, but only treat a difference that survives level 2 as actionable.

LSan is sensitive to Linux tracing. It refuses to run when the process is
being observed through `ptrace`, including `gdb`, `strace`, and some sandbox or
agent runners. Run the instrumented Perl directly from an ordinary terminal
or host shell and check before testing:

```sh
grep TracerPid /proc/$$/status
```

The value should be `TracerPid: 0`. Changing `kernel.yama.ptrace_scope`
controls who may attach with ptrace, but does not detach an already-running
tracer and is usually not needed for LSan.

Keep large sanitizer worktrees under the repository's workspace-local
`./tmp/` directory rather than system `/tmp/`. Remove only the exact
temporary worktree when finished. If `df` reports a full filesystem while
directory totals are small, check for open-but-deleted files with
`lsof -nP +L1`; a terminated process may be required to release such space.

For ccache-backed builds in this development tree, use:

```sh
CCACHE_DIR=/path/to/perldev/.ccache ccache --clear
ccache --clear                 # clear the global/default cache
```

## Failure Triage

- Re-run a failing test alone before broadening.
- When a failure first appears under parallel workers, rerun it serially before assuming the root cause.
- Check environment sensitivity: locale, threads, parallelism, current directory, and randomization.
- For generated-file failures, identify the generator and rerun regen before editing output by hand.
- For platform failures, search `README.*`, `hints/`, and existing skip/todo logic.
- When reading a long-running tmux test or build, capture the current pane and
  confirm the command and final prompt before diagnosing a failure; scrollback
  can contain an earlier failed invocation.
