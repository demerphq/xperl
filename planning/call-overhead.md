# Call overhead: measurements and prototypes

Work item: "Calls" in [TODO.md](TODO.md). The twelve commits landed on
`xperl/main` on 2026-12-06, from `f6c1c17eaf` to `558ceb761f`; this report
was written at their original base, `dd68fa4294`, and the measurements refer
to that base. A full threaded DEBUGGING suite passed on the landed code.

## Summary

Twelve commits, each measured on its own. Seven are generic and marked
`Blead-port: suitable`. Five are XPerl-only: fixes for costs XPerl
added, and one correction to the first of them. Over the 24 call
micro-benchmarks below, the average cost per call drops from 1927 to
1661 instructions (-13.8%), and from blead's 1902 (-12.7%). The core
`call::` benchmarks in `t/perf/benchmarks` drop from 1395 to 1266 on
average (-9.2%), with no case slower. Typical wins: a sub that unpacks
three arguments with `my (...) = @_` or a signature is about 20% cheaper
per call, a recursive `fib` 17%, a sub returning a number 13%.

Three of the four listed candidates are done: the fused `my (...) = @_`,
signature binding straight from `@_`'s array, and a cheaper leaf call.
Per Yves, `@_` elision and the method cache are not implemented in this
round; they stay written up under "Design questions" with expected
gains.

On the build XPerl installs use (`PERL_RC_STACK`), measured unthreaded
`-O3`, the 24 call cases drop from 2122 to 1814 instructions on average
(-14.5%), and the core `call::`, `func::shift` and `expr::array`
benchmarks (48 cases) from 854 to 781 (-8.6%), none slower. Two commits
exist for that build: `shift` no longer goes through the stack wrapper
(126 Ir per shift), and the lone-scalar return fast path now also works
with a refcounted stack (38 Ir per call).

The `blead` checkout was restored to its previous threaded DEBUGGING
RC_STACK configuration; see Setup.

## Setup

All numbers are cachegrind/callgrind instruction reads (Ir) on Linux
x86_64, gcc, unthreaded non-DEBUGGING `-O3` (`ccfg_nd_nt -des`), no
`PERL_RC_STACK`. They are deterministic; repeated runs agree exactly.

- XPerl: `tmp/calls` at `dd68fa4294`, perl 5.45.5.
- Blead: the standing `blead` checkout at `234eb25561` (=
  `perl5/blead`), reconfigured from its previous threaded DEBUGGING
  RC_STACK build to the same `-O3` unthreaded mode for the comparison,
  then restored to threaded DEBUGGING RC_STACK
  (`ccfg -des -Accflags=-DPERL_RC_STACK`, then `test_prep`) once blead
  numbers were no longer needed. The XPerl base merges blead at
  `80a7e7220d`, 123 commits behind that blead.
- `Porting/bench.pl --perlargs=-Ilib` over the `call::` cases of
  `t/perf/benchmarks`, plus a supplementary portable benchfile
  `tmp/calls-bench/calls.bench` covering 0/1/3 args, `my (...) = @_` vs
  `shift`, signatures with 0/1/3 params and defaults, leaf subs, methods
  (direct, inherited, accessors, class) and closures.
- Per-function breakdowns: callgrind at 100k and 300k iterations of the
  same loop, differenced and divided by 200k (helper
  `tmp/calls-bench/tools/cgdiff.pl`, drivers
  `tmp/calls-bench/prof/run.sh` and `run2.sh`). This cancels startup,
  which differs a lot between perls.
- Scratch worktrees, all detached: `tmp/calls-dbg` (threaded DEBUGGING,
  `ccfg -des`, used for the debug test runs and the full suite) and
  `tmp/calls-o3` (second unthreaded `-O3` tree, then the `PERL_RC_STACK`
  `-O3` builds for the RC measurements; it is now configured threaded
  DEBUGGING `PERL_RC_STACK` for the RC test run).

## Baseline: XPerl vs blead, and the whole series

Ir per call, bench.pl (includes the ~110 Ir loop overhead):

| case | blead | XPerl base | tip |
| --- | ---: | ---: | ---: |
| f() empty | 349 | 349 | 349 |
| f(1) empty | 399 | 399 | 398 |
| f(1,2,3) empty | 457 | 457 | 456 |
| my ($a) = @_ | 870 | 873 | 734 |
| my ($a,$b,$c) = @_ | 1269 | 1271 | 1044 |
| my $a = shift | 745 | 761 | 731 |
| 3x shift | 1385 | 1421 | 1333 |
| my ($a,$b)=@_; $a+$b | 1485 | 1500 | 1217 |
| sig () | 441 | 468 | 435 |
| sig ($a) | 761 | 803 | 722 |
| sig ($a,$b,$c) | 1245 | 1299 | 1010 |
| sig ($a,$b) { $a+$b } | 1409 | 1470 | 1194 |
| sig with defaults, 1 arg | 1492 | 1362 | 1146 |
| sig with defaults, 3 args | 1353 | 1407 | 1118 |
| leaf `sub { 1 }` | 677 | 690 | 599 |
| leaf `$_[0] + $_[1]` | 899 | 912 | 820 |
| fib(5) | 22088 | 22202 | 18332 |
| $o->m() | 604 | 597 | 597 |
| inherited $o->m() | 614 | 616 | 616 |
| accessor `$_[0]{x}` | 1280 | 1358 | 1264 |
| accessor `my $s = shift` | 1620 | 1714 | 1591 |
| Class->m() | 748 | 720 | 719 |
| call closure | 683 | 696 | 605 |
| make closure | 2777 | 2902 | 2830 |
| **average** | 1902 | 1927 | 1661 |

Core `call::` benchmarks from `t/perf/benchmarks` (base -> tip): args3
1271 -> 1044, signature_args3 1299 -> 1010, args2_ret1 1500 -> 1217,
args3_ret3 2413 -> 2043, recursive 2835 -> 2363, scalar 742 -> 687,
signature_empty 468 -> 435, generator::yield 3676 -> 3607, goto::empty
1386 -> 1367, goto::args3 2235 -> 2230; the empty-sub and method cases
are unchanged. Average 1394.9 -> 1266.3.

The call frame itself (`pp_entersub` 178 Ir, `pp_leavesub` 84 Ir for an
empty sub) is instruction-for-instruction the same as blead. Async,
generator and task support add no cost to an ordinary call; XPerl was
within a few percent of blead everywhere before this work.

### XPerl-specific costs found at the base

1. **Inlined diagnostic helpers** (fixed, commit 1). The generated
   structured-diagnostic helpers were `static inline`; GCC inlined the
   whole construction into hot functions at each throw site, which
   changed register allocation even though the path never runs
   (`save_clearsv` 34 Ir vs blead's 26, paid per `my` variable).
2. **`S_check_argc` outlined** (fixed, commit 6): 31 Ir per signature
   call; blead inlines the same check.
3. **`class_take_storage` called for every freed array, hash and sub**
   (fixed, commit 8), and the suspended-frame lookup on every freed sub
   (fixed, commit 9).
4. `pp_leavesub` is 6 Ir heavier from the `CX_LEAVE_SCOPE` change that
   re-reads `cx` after destructors. A correctness fix; stays.
5. **`pp_iter`**: 111-112 Ir vs 92 per `for my $i (1..N)` iteration,
   from generator-driven and async-loop support (`iter_source`,
   `iter_async_values` checked per iteration). Not a call cost; it
   belongs to the Loops item. A contained fix is possible: move both
   checks behind one unlikely test of a loop-context flag.
6. Hash fetch (`S_hv_common_general` etc.) costs ~50 Ir more than blead
   per accessor. Belongs to the hash work.
7. `pp_anoncode` +15 Ir per closure creation (role, generator and async
   checks). Small; left alone.
8. The `_IF_ENABLED` warning helpers build their parameter array before
   testing whether the warning is enabled. Not on a call path measured
   here, but worth a look in the diagnostics work.

The method lookup itself (`pp_method_named` + `S_opmethod_stash` + stash
fetch, about 210 Ir) is no slower than blead's (about 222): blead
partially inlines `S_opmethod_stash`, XPerl calls it, and XPerl's stash
fetch is cheaper.

## PERL_RC_STACK builds

XPerl installs are built with `PERL_RC_STACK`, so the series was
re-measured on an unthreaded `-O3` build with
`-Accflags=-DPERL_RC_STACK` (`tmp/calls-o3`, binaries in
`tmp/calls-bench/bin/perl-rc-*`, data in `tmp/calls-bench/rc-x.time` and
`rc-core.time`). Calls cost more on that build: the base averages 2122
Ir over the 24 cases against 1927 without RC. Commit 4 (inline `@_`
shift) never applies there because `@_` is real, and commit 7 was
compiled out, so commits 11 and 12 add RC forms of both.

| case | base | tip before 11-12 | + commit 11 | + commit 12 |
| --- | ---: | ---: | ---: | ---: |
| my ($a) = @_ | 951 | 787 | 787 | 787 |
| my ($a,$b,$c) = @_ | 1417 | 1127 | 1127 | 1127 |
| my $a = shift | 969 | 962 | 836 | 836 |
| 3x shift | 1933 | 1914 | 1536 | 1536 |
| my ($a,$b)=@_; $a+$b | 1641 | 1351 | 1351 | 1313 |
| sig ($a,$b,$c) | 1382 | 1093 | 1093 | 1093 |
| sig ($a,$b) { $a+$b } | 1567 | 1328 | 1328 | 1290 |
| leaf `sub { 1 }` | 729 | 675 | 675 | 637 |
| fib(5) | 24435 | 20493 | 20493 | 20217 |
| accessor `my $s = shift` | 1920 | 1857 | 1728 | 1690 |
| call closure | 735 | 681 | 681 | 643 |
| make closure | 2910 | 2838 | 2838 | 2838 |
| **average (24 cases)** | 2122 | 1863 | 1836 | 1814 |

Methods, empty subs and the empty-arg cases are unchanged. Over the 48
`call::`, `func::shift` and `expr::array` cases of `t/perf/benchmarks`
the average goes from 854 at base to 782 before commits 11-12 and 781
after, with no case slower than base. Wall-clock was not measured.

## Where a call's time goes (tip)

`$x = f($i)` with `sub f { my ($n) = @_; $n + 1 }`, 1236 Ir per
iteration (base: 1316):

| function | Ir | notes |
| --- | ---: | --- |
| pp_entersub | 193 | frame push, `@_` set-up, arg copy |
| sv_setsv_flags | 126 | 3 scalar copies: into `$n`, return copy, into `$x` |
| pp_padrange | 118 | intro + fused `my ($n) = @_` |
| pp_iter | 112 | loop, not the call |
| leave_scope | 96 | clears `$n` |
| pp_leavesub | 93 | frame pop, `@_` clear |
| leave_adjust_stacks | 80 | return value copy (fast path) |
| pp_nextstate | 75 | 3 statements |
| runops, add, padsv, ... | rest | |

What is left is mostly irreducible without changing semantics: the frame
push/pop, the `@_` install/clear, the copies required by value
semantics, and the save stack. The large remaining items all need a
design decision (below).

## Commits

Oldest first on base `dd68fa4294`. Each was measured alone against its
parent (Ir per iteration). Cases not listed did not move.

1. `2a9839867f` **diag - keep the generated diagnostic helpers out of
   line** (XPerl-only). `regen/diag.pl` emits `PERL_DIAG_HELPER` /
   `PERL_DIAG_HELPER_NO_RET` (static, noinline, cold on GCC >= 4.3 and
   clang; `static inline` elsewhere). 3x shift 1421 -> 1393, sig3 1299
   -> 1283, accessor-shift 1714 -> 1693; average of call cases 1927
   -> 1914. Helps every hot function with a diagnostic site.
2. `43ac0cd2dd` **signatures - introduce consecutive parameters with one
   save entry** (Blead-port: suitable). New `OPpMULTIPARAM_PADRANGE`;
   one `SAVEt_CLEARPADRANGE` for all positional parameters and direct
   reads from `AvARRAY(@_)`. sig1 797 -> 761, sig3 1283 -> 1049,
   sig2_ret1 1450 -> 1315, defaults 1346 -> 1185 / 1391 -> 1157; empty
   signature 468 -> 476 (+8, accepted).
3. `c103e5496e` **padrange - assign my (...) = @_ without a list
   assignment** (Blead-port: suitable). Peep flags a void
   `my ($scalar, ...) = @_` aassign (`OPpASSIGN_MY_ARGS`); `pp_padrange`
   copies the arguments and skips the aassign, falling back when magic
   or references are involved. my1 874 -> 734, my3 1273 -> 1044,
   my2_ret1 1493 -> 1299, fib(5) 22068 -> 19968, args3_ret3 2408 ->
   2183; goto::args3 2231 -> 2243 (+12: its target's assign is not
   void).
4. `b274d942d3` **pp_shift - shift the plain @_ of a sub call inline**
   (Blead-port: suitable). 23 Ir per shift: 3x shift 1393 -> 1324,
   accessor-shift 1693 -> 1670. Not active on `PERL_RC_STACK` builds,
   where `@_` is real.
5. `c4d9b9d927` **sv_free2 - free a plain number or undef without
   sv_clear()** (Blead-port: suitable). 47 Ir per freed numeric temp:
   leaf_ret1 681 -> 634, fib(5) 19968 -> 18605, accessor 1346 -> 1299;
   make closure 2898 -> 2910 (+12, one more flag test per bodied free).
6. `58d23e487c` **signatures - inline the argument count check**
   (XPerl-only). ~40 Ir per signatured call: sig0 476 -> 435, sig3 1049
   -> 1010.
7. `b42e0da447` **leave_adjust_stacks - return a lone plain scalar
   without the loop** (Blead-port: suitable). 35 Ir per number/undef/ref
   returned in scalar context with no temps: leaf_ret1 634 -> 599,
   accessor 1299 -> 1264, fib(5) 18605 -> 18332. Adds return-copy tests
   to `t/op/sub.t`.
8. `41ce98e2e7` **sv_clear - look for class storage only when there is
   magic** (XPerl-only). ~20 Ir per freed array/hash/sub: `[1]` 1202 ->
   1181, `{a=>1}` 1515 -> 1497, make closure 2910 -> 2849.
9. `b573a0b323` **cv_undef - check for suspended frames only when the
   sub has magic** (XPerl-only). make closure 3021 -> 3002 (loop with a
   captured variable).
10. `82c3fdc6d2` **regexec - keep the diagnostic helpers inline in the
    regex engine** (XPerl-only). Fixes a regression from commit 1 found
    by the full `t/perf/benchmarks` run: with calls at its error sites,
    GCC compiled `S_regmatch` into a slower main loop (+657 Ir in
    `S_regmatch` alone on one case, no new calls). Regex cases had
    become 2-5% slower than base and blead, e.g. regex::slc::never 19715
    -> 20371, regex::intuit::an00_cl00_fx00_fl00 504506 -> 516549,
    regex::whilem::max_captures_fail 9471 -> 9940. Not caused by
    `regnext` going out of line (force-inlining it changed nothing) nor
    by the `cold` attribute. `regexec.c` (and hence `re.so`) now defines
    `PERL_DIAG_HELPERS_INLINE` before `perl.h`; the regex cases return
    to base (19710, 504501, 9466), nothing else moves. Doing the same in
    `sv.c` would recover 13-19 Ir on `sprintf` (func::sprintf::d 821 vs
    base 812) but costs 5-24 Ir on call and copy paths, so `sv.c` stays
    out of line.
11. `76c2d189d4` **pp_shift - run shift and pop without the stack
    wrapper** (Blead-port: suitable). On `PERL_RC_STACK` builds
    `pp_shift` went through `pp_wrap()`. Now native: the reference
    av_shift/av_pop returns from a real array moves to the stack. RC
    `-O3`: 126 Ir per shift (my1_shift 962 -> 836, my3_shift 1914 ->
    1536, accessor-shift 1857 -> 1728). Non-RC: +3 Ir per shift (3x
    shift 1324 -> 1333).
12. `61d1be3e2f` **leave_adjust_stacks - take the lone scalar return
    path with RC stack** (Blead-port: suitable). Commit 7's fast path
    was `#ifndef PERL_RC_STACK`. With a refcounted stack it now swaps
    the copy into the value's slot when the value is the only item in
    the frame. RC `-O3`: 38 Ir per scalar return (leaf_ret1 675 -> 637,
    fib(5) 20493 -> 20217). Non-RC builds unchanged.

Commit 2 was amended during the work to add a `(PADOFFSET)` cast to a
DEBUGGING-only assert (sign-compare warning on the threaded debug
build); the pre-amend tip is `backup/call-overhead-c4` (`47e7a54ec4`).
Commit 1 was later amended to define the `PERL_DIAG_HELPER` macros
outside the `PERL_NO_INLINE_FUNCTIONS` block, because
`porting/cpphdrcheck.t` test 6 includes `perldiag_helpers.inc` with that
macro set and failed in the first full-suite run; its message is
unchanged. Commits 2-10 were replayed on top; the tree differs from the
pre-rebase tip only in that `perl.h` block. The pre-rebase tip is
`backup/call-overhead-c10` (`8d8670efe1`). All commit IDs above are the
current ones.

### Tried and dropped

- **Single-scalar return fast path inside `pp_leavesub`** instead of
  `leave_adjust_stacks`: 17 Ir more saved on scalar returns, but every
  other call paid 8 Ir for `pp_leavesub`'s larger prologue. Net zero.
- **Copy loop instead of `memcpy` for `@_` in `pp_entersub`**: 1 arg -6,
  0 args +7, 3 args +2. glibc's small `memcpy` is already fine.
- **Specialising `sv_setsv` for argument copies**: it already has an
  inline bodyless fast path; nothing left to take.
- **`S_opmethod_stash` inlining**: the XPerl method lookup is already no
  slower than blead's overall.
- **`pp_nextstate`, `cx_popsub`, the `leave_scope` CLEARSV path**: same
  as blead and already tight.

## Design questions (not implemented)

Yves decided that `@_` elision and the method cache are bigger changes
than are in scope for now, so they were not implemented. They and the
other ideas below stay here with their expected gains.

1. **Elide `@_` for subs that never use it** (the "cheaper leaf-call
   frame" and "bind signature params from the argument stack" ideas).
   `pp_entersub` installs `@_`, copies the args in, and `cx_popsub`
   clears it; signatured subs read through it. Skipping it when the
   compiler sees no `@_`/`goto &`/`&f;` use, and binding signature
   parameters straight from the stack, would save roughly 40-60 Ir per
   call (6-10% of a small call). The cost is semantic: `caller` fills
   `@DB::args` from the frame's `@_`, and Carp's stack traces depend on
   it, so traces from such subs would lose their arguments unless the
   debugger/Carp path reconstructs them (e.g. keep the args on the stack
   frame and make `caller` read them from there). `@_` inside string
   eval also needs a story. This is a language/compat decision.
2. **Per-call-site method cache.** Of an empty method call's ~590 Ir,
   ~210 is lookup. A per-interpreter direct-mapped table keyed by the op
   (optrees are shared between ithreads, so not in the op), holding
   refcounted method name, stash and CV, validated by
   `PL_sub_generation + HvMROMETA(stash)->cache_gen`, would save about
   110-150 Ir per method call (-20% on `$o->m()`, ~-10% on an accessor).
   The blocker: a directly defined method is re-fetched from the stash
   on every call today, so a raw stash store such as `$Foo::{m} = \&new`
   (which does not bump the generation) takes effect immediately; with a
   cache it would not, unless the code also calls
   `mro::method_changed_in`, as is already required for inherited
   methods. Options: (a) accept and document that rule for direct
   methods too, (b) bump the generation on stash element stores and
   deletes (costs every stash store), (c) no cache. With (a) or (b) it
   is a moderate, self-contained change (new intrpvar, perl_clone and
   perl_destruct handling, tests for redefinition, @ISA changes,
   `local *glob`, stash deletes, string-eval and threads).
3. **Return-value copy elision.** `$x = f()` copies the value twice
   (into the mortal in `leave_adjust_stacks`, then into `$x`), and the
   mortal is freed at the next statement. Letting the callee's return
   write into the caller's target needs the call op to know its consumer
   (a new `entersub` private flag plus a target), which touches the
   frame layout and `caller`/`wantarray` paths. Expected gain ~60-80 Ir
   per scalar-returning call. A large redesign by your criteria; not
   tried.
4. **`PADTMP` argument copies.** `f($x + 1)` makes a mortal copy of each
   pad temporary argument in `pp_entersub`, because `@_` aliases it and
   a recursive call would overwrite the shared pad slot. Avoiding it
   needs per-depth pad temps or an RC stack; out of scope.

## Validation

Per revision, "focused" means the call-related list run under
`t/harness` with `TEST_JOBS`: op/sub*, signatures*, method*, caller,
local, goto, async*, generator*, die*, xperl_exception*,
xperl_diagpacks, require_errors, closure, args, lexsub, my*, aassign,
array, recurse, class*, class/*, comp/*, perf/*, re/pat*, uni/*,
lib/warnings, lib/B/Deparse*, ext/B/t/*, porting/regen (245 files on the
debug build; the -O3 runs used a similar list including op/sv*, op/ref,
op/weakref, Devel-Peek and porting/diag).

| commit | -O3 unthreaded focused | threaded DEBUGGING focused |
| --- | --- | --- |
| 1 `2a9839867f` (was `464b5f80f8`) | PASS | PASS (`tmp/calls-dbg-c1.log`) |
| 2 | PASS after updating `optree_signatures.t` expectations | PASS at pre-amend `a29895ed25` (`c2.log`) |
| 3 | PASS after updating `optree_misc.t` expectations | PASS at pre-amend `99d8a9d9c2` (`c3.log`) |
| 4 | PASS | PASS at pre-amend `47e7a54ec4` (`c4.log`) |
| 5 `c4d9b9d927` (was `64d4163148`) | PASS | PASS (`c5.log`) |
| 6 `58d23e487c` (was `595b313a71`) | PASS (212 files) | PASS (`c6.log`) |
| 7 `b42e0da447` (was `26a907efe3`) | PASS (215 files) | PASS (`c7.log`, pre-rebase IDs) |
| 8 `41ce98e2e7` (was `00e7b0ac90`) | PASS (class, free-path subset) | PASS (`c8.log`, pre-rebase IDs) |
| 9 `b573a0b323` (was `58fb8a8339`) | PASS (generator, async, sub subset) | PASS (`c9.log`, pre-rebase IDs) |
| 10 `82c3fdc6d2` | PASS (re/*, ext/re, porting/diag, regen, sub, signatures; at pre-rebase `8d8670efe1`) | covered by the full suite |
| 11 `76c2d189d4` | PASS (shift/pop, array, tie, sub, goto, caller, generator subset) | covered by the full suite |
| 12 `61d1be3e2f` | PASS (sub, args, signatures) | covered by the full suite |

Full core suite, once, on the final tip `61d1be3e2f`, threaded DEBUGGING
(`tmp/calls-dbg`, `TEST_JOBS=16 make -j16 test_harness`): PASS, all
tests successful (`tmp/calls-fullsuite-dbg.log`). An earlier full run on
the pre-rebase tip `8d8670efe1` failed only `porting/cpphdrcheck.t` test
6, which the amended commit 1 fixes
(`tmp/calls-fullsuite-dbg-8d8670efe1.log`).

Threaded DEBUGGING `PERL_RC_STACK` focused run (the same 245 files plus
op/args, push, splice, tiearray) at `61d1be3e2f` in `tmp/calls-o3`: PASS
(`tmp/calls-rcdbg-tip.log`).

Full `t/perf/benchmarks` file, base vs final tip, unthreaded `-O3`
(`tmp/calls-bench/full-cmp2.txt`): about 800 cases at least 1% faster,
20 at least 1% slower, average 9469 -> 9456. The regex cases slowed by
commit 1 are back to base. The slower cases are all small: 11 non-void
`expr::aassign` cases +3 to +13 Ir (the extra test commit 3 adds to
every list assignment), five `func::index::long_const*` +5 or +6,
`func::sprintf::d` and `foo_f0` +9 and +15 (`sv.c` keeps the out-of-line
diagnostic helpers, see commit 10), and two `expr::concat::mg` cases +24
(2355 -> 2379).

Wall-clock (XBench): not run. Workloads are prepared in
`tmp/calls-bench/wall/`.

## Next steps

1. Blead porting is parked per Yves. When it resumes, port commits 2, 3,
   4, 5, 7, 11 and 12 (`Blead-port: suitable`) on a `yves/` branch from
   `perl5/blead` and re-measure there.
2. `@_` elision and the method cache stay design questions only, per
   Yves; the method cache (option a) is the biggest remaining contained
   win for OO code.
3. Optional: `sprintf` could regain 9-15 Ir by keeping inline diagnostic
   helpers in a separate translation unit for the format code, if that
   is ever split out of `sv.c`.
4. Loops item: the `pp_iter` overhead noted above.
5. Run the wall-clock XBench comparison
   (`tmp/calls-bench/wall/run.pl BASEPERL TIPPERL`) on an idle machine.
